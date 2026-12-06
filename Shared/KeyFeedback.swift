import AudioToolbox
import UIKit

/// Звук и виброотклик нажатия клавиш: «Звуки», «Виброотклик клавиш» и «Сила виброотклика» (приложение →
/// «Звуки и вибрации», файл `settings` общей папки). Клавиатура откликается в момент касания клавиши,
/// повтор «стереть» по удержанию - только звуком, долгое нажатие (окошко, меню глобуса, режим курсора, голос) -
/// только вибрацией.
/// Приложение даёт попробовать тот же звук и ту же вибрацию.
///
/// Звук - стандартные звуки клавиатуры iOS (буква или знак, «стереть», служебная клавиша) через системные звуки:
/// в беззвучном режиме их нет, громкость - как у звонка и уведомлений. Вибрация - удар UIImpactFeedbackGenerator
/// с силой по ползунку. Клавиатуре iOS даёт звук и вибрацию только с полным доступом (без него у неё нет
/// динамика), поэтому без доступа клавиатура их и не просит.
final class KeyFeedback {
    /// Системные звуки клавиатуры iOS.
    enum Sound: SystemSoundID {
        /// Буквы, цифры и знаки.
        case input = 1104
        /// «Стереть».
        case delete = 1155
        /// Пробел, ввод, Shift, «123», глобус.
        case modifier = 1156
    }

    private var sound = false
    private var haptics = false
    private var strength = UserWordsSettings().hapticStrength
    private var generator: UIImpactFeedbackGenerator?

    /// Значения из файла `settings`; allowed - можно ли откликаться (у клавиатуры - есть ли полный доступ).
    func apply(_ settings: UserWordsSettings, allowed: Bool = true) {
        sound = allowed && settings.sound
        haptics = allowed && settings.haptics
        strength = settings.hapticStrength
        if haptics { prepare() } else { generator = nil }
    }

    /// Палец коснулся клавиши. repeated - повтор «стереть» по удержанию: только звук, иначе при долгом
    /// стирании телефон дрожит без перерыва.
    func keyDown(_ sound: Sound, repeated: Bool = false) {
        if haptics, !repeated { vibrate(strength: strength) }
        if self.sound { play(sound) }
    }

    /// Сработало долгое нажатие: окошко знаков, меню глобуса, режим курсора, начало записи голоса.
    /// Только вибрация: выключенный «Виброотклик клавиш» гасит всю вибрацию клавиатуры.
    func keyHeld() {
        if haptics { vibrate(strength: strength) }
    }

    /// Удар силой strength (0...1): тот же у клавиш и у пробы в приложении.
    func vibrate(strength: Double) {
        let generator = prepare()
        generator.impactOccurred(intensity: Self.intensity(strength))
        generator.prepare()  // следующее касание - без задержки на запуск вибромотора
    }

    func play(_ sound: Sound) {
        AudioServicesPlaySystemSound(sound.rawValue)
    }

    @discardableResult
    private func prepare() -> UIImpactFeedbackGenerator {
        if let generator { return generator }
        let made = UIImpactFeedbackGenerator(style: .rigid)
        made.prepare()
        generator = made
        return made
    }

    /// Положение ползунка в силу удара: на левом краю отклик слабый, но ещё чувствуется.
    static func intensity(_ strength: Double) -> CGFloat {
        CGFloat(0.25 + 0.75 * min(max(strength, 0), 1))
    }
}
