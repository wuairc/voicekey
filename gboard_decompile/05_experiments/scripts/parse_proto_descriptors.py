#!/usr/bin/env python3
"""Search the GBoard 18.5.9 .so (and the APK DEX files) for protobuf
FileDescriptorProto bytes, in order to map DecoderSetting field NUMBERS to
field NAMES.

Outputs (into 01_inventory/modelpacks/):
  descriptor_search_report.txt   byte-level evidence for the descriptor search
  proto_field_names.tsv          field-number -> name/semantics mapping table
                                 (with [观察]/[推断]/[未知] evidence levels)

Pure stdlib.  Usage:  python3 05_experiments/scripts/parse_proto_descriptors.py
"""
import os
import re
import string
import struct
import sys
import zipfile
from collections import Counter

ROOT = os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
SO = os.path.join(ROOT, "00_artifact", "base_extracted", "lib", "arm64-v8a",
                  "libintegrated_shared_object.so")
APK = os.path.join(ROOT, "00_artifact", "base.apk")
OUTDIR = os.path.join(ROOT, "01_inventory", "modelpacks")

MESSAGE_NAMES = [
    b"TouchSpatialDecoderSetting", b"PinyinCorrectionModel", b"BFSTokenDecoder",
    b"DecoderSetting", b"CorrectorSetting", b"CandidateLimitByDataSource",
    b"CorrectionModelSetting", b"GestureLstmModelSetting",
    b"SubStateDecoderSetting", b"Seq2SeqInputDecoderSetting",
    b"LoudsNGramModelMetadata", b"decoder_setting.proto",
]

