#!/usr/bin/env python3
"""把 rime-ice 词库编译成 gboard_engine 使用的二进制 token 词典。

输入（均为本机已有文件，不联网）：
  - rime-ice 的 cn_dicts/*.dict.yaml（词\t音节序列\t权重）
  - 用户补充词库 extra.dict.yaml（同格式，可选）
  - 小鹤双拼 schema（只用其 speller/algebra 规则生成「音节 -> 两键码」）

输出（写入 --out 目录）：
  - pinyin_table.tsv   音节 token 表：token_id \t 音节 \t 小鹤码(空格分隔)
  - rime_ice_core.bin  词典（键盘扩展用的就是这一份）

注意：rime-ice 的 tencent.dict.yaml 列定义是 `text, weight`，没有注音列，无法按拼音检索，本工具不使用它。

二进制布局（全部小端）：
  u32  magic 'GBK1'
  u32  n_syllables；随后每个音节 u8 长度 + UTF-8 字节
  u32  n_entries
  u32  token_offsets[n_entries + 1]      每个词条的 token 序列在 tokens 中的区间
  u16  tokens[token_offsets[n_entries]]  token id 序列（按字典序排列，短前缀在前）
  u32  word_offsets[n_entries + 1]       词条文本在 words 中的区间
  u8   words[word_offsets[n_entries]]    UTF-8 文本
  f32  log_weights[n_entries]            ln(权重)
  f32  block_max[ceil(n_entries / 64)]   每 64 个词条的最大 ln(权重)，供补全取 top-k

用法：
  python3 tools/build_dict.py \
      --rime-ice-dir ../ios/Pinyin/.cache/data/cn_dicts \
      --extra-dict    ../ios/Pinyin/.cache/data/extra.dict.yaml \
      --flypy-schema  ../ios/Pinyin/rime/vk_sp_flypy.schema.yaml \
      --out build
"""
import argparse
import math
import os
import re
import struct
import sys
from collections import Counter

BLOCK = 64
MAGIC = b"GBK1"


def parse_dict(path, default_weight=None):
    """解析 rime dict yaml，返回 [(word, [syllable], weight)]。

    词库头部（--- 到 ... 之间）不是词条。rime-ice 的 tencent / others 是两列格式，
    没有权重列，由调用方传入 default_weight。
    """
    rows, bad = [], 0
    started = False
    with open(path, encoding="utf-8") as fh:
        for line in fh:
            line = line.rstrip("\n")
            if not started:
                if line == "...":
                    started = True
                continue
            if not line or line.startswith("#"):
                continue
            parts = line.split("\t")
            if len(parts) == 2 and default_weight is not None:
                parts = parts + [str(default_weight)]
            if len(parts) != 3:
                bad += 1
                continue
            word, syls, weight = parts
            try:
                w = float(weight)
            except ValueError:
                bad += 1
                continue
            if w <= 0 or not syls:
                bad += 1
                continue
            rows.append((word, syls.split(" "), w))
    return rows, bad


def load_algebra(path):
    """从 rime schema 里取出 speller/algebra 规则列表。"""
    rules, inside = [], False
    with open(path, encoding="utf-8") as fh:
        for line in fh:
            if re.match(r"^speller:", line):
                inside = True
                continue
            if inside:
                if re.match(r"^\S", line):  # 顶层键，speller 段结束
                    break
                m = re.match(r"^\s*-\s*['\"]?([^'\"\s#]+)", line)
                if m and "/" in m.group(1):
                    rules.append(m.group(1))
    return rules


