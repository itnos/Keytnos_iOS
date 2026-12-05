#import "SwipeRecognizer.h"

#include <algorithm>
#include <memory>
#include <string>
#include <unordered_map>
#include <unordered_set>
#include <vector>

#include "MappedTrie.hpp"
// в комментариях заголовков FUTO повторяется описание параметра; сами исходники FUTO не правим
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdocumentation"
#include "swipe_decoder/engine.hpp"
#include "swipe_decoder/layout.hpp"
#pragma clang diagnostic pop

static NSString *const KBSwipeErrorDomain = @"KBSwipeRecognizer";

static NSError *KBError(NSInteger code, NSString *message) {
    return [NSError errorWithDomain:KBSwipeErrorDomain code:code userInfo:@{NSLocalizedDescriptionKey : message}];
}

@interface KBSwipeCandidate ()
- (instancetype)initWithWord:(NSString *)word
                    surfaces:(NSArray<NSString *> *)surfaces
                       score:(float)score
                   frequency:(NSInteger)frequency
                         own:(BOOL)own;
@end

@implementation KBSwipeCandidate
- (instancetype)initWithWord:(NSString *)word
                    surfaces:(NSArray<NSString *> *)surfaces
                       score:(float)score
                   frequency:(NSInteger)frequency
                         own:(BOOL)own {
    if ((self = [super init])) {
        _word = [word copy];
        _surfaces = [surfaces copy];
        _score = score;
        _frequency = frequency;
        _own = own;
    }
    return self;
}
- (NSString *)description {
    return [NSString stringWithFormat:@"%@ (%.2f)", _word, _score];
}
@end

@implementation KBPersonalWord
- (instancetype)initWithKey:(NSString *)key
                    surface:(NSString *)surface
                  frequency:(NSInteger)frequency
                        own:(BOOL)own {
    if ((self = [super init])) {
        _key = [key copy];
        _surface = [surface copy];
        _frequency = frequency;
        _own = own;
    }
    return self;
}
- (NSString *)description {
    return [NSString stringWithFormat:@"%@ (%ld%@)", _surface, (long)_frequency, _own ? @", своё" : @""];
}
@end

// Текст в буквы словаря: буквы раскладки остаются как есть, у остальных снимается надстрочный знак
// (ё → е, é → e), как в tools/build_dictionary.py. Остальные замены (ъ → ь, дефисы) делает MappedTrie.
static std::string KBTrieText(NSString *text, NSString *alphabet) {
    NSString *lower = text.lowercaseString;
    NSMutableString *out = [NSMutableString stringWithCapacity:lower.length];
    [lower enumerateSubstringsInRange:NSMakeRange(0, lower.length)
                              options:NSStringEnumerationByComposedCharacterSequences
                           usingBlock:^(NSString *ch, NSRange, NSRange, BOOL *) {
        NSString *composed = ch.precomposedStringWithCanonicalMapping;  // «и» + знак краткой → «й»
        if ([alphabet rangeOfString:composed options:NSLiteralSearch].location != NSNotFound) {
            [out appendString:composed];
            return;
        }
        NSString *base = ch.decomposedStringWithCanonicalMapping;
        unichar first = base.length ? [base characterAtIndex:0] : 0;
        if (first && !CFStringIsSurrogateHighCharacter(first) && !CFStringIsSurrogateLowCharacter(first)) {
            [out appendFormat:@"%C", first];
        }
    }];
    const char *utf8 = out.UTF8String;
    return utf8 ? std::string(utf8) : std::string();
}

static NSArray<NSString *> *KBStrings(const std::vector<std::string> &strings) {
    NSMutableArray<NSString *> *out = [NSMutableArray arrayWithCapacity:strings.size()];
    for (const std::string &s : strings) {
        NSString *string = [NSString stringWithUTF8String:s.c_str()];
        if (string) [out addObject:string];
    }
    return out;
}

