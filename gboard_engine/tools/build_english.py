#!/usr/bin/env python3
"""把英文词频表编译成 gboard_engine 使用的英文词典 english.bin。

输入：tools/data/en_50k.txt（词 <Tab> 词频），来自 hermitdave/FrequencyWords 的
OpenSubtitles 2018 英文词频（前 5 万词）。这里只取纯小写字母的词。

输出（写入 --out 目录）：
  english.bin  词典（键盘扩展和测试用的就是这一份）

二进制布局（全部小端）：
  u32  magic 'ENW1'
  u32  n
  u32  offsets[n + 1]      每个词的字节区间
  u8   words[...]          UTF-8 文本，按字典序排列，所以同一个前缀的词是一段连续区间
  f32  log_weights[n]      ln(词频)

用法：
  python3 tools/build_english.py --out build
"""
import argparse
import math
import struct
import sys

MAGIC = b"ENW1"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--freq", default="tools/data/en_50k.txt")
    ap.add_argument("--out", default="build")
    args = ap.parse_args()

    rows = []
    with open(args.freq, encoding="utf-8") as f:
        for line in f:
            parts = line.split()
            if len(parts) != 2:
                continue
            word, count = parts
            # 只留纯小写字母的词：带撇号、连字符、数字的没法用字母键直接打出来
            if not word.isascii() or not word.isalpha() or not word.islower():
                continue
            rows.append((word, int(count)))
    rows.sort()
    n = len(rows)

    offsets = [0]
    words = bytearray()
    for word, _ in rows:
        words += word.encode()
        offsets.append(len(words))
    log_weights = [math.log(c) for _, c in rows]

    out = bytearray(MAGIC)
    out += struct.pack("<I", n)
    out += struct.pack(f"<{n + 1}I", *offsets)
    out += words
    out += struct.pack(f"<{n}f", *log_weights)
    with open(f"{args.out}/english.bin", "wb") as f:
        f.write(out)
    print(f"english.bin: {n} 个词，{len(out) // 1024} KB", file=sys.stderr)


if __name__ == "__main__":
    main()
