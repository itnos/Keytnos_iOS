import Foundation
import os

/// Слово, которое человек закончил набирать (TextInput): его учит личная база.
struct CommittedWord: Equatable {
    /// Как стоит в тексте.
    let text: String
    /// Регистр выбрал человек. false - заглавная только из-за начала предложения (Shift включила клавиатура).
    let explicitCase: Bool
    /// Человек сам оставил своё написание вместо исправления (нажал своё слово в кавычках в строке подсказок).
    /// Если такого слова нет ни в словаре, ни в базе, клавиатура предложит добавить его в мои слова.
    let confirmed: Bool
}

/// Что стало с законченным словом в личной базе.
enum LearnResult {
    /// Слово из словаря или уже своё: счётчик +1.
    case learned
    /// Слова нет ни в общем словаре, ни в базе: само не учится, его можно только добавить (add).
    case unknown
    /// Обучение выключено в приложении или это не слово.
    case skipped
}

/// Личная база слов в клавиатуре.
///
/// Учит слова, которые человек заканчивает набирать, и отдаёт их движку вторым словарём (SwipeService →
/// SwipeRecognizer): частые слова человека поднимаются в свайпе и подсказках. Сами учатся только слова
/// из общего словаря, в его написании (опечатка после пробела в базу не попадает); новое слово (имя, «щас»)
/// попадает в базу, только когда человек сам его добавил (add). Сохраняет выученное в общую папку, если у клавиатуры полный
/// доступ, иначе - отложенными правками в свою папку (переедут в общую, когда доступ включат). Правки человека
/// из приложения (добавить, удалить, очистить, выключатель обучения) и загрузку из файла («Перенос данных»)
/// читает при каждом открытии клавиатуры. Нецензурные слова (ProfanityWords) идут движку вместе с базой, пока включён
/// их переключатель, и учатся так же, как словарные.
/// Устройство файлов - Shared/UserWords.swift. Всё состояние живёт на своей очереди: главный поток файлов не ждёт.
final class PersonalDictionary {
    private let queue = DispatchQueue(label: "net.sit30.keytnos.userwords", qos: .utility)
    private let swipeService: SwipeService
    private let log = Logger(subsystem: "net.sit30.keytnos", category: "userwords")

    private struct State {
        var base = UserWordList()          // база из общей папки, как прочитана
        var baseDate: Date?                // время изменения её файла: перечитывать только новую
        var edits: [UserWordEdit] = []     // правки человека из приложения
        var editsDate: Date?
        var imported = UserWordList()      // загрузка из файла (приложение, «Перенос данных»)
        var importDate: Date?
        var delta = UserWordList()         // выученное и забытое, ещё не записанное в общую базу
        var effective = UserWordList()     // база + правки + delta: этим пользуется клавиатура
    }
    private var states: [String: State] = [:]   // только на queue
    private var loaded = false
    private var learning = true
    /// «Нецензурные слова» (приложение → «Персонализация»): слова ProfanityWords идут движку.
    private var profanity = true
    private var fullAccess = false
    private var unsaved = 0
    /// Последнее выученное слово и как было до него: «стереть» сразу после конца слова отменяет выученное.
    private var last: (language: String, key: String, effective: UserWord?, delta: UserWord?)?

    /// Сохранять после стольких выученных слов (и всегда, когда клавиатура закрывается).
    static let saveEvery = 20

    init(swipeService: SwipeService) {
        self.swipeService = swipeService
    }

    /// Клавиатура открылась: перечитать изменившиеся файлы (база, правки приложения, выключатель)
    /// и отдать слова движку. fullAccess - UIInputViewController.hasFullAccess.
    func reload(fullAccess: Bool) {
        queue.async { [self] in
            self.fullAccess = fullAccess
            load()
        }
    }

    /// Слово закончено: счётчик +1, если это правильное слово (из общего словаря или уже своё).
    /// completion - на главном потоке.
    func learn(_ word: CommittedWord, language: String, completion: ((LearnResult) -> Void)? = nil) {
        queue.async { [self] in
            let result = learnNow(word, language: language)
            if let completion { DispatchQueue.main.async { completion(result) } }
        }
    }

    private func learnNow(_ word: CommittedWord, language: String) -> LearnResult {
        if !loaded { load() }
        guard learning, UserWords.isWord(word.text), var state = states[language] else { return .skipped }
        let key: String, surface: String
        if let spelling = swipeService.dictionarySpelling(of: word.text, language: language) {
            // слово словаря - в словарном написании: «еще» → «ещё», «москва» → «Москва», «Привет» → «привет»
            key = spelling.lowercased()
            surface = spelling
        } else if let own = state.effective.words[word.text.lowercased()] {
            key = word.text.lowercased()  // своё новое слово, добавленное раньше
            surface = own.surface
        } else if language == ProfanityWords.language, profanity,
                  let listed = ProfanityWords.entry(word.text.lowercased()) {
            key = word.text.lowercased()  // нецензурное: в общем словаре его нет, написание из списка
            surface = listed.surface
        } else {
            return .unknown
        }
        let now = UserWords.now
        last = (language, key, state.effective.words[key], state.delta.words[key])
        state.delta.learn(key: key, surface: surface, confirmed: false, at: now)
        state.effective.learn(key: key, surface: surface, confirmed: false, at: now)
        states[language] = state
        publish(key, state.effective.words[key], language: language)
        unsaved += 1
        if unsaved >= Self.saveEvery { persist() }
        return .learned
    }

