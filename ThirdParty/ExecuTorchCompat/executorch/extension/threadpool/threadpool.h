// Заголовок пула потоков ExecuTorch для исходников FUTO Swipe (encoder.cpp, decoder.cpp, context_lm.cpp).
// В пакете ExecuTorch для Apple (SPM, ветка swiftpm-1.6.0) библиотека libthreadpool есть, а этого заголовка нет.
// Здесь объявлено только то, что зовёт FUTO, с теми же именами и сигнатурами, что в
// executorch v1.6.0 extension/threadpool/threadpool.h: невиртуальные функции, вызов через указатель,
// поэтому полное описание класса не нужно. Символы сверены через nm с libthreadpool_ios.a 04.12.2026.
// При обновлении ExecuTorch сверить сигнатуры заново.

#pragma once

#include <cstddef>
#include <cstdint>

namespace executorch::extension::threadpool {

class ThreadPool final {
public:
    ThreadPool() = delete;
    ThreadPool(const ThreadPool&) = delete;
    ThreadPool& operator=(const ThreadPool&) = delete;

    size_t get_thread_count() const;

    // В ExecuTorch помечена устаревшей, FUTO глушит это предупреждение у себя.
    [[deprecated("This API is experimental and may change without notice.")]]
    bool _unsafe_reset_threadpool(uint32_t num_threads);
};

ThreadPool* get_threadpool();

}  // namespace executorch::extension::threadpool
