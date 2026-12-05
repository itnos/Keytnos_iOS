// swift-tools-version:5.9
// Готовые библиотеки ExecuTorch для iPhone и симулятора (статические xcframework с S3 PyTorch) -
// только то, что нужно энкодеру FUTO Swipe: рантайм, бэкенд XNNPACK, ядра CPU.
// Ссылки и контрольные суммы - из Package.swift ExecuTorch, ветка swiftpm-1.6.0 (github.com/pytorch/executorch).
// Свой пакет вместо самого пакета ExecuTorch: тот при подключении клонирует весь репозиторий executorch
// со всей историей, а здесь качаются только пять архивов (около 12 МБ).
// Библиотеки нужно грузить целиком (-force_load в OTHER_LDFLAGS расширения), иначе ядра и бэкенд
// не зарегистрируются и модель не загрузится («unregistered kernel / backend»).
// Новая версия: взять version и checksum из Package.swift нужной ветки swiftpm-X.Y.Z.
import PackageDescription

let version = "1.6.0"
let url = "https://ossci-ios.s3.amazonaws.com/executorch/"

let binaries: [(name: String, checksum: String)] = [
    ("executorch", "2145548f7210d2e2e67f9517536659b39f1a3451269df550c1c2326ce5ca679a"),
    ("backend_xnnpack", "fab4e8af45e8954f4e08c13cf000a208ba33adae974d5b26e1e99f03abecc08d"),
    ("kernels_optimized", "0ef3114ffe9bc37f4e34d65cc9e55df36fe0be96d558a3aec6f2f0a7bcdecaf7"),
    ("threadpool", "df8087643fe7dcf2ee9aca9e25157102642eb214173240d28a92d5416ab23edd"),
    ("kleidiai", "b99d9674770c4eb7183c971ed852838a4a9194c909bdb54b28272c4e402d25c3"),
]

let package = Package(
    name: "ExecuTorchApple",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "ExecuTorchRuntime", targets: ["ExecuTorchRuntime"]),
    ],
    targets: binaries.map {
        .binaryTarget(name: $0.name, url: "\(url)\($0.name)-\(version).zip", checksum: $0.checksum)
    } + [
        .target(
            name: "ExecuTorchRuntime",
            dependencies: binaries.map { .target(name: $0.name) },
            linkerSettings: [
                .linkedFramework("Accelerate"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreImage"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("Foundation"),
                .linkedLibrary("c++"),
            ]
        ),
    ]
)