// Отличаются только регистром первой буквы: «москва» и «Москва» (но не «спс» и «СПС»).
static BOOL KBSameButFirstLetterCase(NSString *a, NSString *b) {
    if (a.length == 0 || b.length == 0) return NO;
    const NSRange fa = [a rangeOfComposedCharacterSequenceAtIndex:0], fb = [b rangeOfComposedCharacterSequenceAtIndex:0];
    return [[a substringToIndex:NSMaxRange(fa)].lowercaseString isEqualToString:[b substringToIndex:NSMaxRange(fb)].lowercaseString] &&
           [[a substringFromIndex:NSMaxRange(fa)] isEqualToString:[b substringFromIndex:NSMaxRange(fb)]];
}

// Написания одного слова из двух словарей: сначала привычные человеку (личный словарь, по его частоте),
// потом остальные из общего. Личное написание с первой строчной берёт заглавную из общего словаря: человек
// набрал «Москва» в начале предложения (в базу оно идёт строчными) - в подсказке всё равно «Москва».
// Сокращения не трогаются: «спс» человека остаётся «спс», хотя в общем словаре есть «СПС».
static NSArray<NSString *> *KBMergeSurfaces(NSArray<NSString *> *personal, NSArray<NSString *> *common) {
    NSMutableArray<NSString *> *out = [NSMutableArray arrayWithCapacity:personal.count + common.count];
    for (NSString *surface in personal) {
        NSString *pick = surface;
        if ([surface isEqualToString:surface.lowercaseString]) {
            for (NSString *c in common) {
                if (![c isEqualToString:surface] && KBSameButFirstLetterCase(c, surface)) {
                    pick = c;
                    break;
                }
            }
        }
        if (![out containsObject:pick]) [out addObject:pick];
    }
    for (NSString *c in common) {
        if (![out containsObject:c]) [out addObject:c];
    }
    return out;
}

namespace {
// Запись личного словаря: написание, его буквенная форма в словаре текущего языка, частота 0..255,
// своё слово из «Моих слов» (KBPersonalWord.own).
struct PersonalEntry {
    std::string surface;
    std::string path;
    uint8_t freq = 0;
    bool own = false;
};

size_t codepointCount(const std::string &s) {
    size_t n = 0;
    for (unsigned char c : s) n += (c & 0xC0) != 0x80;
    return n;
}
}  // namespace

@implementation KBSwipeRecognizer {
    // Открытые словари по пути. Движок держит указатели на их ITrie, поэтому словари живут до конца объекта.
    std::unordered_map<std::string, std::unique_ptr<kb::MappedTrie>> _tries;
    kb::MappedTrie *_trie;  // словарь текущего языка
    std::unique_ptr<swipe_decoder::SwipeEngine> _engine;
    swipe_decoder::KeyboardLayout _layout;
    // Личный словарь текущего языка: записи по слову строчными и дерево в памяти, собранное из них
    // (MappedTrie::build). Пересобирается лениво, перед ближайшим распознаванием или поиском.
    std::unordered_map<std::string, PersonalEntry> _personal;
    std::unique_ptr<kb::MappedTrie> _personalTrie;
    std::unordered_set<std::string> _ownPaths;  // буквенные формы своих слов: подсказки ставят их первыми
    BOOL _personalDirty;
}

// Открывает словарь или берёт уже открытый (по пути); _trie указывает на текущий.
- (kb::MappedTrie *)openDictionary:(NSString *)path error:(NSError **)error {
    const std::string key = path.UTF8String;
    auto found = _tries.find(key);
    if (found != _tries.end()) return found->second.get();
    auto trie = std::make_unique<kb::MappedTrie>();
    std::string message;
    if (!trie->open(key, message)) {
        if (error) *error = KBError(1, [NSString stringWithUTF8String:message.c_str()]);
        return nullptr;
    }
    kb::MappedTrie *raw = trie.get();
    _tries.emplace(key, std::move(trie));
    return raw;
}

