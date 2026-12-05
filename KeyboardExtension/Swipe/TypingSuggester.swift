import CoreGraphics
import simd

/// Подсказки к слову, набранному нажатиями.
///
/// Откуда берутся варианты:
/// - движок FUTO, тот же, что у свайпа: точки нажатий соединяются в ломаную и распознаются как жест
///   (опыт на Mac: из 20 слов с опечатками и без 18 исправлены первым вариантом);
/// - слова словаря на одну правку от набранного: пропущенная или лишняя буква, переставленные соседние,
///   соседняя клавиша вместо нужной. Так находятся слова, которых движок не видит: при переставленных
///   буквах («пирвет») путь пальца идёт не туда;
/// - дописывание: слова словаря, которые начинаются с набранного (движок всегда ищет целое слово),
///   и с начал на одну правку от набранного («спсиб» → «спасиб…» → «спасибо»).
///
/// Цена варианта (меньше - лучше) складывается из трёх частей, все в одних единицах:
/// - ошибки набора: не та буква - по точке касания: 0,5 · (d² до нужной клавиши - d² до нажатой), d в ширинах
///   клавиши, от 0,15 до 1,2 (точное нажатие соседней по ряду - 0,5, на ряд ниже или выше - 1,1); пропущенная
///   или лишняя буква 0,8 (повтор той же буквы 0,4), переставленные соседние 0,6;
/// - недописанный хвост: первая буква 0,4, следующие по 0,15;
/// - редкость слова по частоте словаря AOSP (0..255): (255 - частота) · 0,01. Вес подобран на стенде
///   на словах с опечатками: с большим весом частые книжные слова словаря вытесняют верные исправления
///   («привт» → «привело» вместо «привет»), с меньшим редкие слова обходят частые;
/// - дописывание от начала с опечаткой: ещё 0,1 (и ошибка, и недописанное слово сразу);
/// - у вариантов движка ещё место в его списке: 0,15 за место. Порядок движка учитывает весь путь пальца,
///   но для нажатий он смещён: буквы на прямой между нажатиями движок считает пройденными, как в свайпе
///   («привт» → «приват» выше «привет»), поэтому вес места небольшой.
/// Набранное слово, если оно есть в словаре, получает скидку 1,0: человек скорее набрал то, что хотел.
/// Свои слова из «Моих слов» (фамилии, email) - вне общей цены: начало набрано (не больше одной опечатки) -
/// они первыми, раньше любых словарных.
/// Считается на очереди SwipeService, как и сам движок.
enum TypingSuggester {
    /// Сколько вариантов нужно строке подсказок.
    static let limit = 3

    /// Ломаная через точки нажатий (0..1) с ровной скоростью быстрого свайпа - на таком жесте движок и проверяли.
    /// area - размер области букв в pt (KeyboardGeometry.lettersArea): по нему считается время между точками.
    static func gesture(through points: [CGPoint], area: CGSize) -> (x: [Float], y: [Float], t: [Float]) {
        guard let first = points.first else { return ([], [], []) }
        let speed: CGFloat = 900               // pt/с
        let step: CGFloat = 1000.0 / 60.0      // мс между точками
        var x = [Float(first.x)], y = [Float(first.y)], t: [Float] = [0]
        var time: CGFloat = 0
        for (a, b) in zip(points, points.dropFirst()) {
            let length = hypot((b.x - a.x) * area.width, (b.y - a.y) * area.height)
            let steps = max(2, Int((length / speed * 1000 / step).rounded(.up)))
            for s in 1...steps {
                let f = CGFloat(s) / CGFloat(steps)
                time += step
                x.append(Float(a.x + (b.x - a.x) * f))
                y.append(Float(a.y + (b.y - a.y) * f))
                t.append(Float(time))
            }
        }
        return (x, y, t)
    }