def flypy_codes(syllable, rules):
    """对单个音节依次套用 algebra，返回全部两键码。"""
    forms = [syllable]
    for rule in rules:
        parts = rule.split("/")
        op = parts[0]
        if op == "erase":
            pat = re.compile(parts[1])
            forms = [f for f in forms if not pat.search(f)]
            continue
        if len(parts) < 3:
            continue
        pat_s, rep = parts[1], parts[2]
        pat_s = re.sub(r"\$(\d+)", r"\\\1", pat_s)
        rep = re.sub(r"\$(\d+)", r"\\\1", rep)
        pat = re.compile(pat_s)
        new = []
        for f in forms:
            if op == "derive":
                m = pat.sub(rep, f)
                new.append(f)
                if m != f:
                    new.append(m)
            elif op == "xform":
                new.append(pat.sub(rep, f))
            elif op == "xlit":
                table = str.maketrans(pat_s, rep)
                new.append(f.translate(table))
            else:
                new.append(f)
        seen, dedup = set(), []
        for f in new:
            if f not in seen:
                seen.add(f)
                dedup.append(f)
        forms = dedup
    codes = []
    for f in forms:
        if len(f) == 2 and f.isalpha() and f not in codes:
            codes.append(f)
    return codes


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--rime-ice-dir", required=True)
    ap.add_argument("--extra-dict", default=None)
    ap.add_argument("--flypy-schema", required=True)
    ap.add_argument("--out", default="build")
    args = ap.parse_args()

    cn = os.path.join(args.rime_ice_dir)
    tiers = {
        "core": ["8105.dict.yaml", "base.dict.yaml", "ext.dict.yaml", "others.dict.yaml"],
    }
    # others 是没有权重列的补充词条，给中等偏低权重。
    default_weights = {"others.dict.yaml": 1000.0}
    all_rows, skipped_rows = [], 0
    for tier, files in tiers.items():
        for name in files:
            path = os.path.join(cn, name)
            rows, bad = parse_dict(path, default_weights.get(name))
            skipped_rows += bad
            for word, syls, w in rows:
                all_rows.append((word, syls, w, tier))
            print(f"{name}: {len(rows)} 条 (格式异常跳过 {bad})", file=sys.stderr)
    if args.extra_dict:
        rows, bad = parse_dict(args.extra_dict)
        skipped_rows += bad
        for word, syls, w in rows:
            all_rows.append((word, syls, w, "core"))
        print(f"extra: {len(rows)} 条 (格式异常跳过 {bad})", file=sys.stderr)

    # 音节表：词库里出现过的全部音节，按字典序编号 = token id
    syllables = sorted({s for _, syls, _, _ in all_rows for s in syls})
    sid = {s: i for i, s in enumerate(syllables)}
    print(f"音节 token 数: {len(syllables)}", file=sys.stderr)

    rules = load_algebra(args.flypy_schema)
    print(f"小鹤 algebra 规则数: {len(rules)}", file=sys.stderr)
    codes = {s: flypy_codes(s, rules) for s in syllables}
    no_code = [s for s, c in codes.items() if not c]
    if no_code:
        print(f"警告: {len(no_code)} 个音节没有小鹤码: {no_code[:20]}", file=sys.stderr)

    os.makedirs(args.out, exist_ok=True)
    table_path = os.path.join(args.out, "pinyin_table.tsv")
    with open(table_path, "w", encoding="utf-8") as out:
        for i, s in enumerate(syllables):
            out.write(f"{i}\t{s}\t{' '.join(codes[s])}\n")
    print(f"写出 {table_path}", file=sys.stderr)

    for variant, tiers_wanted in (("core", {"core"}),):
        rows = [r for r in all_rows if r[3] in tiers_wanted]
        entries = []
        dropped = Counter()
        for word, syls, w, _ in rows:
            ids = []
            ok = True
            for s in syls:
                if s in sid:
                    ids.append(sid[s])
                else:
                    ok = False
                    break
            if not ok or not all(s.isalpha() for s in syls):
                # 个别词条的注音是数字等非拼音（如「100」），无法用键盘输入，丢弃
                dropped["unknown_syllable"] += 1
                continue
            entries.append((ids, word, w))
        # 按 token 序列字典序（短前缀在前），同序列按权重降序
        entries.sort(key=lambda e: (e[0], -e[2]))
        n = len(entries)

        token_offsets = [0]
        tokens = bytearray()
        for ids, _, _ in entries:
            tokens += struct.pack(f"<{len(ids)}H", *ids)
            token_offsets.append(len(tokens) // 2)
        word_offsets = [0]
        words = bytearray()
        for _, word, _ in entries:
            b = word.encode("utf-8")
            words += b
            word_offsets.append(len(words))
        logw = [math.log(w) for _, _, w in entries]
        block_max = [max(logw[i:i + BLOCK]) for i in range(0, n, BLOCK)] or [-math.inf]

        out_path = os.path.join(args.out, f"rime_ice_{variant}.bin")
        with open(out_path, "wb") as f:
            f.write(MAGIC)
            f.write(struct.pack("<I", len(syllables)))
            for s in syllables:
                b = s.encode("utf-8")
                f.write(struct.pack("<B", len(b)))
                f.write(b)
            f.write(struct.pack("<I", n))
            f.write(struct.pack(f"<{len(token_offsets)}I", *token_offsets))
            f.write(tokens)
            f.write(struct.pack(f"<{len(word_offsets)}I", *word_offsets))
            f.write(words)
            f.write(struct.pack(f"<{n}f", *logw))
            f.write(struct.pack(f"<{len(block_max)}f", *block_max))
        size = os.path.getsize(out_path)
        print(f"写出 {out_path}: {n} 条, {size / 1048576:.1f} MiB", file=sys.stderr)
    if dropped:
        print(f"因含未知音节而丢弃: {dict(dropped)}", file=sys.stderr)
    print(f"格式异常跳过合计: {skipped_rows}", file=sys.stderr)


if __name__ == "__main__":
    main()