// Раскладка для движка: центры клавиш в порядке букв словаря (индекс буквы в словаре = индекс клавиши).
- (BOOL)makeLayout:(swipe_decoder::KeyboardLayout &)layout
           forTrie:(kb::MappedTrie *)trie
        keyLetters:(NSString *)keyLetters
          centersX:(const float *)centersX
          centersY:(const float *)centersY
             error:(NSError **)error {
    std::vector<int> keys = swipe_decoder::utf8_to_codepoints(keyLetters.UTF8String);
    std::vector<int> alphabet = swipe_decoder::utf8_to_codepoints(trie->alphabet());
    std::vector<float> cx, cy;
    for (int letter : alphabet) {
        auto it = std::find(keys.begin(), keys.end(), letter);
        if (it == keys.end()) {
            std::string s;
            swipe_decoder::utf8_encode_one(letter, s);
            if (error) *error = KBError(2, [NSString stringWithFormat:@"на раскладке нет буквы «%s»", s.c_str()]);
            return NO;
        }
        const size_t i = static_cast<size_t>(it - keys.begin());
        cx.push_back(centersX[i]);
        cy.push_back(centersY[i]);
    }
    layout = swipe_decoder::make_layout(trie->alphabet(), cx.data(), cy.data(), static_cast<int>(cx.size()));
    return YES;
}

- (instancetype)initWithModelPath:(NSString *)modelPath
                   dictionaryPath:(NSString *)dictionaryPath
                       keyLetters:(NSString *)keyLetters
                         centersX:(const float *)centersX
                         centersY:(const float *)centersY
                            error:(NSError **)error {
    if (!(self = [super init])) return nil;

    _trie = [self openDictionary:dictionaryPath error:error];
    if (!_trie) return nil;
    if (![self makeLayout:_layout forTrie:_trie keyLetters:keyLetters centersX:centersX centersY:centersY error:error]) return nil;

    swipe_decoder::SwipeEngine::Config config;
    config.num_threads = 1;  // модель маленькая: один поток быстрее, чем будить пул (так и у FUTO по умолчанию)
    config.beam_width = 100;
    config.top_k = 5;
    config.encoder_path = modelPath.UTF8String;
    config.layout = _layout;
    config.dictionaries = {_trie->itrie()};

    _engine = std::make_unique<swipe_decoder::SwipeEngine>();
    if (!_engine->init(config)) {
        if (error) *error = KBError(3, [NSString stringWithFormat:@"движок не загрузил модель %@", modelPath.lastPathComponent]);
        return nil;
    }
    return self;
}

- (NSString *)letters {
    return [NSString stringWithUTF8String:_trie->alphabet().c_str()];
}

- (NSUInteger)dictionaryWordCount {
    return _trie->wordCount();
}

- (BOOL)useDictionaryAtPath:(NSString *)dictionaryPath
                 keyLetters:(NSString *)keyLetters
                   centersX:(const float *)centersX
                   centersY:(const float *)centersY
                      error:(NSError **)error {
    kb::MappedTrie *trie = [self openDictionary:dictionaryPath error:error];
    if (!trie) return NO;
    swipe_decoder::KeyboardLayout layout;
    if (![self makeLayout:layout forTrie:trie keyLetters:keyLetters centersX:centersX centersY:centersY error:error]) return NO;
    swipe_decoder::SwipeEngine::Mode mode;
    mode.layout = layout;
    mode.dictionaries = std::vector<ITrie *>{trie->itrie()};
    if (!_engine->setMode(mode)) {
        if (error) *error = KBError(4, @"движок не принял новый словарь и раскладку");
        return NO;
    }
    if (trie != _trie) _personal.clear();  // слова прежнего языка: буквенные формы считались по его алфавиту
    _personalTrie.reset();                 // движок уже смотрит только на новый общий словарь
    _ownPaths.clear();
    _personalDirty = !_personal.empty();
    _trie = trie;
    _layout = layout;
    return YES;
}

- (BOOL)setKeyLetters:(NSString *)keyLetters centersX:(const float *)centersX centersY:(const float *)centersY error:(NSError **)error {
    swipe_decoder::KeyboardLayout layout;
    if (![self makeLayout:layout forTrie:_trie keyLetters:keyLetters centersX:centersX centersY:centersY error:error]) return NO;
    if (layout.key_cx == _layout.key_cx && layout.key_cy == _layout.key_cy) return YES;
    swipe_decoder::SwipeEngine::Mode mode;
    mode.layout = layout;
    if (!_engine->setMode(mode)) {
        if (error) *error = KBError(4, @"движок не принял новую раскладку");
        return NO;
    }
    _layout = layout;
    return YES;
}