    /// Буквенные формы на одну правку от набранного - их ищут в словаре (SwipeRecognizer.words(forPaths:)).
    static func edits(of typed: [Character], keys: [Character: SIMD2<Float>]) -> [String] {
        guard typed.count >= 2 else { return [] }
        let letters = Array(keys.keys)
        var out = Set<String>()
        for i in typed.indices {
            var extra = typed
            extra.remove(at: i)
            out.insert(String(extra))                       // лишняя буква
            if i + 1 < typed.count, typed[i] != typed[i + 1] {
                var swapped = typed
                swapped.swapAt(i, i + 1)
                out.insert(String(swapped))                 // переставленные соседние
            }
            if let p = keys[typed[i]] {
                for c in letters where c != typed[i] {
                    guard let q = keys[c], simd_distance(p, q) < neighborDistance else { continue }
                    var near = typed
                    near[i] = c
                    out.insert(String(near))                // соседняя клавиша
                }
            }
        }
        for i in 0...typed.count {
            for c in letters {
                var missing = typed
                missing.insert(c, at: i)
                out.insert(String(missing))                 // пропущенная буква
            }
        }
        out.remove(String(typed))
        return Array(out)
    }

    /// Варианты по порядку, лучший первым, в написании словаря (регистр под набранное подгоняет TextInput),
    /// с ценой для проверки. typed - как набрано, typedPath - его буквенная форма (SwipeRecognizer.path),
    /// own - само набранное слово, если оно есть в словаре. keys - центры клавиш в ширинах клавиши,
    /// touches - точки касаний по буквам typedPath в тех же единицах (не совпало число - берутся центры клавиш).
    static func rank(typed: String, typedPath: String, own: SwipeCandidate?, corrections: [SwipeCandidate],
                     engine: [SwipeCandidate], completions: [SwipeCandidate], fuzzyCompletions: [SwipeCandidate],
                     path: (String) -> String,
                     touches: [SIMD2<Float>], keys: [Character: SIMD2<Float>]) -> [(text: String, cost: Float)] {
        let typedLetters = Array(typedPath)
        let touches = touches.count == typedLetters.count ? touches : typedLetters.map { keys[$0] ?? .zero }
        let maxError = maxError(forLength: typedLetters.count)
        var scored: [(text: String, cost: Float)] = []
        // само набранное слово и другие его написания: «все» → «всё», «еще» → «ещё», «москва» → «Москва»
        if let own {
            // набрано своё слово из «Моих слов» целиком - оно первым, как и при дописывании
            let base = own.own ? -ownWordPriority : rarity(own.frequency) - ownWordBonus
            for (i, surface) in own.surfaces.enumerated() {
                let exact = surface.lowercased() == typed.lowercased()
                scored.append((surface, base + (exact ? 0 : 0.05) + Float(i) * 0.01))
            }
        }
        func add(_ candidate: SwipeCandidate, penalty: Float) {
            let m = match(typedLetters, Array(path(candidate.word)), touches: touches, keys: keys)
            if candidate.own {
                // своё слово из «Моих слов» - первым, если набранное - его начало;
                // длинный хвост почти не мешает: «вко» → «ВКонтакте», «nam» → «name@example.com». С опечаткой (не больше одной) -
                // только если набранное само не слово: «окон» остаётся «окон», а не «ВКонтакте»
                let allowed = m.error == 0 || (own == nil && m.error <= min(maxError, 1.0))
                guard typedLetters.count >= 2, allowed else { return }
                scored.append((candidate.word, m.error + m.tail * ownTailWeight - ownWordPriority))
                return
            }
            guard m.error <= maxError else { return }
            scored.append((candidate.word, m.error + m.tail + rarity(candidate.frequency) + penalty))
        }
        corrections.forEach { add($0, penalty: 0) }
        completions.forEach { add($0, penalty: 0) }
        fuzzyCompletions.forEach { add($0, penalty: fuzzyCompletionCost) }
        for (i, candidate) in engine.enumerated() { add(candidate, penalty: Float(i) * engineRankCost) }
        // равная цена - порядок добавления
        let ordered = scored.enumerated().sorted { ($0.element.cost, $0.offset) < ($1.element.cost, $1.offset) }
        var out: [(text: String, cost: Float)] = []
        for item in ordered.map(\.element) where !out.contains(where: { $0.text.lowercased() == item.text.lowercased() }) {
            out.append(item)
            if out.count == limit { break }
        }
        return out
    }

