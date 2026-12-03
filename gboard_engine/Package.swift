// swift-tools-version:5.9
// GBoard 风格中文拼音引擎（全拼 + 小鹤双拼）。纯 Swift，零第三方依赖。
// 本目录独立于上游 `ios/`，不引用其中任何文件。
import PackageDescription

let package = Package(
    name: "gboard_engine",
    platforms: [.macOS(.v13), .iOS(.v16)],
    products: [
        .library(name: "GboardEngine", targets: ["GboardEngine"]),
        .executable(name: "gboard_cli", targets: ["gboard_cli"]),
    ],
    targets: [
        .target(
            name: "GboardEngine",
            resources: [.process("Resources")]
        ),
        .executableTarget(
            name: "gboard_cli",
            dependencies: ["GboardEngine"]
        ),
        .testTarget(
            name: "GboardEngineTests",
            dependencies: ["GboardEngine"]
        ),
    ],
    swiftLanguageVersions: [.v5]
)
