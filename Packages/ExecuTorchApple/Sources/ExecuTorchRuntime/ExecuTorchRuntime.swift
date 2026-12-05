// Пустая цель-обёртка: SwiftPM нужен хотя бы один исходник, чтобы собрать продукт ExecuTorchRuntime
// из бинарных целей. Код движка обращается к ExecuTorch из C++ (ThirdParty/FutoSwipe/src/encoder.cpp).
enum ExecuTorchRuntime {
    static let version = "1.6.0"
}
