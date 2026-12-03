// swift-tools-version:5.9
import PackageDescription

// 复现工程：编译仓库里真实的 ios/Keyboard/Typing.swift（由 run.sh 每次运行时复制），
// 只把 Pinyin / UIKit / Bus 换成可观测的桩，用来判定「收起键盘后是否重新初始化 Rime」。
let package = Package(
    name: "SuspendReinit",
    platforms: [.macOS(.v13)],
    targets: [
        .target(name: "UIKit"),
        .target(name: "Pinyin"),
        .executableTarget(name: "Repro", dependencies: ["UIKit", "Pinyin"]),
    ]
)