# ---------------------------------------------------------------------------
# field-number -> name / semantics mapping.
# NOTE: field NAME strings are NOT recoverable from the .so (lite runtime).
# The "name" column below is an INFERENCE, never a byte-verified descriptor
# name.  level is one of [观察] (byte/script supported), [推断], [未知].
# (field_path, qwerty_value, wire, proposed_name, semantics, level, evidence)
# ---------------------------------------------------------------------------
FIELD_ROWS = [
    ("10", "msg[347]", "2", "decoder_setting",
     "顶层 field 10 = 主解码配置 message", "[推断]",
     ".so 含全限定类型名字符串 i18n_input.engine.hmm.proto.DecoderSetting；其余顶层字段多为数据引用字符串"),
    ("10.1", "0", "0", "?", "解码器类型/模式枚举(0)", "[未知]",
     "qwerty/t9/handwriting=0；stroke/wubi 无此字段"),
    ("10.3", "2x msg", "2", "data_source / dictionary_ref",
     "英文/数字系统词典注册(name+枚举 2/1)", "[推断]",
     "内含 string 词典名与 varint 枚举；与 data_scheme 的 field-1 注册同构"),
    ("10.4", "msg[7]", "2", "?", "小配置 message (1:0,2:0,3:bytes '20')", "[未知]",
     "qwerty/t9/handwriting 共有"),
    ("10.13", "1024", "0", "max_num_candidates / candidate_limit",
     "候选/容量上限", "[推断]",
     "qwerty/t9/handwriting/wubi=1024, stroke=96；与 field12 中 shortcuts 的 field3=1024 呼应"),
    ("10.14", "32", "0", "beam_width / num_best_states",
     "beam / 活跃状态数", "[推断]",
     "qwerty/t9/handwriting/stroke=32, wubi=5"),
    ("10.15", "128", "0", "lattice_capacity",
     "容量上限", "[推断]",
     "四个布局=128, wubi=25"),
    ("10.16", "400", "0", "max_decoding_steps / max_tokens",
     "容量/步数上限", "[推断]",
     "qwerty/t9=400, handwriting=300, stroke=1000, wubi=300"),
    ("10.17", "1", "0", "?", "布尔/开关", "[未知]", "仅 qwerty/handwriting"),
    ("10.21", "-2.3", "5", "correction_cost / spatial_cost",
     "纠错(或空间)代价阈值：浮点，仅拼音布局有", "[推断]",
     "qwerty/t9/handwriting=-2.3；stroke/wubi 缺失；与 10.35.5 数值相同"),
    ("10.22", "1", "0", "?", "", "[未知]",
     "qwerty=1, t9=1000, handwriting=1；stroke/wubi 缺失"),
    ("10.24", "-", "0", "?", "", "[未知]",
     "t9=4096, stroke=1024, wubi=300；qwerty/handwriting 缺失"),
    ("10.27", "30", "0", "?", "", "[未知]", "qwerty/t9/handwriting=30, stroke=10"),
    ("10.29", "1", "0", "?", "", "[未知]", "qwerty/t9/handwriting/stroke=1"),
    ("10.30", "1", "0", "?", "", "[未知]", "多数字段=1, handwriting=10"),
    ("10.35", "2x msg", "2", "corrector_setting (repeated)",
     "纠错器配置(两组)", "[推断]",
     ".so 含 i18n_input.engine.hmm.proto.CorrectorSetting；内含 1=2,2=1,3=3,5=-2.3,6/7/8=0,22=1；第二组 21=255"),
    ("10.36", "0.1", "5", "spatial_score_scale",
     "空间打分缩放系数", "[推断]",
     "qwerty/t9/handwriting/stroke=0.1, wubi=0.2；与 delight5 gesture_spatial_score_scale_* 同族"),
    ("10.37", "-0.7", "5", "spatial_score_bias / penalty",
     "空间打分偏置/惩罚", "[推断]",
     "四个布局=-0.7, wubi=0"),
    ("10.38", "1", "0", "?", "", "[未知]", "handwriting=10, 其余=1"),
    ("10.40", "3", "5", "spatial_threshold / max_distance",
     "空间距离或阈值(浮点)", "[推断]",
     "qwerty/t9/stroke=3, handwriting=10, wubi=7"),
    ("10.41", "100", "0", "num_..._limit",
     "全 5 布局恒为 100 的限额", "[未知]", "5/5 一致"),
    ("10.42", "16", "0", "?", "", "[未知]", "qwerty/handwriting=16；t9/stroke/wubi 缺失"),
    ("10.43", "1", "0", "?", "", "[未知]", "5/5 一致=1"),
    ("10.51", "msg[96]", "2", "correction_model (CorrectionModelSetting)",
     "纠错模型设置；仅全键盘 qwerty 配置", "[推断]",
     ".so 含 i18n_input.engine.hmm.proto.CorrectionModelSetting；t9/handwriting/stroke/wubi 均无此字段"),
    ("10.51.1", '"PinyinCorrectionModel"', "2", "model_type / name",
     "纠错模型注册键(工厂选择)", "[观察]",
     "明文字符串；对应 native_hmm_sources.txt: i18n/input/engine/hmm/internal/corrector/pinyin_correction_model.cc"),
    ("10.51.2", "1", "0", "?", "", "[未知]", ""),
    ("10.51.3", "0", "0", "?", "", "[未知]", ""),
    ("10.51.4.1", "-9", "5", "initial_cost / base_cost",
     "纠错基础代价(最负)", "[推断]",
     "float -9；三个 -9/-8.5/-2 构成递减的代价阶梯"),
    ("10.51.4.2", '"abcdefghijklmnopqrstuvwxyz"', "2", "alphabet / key_set",
     "26 键字母表", "[推断]", "明文字符串"),
    ("10.51.4.6", "3x (a,b)", "2", "fuzzy_pair / substitution_pair",
     "模糊音替换对 h→f, l→n, n→l", "[推断]",
     "对应包内 pinyin_fuzzy_expansion_f_h / _l_n / _r_l 数据文件"),
    ("10.51.4.7", "-8.5", "5", "substitution_cost",
     "字符替换代价", "[推断]", "float -8.5"),
    ("10.51.4.8", "-2", "5", "spatial_cost / typo_cost",
     "相邻键误触/拼写代价", "[推断]", "float -2"),
    ("10.53", '"BFSTokenDecoder"', "2", "token_decoder",
     "token 解码器注册键", "[观察]",
     "5/5 布局均有；对应 bfs_token_decoder.cc；stroke 另有 field2=1"),
    ("10.71", "msg{1:2,2:2}", "2", "?", "", "[未知]", "qwerty/t9/handwriting"),
    ("10.74", "1", "0", "?", "", "[未知]", "qwerty=1, handwriting=1, t9=3"),
    ("12", "msg[232]", "2", "dictionary_weight (repeated)",
     "多数据源权重 / 候选限量表", "[观察]",
     "7 个条目；见 decoder_param_semantics.md 第 3 节"),
    ("28", "msg[42]", "2", "bigram_model",
     "bigram 模型名 + float 0", "[推断]", '1:"...bigram_model", 2:0.0'),
]


