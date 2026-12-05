#include "MappedTrie.hpp"

#include <fcntl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

#include <algorithm>
#include <cstring>

#include "swipe_decoder/layout.hpp"  // utf8_to_codepoints, utf8_encode_one

namespace kb {
namespace {

struct Header {
    char magic[8];
    uint32_t nodeCount;
    uint32_t stringsSize;
    uint32_t alphabetBytes;
    uint32_t wordCount;
    uint32_t nodesOffset;
    uint32_t stringsOffset;
};
static_assert(sizeof(Header) == 32, "шапка .trie занимает 32 байта");

constexpr char kMagic[8] = {'K', 'B', 'T', 'R', 'I', 'E', '0', '1'};

// Строчная буква для кириллицы и латиницы. Других алфавитов в словаре пока нет.
int lowercase(int cp) {
    if (cp >= 'A' && cp <= 'Z') return cp + 32;
    if (cp >= 0x0410 && cp <= 0x042F) return cp + 0x20;  // А..Я
    if (cp >= 0x0400 && cp <= 0x040F) return cp + 0x50;  // Ѐ..Џ, в том числе Ё
    return cp;
}

// Те же замены, что FOLD в tools/build_dictionary.py: буквы, которых нет на основной раскладке.
int fold(int cp) {
    if (cp == 0x0451) return 0x0435;  // ё -> е
    if (cp == 0x044A) return 0x044C;  // ъ -> ь
    return cp;
}

bool isLetter(int cp) {
    return (cp >= 'a' && cp <= 'z') || (cp >= 'A' && cp <= 'Z') ||
           (cp >= 0x00C0 && cp <= 0x024F) || (cp >= 0x0400 && cp <= 0x04FF);
}

// Обход для движка: ITrie из ThirdParty/FutoSwipe/include/swipe_decoder/itrie.h.
const MappedTrie& self(void* p) { return *static_cast<const MappedTrie*>(p); }

int numChars(void* p) { return self(p).letterCount(); }
TrieId root(void*) { return 0; }
int charIndex(void* p, TrieId id) {
    uint8_t c = self(p).node(id).charIndex;
    return c == 0xFF ? -1 : c;
}
uint32_t childCount(void* p, TrieId id) { return self(p).node(id).childCount; }
TrieId child(void* p, TrieId id, uint32_t i) { return self(p).node(id).firstChild + i; }
bool isWord(void* p, TrieId id) { return self(p).node(id).surfaces != MappedTrie::kNoWord; }
float logFrequency(void* p, TrieId id) { return static_cast<float>(self(p).node(id).freq); }
uint16_t depth(void* p, TrieId id) { return self(p).node(id).depth; }
const char* word(void* p, TrieId id) { return self(p).firstSurface(id); }  // строка лежит в файле, копия не нужна
void endSearch(void*) {}

const ITrieVTable kVTable = {
    &numChars, &root, &charIndex, &childCount, &child, &isWord, &logFrequency, &depth, &word, &endSearch,
};

}  // namespace

MappedTrie::MappedTrie() {
    itrie_.userdata = this;
    itrie_.vtable = &kVTable;
}

MappedTrie::~MappedTrie() { close(); }

void MappedTrie::close() {
    if (map_) munmap(map_, mapSize_);
    map_ = nullptr;
    mapSize_ = 0;
    std::vector<char>().swap(buffer_);
    nodesOffset_ = 0;
    nodes_ = nullptr;
    strings_ = nullptr;
    nodeCount_ = stringsSize_ = wordCount_ = 0;
    alphabet_.clear();
    alphabetCodepoints_.clear();
}

bool MappedTrie::open(const std::string& path, std::string& error) {
    close();
    int fd = ::open(path.c_str(), O_RDONLY | O_CLOEXEC);
    if (fd < 0) {
        error = "не открыть " + path + ": " + std::strerror(errno);
        return false;
    }
    struct stat st {};
    if (fstat(fd, &st) != 0 || st.st_size < static_cast<off_t>(sizeof(Header))) {
        ::close(fd);
        error = "файл словаря пустой или обрезан";
        return false;
    }
    void* map = mmap(nullptr, static_cast<size_t>(st.st_size), PROT_READ, MAP_PRIVATE, fd, 0);
    ::close(fd);
    if (map == MAP_FAILED) {
        error = std::string("mmap: ") + std::strerror(errno);
        return false;
    }
    map_ = map;
    mapSize_ = static_cast<size_t>(st.st_size);
    if (!attach(static_cast<const char*>(map_), mapSize_, error)) return false;
    madvise(map_, mapSize_, MADV_RANDOM);  // поиск прыгает по дереву, упреждающее чтение не нужно
    return true;
}

bool MappedTrie::openBuffer(std::vector<char> buffer, std::string& error) {
    close();
    if (buffer.size() < sizeof(Header)) {
        error = "словарь в памяти пустой";
        return false;
    }
    buffer_ = std::move(buffer);
    return attach(buffer_.data(), buffer_.size(), error);
}

// Проверяет шапку и узлы словаря, лежащего по адресу base (файл или буфер), и запоминает его части.
bool MappedTrie::attach(const char* base, size_t size, std::string& error) {
    Header h;
    std::memcpy(&h, base, sizeof h);
    const uint64_t nodesEnd = uint64_t(h.nodesOffset) + uint64_t(h.nodeCount) * sizeof(Node);
    const uint64_t stringsEnd = uint64_t(h.stringsOffset) + h.stringsSize;
    const char* problem = nullptr;
    if (std::memcmp(h.magic, kMagic, sizeof kMagic) != 0) {
        problem = "не тот формат словаря (ждали KBTRIE01)";
    } else if (h.nodeCount == 0 || h.stringsSize == 0 || 32 + uint64_t(h.alphabetBytes) > h.nodesOffset ||
               nodesEnd > h.stringsOffset || stringsEnd > size || (h.nodesOffset % 4) != 0) {
        problem = "размеры в шапке словаря не сходятся с файлом";
    }
    if (problem) {
        error = problem;
        close();
        return false;
    }

    nodes_ = reinterpret_cast<const Node*>(base + h.nodesOffset);
    nodesOffset_ = h.nodesOffset;
    nodeCount_ = h.nodeCount;
    strings_ = base + h.stringsOffset;
    stringsSize_ = h.stringsSize;
    wordCount_ = h.wordCount;
    alphabet_.assign(base + 32, h.alphabetBytes);
    alphabetCodepoints_ = swipe_decoder::utf8_to_codepoints(alphabet_);

    // Полная проверка один раз при открытии (около 5 МБ чтения): дальше обход идёт без проверок границ.
    const size_t letters = alphabetCodepoints_.size();
    bool ok = letters > 0 && letters < 0xFF && strings_[stringsSize_ - 1] == '\0' && nodes_[0].charIndex == 0xFF;
    for (uint32_t i = 0; ok && i < nodeCount_; ++i) {
        const Node& n = nodes_[i];
        if (n.childCount > 0 && (n.firstChild <= i || uint64_t(n.firstChild) + n.childCount > nodeCount_)) ok = false;
        if (i > 0 && n.charIndex >= letters) ok = false;
        if (n.surfaces != kNoWord && n.surfaces >= stringsSize_) ok = false;
    }
    if (!ok) {
        close();
        error = "словарь повреждён: узлы ссылаются за пределы файла";
        return false;
    }
    return true;
}

bool MappedTrie::setFrequency(TrieId id, uint8_t freq) {
    if (buffer_.empty() || !isWord(id)) return false;
    reinterpret_cast<Node*>(buffer_.data() + nodesOffset_)[id].freq = freq;
    return true;
}

std::vector<char> MappedTrie::build(const std::string& alphabet, const std::vector<BuildWord>& words) {
    const std::vector<int> letters = swipe_decoder::utf8_to_codepoints(alphabet);
    if (letters.empty() || letters.size() >= 0xFF) return {};
    auto indexOf = [&letters](int cp) -> int {
        for (size_t i = 0; i < letters.size(); ++i) {
            if (letters[i] == cp) return static_cast<int>(i);
        }
        return -1;
    };

    // Дерево во временных узлах, потом нумерация в ширину, как в tools/build_dictionary.py.
    struct Temp {
        std::vector<std::pair<uint8_t, uint32_t>> kids;  // буква -> временный узел
        std::vector<std::string> surfaces;
        uint8_t ch = 0xFF;
        uint8_t depth = 0;
        uint8_t freq = 0;
    };
    std::vector<Temp> temp(1);
    for (const BuildWord& word : words) {
        if (word.surfaces.empty()) continue;
        const std::vector<int> path = swipe_decoder::utf8_to_codepoints(word.path);
        if (path.empty() || path.size() > 255) continue;
        std::vector<uint8_t> chars;
        chars.reserve(path.size());
        for (int cp : path) {
            const int c = indexOf(cp);
            if (c < 0) break;
            chars.push_back(static_cast<uint8_t>(c));
        }
        if (chars.size() != path.size()) continue;  // буква не с этой раскладки
        uint32_t node = 0;
        for (uint8_t c : chars) {
            uint32_t next = UINT32_MAX;
            for (const auto& kid : temp[node].kids) {
                if (kid.first == c) {
                    next = kid.second;
                    break;
                }
            }
            if (next == UINT32_MAX) {
                next = static_cast<uint32_t>(temp.size());
                Temp t;
                t.ch = c;
                t.depth = static_cast<uint8_t>(temp[node].depth + 1);
                temp.push_back(std::move(t));
                temp[node].kids.emplace_back(c, next);
            }
            node = next;
        }
        Temp& end = temp[node];
        for (const std::string& s : word.surfaces) {
            if (!s.empty() && std::find(end.surfaces.begin(), end.surfaces.end(), s) == end.surfaces.end()) {
                end.surfaces.push_back(s);
            }
        }
        end.freq = std::max(end.freq, word.freq);
    }

    std::vector<uint32_t> order{0};
    order.reserve(temp.size());
    std::vector<uint32_t> firstChild(temp.size(), 0);
    for (size_t i = 0; i < order.size(); ++i) {
        Temp& t = temp[order[i]];
        std::sort(t.kids.begin(), t.kids.end());
        firstChild[order[i]] = t.kids.empty() ? 0 : static_cast<uint32_t>(order.size());
        for (const auto& kid : t.kids) order.push_back(kid.second);
    }

    std::string strings;
    std::vector<Node> nodes;
    nodes.reserve(order.size());
    uint32_t wordCount = 0;
    for (uint32_t id : order) {
        const Temp& t = temp[id];
        Node n{};
        n.firstChild = firstChild[id];
        n.surfaces = kNoWord;
        n.childCount = static_cast<uint8_t>(t.kids.size());
        n.charIndex = t.ch;
        n.depth = t.depth;
        if (!t.surfaces.empty()) {
            ++wordCount;
            n.freq = t.freq;
            n.surfaces = static_cast<uint32_t>(strings.size());
            for (const std::string& s : t.surfaces) {
                strings += s;
                strings += '\0';
            }
            strings += '\0';
        }
        nodes.push_back(n);
    }
    if (wordCount == 0) return {};

    std::string alphabetBlock = alphabet;
    alphabetBlock.append((4 - alphabet.size() % 4) % 4, '\0');
    Header h{};
    std::memcpy(h.magic, kMagic, sizeof kMagic);
    h.nodeCount = static_cast<uint32_t>(nodes.size());
    h.stringsSize = static_cast<uint32_t>(strings.size());
    h.alphabetBytes = static_cast<uint32_t>(alphabet.size());
    h.wordCount = wordCount;
    h.nodesOffset = static_cast<uint32_t>(sizeof(Header) + alphabetBlock.size());
    h.stringsOffset = h.nodesOffset + h.nodeCount * static_cast<uint32_t>(sizeof(Node));

    std::vector<char> out(h.stringsOffset + strings.size());
    std::memcpy(out.data(), &h, sizeof h);
    std::memcpy(out.data() + sizeof h, alphabetBlock.data(), alphabetBlock.size());
    std::memcpy(out.data() + h.nodesOffset, nodes.data(), nodes.size() * sizeof(Node));
    std::memcpy(out.data() + h.stringsOffset, strings.data(), strings.size());
    return out;
}

int MappedTrie::charIndexForCodepoint(int cp) const {
    for (int pass = 0; pass < 2; ++pass) {
        for (size_t i = 0; i < alphabetCodepoints_.size(); ++i) {
            if (alphabetCodepoints_[i] == cp) return static_cast<int>(i);
        }
        cp = fold(cp);
    }
    return -1;
}

TrieId MappedTrie::find(const std::string& text) const {
    if (!nodes_) return kNotFound;
    TrieId id = 0;
    for (int cp : swipe_decoder::utf8_to_codepoints(text)) {
        cp = lowercase(cp);
        const int c = charIndexForCodepoint(cp);
        if (c < 0) {
            if (isLetter(cp)) return kNotFound;  // буква не с этой раскладки - такого слова в словаре нет
            continue;                            // дефис, апостроф: в путь не входят
        }
        const Node& n = nodes_[id];
        TrieId next = kNotFound;
        for (uint32_t k = 0; k < n.childCount; ++k) {
            if (nodes_[n.firstChild + k].charIndex == c) {
                next = n.firstChild + k;
                break;
            }
        }
        if (next == kNotFound) return kNotFound;
        id = next;
    }
    return id;
}

std::string MappedTrie::pathLetters(const std::string& text) const {
    std::string out;
    for (int cp : swipe_decoder::utf8_to_codepoints(text)) {
        cp = lowercase(cp);
        const int c = charIndexForCodepoint(cp);
        if (c < 0) {
            if (isLetter(cp)) return std::string();
            continue;
        }
        swipe_decoder::utf8_encode_one(alphabetCodepoints_[static_cast<size_t>(c)], out);
    }
    return out;
}

std::vector<std::string> MappedTrie::surfacesAt(TrieId id) const {
    std::vector<std::string> out;
    if (!nodes_ || id >= nodeCount_ || nodes_[id].surfaces == kNoWord) return out;
    for (const char* s = strings_ + nodes_[id].surfaces; *s; s += std::strlen(s) + 1) out.emplace_back(s);
    return out;
}

std::vector<std::string> MappedTrie::surfaces(const std::string& text) const {
    const TrieId id = find(text);
    if (id == kNotFound || id == 0) return {};
    return surfacesAt(id);
}

std::vector<TrieId> MappedTrie::completions(const std::string& prefix, size_t limit) const {
    std::vector<TrieId> out;
    const TrieId start = find(prefix);
    if (start == kNotFound || start == 0 || limit == 0) return out;
    // ключ: частота в старших битах, в младших - чем короче слово, тем больше
    std::vector<std::pair<uint32_t, TrieId>> found;
    std::vector<TrieId> stack{start};
    while (!stack.empty()) {
        const TrieId id = stack.back();
        stack.pop_back();
        const Node& n = nodes_[id];
        if (id != start && n.surfaces != kNoWord) {
            found.emplace_back((uint32_t(n.freq) << 8) | uint32_t(255 - n.depth), id);
        }
        for (uint32_t k = 0; k < n.childCount; ++k) stack.push_back(n.firstChild + k);
    }
    const size_t take = std::min(limit, found.size());
    std::partial_sort(found.begin(), found.begin() + static_cast<std::ptrdiff_t>(take), found.end(),
                      [](const auto& a, const auto& b) { return a.first > b.first; });
    for (size_t i = 0; i < take; ++i) out.push_back(found[i].second);
    return out;
}

}  // namespace kb
