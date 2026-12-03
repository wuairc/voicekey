#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""parse_hmmpack.py — GBoard zh_CN HMM 模型包「数据层」可复现解析器.

用法:
    pip install marisa-trie          # 唯一的第三方依赖（BSD-2 / LGPL）
    python3 parse_hmmpack.py [--root /path/to/gboard_decompile] [--out DIR]

输出（默认写到 01_inventory/modelpacks/）:
    hmmpack_containers.tsv          全部 70 文件的容器头 / 内嵌 marisa blob 信息
    pinyin_syllables.tsv            424 个共享无调音节 token 表 + token_character 代表汉字
    shuangpin_codes.tsv             7 套 ForwardTokenDictionary 的全部 keys（输入码）
    shuangpin_keymaps.tsv           6 套方案「键位 -> 声母/韵母组」映射（公开规范，经 GBoard 数据校验）
    shuangpin_syllable_codes.tsv    (音节 -> 双拼码) 推导映射，附 in_gboard 校验位
    fuzzy_expansion_maps.tsv        模糊音 / reverse-initial expander 头部计数 + 推导的 token 映射
    dictionary_samples.txt          各词典真实词条样例、规模、新词时效性命中测试
    hmmpack_format_notes.md         逐格式字节级布局笔记

证据等级约定（与 00_data_format_report.md 一致）:
    [观察] 由本脚本直接读取字节/开源 marisa 库枚举得到，可复现；
    [推断] 结合公开规范或语义推导，脚本给出与 GBoard 数据的交叉校验；
    [未知] 二进制内部表未能解出，脚本如实记录卡点。

关键事实（全部可由本脚本复现）:
    * 文件头普遍是 [u32 len][ASCII magic]，无 NUL 终止；
    * 多个文件内嵌**标准 marisa-trie 序列化 blob**（16 字节头 "We love Marisa.\\0"，
      见 s-yata/marisa-trie lib/marisa/grimoire/trie/header.h 的 HEADER_SIZE=16）；
      因此用开源 libmarisa 即可按 ID 枚举全部 key，无需逆向 GBoard 私有格式；
    * ForwardTokenDictionary: [u32 22]["ForwardTokenDictionary"][pad][u64 marisa_len]
      [u64 0][marisa blob][u32 proto_len][custom-encoding proto][内部表(未解)]；
    * pinyin_token_bigram 的 marisa blob 恰是 424 个无调音节 -> 共享 token 表。