// MARK: - Личный словарь

- (PersonalEntry)personalEntry:(KBPersonalWord *)word letters:(NSString *)letters {
    PersonalEntry entry;
    const char *surface = word.surface.UTF8String;
    entry.surface = surface ? surface : "";
    entry.path = _trie->pathLetters(entry.surface);  // обычные слова: буквы раскладки, ё, ъ, дефисы
    if (entry.path.empty()) entry.path = _trie->pathLetters(KBTrieText(word.surface, letters));  // café
    entry.freq = static_cast<uint8_t>(std::clamp<NSInteger>(word.frequency, 0, 255));
    entry.own = word.own;
    return entry;
}

- (void)setPersonalWords:(NSArray<KBPersonalWord *> *)words {
    _personal.clear();
    NSString *letters = self.letters;
    for (KBPersonalWord *word in words) {
        const char *key = word.key.UTF8String;
        if (key) _personal[key] = [self personalEntry:word letters:letters];
    }
    _personalDirty = YES;
}

- (void)updatePersonalWord:(KBPersonalWord *)word {
    const char *key = word.key.UTF8String;
    if (!key) return;
    PersonalEntry entry = [self personalEntry:word letters:self.letters];
    auto found = _personal.find(key);
    const bool known = found != _personal.end();
    const PersonalEntry old = known ? found->second : PersonalEntry{};
    _personal[key] = entry;
    if (_personalDirty) return;
    const bool wasIn = known && !old.path.empty(), isIn = !entry.path.empty();
    if (!wasIn && !isIn) return;  // буквы не с этой раскладки: в дереве такого слова нет и не будет
    // частое: слово уже в дереве, поменялась только частота - правим узел без пересборки (миллисекунды на 10 тысячах)
    if (wasIn && isIn && _personalTrie && old.path == entry.path && old.surface == entry.surface && old.own == entry.own) {
        const TrieId id = _personalTrie->find(entry.path);
        if (_personalTrie->isWord(id) && _personalTrie->surfacesAt(id).size() == 1 &&
            _personalTrie->setFrequency(id, entry.freq)) {
            return;
        }
    }
    _personalDirty = YES;
}

- (nullable NSString *)dictionarySpellingOf:(NSString *)text dictionaryPath:(NSString *)dictionaryPath {
    kb::MappedTrie *trie = [self openDictionary:dictionaryPath error:nil];
    if (!trie) return nil;
    NSString *alphabet = [NSString stringWithUTF8String:trie->alphabet().c_str()];
    const std::string path = trie->pathLetters(KBTrieText(text, alphabet));
    if (path.empty()) return nil;
    const TrieId id = trie->find(path);
    if (!trie->isWord(id)) return nil;
    NSArray<NSString *> *surfaces = KBStrings(trie->surfacesAt(id));
    NSString *lower = text.lowercaseString;
    for (NSString *surface in surfaces) {
        if ([surface.lowercaseString isEqualToString:lower]) return surface;
    }
    return surfaces.firstObject;
}

- (void)removePersonalWordForKey:(NSString *)key {
    const char *utf8 = key.UTF8String;
    if (utf8 && _personal.erase(utf8) > 0) _personalDirty = YES;
}

- (NSUInteger)personalWordCount {
    [self preparePersonal];
    return _personalTrie ? _personalTrie->wordCount() : 0;
}