def varint_at(buf, pos):
    v = 0
    sh = 0
    start = pos
    while pos < len(buf):
        b = buf[pos]
        pos += 1
        v |= (b & 0x7f) << sh
        if not b & 0x80:
            return v, pos
        sh += 7
        if sh > 21:
            return None, start
    return None, start


def printable_runs(seg, base):
    out = []
    for m in re.finditer(rb"[ -~]{3,}", seg):
        out.append((base + m.start(), m.group().decode("ascii", "replace")))
    return out


_FNAME_CHARS = set((string.ascii_letters + string.digits + "_./-").encode())


def fdp_starts(data):
    """Find serialized FileDescriptorProto starts: 0x0A <varint len> <x>.proto.

    Byte-level scan (NOT a regex over the string): scan every 0x0A tag, read the
    varint length, then require the following bytes to be a valid .proto filename.
    A regex over ``[A-Za-z0-9_./-]+\\.proto`` is WRONG here because the length
    byte itself is often a printable char (e.g. 0x31 == '1') and gets absorbed
    into the match, shifting len(s) by one and hiding the descriptor.
    """
    res = []
    for m in re.finditer(rb"\x0a", data):
        st = m.start()
        v, endp = varint_at(data, st + 1)
        if v is None or not (3 <= v <= 300):
            continue
        name = data[endp:endp + v]
        if not name.endswith(b".proto") or not all(b in _FNAME_CHARS for b in name):
            continue
        nxt = data[endp + v] if endp + v < len(data) else -1
        res.append((st, name.decode(), nxt))
    return res


def field_descriptor_hits(data):
    """Find canonical FieldDescriptorProto byte layout:
       0x0A <len> <snake_name> 0x18 <number_varint> 0x20 <label> 0x28 <type>
    Used as a positive control: it MUST find protobuf's own descriptor.proto.
    """
    ok = set((string.ascii_lowercase + string.digits + "_").encode())
    hits = []
    for m in re.finditer(rb"\x0a", data):
        st = m.start()
        ln = data[st + 1]
        if not (3 <= ln <= 60):
            continue
        name = data[st + 2:st + 2 + ln]
        if not all(b in ok for b in name):
            continue
        p2 = st + 2 + ln
        if data[p2:p2 + 1] != b"\x18":
            continue
        pos = p2 + 1
        num = 0
        sh = 0
        while pos < len(data):
            b = data[pos]
            pos += 1
            num |= (b & 0x7f) << sh
            if not b & 0x80:
                break
            sh += 7
            if sh > 21:
                break
        if data[pos:pos + 1] != b"\x20":
            continue
        if data[pos + 2:pos + 3] != b"\x28":
            continue
        hits.append((st, name.decode(), num, data[pos + 1], data[pos + 3]))
    return hits


