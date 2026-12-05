import Foundation
import os
import simd

/// Результат распознавания одного жеста.
struct SwipeResult {
    let gestureId: Int
    let candidates: [SwipeCandidate]
    let modelMs: Double
    let searchMs: Double
    let engineMs: Double
    let pointCount: Int
    let durationMs: Float
    let releaseTime: TimeInterval
}

/// Слово, набранное нажатиями: текст как в поле и ломаная через точки нажатий (TypingSuggester.gesture).
struct TypingRequest {
    let id: Int
    let text: String
    /// Точки нажатий по буквам text (0..1, как точки свайпа), для цены промаха по соседней клавише.
    let touches: [SIMD2<Float>]
    let x: [Float]
    let y: [Float]
    let t: [Float]
}

/// Подсказки к набранному слову: варианты по порядку, лучший первым.
struct TypingResult {
    let id: Int
    let options: [String]
    let engineMs: Double
}

/// Движок свайпа вне главного потока. Модель и словарь грузятся при открытии клавиатуры,
/// все обращения к SwipeRecognizer идут по одной последовательной очереди: движок не потокобезопасен,
/// а очередь сама сохраняет порядок жестов. Ответы возвращаются на главный поток в том же порядке.
final class SwipeService {
    enum State: Equatable {
        case loading
        case ready(loadMs: Double)
        case failed(String)
    }

    /// Состояние для главного потока.
    private(set) var state: State = .loading
    var onStateChange: ((State) -> Void)?

    private let queue = DispatchQueue(label: "net.sit30.keyboard.swipe", qos: .userInteractive)
    private var recognizer: SwipeRecognizer?        // только на queue
    private var language: KeyboardLanguage?         // язык словаря движка, только на queue
    private var keyPositions: [Character: SIMD2<Float>] = [:]  // центры клавиш в ширинах клавиши, только на queue
    private var keyScale = SIMD2<Float>(11, 4.5)                // 0..1 -> ширины клавиши, только на queue
    /// Личный словарь по языкам (PersonalDictionary): движку отдаётся словарь текущего языка, при смене
    /// языка - словарь нового. Язык -> слово строчными -> запись, только на queue.
    private var personalWords: [String: [String: PersonalWord]] = [:]
    /// Номер последнего запроса подсказок к набранному слову: устаревшие запросы в очереди пропускаются.
    private let latestTyping = OSAllocatedUnfairLock(initialState: 0)
    private let log = Logger(subsystem: "net.sit30.keyboard", category: "swipe")

    static let modelName = "honorable_sturgeon"
    static let topK = 5
    /// Вариантов движка для набранного слова больше: часть отсеет пересортировка по близости к набранному.
    static let typingTopK = 8
    /// Слов на дописывание берётся больше, чем покажем: короткие продолжения выигрывают у частых длинных.
    static let completionLimit = 8

    /// Раскладка на экране: язык, буквы клавиш и их центры 0..1 (KeyboardGeometry.letterCenters).
    /// keyScale - во сколько ширин клавиши помещаются 0..1 по x и по y: для цены промаха по соседней клавише.
    /// Первый вызов грузит модель и словарь, следующие меняют язык или только центры клавиш.
    /// Жесты, отправленные после вызова, распознаются уже с этой раскладкой: всё идёт по одной очереди.
    func configure(language: KeyboardLanguage, letters: String, x: [Float], y: [Float], keyScale: SIMD2<Float>) {
        queue.async { [weak self] in
            guard let self else { return }
            self.keyScale = keyScale
            self.keyPositions = Dictionary(zip(letters, zip(x, y)).map { ($0, SIMD2($1.0, $1.1) * keyScale) },
                                           uniquingKeysWith: { first, _ in first })
            let bundle = Bundle(for: SwipeService.self)
            guard let dictionary = bundle.path(forResource: language.dictionaryName, ofType: "trie") else {
                self.log.error("нет словаря \(language.dictionaryName, privacy: .public).trie в расширении")
                self.finishLoading(.failed("нет словаря \(language.dictionaryName)"))
                return
            }
            if let recognizer = self.recognizer {
                do {
                    if language == self.language {
                        try recognizer.setKeyLetters(letters, centersX: x, centersY: y)
                    } else {
                        let started = DispatchTime.now()
                        try recognizer.useDictionary(atPath: dictionary, keyLetters: letters, centersX: x, centersY: y)
                        self.language = language
                        recognizer.setPersonalWords(self.personalList(language.rawValue))
                        let ms = Self.milliseconds(since: started)
                        self.log.notice("язык \(language.rawValue, privacy: .public): словарь за \(ms, format: .fixed(precision: 1), privacy: .public) мс, слов \(recognizer.dictionaryWordCount, privacy: .public)")
                    }
                } catch {
                    self.log.error("раскладка не обновилась: \(error.localizedDescription, privacy: .public)")
                }
                return
            }
            let started = DispatchTime.now()
            guard let model = bundle.path(forResource: Self.modelName, ofType: "pte") else {
                self.finishLoading(.failed("нет модели в расширении"))
                return
            }
            do {
                let recognizer = try SwipeRecognizer(modelPath: model, dictionaryPath: dictionary,
                                                     keyLetters: letters, centersX: x, centersY: y)
                self.recognizer = recognizer
                self.language = language
                recognizer.setPersonalWords(self.personalList(language.rawValue))
                let ms = Self.milliseconds(since: started)
                self.log.notice("движок готов за \(ms, format: .fixed(precision: 1), privacy: .public) мс, язык \(language.rawValue, privacy: .public), слов \(recognizer.dictionaryWordCount, privacy: .public)")
                self.finishLoading(.ready(loadMs: ms))
            } catch {
                self.log.error("движок не загрузился: \(error.localizedDescription, privacy: .public)")
                self.finishLoading(.failed(error.localizedDescription))
            }
        }
    }