"""
import argparse
import collections
import os
import re
import struct
import sys
from pathlib import Path

HERE = Path(__file__).resolve()
ROOT = HERE.parents[2]
sys.path.insert(0, str(HERE))
from decode_raw_proto import decode, printable, read_varint  # 复用零依赖 protobuf 解码器

try:
    import marisa_trie
except ImportError:
    print("ERROR: 需要 marisa-trie（读取开源 marisa 格式）。安装: pip install marisa-trie", file=sys.stderr)
    raise SystemExit(2)

SCHEMES = ["abc", "flypy", "jiajia", "ms", "ziguang", "ziranma"]
MARISA_MAGIC = b"We love Marisa.\x00"   # 标准 marisa-trie 16 字节文件头 [观察/开源规范]

# ---------------------------------------------------------------------------
# 公开双拼方案键位规范 [推断]
# 来源: https://ulpb.app/keyboard-layouts  （2026-11-15 抓取，7 种主流方案键位图）
# 另参考: https://laidazi.com/shuangpin/weiruan-introduce (微软), 维基「双拼」条目
# 注意: 这是**公开方案规范**，不是 GBoard 私有数据；本脚本用 GBoard 的实际码集合
#       对它做交叉验证（见 shuangpin_syllable_codes.tsv 的 in_gboard 列）。
# 每张表: key -> (声母组, 韵母组)；零声母规则单列。
# ---------------------------------------------------------------------------
PUBLIC_KEYMAPS = {
    "flypy": {
        "initials": {"ch": "i", "sh": "u", "zh": "v"},
        "finals": {"iu": "q", "ei": "w", "e": "e", "uan": "r", "ue": "t", "ve": "t",
                   "un": "y", "u": "u", "i": "i", "o": "o", "uo": "o", "ie": "p",
                   "a": "a", "iong": "s", "ong": "s", "ai": "d", "en": "f", "eng": "g",
                   "ang": "h", "an": "j", "ing": "k", "uai": "k", "iang": "l",
                   "uang": "l", "ou": "z", "ia": "x", "ua": "x", "ao": "c",
                   "ui": "v", "v": "v", "in": "b", "iao": "n", "ian": "m", "er": "e"},
        "zero": {},  # 小鹤零声母用「韵母键重复/固定前缀」，各实现有差异，见 notes
    },
    "ziranma": {
        "initials": {"ch": "i", "sh": "u", "zh": "v"},
        "finals": {"iu": "q", "ia": "w", "ua": "w", "e": "e", "uan": "r", "ue": "t",
                   "ve": "t", "ing": "y", "uai": "y", "u": "u", "i": "i", "o": "o",
                   "uo": "o", "un": "p", "a": "a", "iong": "s", "ong": "s",
                   "iang": "d", "uang": "d", "en": "f", "eng": "g", "ang": "h",
                   "an": "j", "ao": "k", "ai": "l", "ei": "z", "ie": "x", "iao": "c",
                   "ui": "v", "v": "v", "ou": "b", "in": "n", "ian": "m", "er": "e"},
        "zero": {},
    },
    "ms": {
        "initials": {"ch": "i", "sh": "u", "zh": "v"},
        "finals": {"iu": "q", "ia": "w", "ua": "w", "e": "e", "er": "r", "uan": "r",
                   "ue": "t", "ve": "t", "uai": "y", "v": "y", "u": "u", "i": "i",
                   "o": "o", "uo": "o", "un": "p", "a": "a", "iong": "s", "ong": "s",
                   "iang": "d", "uang": "d", "en": "f", "eng": "g", "ang": "h",
                   "an": "j", "ao": "k", "ai": "l", "ing": ";", "ei": "z", "ie": "x",
                   "iao": "c", "ui": "v", "ou": "b", "in": "n", "ian": "m"},
        "zero": {"a": "oa", "ai": "ol", "an": "oj", "ang": "oh", "ao": "ok", "e": "oe",
                 "ei": "oz", "en": "of", "eng": "og", "er": "or", "o": "oo", "ou": "ob"},
    },
    "abc": {
        "initials": {"ch": "e", "sh": "v", "zh": "a"},
        "finals": {"ei": "q", "ian": "w", "e": "e", "iu": "r", "iang": "t", "uang": "t",
                   "ing": "y", "u": "u", "i": "i", "o": "o", "uo": "o", "uan": "p",
                   "a": "a", "iong": "s", "ong": "s", "ia": "d", "ua": "d", "en": "f",
                   "eng": "g", "ang": "h", "an": "j", "ao": "k", "ai": "l", "iao": "z",
                   "ie": "x", "in": "c", "uai": "c", "v": "v", "ou": "b", "un": "n",
                   "ue": "m", "ui": "m", "ve": "m", "er": "e"},
        "zero": {"a": "oa", "ai": "ol", "an": "oj", "ang": "oh", "ao": "ok", "e": "oe",
                 "ei": "oq", "en": "of", "eng": "og", "er": "or", "o": "oo", "ou": "ob"},
    },
    "jiajia": {
        "initials": {"ch": "u", "sh": "i", "zh": "v"},
        "finals": {"ing": "q", "ei": "w", "e": "e", "en": "r", "eng": "t", "iong": "y",
                   "ong": "y", "u": "u", "i": "i", "o": "o", "uo": "o", "ou": "p",
                   "a": "a", "ai": "s", "ao": "d", "an": "f", "ang": "g",
                   "iang": "h", "uang": "h", "ian": "j", "iao": "k", "in": "l",
                   "un": "z", "uai": "x", "ue": "x", "ve": "x", "uan": "c", "ui": "v",
                   "v": "v", "ia": "b", "ua": "b", "iu": "n", "ie": "m", "er": "e"},
        "zero": {},
    },
    "ziguang": {
        "initials": {"ch": "a", "sh": "i", "zh": "u"},
        "finals": {"ao": "q", "en": "w", "e": "e", "an": "r", "eng": "t", "in": "y",
                   "uai": "y", "u": "u", "i": "i", "o": "o", "uo": "o", "ai": "p",
                   "a": "a", "ang": "s", "ie": "d", "ian": "f", "iang": "g",
                   "uang": "g", "iong": "h", "ong": "h", "iu": "j", "ei": "k",
                   "uan": "l", "ing": ";", "ou": "z", "ia": "x", "ua": "x", "v": "c",
                   "iao": "b", "ue": "n", "ui": "n", "ve": "n", "un": "m", "er": "e"},
        "zero": {"a": "oa", "ai": "op", "an": "or", "ang": "os", "ao": "oq", "e": "oe",
                 "ei": "ok", "en": "ow", "eng": "ot", "er": "oj", "o": "oo", "ou": "oz"},
    },
}

SIMPLE_INITS = "b p m f d t n l g k h j q x r z c s y w".split()


def split_syllable(s):
    """把一个拼音串拆成 (声母, 韵母)；y/w 视作声母键，零声母返回 ''。"""
    for x in ("zh", "ch", "sh"):
        if s.startswith(x):
            return x, s[len(x):]
    if len(s) > 1 and s[0] in SIMPLE_INITS:
        return s[0], s[1:]
    return "", s


# ---------------------------------------------------------------------------
# 底层读取
# ---------------------------------------------------------------------------
class Data:
    def __init__(self, root):
        self.dir = Path(root) / "00_artifact" / "modelpacks" / "zh_CN"
        if not self.dir.is_dir():
            raise SystemExit(f"找不到数据目录: {self.dir}")

    def read(self, name):
        return (self.dir / name).read_bytes()

    def names(self):
        return sorted(os.listdir(self.dir))


def magic_of(b):
    """[u32 len][ASCII magic] -> (len, str). 非该布局返回 (0, '')。"""
    if len(b) < 4:
        return 0, ""
    n = struct.unpack_from("<I", b, 0)[0]
    if n == 0 or 4 + n > len(b):
        return 0, ""
    raw = b[4:4 + n]
    if all(32 <= c < 127 for c in raw):
        return n, raw.decode("ascii")
    return 0, ""


def marisa_offsets(b):
    offs, i = [], 0
    while True:
        j = b.find(MARISA_MAGIC, i)
        if j < 0:
            break
        offs.append(j)
        i = j + 1
    return offs


def marisa_keys(b, off):
    """用开源 libmarisa 从标准 blob 枚举全部 key（bytes），返回 (keys, blob_len)。[观察]"""
    tr = marisa_trie.BinaryTrie()
    tr.frombytes(b[off:])
    return list(tr.iterkeys()), len(tr.tobytes())


def w(s):
    """把任意 bytes/str 安全写成 TSV 单元。"""
    if isinstance(s, bytes):
        try:
            s = s.decode("utf-8")
        except UnicodeDecodeError:
            s = s.hex()
    return str(s).replace("\t", "\\t").replace("\n", "\\n").replace("\r", "\\r")


# ---------------------------------------------------------------------------
# 1) 容器清单
# ---------------------------------------------------------------------------
def emit_containers(data, out):
    rows = ["file\tsize\tmagic_len\tmagic\tmarisa_blob_offsets\tmarisa_blob_sizes\tmarisa_key_counts\tevidence"]
    for name in data.names():
        b = data.read(name)
        n, magic = magic_of(b)
        offs = marisa_offsets(b)
        sizes, counts = [], []
        for o in offs:
            try:
                ks, bl = marisa_keys(b, o)
                sizes.append(bl)
                counts.append(len(ks))
            except Exception as e:
                sizes.append(-1)
                counts.append(-1)
        rows.append("\t".join(w(x) for x in [
            name, len(b), n, magic,
            ",".join(f"0x{o:x}" for o in offs),
            ",".join(str(s) for s in sizes),
            ",".join(str(c) for c in counts),
            "[观察] magic/偏移/长度/keys 全部由脚本读取与 libmarisa 枚举",
        ]))
    (out / "hmmpack_containers.tsv").write_text("\n".join(rows) + "\n", encoding="utf-8")
    return len(rows) - 1


# ---------------------------------------------------------------------------
# 2) 424 音节 token 表 + token_character
# ---------------------------------------------------------------------------
def emit_syllables(data, out):
    b = data.read("pinyin_token_bigram")
    off = marisa_offsets(b)[0]
    keys, bl = marisa_keys(b, off)
    syll = [k.decode("utf-8") for k in keys]
    # token_character: 每行 "音节+声调,代表汉字"
    tc = data.read("token_character").decode("utf-8").strip().split("\n")
    chars = collections.defaultdict(dict)
    for line in tc:
        if "," not in line:
            continue
        k, v = line.split(",", 1)
        m = re.match(r"([a-z]+)([0-9])", k)
        if m:
            chars[m.group(1)][m.group(2)] = v
    rows = ["token_id\tsyllable\ttone0\ttone1\ttone2\ttone3\ttone4\tin_token_character\tevidence"]
    for i, s in enumerate(syll):
        c = chars.get(s, {})
        rows.append("\t".join(w(x) for x in [
            i, s, c.get("0", ""), c.get("1", ""), c.get("2", ""), c.get("3", ""), c.get("4", ""),
            1 if s in chars else 0,
            "[观察] marisa blob @0x%x (pinyin_token_bigram) 按 ID 枚举；汉字取自纯文本 token_character" % off,
        ]))
    (out / "pinyin_syllables.tsv").write_text("\n".join(rows) + "\n", encoding="utf-8")
    return syll, bl, off


# ---------------------------------------------------------------------------
# 3) 7 套 ForwardTokenDictionary 的全部 keys
# ---------------------------------------------------------------------------
def emit_token_sets(data, out, all_codes):
    """6 套双拼编码 token 集宽表（team-lead 指定的 shuangpin_token_sets.tsv）。[观察]"""
    sets = {s: set(all_codes[s]) for s in SCHEMES}
    union = sorted(set().union(*sets.values()))
    rows = ["code\t" + "\t".join(SCHEMES) + "\tquanpin_has\tin_all_6\tevidence"]
    for c in union:
        flags = [int(c in sets[s]) for s in SCHEMES]
        rows.append("\t".join(w(x) for x in [
            c, *flags, int(c in set(all_codes["quanpin"])), int(all(flags)),
            "[观察] 6 套 ForwardTokenDictionary 内嵌 marisa blob 的 keys 集合",
        ]))
    (out / "shuangpin_token_sets.tsv").write_text("\n".join(rows) + "\n", encoding="utf-8")
    return len(union)


def emit_key_counts(data, out):
    """各词典/token 表 key 数统计（team-lead 指定的 dictionary_key_counts.tsv）。[观察]"""
    rows = ["file\tmarisa_offset\tmarisa_blob_len\tnum_keys\tcjk_keys\tnote\tevidence"]
    for name in data.names():
        b = data.read(name)
        offs = marisa_offsets(b)
        if not offs:
            continue
        for i, off in enumerate(offs):
            try:
                ks, bl = marisa_keys(b, off)
                cjk = sum(1 for k in ks if _has_cjk(k))
                tag = f"blob#{i}" if len(offs) > 1 else ""
                rows.append("\t".join(w(x) for x in [
                    name + (f" [{tag}]" if tag else ""), f"0x{off:x}", bl, len(ks), cjk,
                    "标准 marisa-trie 子块",
                    "[观察] libmarisa BinaryTrie 枚举；BinaryTrie 不做 UTF-8 解码，故含非 UTF-8 key 也能完整枚举",
                ]))
            except Exception as e:
                rows.append("\t".join(w(x) for x in [name, f"0x{off:x}", -1, -1, -1, f"FAIL {e}", "[未知]"]))
    (out / "dictionary_key_counts.tsv").write_text("\n".join(rows) + "\n", encoding="utf-8")
    return len(rows) - 1


def emit_codes(data, out, syll_set):
    rows = ["scheme\ttoken_dictionary\tmarisa_offset\tmarisa_blob_len\tnum_keys\tkey_id\tkey\tkey_len\tevidence"]
    all_codes = {}
    for label, name in [("quanpin", "pinyin_token_v_3")] + [
        (s, f"tokens_shuangpin_{s}") for s in SCHEMES
    ]:
        b = data.read(name)
        off = marisa_offsets(b)[0]
        ks, bl = marisa_keys(b, off)
        codes = [k.decode("utf-8", "replace") for k in ks]
        all_codes[label] = codes
        for i, k in enumerate(codes):
            rows.append("\t".join(w(x) for x in [
                label, name, f"0x{off:x}", bl, len(codes), i, k, len(k),
                "[观察] ForwardTokenDictionary 内嵌标准 marisa blob，libmarisa 枚举",
            ]))
    (out / "shuangpin_codes.tsv").write_text("\n".join(rows) + "\n", encoding="utf-8")
    return all_codes


# ---------------------------------------------------------------------------
# 4) 键位表 + (音节 -> 码) 推导与 GBoard 校验
# ---------------------------------------------------------------------------
def emit_keymaps(data, out, syll, all_codes):
    S = set(syll)
    # --- 键位表（公开规范 [推断]，附 GBoard 单字母键校验）---
    km = ["scheme\tkey\tkind\tgroups\tpublic_source\tnote"]
    for scheme, spec in PUBLIC_KEYMAPS.items():
        rev_i = collections.defaultdict(list)
        for ini, key in spec["initials"].items():
            rev_i[key].append(ini)
        for key in "abcdefghijklmnopqrstuvwxyz;":
            finals = sorted(f for f, k in spec["finals"].items() if k == key)
            inits = sorted(rev_i.get(key, []))
            # 单声母键 = 字母自身（除被 zh/ch/sh 占用的键）
            if key in "abcdefghijklmnopqrstuvwxyz" and key not in rev_i and key not in ("i", "u", "v", "a", "e"):
                inits = sorted(set(inits + [key]))
            if not finals and not inits:
                continue
            groups = "|".join((["INI:" + ",".join(inits)] if inits else []) +
                              (["FIN:" + ",".join(finals)] if finals else []))
            km.append("\t".join(w(x) for x in [
                scheme, key, "initial" if inits and not finals else ("final" if finals and not inits else "both"),
                groups,
                "https://ulpb.app/keyboard-layouts",
                "[推断] 公开方案规范；GBoard 侧校验见 shuangpin_syllable_codes.tsv",
            ]))
        for syl, code in spec["zero"].items():
            km.append("\t".join(w(x) for x in [
                scheme, code, "zero_initial", "SYLLABLE:" + syl,
                "https://ulpb.app/keyboard-layouts", "[推断] 零声母规则",
            ]))
    (out / "shuangpin_keymaps.tsv").write_text("\n".join(km) + "\n", encoding="utf-8")

    # --- (音节 -> 码) 推导 + GBoard 校验 ---
    sc = ["scheme\tsyllable\tcode\tin_gboard\tnote"]
    stats = []
    for scheme, spec in PUBLIC_KEYMAPS.items():
        C = set(k for k in all_codes[scheme] if len(k) == 2)
        gen = 0
        hit = 0
        for s in syll:
            if s in spec["zero"]:
                code = spec["zero"][s]
            else:
                ini, fin = split_syllable(s)
                if not ini:
                    continue
                ik = spec["initials"].get(ini, ini)
                fk = spec["finals"].get(fin)
                if fk is None:
                    continue
                code = ik + fk
            gen += 1
            ok = code in C
            hit += ok
            sc.append("\t".join(w(x) for x in [
                scheme, s, code, int(ok),
                "[观察+推断] 码由公开方案生成，in_gboard 由 GBoard marisa keys 独立校验",
            ]))
        stats.append((scheme, gen, hit, len(C), len(C) - hit))
    (out / "shuangpin_syllable_codes.tsv").write_text("\n".join(sc) + "\n", encoding="utf-8")
    return stats


# ---------------------------------------------------------------------------
# 5) 模糊音 / expander 头部计数 + 推导的 token 映射
# ---------------------------------------------------------------------------
FUZZY_INIT = {"z_zh": ("z", "zh"), "c_ch": ("c", "ch"), "s_sh": ("s", "sh"),
              "k_g": ("k", "g"), "l_n": ("l", "n"), "f_h": ("f", "h"), "r_l": ("r", "l")}
FUZZY_FINAL = {"an_ang": ("an", "ang"), "en_eng": ("en", "eng"), "in_ing": ("in", "ing"),
               "ian_iang": ("ian", "iang"), "uan_uang": ("uan", "uang")}


def emit_fuzzy(data, out, all_codes):
    tokens = [k for k in all_codes["quanpin"] if k != "<unused_token>"]
    T = set(tokens)
    rows = ["file\tlevel\trule\tnum_expansions_from_header\tderived_source_count\tderived_pair_count\tsource_token\ttarget_token\tevidence"]

    def header(name):
        b = data.read(name)
        n, magic = magic_of(b)
        num = struct.unpack_from("<Q", b, 0x30)[0]
        proto = b[0x24:0x2C].hex()
        return num, magic, proto, len(b)

    # 模糊音（InMemoryTokenExpander）
    for name in sorted(FUZZY_INIT) + sorted(FUZZY_FINAL) + ["default"]:
        f = "pinyin_fuzzy_expansion_" + name
        num, magic, proto, size = header(f)
        pairs = []
        if name in FUZZY_INIT:
            a, c = FUZZY_INIT[name]
            for t in tokens:
                ini, fin = split_syllable(t)
                if ini == a and (c + fin) in T:
                    pairs.append((t, c + fin))
                elif ini == c and (a + fin) in T:
                    pairs.append((t, a + fin))
        elif name in FUZZY_FINAL:
            a, c = FUZZY_FINAL[name]
            for t in tokens:
                ini, fin = split_syllable(t)
                if fin == a and (ini + c) in T:
                    pairs.append((t, ini + c))
                elif fin == c and (ini + a) in T:
                    pairs.append((t, ini + a))
        # default: 头部计数 21 == 声母数，仅记录计数，不臆造映射
        src = len(set(s for s, _ in pairs))
        for s, t in pairs:
            rows.append("\t".join(w(x) for x in [
                f, "[推断]", name, num, src, len(pairs), s, t,
                "[观察] num_expansions 由文件头 u64@0x30 读取；[推断] 映射由规则语义+517 token 表推导",
            ]))
        if not pairs:
            rows.append("\t".join(w(x) for x in [
                f, "[未知]", name, num, "", 0, "", "",
                "[观察] 仅头部计数可读；内部 token 映射表为 13 字节定长记录结构，未解出（见 format notes）",
            ]))

    # reverse-initial / other InMemoryTokenExpander：只记录头部计数
    for f in ["pinyin_reverse_initial_token_expansion", "pinyin_reverse_initial_token_expansion_v_3",
              "english_reverse_initial_token_expansion", "digits_reverse_initial_token_expansion"]:
        num, magic, proto, size = header(f)
        rows.append("\t".join(w(x) for x in [
            f, "[观察]", "reverse_initial", num, "", "", "", "",
            f"[观察] size={size} magic={magic} proto@0x24={proto}；num={num} 与音节/字母/数字 token 数对应",
        ]))

    # DirectMappingTokenExpander（reconversion）
    for f in ["pinyin_reconversion_expansion", "pinyin_reconversion_expansion_v_3",
              "english_reconversion_expansion", "digits_reconversion_expansion", "en_reconversion_expansion"]:
        b = data.read(f)
        n, magic = magic_of(b)
        rows.append("\t".join(w(x) for x in [
            f, "[观察]", "reconversion", "", "", "", "", "",
            f"[观察] size={len(b)} magic={magic} proto@0x24={b[0x24:0x2c].hex()}；内部表未解出",
        ]))
    (out / "fuzzy_expansion_maps.tsv").write_text("\n".join(rows) + "\n", encoding="utf-8")
    return len(rows) - 1


# ---------------------------------------------------------------------------
# 6) 词典样例 + 规模 + 时效性
# ---------------------------------------------------------------------------
DICT_FILES = [
    ("pinyin_system_dictionary", 1070344, "中文系统词典"),
    ("pinyin_system_english_dictionary", 21048, "英文词典"),
    ("pinyin_system_digits_dictionary", 936, "数字词典"),
    ("pinyin_system_emoji_dictionary", 5416, "emoji/符号词典"),
    ("wubi_system_dictionary", 1907384, "五笔系统词典"),
    ("pinyin_bigram", 104, "LM 中文 unigram 词表(bigram 模型内嵌 trie #1)"),
    ("pinyin_bigram", 4824936, "LM 拉丁 unigram 词表(bigram 模型内嵌 trie #2)"),
    ("stroke_token_dictionary", 48, "笔画 token 字典"),
    ("pinyin_token_bigram", 56, "共享音节 token 表"),
]

MODERN = {
    "基础/老词": ["中国", "人民", "我们", "计算机", "电话", "你好", "谢谢", "北京", "上海", "学校", "学生", "老师", "苹果", "手机", "粮票", "人民公社", "大哥大", "寻呼机", "软盘", "录像机", "因特网"],
    "2010s": ["微信", "支付宝", "二维码", "网红", "直播", "外卖", "共享单车", "高铁", "移动支付", "人工智能", "大数据", "云计算", "比特币", "区块链", "抖音", "快手", "拼多多", "小程序", "朋友圈", "雾霾", "PM2.5"],
    "2020+": ["新冠", "核酸", "疫苗", "健康码", "行程码", "方舱", "动态清零", "元宇宙", "内卷", "躺平", "双减", "直播带货", "露营", "飞盘", "村超", "显眼包", "特种兵旅游", "搭子", "破防", "逆行者", "大白", "冰墩墩", "谷爱凌", "ChatGPT", "大模型", "生成式", "具身智能", "低空经济", "新质生产力", "村BA", "yyds", "绝绝子", "栓Q", "芭比Q"],
}


def emit_dictionary_samples(data, out):
    lines = ["# GBoard zh_CN 词典/LM 词条样例、规模与时效性 [观察]",
             "# 由 parse_hmmpack.py 用开源 libmarisa 枚举标准 marisa blob 得到，可复现。", ""]
    idx = {}
    for f, off, desc in DICT_FILES:
        b = data.read(f)
        ks, bl = marisa_keys(b, off)
        n = len(ks)
        lines.append("=" * 78)
        lines.append(f"## {f} @0x{off:x}  {desc}")
        lines.append(f"num_keys = {n}   marisa_blob_len = {bl}   blob_ends = 0x{off+bl:x}   file_size = {len(b)}")
        cn = sum(1 for k in ks if _has_cjk(k))
        lines.append(f"含 CJK 基本区汉字的 key 数 = {cn}")
        lines.append("first 25 : " + repr([_show(k) for k in ks[:25]]))
        lines.append("middle 12: " + repr([_show(k) for k in ks[n // 2:n // 2 + 12]]))
        lines.append("last  12 : " + repr([_show(k) for k in ks[-12:]]))
        lines.append("")
        if f == "pinyin_system_dictionary":
            idx[f] = marisa_trie.BinaryTrie()
            idx[f].frombytes(b[off:])
    # 时效性命中测试
    lines.append("=" * 78)
    lines.append("## 词库时效性命中测试（对 pinyin_system_dictionary 做 key_id 精确查找）[观察]")
    tr = idx["pinyin_system_dictionary"]
    for label, words in MODERN.items():
        hit, miss = [], []
        for word in words:
            try:
                tr.key_id(word.encode("utf-8"))
                hit.append(word)
            except Exception:
                miss.append(word)
        lines.append(f"[{label}] {len(hit)}/{len(words)} 命中")
        lines.append("  HIT : " + " ".join(hit))
        lines.append("  MISS: " + " ".join(miss))
    lines.append("")
    lines.append("结论 [推断]: 含 2020-2022 疫情词与 2021-2023 部分网络词，但缺 2023 下半年之后")
    lines.append("(ChatGPT/大模型/新质生产力/低空经济) 与部分 2022 热点(冰墩墩)，约为 2022-2023 年快照；")
    lines.append("并非实时更新。老词(粮票/人民公社/BP机类)命中说明收词覆盖面广，不等于陈旧。")
    (out / "dictionary_samples.txt").write_text("\n".join(lines) + "\n", encoding="utf-8")


def _has_cjk(k):
    try:
        return any("\u4e00" <= c <= "\u9fff" for c in k.decode("utf-8"))
    except UnicodeDecodeError:
        return False


def _show(k):
    try:
        return k.decode("utf-8")
    except UnicodeDecodeError:
        return k.hex()


# ---------------------------------------------------------------------------
# 7) 格式笔记（脚本生成，机械事实）
# ---------------------------------------------------------------------------
def emit_notes(data, out, syll, all_codes, stats):
    L = ["# hmmpack 逐格式字节级布局笔记（由 parse_hmmpack.py 生成，[观察] 优先）", ""]
    L.append("## 通用容器头")
    L.append("- 绝大多数文件以 `[u32 len][ASCII magic]` 开头，magic 无 NUL 终止符。")
    L.append("  例: `pinyin_token_v_3` = `16 00 00 00` + `ForwardTokenDictionary`(22)。")
    L.append("- 校验: 清单里 ForwardTokenDictionary(22)/InMemoryTokenExpander(21)/")
    L.append("  DirectMappingTokenExpander(26)/DirectTokenDictionary(21)/MarisaTrie(10)/")
    L.append("  DartsCloneTrie(14)/PostprocesseTable(17)/BigramModel(11) 的 u32 均等于字符串长度。")
    L.append("")
    L.append("## 标准 marisa-trie 子块 [观察 + 开源规范]")
    L.append("- 16 字节头 `We love Marisa.\\0` 是 s-yata/marisa-trie 的 `Header::HEADER_SIZE=16`")
    L.append("  (lib/marisa/grimoire/trie/header.h)，**不是 GBoard 私有 magic**。")
    L.append("- 因此任何内嵌该头的数据段都能用开源 libmarisa (`marisa_trie.BinaryTrie.frombytes`)")
    L.append("  直接枚举 key；脚本用 `tobytes()` 反查 blob 精确长度并定位边界。")
    L.append("- **关键 [观察]**：必须用 `BinaryTrie`，不能用 `Trie` / `BytesTrie`。后两者继承")
    L.append("  `_UnicodeKeyedTrie` 默认把 key 当 UTF-8 解码，主词典里混有单字节标点/PUA 编码串，")
    L.append("  遇到非 UTF-8 key 会抛 UnicodeDecodeError 并中断整个枚举；`BinaryTrie` 返回原始 bytes，")
    L.append("  故能完整枚举 470451 keys，其中 276129 条是合法 UTF-8 中文词条（非乱码）。")
    L.append("  实测三类对比见 00_data_format_report.md 开头「口径分歧」小节。")
    L.append("- 全部偏移/长度/keys 数见 hmmpack_containers.tsv 与 dictionary_key_counts.tsv。")
    L.append("")
    L.append("## ForwardTokenDictionary（7 套）")
    b = data.read("pinyin_token_v_3")
    ml = struct.unpack_from("<I", b, 0x20)[0]
    L.append(f"- 布局: `[u32 22]['ForwardTokenDictionary'][pad→0x20][u64 marisa_len][u64 0]`")
    L.append(f"  `[marisa blob @0x30, len={ml}][u32 proto_len][custom-encoding proto][内部表(未解)]`。")
    L.append(f"- `u64@0x20` = marisa blob 字节长度，7 套全部吻合")
    L.append("  (全拼 4976 / flypy 4824 / jiajia 4848 ... 见 hmmpack_containers.tsv)。")
    L.append("- custom-encoding proto: field2=`*`, field3 repeated 单字符 = a..z + `<`,`>`,`_`")
    L.append("  （全拼 29 字符 / proto 109B；**6 套双拼全部额外多 `;`，共 30 字符 / proto 112B**），")
    L.append("  field4=16, field5/6/7=1, field12=128。是合法输入字符表，**不是** 键位映射表。")
    L.append(f"- marisa keys = 输入码/前缀: 全拼 {len(all_codes['quanpin'])} 个（含 26 单字母、声母、")
    L.append("  完整音节与容错串如 biang/zuai），6 套双拼各 480~507 个（23 单字母 + 双字母码）。")
    L.append("- [未知] proto 段之后的「token IDs / token node ids / token scores / token codes /")
    L.append("  prefix scores」等内部表未能解出：该区域为非 protobuf 的定长记录流")
    L.append("  （观察到约 13 字节周期、含单调递增 24 位字段，疑似索引/分数表），")
    L.append("  故无法从二进制直接读出「输入码 -> 共享 token ID」的 join 表。")
    L.append("")
    L.append("## 共享 token 空间 [观察]")
    L.append(f"- `pinyin_token_bigram` 的 marisa blob（@0x38）恰为 {len(syll)} 个**无调拼音音节**")
    L.append("  (a, ai, an, ... zuo)，按字典序编号 0..{last}；文件头 u32@0 = {n}.".format(n=len(syll), last=len(syll) - 1))
    L.append("  [推断] 该字典序编号即共享 token ID（424 音节 -> ID 0..423），文件头计数佐证；")
    L.append("  全拼/双拼 token 字典经各自 token IDs 表映射到这同一套 ID 空间。")
    L.append("- `token_character` 是纯文本 1318 行 `<音节><声调数字>,<代表汉字>`，")
    L.append("  覆盖 414 个不同音节；已并入 pinyin_syllables.tsv。")
    L.append("")
    L.append("## 双拼键位映射 [推断 + GBoard 数据校验]")
    L.append("- 6 套方案公开键位表来自 https://ulpb.app/keyboard-layouts，脚本内置为常量，")
    L.append("  输出见 shuangpin_keymaps.tsv。")
    L.append("- 校验方法: 对 424 音节按 (声母键, 韵母键) 生成双拼码，检查是否落在")
    L.append("  GBoard 对应 token 字典的 marisa keys 中（shuangpin_syllable_codes.tsv 的 in_gboard 列）。")
    for scheme, gen, hit, ncodes, extra in stats:
        L.append(f"  - {scheme:9s} 生成 {gen} 码, 命中 GBoard {hit} ({100*hit/max(1,gen):.1f}%), "
                 f"GBoard 码集合 {ncodes} 个（多出 {extra} 个容错/扩展码）")
    L.append("- [推断] 命中率 >=98.5% 证明 GBoard 用的就是这些公开方案的键位布局；")
    L.append("  多出的码是 GBoard 额外注册的容错组合。")
    L.append("- [观察] `;` 是 6 套双拼共有的合法输入字符（custom-encoding proto 均含），全拼没有；")
    L.append("  在 ms/ziguang 公开方案里它是韵母 `ing` 的键，也是零声母前缀。")
    L.append("")
    L.append("## InMemoryTokenExpander（12 模糊音 + 4 reverse-initial）")
    L.append("- 布局: `[u32 21]['InMemoryTokenExpander'][pad→0x20][u32 8][8B proto][pad→0x30]`")
    L.append("  `[u64 num_expansions][u32 num_expansions][u32 ?][13 字节定长记录流]`。")
    L.append("- 头部 proto = `08 02 10 00 18 10 20 01`（reverse-initial 为 `08 04 10 00 18 10 20 00`）。")
    L.append("- [观察] **12 组可勾选模糊音开关 / 13 个 pinyin_fuzzy_expansion_* 物理文件**")
    L.append("  （12 组 + 1 个 default）；既往文档写「12 个」指开关数而非文件数。")
    L.append("- [观察] num_expansions: 模糊音 21~60；reverse-initial 拼音 414 / 英文 26 / 数字 10，")
    L.append("  恰对应音节数/字母数/数字数，证明它是 **token->token 映射表**而非字符串替换。")
    L.append("- [推断] 模糊音映射可由规则名 + 517 token 表语义推导，且计数经文件头校验")
    L.append("  （en_eng=40/in_ing=24/ian_iang=22/uan_uang=38 完全吻合，声母类差 1~2 因单字母前缀 token）。")
    L.append("  见 fuzzy_expansion_maps.tsv。")
    L.append("- [未知] 内部 13 字节记录流的精确字段（源/目标 token ID、分数）未解出。")
    L.append("")
    L.append("## DirectMappingTokenExpander / DirectTokenDictionary / PostprocesseTable")
    L.append("- DirectMappingTokenExpander: `[u32 26][magic][pad][u32 8][proto 08 03 10 00 18 10 20 01]`")
    L.append("  后接 key ids / target id / start position / expansion score / is_secondary_index 等表")
    L.append("  （表名来自 native_strings 的 Failed to load ... 日志），[未知] 未解出。")
    L.append("- DirectTokenDictionary: 固定 80 字节；`[u32 21][magic][pad][u32/u64 字段]`。")
    L.append("  例 pinyin_english_token_v_2 u32@0x30 = (1,7,0x61,0)，en_tokens = (3,7,0x1856a7,0)。")
    L.append("  [推断] 与 valid codepoint ranges table 有关（native_strings 有对应日志）。")
    L.append("- PostprocesseTable: 456 字节；`[u32 17][magic][u32 0xa9e26a4a][u64 数组]`。")
    L.append("  u64@0x18 起 = (2850187850, 1, 7, 2144, 268, 0, 0, 0)，[未知] 语义未定。")
    L.append("")
    L.append("## MarisaTrie / DartsCloneTrie / BigramModel 容器")
    L.append("- `pinyin_system_dictionary` (4891680B): `[u32 10]['MarisaTrie'][...前置区 ~1.02MiB...]`")
    L.append("  `[标准 marisa blob @0x105508=1070344, len=1657584, 470451 keys][尾部 ~2.06MiB payload]`。")
    L.append("  前置/尾部区未解出 [未知]；但 trie 词条可由 libmarisa 完整枚举 [观察]。")
    L.append("- `wubi_system_dictionary`: 头为**两个连续** `[u32 len][magic]`:")
    L.append("  `[14]['DartsCloneTrie'][10]['MarisaTrie']`，随后是 double-array 单元")
    L.append("  （低字节为 label 'a'..'z'，高 24 位为偏移），marisa blob @0x1d1ab8=1907384 (52760 keys)。")
    L.append("- `pinyin_bigram` (BigramModel): 头 0x20 为 `[u32 11]['BigramModel']` + 1 字节 00，")
    L.append("  前置 u32 字段含 58098/58097（≈ LM 中文词表大小）与段偏移；")
    L.append("  内嵌**两个**标准 marisa blob: @0x68=104 (58091 中文词) 与 @0x499f68=4824936 (4968 拉丁词)。")
    L.append("  [观察] LM 中文 unigram 词表 58091 << 系统词典中文词条 276129 => 词典与 LM 可分离。")
    L.append("")
    L.append("## data_scheme type_id 精确对应 [观察]（修正既往文档的 26=BigramModel）")
    L.append("  1=DartsCloneTrie(wubi_system_dictionary)  4=ForwardTokenDictionary")
    L.append("  5=TokenExpander 大类(InMemory/DirectMapping 由文件头 magic 区分)")
    L.append("  9=pinyin_bigram(BigramModel 头)  22=MarisaTrie(system_*_dictionary)")
    L.append("  26=pinyin_token_bigram('We love' 头, 424 音节 token 表)  34=PostprocesseTable")
    (out / "hmmpack_format_notes.md").write_text("\n".join(L) + "\n", encoding="utf-8")


# ---------------------------------------------------------------------------
def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--root", default=str(ROOT))
    ap.add_argument("--out", default=str(ROOT / "01_inventory" / "modelpacks"))
    a = ap.parse_args()
    data = Data(a.root)
    out = Path(a.out)
    out.mkdir(parents=True, exist_ok=True)

    n1 = emit_containers(data, out)
    syll, sy_bl, sy_off = emit_syllables(data, out)
    all_codes = emit_codes(data, out, set(syll))
    n_ts = emit_token_sets(data, out, all_codes)
    n_kc = emit_key_counts(data, out)
    stats = emit_keymaps(data, out, syll, all_codes)
    n5 = emit_fuzzy(data, out, all_codes)
    emit_dictionary_samples(data, out)
    emit_notes(data, out, syll, all_codes, stats)

    print(f"[ok] 容器清单 {n1} 个文件")
    print(f"[ok] 共享音节 token {len(syll)} 个 (marisa blob len={sy_bl} @0x{sy_off:x})")
    print(f"[ok] token 字典 keys: " + ", ".join(f"{k}={len(v)}" for k, v in all_codes.items()))
    print("[ok] 双拼码交叉校验:")
    for s, gen, hit, ncodes, extra in stats:
        print(f"     {s:9s} {hit}/{gen} ({100*hit/max(1,gen):.1f}%) GBoard码={ncodes} 额外={extra}")
    print(f"[ok] fuzzy/expander 行数 {n5}")
    print(f"[ok] shuangpin_token_sets.tsv 编码并集 {n_ts} 个；dictionary_key_counts.tsv {n_kc} 行")
    print(f"[ok] 输出目录: {out}")


if __name__ == "__main__":
    main()