    /// Человек сам добавил новое слово из строки подсказок («Добавить в мои слова»). Сохраняется сразу.
    func add(_ word: CommittedWord, language: String) {
        queue.async { [self] in
            if !loaded { load() }
            guard UserWords.isWord(word.text), var state = states[language] else { return }
            let key = word.text.lowercased()
            // заглавная из-за начала предложения не запоминается: «Щас» в начале фразы → «щас»
            let surface = word.explicitCase ? word.text : (state.effective.words[key]?.surface ?? UserWords.lowercasedFirst(word.text))
            let now = UserWords.now
            state.delta.learn(key: key, surface: surface, confirmed: true, at: now)
            state.effective.learn(key: key, surface: surface, confirmed: true, at: now)
            states[language] = state
            publish(key, state.effective.words[key], language: language)
            persist()
        }
    }

    /// «Стереть» сразу после конца слова вернуло его под курсор: выученное отменяется.
    func revert(_ word: CommittedWord, language: String) {
        queue.async { [self] in
            guard let last, last.language == language, last.key == word.text.lowercased(),
                  var state = states[language] else { return }
            state.effective.words[last.key] = last.effective
            state.delta.words[last.key] = last.delta
            states[language] = state
            self.last = nil
            unsaved = max(0, unsaved - 1)
            publish(last.key, last.effective, language: language)
        }
    }

    /// Забыть слово (долгое нажатие на подсказку). Сохраняется сразу.
    func forget(_ text: String, language: String) {
        queue.async { [self] in
            guard var state = states[language] else { return }
            let key = text.lowercased()
            state.effective.words[key] = nil
            state.delta.forget(key: key, at: UserWords.now, keepMark: true)
            states[language] = state
            publish(key, nil, language: language)  // слово из нецензурных остаётся с частотой списка, пока он включён
            persist()
        }
    }

    /// Есть ли слово в личной базе. Ответ на главном потоке.
    func contains(_ text: String, language: String, completion: @escaping (Bool) -> Void) {
        queue.async { [self] in
            var has = false
            if let word = states[language]?.effective.words[text.lowercased()] {
                has = word.count > 0 || word.isOwn
            }
            DispatchQueue.main.async { completion(has) }
        }
    }

    /// Записать выученное (клавиатура закрывается).
    func save() {
        queue.async { [self] in
            if unsaved > 0 || states.values.contains(where: { !$0.delta.words.isEmpty }) { persist() }
        }
    }

    // MARK: - Файлы

    private func load() {
        let shared = UserWordsFiles.sharedFolder
        let settings = shared.map(UserWordsFiles.readSettings) ?? UserWordsSettings()
        learning = settings.learning
        let profanityChanged = settings.profanity != profanity
        profanity = settings.profanity
        var pending = false
        for language in UserWords.languages {
            var state = states[language] ?? State()
            // переключили нецензурные слова: базу этого языка движку отдать заново
            var changed = !loaded || (profanityChanged && language == ProfanityWords.language)
            if let shared {
                let wordsURL = UserWordsFiles.words(shared, language)
                let wordsDate = UserWordsFiles.modified(wordsURL)
                if !loaded || wordsDate != state.baseDate {
                    state.base = UserWordsFiles.read(wordsURL).map(UserWordList.init(text:)) ?? UserWordList()
                    state.baseDate = wordsDate
                    changed = true
                }
                let importURL = UserWordsFiles.importFile(shared, language)
                let importDate = UserWordsFiles.modified(importURL)
                if !loaded || importDate != state.importDate {
                    state.imported = UserWordsFiles.read(importURL).map(UserWordList.init(text:)) ?? UserWordList()
                    state.importDate = importDate
                    changed = true
                }
                let editsURL = UserWordsFiles.edits(shared, language)
                let editsDate = UserWordsFiles.modified(editsURL)
                if !loaded || editsDate != state.editsDate {
                    state.edits = UserWordsFiles.read(editsURL).map(UserWordEdit.parse) ?? []
                    state.editsDate = editsDate
                    changed = true
                }
            }
            if !loaded, let folder = UserWordsFiles.privateFolder,
               let text = UserWordsFiles.read(UserWordsFiles.delta(folder, language)) {
                state.delta = UserWordList(text: text)  // выученное без полного доступа в прошлые разы
            }
            if changed {
                state.effective = Self.combine(state)
                publishAll(state.effective, language: language)
            }
            if !state.delta.words.isEmpty || state.edits.contains(where: { $0.time > state.base.appliedEdits })
                || state.imported.appliedImport > state.base.appliedImport {
                pending = true
            }
            states[language] = state
        }
        loaded = true
        log.notice("личная база: ru \(self.states["ru"]?.effective.words.count ?? 0, privacy: .public), en \(self.states["en"]?.effective.words.count ?? 0, privacy: .public), полный доступ \(self.fullAccess, privacy: .public), учиться \(self.learning, privacy: .public), нецензурные \(self.profanity, privacy: .public)")
        // с полным доступом сразу переносим в общую базу отложенное и правки приложения
        if fullAccess, pending { persist() }
    }