    // MARK: - Личный словарь

    /// Все слова личной базы языка (PersonalDictionary после чтения файлов): заменяют прежние.
    func setPersonalWords(_ words: [PersonalWord], language: String) {
        queue.async { [weak self] in
            guard let self else { return }
            self.personalWords[language] = Dictionary(words.map { ($0.key, $0) }, uniquingKeysWith: { _, last in last })
            if self.language?.rawValue == language { self.recognizer?.setPersonalWords(words) }
        }
    }

    /// Одно слово выучено или поменялось.
    func updatePersonalWord(_ word: PersonalWord, language: String) {
        queue.async { [weak self] in
            guard let self else { return }
            self.personalWords[language, default: [:]][word.key] = word
            if self.language?.rawValue == language { self.recognizer?.updatePersonalWord(word) }
        }
    }

    /// Слово забыто (key - строчными).
    func removePersonalWord(key: String, language: String) {
        queue.async { [weak self] in
            guard let self else { return }
            self.personalWords[language]?[key] = nil
            if self.language?.rawValue == language { self.recognizer?.removePersonalWord(forKey: key) }
        }
    }

    /// Написание слова в общем словаре языка (nil - такого слова нет): личная база учит только правильные слова.
    /// Ждёт очередь движка, поэтому звать только не с главного потока (PersonalDictionary - со своей очереди).
    func dictionarySpelling(of text: String, language: String) -> String? {
        dispatchPrecondition(condition: .notOnQueue(.main))
        return queue.sync {
            guard let recognizer, let language = KeyboardLanguage(rawValue: language),
                  let path = Bundle(for: SwipeService.self).path(forResource: language.dictionaryName, ofType: "trie")
            else { return nil }
            return recognizer.dictionarySpelling(of: text, dictionaryPath: path)
        }
    }

    private func personalList(_ language: String) -> [PersonalWord] {
        personalWords[language].map { Array($0.values) } ?? []
    }

    private static func milliseconds(since start: DispatchTime) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000
    }

    func recognize(_ gesture: SwipeGesture, id: Int, completion: @escaping (SwipeResult) -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            var candidates: [SwipeCandidate] = []
            var model = 0.0, search = 0.0, total = 0.0
            if let recognizer = self.recognizer {
                candidates = recognizer.recognizeX(gesture.x, y: gesture.y, t: gesture.t,
                                                   count: gesture.x.count, topK: Self.topK)
                model = recognizer.lastModelMs
                search = recognizer.lastSearchMs
                total = recognizer.lastTotalMs
            }
            let result = SwipeResult(gestureId: id, candidates: candidates, modelMs: model, searchMs: search,
                                     engineMs: total, pointCount: gesture.x.count, durationMs: gesture.durationMs,
                                     releaseTime: gesture.releaseTime)
            DispatchQueue.main.async { completion(result) }
        }
    }

    /// Подсказки к слову, набранному нажатиями (TypingSuggester): исправление движком и дописывание из словаря.
    /// Если, пока запрос ждал очереди, пришёл новый (нажата ещё буква), старый пропускается без ответа.
    func suggest(_ request: TypingRequest, completion: @escaping (TypingResult) -> Void) {
        latestTyping.withLock { $0 = request.id }
        queue.async { [weak self] in
            guard let self, let recognizer = self.recognizer,
                  self.latestTyping.withLock({ $0 }) == request.id else { return }
            var options: [String] = []
            var engineMs = 0.0
            let typedPath = recognizer.path(forText: request.text)
            if !typedPath.isEmpty {
                var engine: [SwipeCandidate] = []
                if request.x.count >= 2 {
                    engine = recognizer.recognizeX(request.x, y: request.y, t: request.t,
                                                   count: request.x.count, topK: Self.typingTopK)
                    engineMs = recognizer.lastTotalMs
                }
                let edits = TypingSuggester.edits(of: Array(typedPath), keys: self.keyPositions)
                // недописанное слово с опечаткой: «спсиб» → начало «спасиб» → «спасибо»
                let fuzzy = typedPath.count >= 3 ? recognizer.completions(forPaths: edits, limit: 3) : []
                options = TypingSuggester.rank(typed: request.text, typedPath: typedPath,
                                               own: recognizer.words(forPaths: [typedPath]).first,
                                               corrections: recognizer.words(forPaths: edits),
                                               engine: engine,
                                               completions: recognizer.completions(forPrefix: request.text,
                                                                                   limit: Self.completionLimit),
                                               fuzzyCompletions: fuzzy,
                                               path: { recognizer.path(forText: $0) },
                                               touches: request.touches.map { $0 * self.keyScale },
                                               keys: self.keyPositions).map(\.text)
            }
            let result = TypingResult(id: request.id, options: options, engineMs: engineMs)
            DispatchQueue.main.async { completion(result) }
        }
    }

    deinit {
        log.notice("движок освобождён")  // проверка: закрытая клавиатура не держит прежний движок в памяти
    }

    private func finishLoading(_ newState: State) {
        DispatchQueue.main.async {
            self.state = newState
            self.onStateChange?(newState)
        }
    }
}
