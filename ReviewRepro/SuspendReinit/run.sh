#!/usr/bin/env bash
# TC-1：收起键盘后是否重新初始化 Rime
# 每次运行都从仓库复制真实的 ios/Keyboard/Typing.swift 来编译，不维护副本。
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$HERE/../.."
SRC="$ROOT/ios/Keyboard/Typing.swift"

# --- 防止复现脚本静默过期：源码结构变了就报错，而不是拿旧结论糊弄 ---
python3 - "$ROOT" <<'PY'
import sys, pathlib
root = pathlib.Path(sys.argv[1])
vc = (root / "ios/Keyboard/KeyboardViewController.swift").read_text()
body = vc[vc.index("override func viewWillDisappear"):vc.index("override func viewWillLayoutSubviews")]
order = ["composer.clear()", "PinyinLoader.suspend()", "syncMarked()", "closeSheet()"]
pos = [body.index(x) for x in order]
assert pos == sorted(pos), f"viewWillDisappear 顺序已变: {list(zip(order, pos))}"
typing = (root / "ios/Keyboard/Typing.swift").read_text()
clear = typing[typing.index("    func clear() {"):typing.index("/// 按键耗时与内存")]
assert "sessionLoaded = false" not in clear, "Composer.clear() 现在会重置 sessionLoaded，本用例需重写"
assert "queue.sync { make(layout) }" in typing, "PinyinLoader.session 实现已变"
print("guard: viewWillDisappear 顺序与 Composer.clear 语义仍与审查时一致")
PY

cp "$SRC" "$HERE/Sources/Repro/Typing.swift"
cd "$HERE"
echo "=== CONTROL（收起后不再访问 composer）==="
swift run -q --disable-sandbox Repro control || { echo "control 未按预期通过"; exit 2; }
echo
echo "=== DISAPPEAR（完整复现 viewWillDisappear:201-207）==="
swift run -q --disable-sandbox Repro disappear