    static let engineRankCost: Float = 0.15
    /// Дописывание от начала с опечаткой («спсиб» → «спасибо»): и ошибка, и недописанное слово сразу - реже.
    static let fuzzyCompletionCost: Float = 0.1
    /// Вес редкости слова на единицу частоты AOSP.
    static let rarityWeight: Float = 0.01
    static let ownWordBonus: Float = 1.0
    /// Свои слова из «Моих слов» идут раньше любых других: скидка больше всех остальных частей цены.
    static let ownWordPriority: Float = 3.0
    /// Недописанный хвост своего слова почти бесплатен: человек сам добавил его, чтобы не набирать целиком.
    static let ownTailWeight: Float = 0.1
    /// Клавиши ближе этого (в ширинах клавиши) - соседние: по ряду, над, под и наискосок.
    static let neighborDistance: Float = 1.9

    /// Редкость слова: 0 у самых частых, около 2,5 у самых редких.
    static func rarity(_ frequency: Int) -> Float {
        Float(255 - min(max(frequency, 0), 255)) * rarityWeight
    }

    /// Сопоставление набранного со словом словаря: error - опечатки (исправленное расстояние Дамерау-Левенштейна
    /// с ценой ошибок нажатия), tail - буквы слова после набранного (слово ещё не дописано).
    /// Из всех способов разбить слово на «набранное с опечатками» и «хвост» берётся самый дешёвый.
    static func match(_ typed: [Character], _ word: [Character], touches: [SIMD2<Float>],
                      keys: [Character: SIMD2<Float>]) -> (error: Float, tail: Float) {
        let n = typed.count, m = word.count
        if n == 0 { return (0, tailCost(m)) }
        if m == 0 { return (Float(n), 0) }
        var d = [[Float]](repeating: [Float](repeating: 0, count: m + 1), count: n + 1)
        for i in 1...n { d[i][0] = d[i - 1][0] + extraCost(typed, i) }
        for j in 1...m { d[0][j] = d[0][j - 1] + missingCost(word, j) }
        for i in 1...n {
            for j in 1...m {
                var best = d[i - 1][j - 1] + substitutionCost(typed[i - 1], word[j - 1], touch: touches[i - 1], keys: keys)
                best = min(best, d[i - 1][j] + extraCost(typed, i))
                best = min(best, d[i][j - 1] + missingCost(word, j))
                if i > 1, j > 1, typed[i - 1] == word[j - 2], typed[i - 2] == word[j - 1], typed[i - 1] != typed[i - 2] {
                    best = min(best, d[i - 2][j - 2] + 0.6)  // переставлены соседние буквы: «пирвет»
                }
                d[i][j] = best
            }
        }
        var result = (error: d[n][m], tail: Float(0))
        for j in 0..<m where d[n][j] + tailCost(m - j) < result.error + result.tail {
            result = (d[n][j], tailCost(m - j))
        }
        return result
    }

    /// Недописанные буквы: первая дороже, следующие дешевле.
    private static func tailCost(_ count: Int) -> Float {
        count == 0 ? 0 : 0.4 + 0.15 * Float(count - 1)
    }

    /// Предел опечаток: чем длиннее слово, тем больше ошибок в нём можно простить.
    private static func maxError(forLength n: Int) -> Float {
        switch n {
        case ...2: return 0.5
        case 3: return 1.0
        case 4...5: return 1.5
        case 6...8: return 2.0
        default: return 2.5
        }
    }

    /// Лишняя буква в набранном; повтор той же буквы («приввет») - мелкая ошибка.
    private static func extraCost(_ typed: [Character], _ i: Int) -> Float {
        i > 1 && typed[i - 1] == typed[i - 2] ? 0.4 : 0.8
    }

    /// Пропущенная буква; пропущенный повтор («клас» вместо «класс») - мелкая ошибка.
    private static func missingCost(_ word: [Character], _ j: Int) -> Float {
        j > 1 && word[j - 1] == word[j - 2] ? 0.4 : 0.8
    }

    /// Нажата буква a там, где по слову нужна b: чем ближе касание к клавише b (по сравнению с клавишей a),
    /// тем мельче ошибка. Касание у края клавиши в сторону b стоит дешевле точного нажатия в центр a.
    private static func substitutionCost(_ a: Character, _ b: Character, touch: SIMD2<Float>,
                                         keys: [Character: SIMD2<Float>]) -> Float {
        if a == b { return 0 }
        guard let pressed = keys[a], let wanted = keys[b] else { return 1.2 }
        let cost = 0.5 * (simd_distance_squared(touch, wanted) - simd_distance_squared(touch, pressed))
        return min(max(cost, 0.15), 1.2)
    }
}
