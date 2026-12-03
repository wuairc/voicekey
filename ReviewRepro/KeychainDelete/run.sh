#!/usr/bin/env bash
# TC-3 / TC-4：Bus 的「写失败即删」「超限即删」在零并发下的确定性后果
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$HERE/../.."

# 防止等价实现与真实源码脱节：任何一行变了就停下来要求重写用例
python3 - "$ROOT" <<'PY'
import sys, pathlib
root = pathlib.Path(sys.argv[1])
bus = (root / "ios/Shared/Bus.swift").read_text()
vc  = (root / "ios/Keyboard/KeyboardViewController.swift").read_text()
must = [
    "if !kcWrite(file, d) { kcDelete(file) }",
    "kcDelete(file)",
    "private static let keychainLimit = 8192",
    'private static let persistedFiles: Set<String> = ["config.json", "history.json", "typing.json"]',
    "if keychainReady, let d = kcRead(file) { return d }",
    'guard Bundle.main.bundleURL.pathExtension != "appex", persistedFiles.contains(file),',
    'guard text.count <= 5000 else { return false }',
    'Array(items.prefix(20))',
]
for m in must:
    src = vc if m.startswith(("guard text", "Array(items")) else bus
    assert m in src, f"源码已变，复现用例需重写：{m}"
print("guard: Bus.write / blob / persist 与剪贴板上限仍与审查时一致")
PY

swiftc -O "$HERE/main.swift" -o "$HERE/repro"
"$HERE/repro"