// Пересобирает дерево личного словаря, если записи менялись, и отдаёт движку оба словаря.
- (void)preparePersonal {
    if (!_personalDirty) return;
    _personalDirty = NO;
    std::unordered_map<std::string, std::vector<const PersonalEntry *>> byPath;
    _ownPaths.clear();
    for (const auto &item : _personal) {
        const PersonalEntry &entry = item.second;
        if (entry.path.empty()) continue;  // буквы не с этой раскладки
        byPath[entry.path].push_back(&entry);
        if (entry.own) _ownPaths.insert(entry.path);
    }
    std::vector<kb::MappedTrie::BuildWord> words;
    words.reserve(byPath.size());
    for (auto &group : byPath) {
        auto &list = group.second;
        std::sort(list.begin(), list.end(), [](const PersonalEntry *a, const PersonalEntry *b) {
            return a->freq != b->freq ? a->freq > b->freq : a->surface < b->surface;
        });
        kb::MappedTrie::BuildWord word;
        word.path = group.first;
        for (const PersonalEntry *entry : list) {
            word.surfaces.push_back(entry->surface);
            word.freq = std::max(word.freq, entry->freq);
        }
        words.push_back(std::move(word));
    }
    std::unique_ptr<kb::MappedTrie> trie;
    std::vector<char> buffer = kb::MappedTrie::build(_trie->alphabet(), words);
    if (!buffer.empty()) {
        trie = std::make_unique<kb::MappedTrie>();
        std::string error;
        if (!trie->openBuffer(std::move(buffer), error)) trie.reset();
    }
    swipe_decoder::SwipeEngine::Mode mode;
    mode.dictionaries = trie ? std::vector<ITrie *>{_trie->itrie(), trie->itrie()} : std::vector<ITrie *>{_trie->itrie()};
    _engine->setMode(mode);
    _personalTrie = std::move(trie);  // прежнее дерево освобождается, когда движок уже смотрит на новое
}

// Слово по буквенной форме сразу из обоих словарей: написания (привычные человеку первыми) и большая
// из двух частот. nil - такого слова нет ни там, ни там. Без жеста (useScore = NO) score - частота.
- (nullable KBSwipeCandidate *)candidateForPath:(const std::string &)path score:(float)score useScore:(BOOL)useScore {
    NSArray<NSString *> *common = @[], *personal = @[];
    int frequency = -1;
    BOOL own = NO;
    const TrieId id = _trie->find(path);
    if (_trie->isWord(id)) {
        common = KBStrings(_trie->surfacesAt(id));
        frequency = _trie->node(id).freq;
    }
    if (_personalTrie) {
        const TrieId personalId = _personalTrie->find(path);
        if (_personalTrie->isWord(personalId)) {
            personal = KBStrings(_personalTrie->surfacesAt(personalId));
            frequency = std::max(frequency, static_cast<int>(_personalTrie->node(personalId).freq));
            own = _ownPaths.count(path) > 0;
        }
    }
    if (frequency < 0) return nil;
    NSArray<NSString *> *surfaces = KBMergeSurfaces(personal, common);
    if (surfaces.count == 0) return nil;
    return [[KBSwipeCandidate alloc] initWithWord:surfaces.firstObject
                                         surfaces:surfaces
                                            score:useScore ? score : static_cast<float>(frequency)
                                        frequency:frequency
                                              own:own];
}

// Буквенная форма написания из словаря (первое написание узла, слово от движка). Буквы со знаками
// (café, tést) MappedTrie сам не сводит к основной букве - тогда через KBTrieText.
- (std::string)pathOfSurface:(const char *)surface {
    std::string path = _trie->pathLetters(surface);
    if (path.empty()) {
        NSString *text = [NSString stringWithUTF8String:surface];
        if (text) path = _trie->pathLetters(KBTrieText(text, self.letters));
    }
    return path;
}

// Дописывание по началу (буквенная форма) из обоих словарей: до limit слов, частые и короткие первыми.
- (void)appendCompletionsOf:(const std::string &)prefix limit:(NSInteger)limit to:(NSMutableArray<KBSwipeCandidate *> *)result {
    if (limit <= 0) return;
    std::vector<std::string> paths;
    std::unordered_set<std::string> seen;
    for (const kb::MappedTrie *trie : {static_cast<const kb::MappedTrie *>(_trie), static_cast<const kb::MappedTrie *>(_personalTrie.get())}) {
        if (!trie) continue;
        for (TrieId id : trie->completions(prefix, static_cast<size_t>(limit))) {
            std::string path = [self pathOfSurface:trie->firstSurface(id)];
            if (!path.empty() && seen.insert(path).second) paths.push_back(std::move(path));
        }
    }
    std::vector<std::pair<KBSwipeCandidate *, size_t>> found;
    for (const std::string &path : paths) {
        KBSwipeCandidate *candidate = [self candidateForPath:path score:0 useScore:NO];
        if (candidate) found.emplace_back(candidate, codepointCount(path));
    }
    std::stable_sort(found.begin(), found.end(), [](const auto &a, const auto &b) {
        if (a.first.frequency != b.first.frequency) return a.first.frequency > b.first.frequency;
        return a.second < b.second;  // при равной частоте короче раньше
    });
    for (size_t i = 0; i < found.size() && static_cast<NSInteger>(i) < limit; ++i) [result addObject:found[i].first];
}

