// Словарь клавиатуры для движка FUTO Swipe: дерево букв из файла .trie, открытого через mmap,
// или из памяти в том же формате (личный словарь человека собирается прямо на телефоне, build()).
// Формат файла и причины, почему не встроенное дерево FUTO, - в шапке tools/build_dictionary.py.
// Движок обходит словарь через интерфейс ITrie (ThirdParty/FutoSwipe/include/swipe_decoder/itrie.h).
// Класс не потокобезопасен так же, как SwipeEngine: обращаться к нему с одной очереди.

#pragma once

#include <cstdint>
#include <string>
#include <vector>

#include "swipe_decoder/itrie.h"

namespace kb {

class MappedTrie {
public:
    MappedTrie();
    ~MappedTrie();
    MappedTrie(const MappedTrie&) = delete;
    MappedTrie& operator=(const MappedTrie&) = delete;

    // Открывает и проверяет файл. При ошибке возвращает false и пишет причину в error.
    bool open(const std::string& path, std::string& error);

    // То же для словаря в памяти (буфер из build()): словарь держит буфер у себя.
    bool openBuffer(std::vector<char> buffer, std::string& error);

    // Слово для словаря в памяти: буквенная форма (как pathLetters), написания по порядку показа, частота 0..255.
    struct BuildWord {
        std::string path;
        std::vector<std::string> surfaces;
        uint8_t freq = 0;
    };

    // Собирает словарь в формате .trie (как tools/build_dictionary.py) для букв alphabet. Слова с буквами
    // не из alphabet и пустые пропускаются; одинаковые буквенные формы сливаются (написания по порядку,
    // частота - большая). Нет ни одного слова - пустой буфер.
    static std::vector<char> build(const std::string& alphabet, const std::vector<BuildWord>& words);

    // Буквы раскладки в порядке индексов движка (UTF-8), например "абвг...юя".
    const std::string& alphabet() const { return alphabet_; }
    int letterCount() const { return static_cast<int>(alphabetCodepoints_.size()); }
    uint32_t wordCount() const { return wordCount_; }
    uint32_t nodeCount() const { return nodeCount_; }

    // Для передачи в SwipeEngine::Config::dictionaries. Живёт, пока жив MappedTrie.
    ITrie* itrie() { return &itrie_; }

    // Все написания слова из словаря по убыванию частоты: для «все» это {"все", "всё"}.
    // Слово ищется по буквенной форме, регистр, ё/ъ и дефисы не важны. Нет слова - пустой список.
    std::vector<std::string> surfaces(const std::string& word) const;

    // Узел слова или начала слова по буквенной форме (как в surfaces). kNotFound - такого пути в словаре нет,
    // 0 (корень) - в тексте нет ни одной буквы.
    TrieId find(const std::string& text) const;
    static constexpr TrieId kNotFound = 0xFFFFFFFFu;

    // Буквенная форма текста: буквы словаря (UTF-8, строчные, ё -> е, ъ -> ь), без дефисов и апострофов.
    // Пустая строка - в тексте есть буква не с этой раскладки.
    std::string pathLetters(const std::string& text) const;

    // Все написания слова в узле id по убыванию частоты; пусто, если в узле не кончается слово.
    std::vector<std::string> surfacesAt(TrieId id) const;

    // Дописывание: до limit слов, которые начинаются с prefix и длиннее него, по убыванию частоты
    // (при равной частоте короче раньше). Обход поддерева: на одну букву - доли миллисекунды.
    std::vector<TrieId> completions(const std::string& prefix, size_t limit) const;

    struct Node {
        uint32_t firstChild;
        uint32_t surfaces;   // смещение в блоке строк или kNoWord
        uint8_t childCount;
        uint8_t charIndex;   // у корня 0xFF
        uint8_t depth;
        uint8_t freq;
    };
    static_assert(sizeof(Node) == 12, "узел .trie занимает 12 байт");
    static constexpr uint32_t kNoWord = 0xFFFFFFFFu;

    const Node& node(TrieId id) const { return nodes_[id]; }
    const char* firstSurface(TrieId id) const { return strings_ + nodes_[id].surfaces; }
    // В узле кончается слово (id из find: kNotFound и корень - не слова).
    bool isWord(TrieId id) const { return nodes_ && id < nodeCount_ && id != 0 && nodes_[id].surfaces != kNoWord; }

    // Новая частота слова без пересборки. Только у словаря в памяти (openBuffer): файл открыт для чтения.
    bool setFrequency(TrieId id, uint8_t freq);

private:
    void close();
    bool attach(const char* base, size_t size, std::string& error);
    int charIndexForCodepoint(int cp) const;

    void* map_ = nullptr;
    size_t mapSize_ = 0;
    std::vector<char> buffer_;  // словарь в памяти (openBuffer)
    size_t nodesOffset_ = 0;
    const Node* nodes_ = nullptr;
    uint32_t nodeCount_ = 0;
    const char* strings_ = nullptr;
    uint32_t stringsSize_ = 0;
    uint32_t wordCount_ = 0;
    std::string alphabet_;
    std::vector<int> alphabetCodepoints_;
    ITrie itrie_;
};

}  // namespace kb