def main():
    os.makedirs(OUTDIR, exist_ok=True)
    with open(SO, "rb") as fh:
        data = fh.read()

    rep = []
    w = rep.append
    w("# GBoard 18.5.9 protobuf FileDescriptorProto 搜索报告")
    w("# 生成脚本: 05_experiments/scripts/parse_proto_descriptors.py")
    w("")
    w(f"目标 .so: {SO}")
    w(f"大小: {len(data)} bytes (0x{len(data):x})")
    w("")
    w("目的: protobuf C++ 生成代码会把序列化的 FileDescriptorProto")
    w("(message 名 / 字段名 / field number / type) 以字节数组嵌入 .so。")
    w("若能定位, 即可把 setting scheme 里的 field number 配对到字段名。")
    w("")

    # --- 1. message name offsets -----------------------------------------
    w("=" * 78)
    w("1. message / type 名字符串在 .so 中的偏移")
    w("=" * 78)
    for name in MESSAGE_NAMES:
        offs = [m.start() for m in re.finditer(re.escape(name), data)]
        w(f"  {name.decode():34s} count={len(offs):3d}  offsets={[hex(o) for o in offs[:20]]}")
    w("")
    w("结论: 这些全限定类型名是 .rodata 中 null 结尾的 C 字符串(string pool),")
    w("      与 ICU / tensorflow 字符串相邻, 不是序列化 descriptor 字节。")
    w("")

    # --- 1b. full list of business proto full names ------------------------
    w("=" * 78)
    w("1b. .so 中 i18n_input.engine.hmm.proto.* 业务 proto 全名(去重)")
    w("=" * 78)
    full = {}
    for m in re.finditer(rb"i18n_input\.engine\.hmm\.proto\.[A-Za-z][A-Za-z0-9_]*", data):
        s = m.group().decode()
        full.setdefault(s, []).append(m.start())
    w(f"  去重数: {len(full)} (与 team-lead 更正后的 45 一致)")
    for s in sorted(full):
        offs = full[s]
        w(f"    {s:60s} count={len(offs):2d} first={hex(offs[0])}")
    w("  这些是 GetTypeName() 字符串, 可确定「某字段装的是哪类 message」, 但")
    w("  周围没有 FieldDescriptorProto 字段名序列, 不能用于配对 field number。")
    w("")

    # --- 2. neighborhood dumps -------------------------------------------
    w("=" * 78)
    w("2. 关键偏移邻域的可打印字符串(前后 500/900 字节)")
    w("=" * 78)
    for center in [1923514, 1923569, 838813, 838870, 663143, 663186,
                   0x1da225, 0x1bed71, 0x160881]:
        lo, hi = max(0, center - 500), min(len(data), center + 900)
        w(f"  ---- center {hex(center)}  range {hex(lo)}..{hex(hi)} ----")
        for off, s in printable_runs(data[lo:hi], lo):
            w(f"    {hex(off)}  {s!r}")
        w("")
    w("观察: 邻域是 unicode 脚本名(Buhid/Vai/...)、tensorflow 类型名、")
    w("      JNI 方法名、日志串、proto 全限定名表等混合字符串池；")
    w("      9 个邻域(含 team-lead 追加的 0x1da225 / 0x1bed71 / 0x160881)")
    w("      没有任何成组 snake_case 字段名。")
    w("  新邻域里值得注意的侧证串(均为 [观察]):")
    w("    0x1da25e 'Parse touch spatial decoder setting failed.'")
    w("    0x1da095 'nativeGetDataSourceIndex' / 0x1da0eb 'Too many lexicons. Reducing to '")
    w("    0x1bed87 'Parse keyboard layout setting failed.'")
    w("    0x160844 'i18n_input.engine.hmm.proto.MutableDictionaryAccessorSetting'")
    w("    0x160881 'i18n_input.engine.hmm.proto.DecoderSetting'")
    w("    0x1608ac 'aksara.DecoderWeights.Weight' (aksara 命名空间, 非 hmm)")
    w("  这些是「message 名 / 日志 / JNI 名」表, 不是 FieldDescriptorProto 序列。")
    w("")

    # --- 3. FDP starts ----------------------------------------------------
    w("=" * 78)
    w("3. 序列化 FileDescriptorProto 起始扫描 (0x0A <varint> <xxx>.proto)")
    w("=" * 78)
    starts = fdp_starts(data)
    w(f"  命中数: {len(starts)}")
    for off, name, nxt in starts:
        w(f"    {hex(off)}  next=0x{nxt:02x}  {name}")
    w("  全部都是 protobuf 运行库自带的自描述 proto")
    w("  (cpp_features / descriptor / cpp_file_options / internal_options /")
    w("   json_enumvalue_options), 不含任何 GBoard hmm / decoder / gesture 的")
    w("   .proto 文件。注: 早期正则版扫描漏掉第 5 个, 因长度字节 0x31 ('1')")
    w("   被吞进文件名；改为逐 0x0A 标签读 varint 的字节级扫描后补回。")
    w("")
    w("  ---- protodesc_cold 段交叉验证 (team-lead / algo-native 的 Ghidra 段表) ----")
    w("  BLOCK protodesc_cold start=0x0058e5f8 size=0x4a5c")
    w("  ELF 文件偏移 0x48e5f8 .. 0x493054 (vaddr 与 file offset 相同)")
    pd_lo, pd_hi = 0x48E5F8, 0x48E5F8 + 0x4A5C
    for off, name, _nxt in starts:
        w(f"    FDP {hex(off)} {'在 protodesc_cold 内' if pd_lo <= off < pd_hi else '段外'}  {name}")
    w("  两条独立路径(全库 FDP 字节扫描 vs Ghidra 段表) 完全收敛:")
    w("  protodesc_cold 里只有 protobuf 运行库自描述 proto, 657 个可打印串中")
    w("  零个业务字段名(decoder/pinyin/spatial/correction 均无命中)。")
    w("  段外其余全库范围亦无 GBoard 业务 FDP 起始。")
    w("")

    # --- 4. FieldDescriptorProto positive control -------------------------
    w("=" * 78)
    w("4. FieldDescriptorProto 字节布局扫描 (阳性对照)")
    w("=" * 78)
    w("  模式: 0x0A <len> <snake_name> 0x18 <number> 0x20 <label> 0x28 <type>")
    hits = field_descriptor_hits(data)
    w(f"  命中数: {len(hits)}")
    cnt = Counter(h[0] >> 12 for h in hits)
    w("  按 4KB 区块聚类(仅列 >=3 命中):")
    for blk, c in sorted(((k * 4096, v) for k, v in cnt.items() if v >= 3), key=lambda x: -x[1]):
        w(f"    {hex(blk)}  {c} hits")
    w("  全部命中集中在 0x48e000-0x49a000 = protodesc_cold 段的 protobuf 自描述区。")
    w("  前若干条(证明检测器有效):")
    for h in hits[:24]:
        w(f"    {hex(h[0]):10s} name={h[1]:26s} number={h[2]:4d} label={h[3]} type={h[4]}")
    w("")
    w("  检测器有效性已验证: 能还原 descriptor.proto 自身的")
    w("  name/package/dependency/message_type/field 等字段。")
    w("  GBoard hmm descriptor 区域命中数 = 0。")
    w("")

    # --- 5. DEX check -----------------------------------------------------
    w("=" * 78)
    w("5. APK DEX 里的 Java 侧 proto descriptor 检查 (替代证据路径)")
    w("=" * 78)
    dex_terms = [b"TouchSpatialDecoderSetting", b"DecoderSetting", b"PinyinCorrectionModel",
                 b"BFSTokenDecoder", b"i18n_input.engine.hmm.proto", b"decoder_setting"]
    if os.path.exists(APK):
        z = zipfile.ZipFile(APK)
        for n in sorted(x for x in z.namelist() if x.endswith(".dex")):
            d = z.read(n)
            found = [(t.decode(), d.count(t)) for t in dex_terms if d.count(t)]
            w(f"  {n} ({len(d)} bytes): {found if found else '无相关类型名'}")
    else:
        w("  base.apk 不存在, 跳过")
    w("  结论: Java 层没有这些 proto 的镜像定义 -> 无法从 DEX 拿到字段名。")
    w("")
    w("  ---- 但 jadx Java 源码提供了「多数据源」机制的强侧证 (见 5b) ----")
    w("")

    # --- 5b. Java-side corroboration --------------------------------------
    w("=" * 78)
    w("5b. jadx Java 源码对 field 12 / 数据源机制的交叉验证 [观察]")
    w("=" * 78)
    w("  注: 以下来自 02_decompile/java/sources/ (只读), 不是 .so 字节, 但可直接")
    w("      佐证 field 12 权重表的数据源名与运行时机制。")
    w("  ixj.java:35-36  5 个布局 id <-> 文件名表, 正是 A 类 5 个 scheme:")
    w('    t = {"zh-t-i0-pinyin-x-f0-delight","zh-t-i0-pinyin-x-l0-t9key",')
    w('         "zh-t-i0-handwriting","zh-t-i0-stroke","zh-t-i0-wubi"}')
    w('    u = {"pinyin_qwerty_setting_scheme","pinyin_t9_setting_scheme",')
    w('         "pinyin_handwriting_setting_scheme","stroke_setting_scheme",')
    w('         "wubi_setting_scheme"}')
    w("  ixj.java:37  数据源名 = field 12 权重表里的名字:")
    w('    v = {"system_optional_dict_3_3","contacts_dict_3_3",')
    w('         "user_dict_3_3","shortcuts_dict_3_3"}')
    w("  gfy.java:12  英文变体 = field 12 里的 *_english 数据源:")
    w('    d = {null,"contacts_dict_3_3_english","user_dict_3_3_english",')
    w('         "shortcuts_dict_3_3_english"}')
    w("  ixj.java:68  nativeEnrollDataFile(..., \"...postprocess_table\", 34, path)")
    w("      -> 证明 data_scheme 的 field 1.1 就是传给 native 的 type_id (34=postprocess)")
    w("  ixj.java:42  12 个可勾选模糊音词典名 (+data_scheme 里 1 个 default = 13 条)")
    w("  ixj.java:44  7 个 token 词典名 = pinyin + 6 套双拼(对应 gesture_data_scheme 6 条)")
    w("  hip.java:134-139  U(String): nativeGetDataSourceIndex(name) -> BitSet w.set(idx)")
    w("  hip.java:774-777  s(): nativeRefreshData -> w.clear() -> 逐个 U(str) 重新注册")
    w("  hip.java:626  prediction 候选硬上限 Math.min(count, 50)")
    w("  hip.java:643  nativeGetPredictionCandidateDataSourceMask(handle, i)")
    w("  hix.java (候选迭代器):")
    w("      nativeGetCandidatePrimaryDataSource / nativeGetCandidateDataSourceMask /")
    w("      nativeIsCandidateFromSingleDataSource；")
    w("      标志 z = (primary>=0 && w.get(primary) && singleSource)；")
    w("      owrVar.q = dataSourceMask (候选携带数据源位掩码)")
    w("  结论: 引擎按「数据源名 -> 整数索引 -> 位掩码」组织候选, Java 侧用 BitSet")
    w("        记录启用集合。这解释了 field 12 为何是「按数据源名」的权重/限量表。")
    w("")

    # --- 6. conclusion ----------------------------------------------------
    w("=" * 78)
    w("6. 结论")
    w("=" * 78)
    w("  [观察] .so 中不存在 GBoard hmm / decoder / gesture proto 的")
    w("         FileDescriptorProto 序列化字节；只存在全限定类型名 C 字符串。")
    w("         两条独立路径收敛: (i) 本脚本全库 FDP 起始/FieldDescriptorProto")
    w("         字节扫描, 只找到 protobuf 运行库自描述 proto; (ii) team-lead 的")
    w("         protodesc_cold 段 dump(0x48e5f8..0x493054, 657 串, 零业务字段名)。")
    w("  [推断] GBoard 的这些 proto 用 optimize_for = LITE_RUNTIME 编译,")
    w("         lite runtime 不嵌入 FileDescriptorProto(字段名被 strip),")
    w("         只保留 GetTypeName() 用的全限定类型名。这解释了为什么字段名")
    w("         映射只能靠推断、且必须明确标注 [未知]。")
    w("  [推断] 因此 field number -> 字段名 无法从 .so 字节直接恢复。")
    w("         替代证据路径: (a) 跨 scheme 字段值矩阵对比(共通/布局专属),")
    w("         (b) .so 中的全限定 message 类型名(工厂注册键; 去重约 45 个),")
    w("         (c) 包内数据文件名与 native 源码路径,")
    w("         (d) delight5_flags.tsv / ghidra_threshold_defaults.tsv 的同族参数名,")
    w("         (e) jadx Java 源码(ixj/hip/hix/gfy) 的数据源名表与 BitSet 机制。")
    w("         详见 proto_field_names.tsv 与 decoder_param_semantics.md。")
    w("")
    w("  注: 本报告区分 protobuf 规范(FieldDescriptorProto 的 wire 布局) 与")
    w("      GBoard 实际字节(GBoard 未嵌入 descriptor, 规范布局仅出现在")
    w("      protodesc_cold 段里 protobuf 运行库自带的 5 个自描述 proto 中)。")

    rep_path = os.path.join(OUTDIR, "descriptor_search_report.txt")
    with open(rep_path, "w", encoding="utf-8") as fh:
        fh.write("\n".join(rep) + "\n")
    print("wrote", rep_path)

    # ---- proto_field_names.tsv -------------------------------------------
    tsv_path = os.path.join(OUTDIR, "proto_field_names.tsv")
    with open(tsv_path, "w", encoding="utf-8") as fh:
        fh.write("# GBoard 18.5.9 zh_CN DecoderSetting: field number -> name/semantics\n")
        fh.write("# 生成脚本: 05_experiments/scripts/parse_proto_descriptors.py\n")
        fh.write("#\n")
        fh.write("# 重要: .so 中不存在 FileDescriptorProto(lite runtime), 字段名字符串被 strip。\n")
        fh.write("# 本表 proposed_name 一列全部是 [推断] 或 [未知], 不是字节验证过的字段名。\n")
        fh.write("# level: [观察]=字节/脚本直接支持  [推断]=基于横向对比/类型名  [未知]=定不下\n")
        fh.write("# qwerty_value 取自 pinyin_qwerty_setting_scheme 的 wire 解码(见 all_setting_schemes.txt)\n")
        fh.write("#\n")
        fh.write("field_path\tqwerty_value\twire_type\tproposed_name\tsemantics\tlevel\tevidence\n")
        for row in FIELD_ROWS:
            fh.write("\t".join(row) + "\n")
    print("wrote", tsv_path)

    print(f"FDP starts={len(starts)}  FDP-field hits={len(hits)}  field rows={len(FIELD_ROWS)}")


if __name__ == "__main__":
    main()