// MARK: - Поиск по словарям

- (NSString *)pathForText:(NSString *)text {
    const std::string path = _trie->pathLetters(KBTrieText(text, self.letters));
    return [NSString stringWithUTF8String:path.c_str()] ?: @"";
}

- (NSArray<NSString *> *)surfacesForText:(NSString *)text {
    [self preparePersonal];
    const std::string path = _trie->pathLetters(KBTrieText(text, self.letters));
    if (path.empty()) return @[];
    return [self candidateForPath:path score:0 useScore:NO].surfaces ?: @[];
}

- (NSArray<KBSwipeCandidate *> *)completionsForPrefix:(NSString *)prefix limit:(NSInteger)limit {
    [self preparePersonal];
    NSMutableArray<KBSwipeCandidate *> *result = [NSMutableArray array];
    const std::string path = _trie->pathLetters(KBTrieText(prefix, self.letters));
    if (!path.empty()) [self appendCompletionsOf:path limit:limit to:result];
    return result;
}

- (NSArray<KBSwipeCandidate *> *)wordsForPaths:(NSArray<NSString *> *)paths {
    [self preparePersonal];
    NSMutableArray<KBSwipeCandidate *> *result = [NSMutableArray array];
    for (NSString *path in paths) {
        const char *utf8 = path.UTF8String;
        if (!utf8 || !*utf8) continue;
        KBSwipeCandidate *candidate = [self candidateForPath:utf8 score:0 useScore:NO];
        if (candidate) [result addObject:candidate];
    }
    return result;
}

- (NSArray<KBSwipeCandidate *> *)completionsForPaths:(NSArray<NSString *> *)paths limit:(NSInteger)limit {
    [self preparePersonal];
    NSMutableArray<KBSwipeCandidate *> *result = [NSMutableArray array];
    for (NSString *path in paths) {
        const char *utf8 = path.UTF8String;
        if (utf8 && *utf8) [self appendCompletionsOf:utf8 limit:limit to:result];
    }
    return result;
}

// MARK: - Жест

- (NSArray<KBSwipeCandidate *> *)recognizeX:(const float *)x
                                          y:(const float *)y
                                          t:(const float *)t
                                      count:(NSInteger)count
                                       topK:(NSInteger)topK {
    _lastModelMs = _lastSearchMs = _lastTotalMs = 0;
    if (count < 2) return @[];
    [self preparePersonal];
    // одно слово может прийти из обоих словарей («все» из общего, «всё» из личного): просим с запасом
    const int requested = static_cast<int>(topK) + (_personalTrie ? 2 : 0);
    std::vector<swipe_decoder::DecodedWord> words =
        _engine->recognize(x, y, t, static_cast<size_t>(count), {}, requested);

    const auto &timing = _engine->last_timing();
    _lastModelMs = (timing.resample_us + timing.encoder_us + timing.decoder_us) / 1000.0;
    _lastSearchMs = timing.beam_us / 1000.0;
    _lastTotalMs = timing.total_us / 1000.0;

    NSMutableArray<KBSwipeCandidate *> *result = [NSMutableArray arrayWithCapacity:words.size()];
    std::unordered_set<std::string> seen;
    for (const auto &w : words) {
        const std::string path = [self pathOfSurface:w.word.c_str()];
        if (path.empty() || !seen.insert(path).second) continue;
        KBSwipeCandidate *candidate = [self candidateForPath:path score:w.final_score useScore:YES];
        if (candidate) [result addObject:candidate];
        if (static_cast<NSInteger>(result.count) == topK) break;
    }
    return result;
}

@end
