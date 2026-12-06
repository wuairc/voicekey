#!/bin/bash
# rime-ice 词库 + 本地补充新词 → gboard_engine 的二进制词典，供命令行工具、测试和 iOS 键盘共用
# 产物：gboard_engine/build/rime_ice_core.bin（键盘扩展打包这一份）、pinyin_table.tsv（同时复制进 Resources）
set -euo pipefail
cd "$(dirname "$0")/.."
source tools/versions.env
CACHE=$PWD/.cache
STAMP="rime-ice $RIME_ICE_TAG $(cat tools/data/*.txt tools/data/flypy.schema.yaml tools/build_dict.py | shasum -a 256 | cut -c1-16)"
if [ -f build/VERSION ] && [ "$(cat build/VERSION)" = "$STAMP" ] && [ -f build/rime_ice_core.bin ]; then exit 0; fi
mkdir -p "$CACHE/data"

fetch() { # fetch <url> <file> <sha256>
    if ! echo "$3  $2" | shasum -a 256 -c - >/dev/null 2>&1; then
        rm -f "$2"
        curl -fsSL --retry 5 --retry-delay 2 --retry-all-errors --connect-timeout 20 -o "$2.part" "$1"
        mv -f "$2.part" "$2"
    fi
    echo "$3  $2" | shasum -a 256 -c - >/dev/null
}
ZIP=$CACHE/rime-ice-$RIME_ICE_TAG.zip
fetch "https://github.com/iDvel/rime-ice/releases/download/$RIME_ICE_TAG/full.zip" "$ZIP" "$RIME_ICE_SHA256"

WORK=$CACHE/data
rm -rf "$WORK" && mkdir -p "$WORK"
unzip -q -o "$ZIP" cn_dicts/8105.dict.yaml cn_dicts/base.dict.yaml cn_dicts/ext.dict.yaml \
    cn_dicts/tencent.dict.yaml cn_dicts/others.dict.yaml -d "$WORK"
# 只补雾凇没有的词（人工智能、搜狗流行词），权重对齐雾凇里手调热词
{
    printf '%s\n' '---' 'name: extra' 'sort: by_weight' '...' ''
    awk -F'\t' '
        FILENAME ~ /cn_dicts\// { if (index($0, "\t") && $0 !~ /^#/) have[$1] = 1; next }
        NF >= 2 && $0 !~ /^#/ && !($1 in have) { have[$1] = 1; print $1 "\t" $2 "\t9999" }
    ' "$WORK"/cn_dicts/*.dict.yaml tools/data/*.txt
} > "$WORK/extra.dict.yaml"

python3 tools/build_dict.py --rime-ice-dir "$WORK/cn_dicts" --extra-dict "$WORK/extra.dict.yaml" \
    --flypy-schema tools/data/flypy.schema.yaml --out build
cp build/pinyin_table.tsv Sources/GboardEngine/Resources/pinyin_table.tsv
python3 tools/build_english.py --out build
echo "$STAMP" > build/VERSION
echo "gboard_engine/build/rime_ice_core.bin $(du -h build/rime_ice_core.bin | cut -f1)"