    /// База + ещё не внесённая загрузка из файла и правки приложения (по порядку времени) + отложенные правки
    /// клавиатуры. Правки приложения применяются и к отложенным: удалённое в приложении после употребления
    /// не возвращается при слиянии.
    private static func combine(_ state: State) -> UserWordList {
        var base = state.base
        base.applyPending(import: state.imported, edits: state.edits)
        var delta = state.delta
        delta.apply(state.edits, addsWords: false)
        base.merge(delta)
        return base
    }

    private func persist() {
        unsaved = 0
        last = nil  // записанное уже не отменить: отмена вернула бы отложенные правки второй раз
        let now = UserWords.now
        var savedShared = false
        if fullAccess, let shared = UserWordsFiles.sharedFolder {
            savedShared = true
            for language in UserWords.languages {
                guard var state = states[language] else { continue }
                let hasEdits = state.edits.contains { $0.time > state.base.appliedEdits }
                let hasImport = state.imported.appliedImport > state.base.appliedImport
                guard !state.delta.words.isEmpty || hasEdits || hasImport else { continue }
                let url = UserWordsFiles.words(shared, language)
                // базу могла записать клавиатура в другом приложении: берём свежую
                var base = UserWordsFiles.read(url).map(UserWordList.init(text:)) ?? state.base
                base.applyPending(import: state.imported, edits: state.edits)
                var delta = state.delta
                delta.apply(state.edits, addsWords: false)
                base.merge(delta)
                base.prune(at: now)
                base.appliedEdits = max(base.appliedEdits, state.edits.map(\.time).max() ?? 0)
                base.saved = now
                do {
                    try UserWordsFiles.write(base.text, to: url)
                    state.base = base
                    state.baseDate = UserWordsFiles.modified(url)
                    state.delta = UserWordList()
                    state.effective = base
                    states[language] = state
                    if let folder = UserWordsFiles.privateFolder {
                        try? FileManager.default.removeItem(at: UserWordsFiles.delta(folder, language))
                    }
                } catch {
                    log.error("база \(language, privacy: .public) не записалась в общую папку: \(error.localizedDescription, privacy: .public)")
                    savedShared = false
                }
            }
        }
        guard !savedShared, let folder = UserWordsFiles.privateFolder else { return }
        // без полного доступа (или запись не удалась) - отложенные правки в свою папку
        for language in UserWords.languages {
            guard let state = states[language] else { continue }
            let url = UserWordsFiles.delta(folder, language)
            if state.delta.words.isEmpty {
                try? FileManager.default.removeItem(at: url)
            } else {
                do {
                    try UserWordsFiles.write(state.delta.text, to: url)
                } catch {
                    log.error("отложенные слова \(language, privacy: .public) не записались: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
    }

    // MARK: - Движок

    private func publishAll(_ list: UserWordList, language: String) {
        let now = UserWords.now
        var keys = Set(list.words.keys)
        if language == ProfanityWords.language, profanity { keys.formUnion(ProfanityWords.all.keys) }
        let words = keys.compactMap { engineWord($0, list.words[$0], language: language, now: now) }
        swipeService.setPersonalWords(words, language: language)
    }

    private func publish(_ key: String, _ word: UserWord?, language: String) {
        if let entry = engineWord(key, word, language: language, now: UserWords.now) {
            swipeService.updatePersonalWord(entry, language: language)
        } else {
            swipeService.removePersonalWord(key: key, language: language)
        }
    }

    /// Слово key для движка: из базы, из нецензурных слов (частота - большая из двух) или nil - движку оно не нужно.
    /// Нецензурные слова выключены - их нет и среди выученных; в «Моих словах» они остаются: их добавил сам человек.
    private func engineWord(_ key: String, _ word: UserWord?, language: String, now: TimeInterval) -> PersonalWord? {
        let listed = language == ProfanityWords.language ? ProfanityWords.entry(key) : nil
        if listed != nil, !profanity {
            guard let word, word.isOwn else { return nil }
            return PersonalWord(key: key, surface: word.surface, frequency: word.frequency(at: now), own: true)
        }
        guard let word, word.count > 0 || word.isOwn else {
            return listed.map { PersonalWord(key: key, surface: $0.surface, frequency: $0.frequency, own: false) }
        }
        return PersonalWord(key: key, surface: word.surface, frequency: max(word.frequency(at: now), listed?.frequency ?? 0),
                            own: word.isOwn)
    }
}
