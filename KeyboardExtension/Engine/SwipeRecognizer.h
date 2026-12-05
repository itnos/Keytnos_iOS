// Мост от Swift к движку FUTO Swipe (C++): модель-энкодер через ExecuTorch, общий словарь MappedTrie
// и личный словарь человека (слова, которые он набирает сам; собирается в памяти из UserWords).
// Класс не потокобезопасен, как и сам swipe_decoder::SwipeEngine: создавать и звать с одной
// последовательной очереди (SwipeService.swift), не с главного потока.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Слово-кандидат для одного жеста.
NS_SWIFT_NAME(SwipeCandidate)
@interface KBSwipeCandidate : NSObject
/// Написание, которое отдал движок: самое частое для этой буквенной формы.
@property (nonatomic, readonly, copy) NSString *word;
/// Все написания из словаря по убыванию частоты, первое равно word. Для «все» - «все», «всё».
@property (nonatomic, readonly, copy) NSArray<NSString *> *surfaces;
/// Итоговая оценка движка (больше - лучше), для журнала.
@property (nonatomic, readonly) float score;
/// Частота слова, 0..255 (шкала AOSP: больше - чаще): большая из общего и личного словарей.
@property (nonatomic, readonly) NSInteger frequency;
/// Своё слово человека из «Моих слов» (фамилия, название, email): подсказки ставят его первым.
@property (nonatomic, readonly) BOOL own;
- (instancetype)init NS_UNAVAILABLE;
@end

/// Слово личного словаря.
NS_SWIFT_NAME(PersonalWord)
@interface KBPersonalWord : NSObject
/// Слово строчными: по нему запись меняется и удаляется.
@property (nonatomic, readonly, copy) NSString *key;
/// Написание для подсказок: словарное или то, что человек сам подтвердил.
@property (nonatomic, readonly, copy) NSString *surface;
/// Частота 0..255 в шкале словаря, из счётчика употреблений (у своих слов 255).
@property (nonatomic, readonly) NSInteger frequency;
/// Своё слово из «Моих слов» (добавил человек): в подсказках первым.
@property (nonatomic, readonly) BOOL own;
- (instancetype)initWithKey:(NSString *)key
                    surface:(NSString *)surface
                  frequency:(NSInteger)frequency
                        own:(BOOL)own NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
@end

NS_SWIFT_NAME(SwipeRecognizer)
@interface KBSwipeRecognizer : NSObject

/// Открывает словарь и модель. keyLetters - буквы клавиш строкой (по одной на клавишу, в любом порядке),
/// centersX и centersY - центры этих клавиш в координатах 0..1, той же системе, что у точек жеста.
/// На раскладке должны быть все буквы словаря (letters), иначе ошибка.
- (nullable instancetype)initWithModelPath:(NSString *)modelPath
                            dictionaryPath:(NSString *)dictionaryPath
                                keyLetters:(NSString *)keyLetters
                                  centersX:(const float *)centersX
                                  centersY:(const float *)centersY
                                     error:(NSError **)error NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

/// Буквы словаря в порядке индексов движка, например «абвгдежзийклмнопрстуфхцчшщыьэюя».
@property (nonatomic, readonly, copy) NSString *letters;
@property (nonatomic, readonly) NSUInteger dictionaryWordCount;

/// Новые центры клавиш (поменялись размеры клавиатуры), аргументы как у инициализатора.
- (BOOL)setKeyLetters:(NSString *)keyLetters centersX:(const float *)centersX centersY:(const float *)centersY error:(NSError **)error;

/// Другой язык: словарь и раскладка вместе (модель одна на все раскладки). Уже открытые словари
/// остаются в памяти (mmap, чистые страницы), поэтому обратное переключение мгновенное.
/// Личный словарь прежнего языка убирается: слова нового языка передаёт setPersonalWords.
- (BOOL)useDictionaryAtPath:(NSString *)dictionaryPath
                 keyLetters:(NSString *)keyLetters
                   centersX:(const float *)centersX
                   centersY:(const float *)centersY
                      error:(NSError **)error;

/// Личный словарь текущего языка: заменяет прежний целиком. Движок ищет слова в нём вместе с общим словарём
/// (FUTO Swipe принимает несколько словарей и сводит их варианты), частота слова - большая из двух.
/// Дерево в памяти пересобирается при следующем распознавании или поиске (10 тысяч слов - миллисекунды).
- (void)setPersonalWords:(NSArray<KBPersonalWord *> *)words;
/// Добавляет или меняет одно слово личного словаря.
- (void)updatePersonalWord:(KBPersonalWord *)word NS_SWIFT_NAME(updatePersonalWord(_:));
/// Убирает слово из личного словаря (key - слово строчными).
- (void)removePersonalWordForKey:(NSString *)key;
/// Сколько слов личного словаря участвует в поиске (после пересборки).
@property (nonatomic, readonly) NSUInteger personalWordCount;

/// Написание слова в общем словаре языка (файл dictionaryPath; уже открытые словари берутся из памяти):
/// то же слово без учёта регистра, если оно там есть («москва» → «Москва»), иначе самое частое написание
/// той же буквенной формы («еще» → «ещё»). nil - такого слова в общем словаре нет. Личная база учит только такие.
- (nullable NSString *)dictionarySpellingOf:(NSString *)text dictionaryPath:(NSString *)dictionaryPath;

/// Распознаёт жест: точки x, y в 0..1, t - миллисекунды от начала жеста. До topK кандидатов, лучший первым.
- (NSArray<KBSwipeCandidate *> *)recognizeX:(const float *)x
                                          y:(const float *)y
                                          t:(const float *)t
                                      count:(NSInteger)count
                                       topK:(NSInteger)topK;

/// Буквенная форма текста в словаре текущего языка: строчные буквы раскладки, ё → е, ъ → ь,
/// без надстрочных знаков (é → e), дефисов и апострофов. Пустая строка - в тексте есть буква не с этой раскладки.
- (NSString *)pathForText:(NSString *)text;

/// Все написания слова по убыванию частоты («все» → «все», «всё»); привычное человеку написание первым.
/// Пусто - такого слова нет ни в общем, ни в личном словаре.
- (NSArray<NSString *> *)surfacesForText:(NSString *)text;

/// Здесь и ниже поиск идёт сразу по общему и личному словарям, у слова частота - большая из двух.

/// Дописывание: до limit слов, которые начинаются с prefix и длиннее него, по убыванию частоты.
/// score у кандидата - его частота (0..255).
- (NSArray<KBSwipeCandidate *> *)completionsForPrefix:(NSString *)prefix limit:(NSInteger)limit;

/// Слова для буквенных форм (как у pathForText). Форм, которых нет в словарях, в ответе нет.
- (NSArray<KBSwipeCandidate *> *)wordsForPaths:(NSArray<NSString *> *)paths;

/// Дописывание для нескольких начал сразу (буквенные формы): до limit слов на каждое начало, по частоте.
/// Начала, с которых не начинается ни одно слово, пропускаются.
- (NSArray<KBSwipeCandidate *> *)completionsForPaths:(NSArray<NSString *> *)paths limit:(NSInteger)limit;

/// Время последнего распознавания по этапам, миллисекунды.
@property (nonatomic, readonly) double lastModelMs;
@property (nonatomic, readonly) double lastSearchMs;
@property (nonatomic, readonly) double lastTotalMs;

@end

NS_ASSUME_NONNULL_END
