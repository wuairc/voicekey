#!/bin/bash
# 不签名编译：App、键盘扩展、单元测试、界面测试（模拟器 SDK，不需要模拟器运行时）
# 本机有些环境不允许嵌套沙盒：Xcode 解析 SwiftPM 依赖包、运行 SwiftUI 宏插件都会失败，
# 所以临时关掉依赖包清单沙盒（结束即恢复），并给编译器加 -disable-sandbox
cd "$(dirname "$0")"
DOMAIN=com.apple.dt.Xcode
PKEY=IDEPackageSupportDisableManifestSandbox
defaults write "$DOMAIN" "$PKEY" -bool YES
trap 'defaults delete "$DOMAIN" "$PKEY"' EXIT
xcodegen generate --quiet
# VoiceKey  scheme 只带 App 和键盘扩展；两个测试 scheme 要单独编译，不然测试里的 API 改动漏不出来
for SCHEME in VoiceKey VoiceKeyTests VoiceKeyUITests; do
    xcodebuild -project VoiceKeyIOS.xcodeproj -scheme "$SCHEME" -destination 'generic/platform=iOS Simulator' \
        -derivedDataPath build/v2dd CODE_SIGNING_ALLOWED=NO OTHER_SWIFT_FLAGS="-disable-sandbox" build-for-testing 2>&1 \
        | grep -E "error:|warning:.*(Keyboard|KeyboardV2|Shared|App|Tests|UITests)/|BUILD" | sed 's|/Users/ty/code/tool/voicekey/||' | sort -u | head -60
done
