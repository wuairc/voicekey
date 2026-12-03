# 中文双拼：确定支持，6 种方案

## 1. 结论（先回答最关键的问题）

**[观察，证据充分] GBoard Android 18.5.9 支持双拼，共 6 种方案，且只用于简体中文拼音：**

| 显示名（zh-CN） | `pinyin_scheme` 值 | token 字典名 |
|---|---|---|
| 全拼 | `quanpin` | `zh_t_i0_pinyin_android_token_dictionary` |
| 双拼 - 智能 ABC | `shuangpin_abc` | `zh_t_i0_shuangpin_abc_android_token_dictionary` |
| 双拼 - 小鹤双拼 | `shuangpin_flypy` | `zh_t_i0_shuangpin_flypy_android_token_dictionary` |
| 双拼 - 拼音加加 | `shuangpin_jiajia` | `zh_t_i0_shuangpin_jiajia_android_token_dictionary` |
| 双拼 - 微软 | `shuangpin_ms` | `zh_t_i0_shuangpin_ms_android_token_dictionary` |
| 双拼 - 紫光 | `shuangpin_ziguang` | `zh_t_i0_shuangpin_ziguang_android_token_dictionary` |
| 双拼 - 自然码 | `shuangpin_ziranma` | `zh_t_i0_shuangpin_ziranma_android_token_dictionary` |

> 与用户的移植范围（全拼 + 双拼）**完全对得上**，不需要自己发明双拼架构。

## 2. 证据链

### 2.1 设置项与显示名 [观察]

- `res/xml/_0_resource_name_obfuscated_res_0x7f171240.xml`（拼音设置页）：
  ```xml
  <ListPreference
      android:entries="@array/_0_resource_name_obfuscated_res_0x7f03003d"
      android:entryValues="@array/_0_resource_name_obfuscated_res_0x7f030054"
      android:key="@string/_0_resource_name_obfuscated_res_0x7f140a4e"   <!-- pinyin_scheme -->
      android:summary="%s" ... />
  ```
- `res/values/arrays.xml:2321-2329`（显示项，`0x7f03003d`）与 `:2452-2460`（值项，`0x7f030054`）逐项对应，各 7 项；`res/values/strings.xml` 中 `0x7f1408e8`=`quanpin`、`0x7f1408ea..0x7f1408ef` 为 6 个 `shuangpin_*`。
- `res/values-zh/strings.xml:1337,1766-1771` 的中文文案：`全拼`、`双拼 - 智能 ABC / 小鹤双拼 / 拼音加加 / 微软 / 紫光 / 自然码`。繁体 `values-zh-rHK` / `values-zh-rTW` 及英/日/俄等 30+ 语言也有对应翻译，说明是正式功能而非残留。
- 设置页还带 `chinese_english_mixed_input` (`0x7f14090b`)、`chinese_digits_mixed_input` (`0x7f14090a`) 两个开关。

### 2.2 引擎工厂的切换逻辑 [观察]

`defpackage/ixj.java`（`PinyinHmmEngineFactory`）：

```java
:43  static final int[] a = { 0x7f1408e8, 0x7f1408ea, 0x7f1408eb, 0x7f1408ec,
                             0x7f1408ed, 0x7f1408ee, 0x7f1408ef };   // 7 个方案字符串资源
:44  static final String[] b = { "zh_t_i0_pinyin_android_token_dictionary",
                                "zh_t_i0_shuangpin_abc_android_token_dictionary", ... };

:208-219  public final String o() {
    String v = prefs.getString(0x7f140a4e /* pinyin_scheme */, "");
    if (v.isEmpty()) return "zh_t_i0_pinyin_android_token_dictionary";   // 默认全拼
    for (int i = 0; i < 7; i++) if (v.equals(getString(a[i]))) return b[i];
    return "zh_t_i0_pinyin_android_token_dictionary";
}
```

- `defpackage/ixk.java:13`：
  ```java
  protected static final String[] d = {"", "zh_t_i0_shuangpin_abc_android_token_id_table", ...};
  ```
  → 手势/滑行解码器按方案装载不同的 `token_id_table`。
- `ixk.g()` 同样按 `ixj.a[]` 匹配当前方案（`:37-...`），并对 9key 布局做 `-5.0f` 参数调整。
- `AbstractHmmPinyinDecodeProcessor.J()`（`:31-41`）：若当前方案是 `shuangpin_ms` 或 `shuangpin_ziguang`，置位 `aH(9007199254740992L, true)`；`defpackage/qce.java:94` 定义 `SHUANGPIN_MS_ZIGUANG = 9007199254740992L`。
- `res/values/strings.xml` 存在 debug 键 `0x7f140ccc = pref_key_debug_chinese_shuangpin_state` 与 `SHUANGPIN_MS_ZIGUANG`（`qce.java`），说明微软/紫光在 Java 层共用同一个**状态位**（都需处理 `;` 键与零声母规则）。**但这不等于两者键位表相同**：本轮实测 `tokens_shuangpin_ms` 的双字母码集合为 462 个、`tokens_shuangpin_ziguang` 为 456 个，两者不同（见 `01_inventory/modelpacks/shuangpin_codes.tsv`）。旧版「两者键位布局一致、可共用一份表」的推断**已作废**。

### 2.3 与全拼共用引擎 [观察，最重要的架构结论]

- `HmmPinyinQwertyDecodeProcessor.s()` 无论方案如何都返回 `ixj.n(ctx).N("zh-t-i0-pinyin-x-f0-delight")` —— **同一个引擎 ID**。
- `ixj.java:35` 的引擎数组里没有 `zh-t-i0-shuangpin-*` 这样的引擎。
- `ixj.X()` (`:89-102`) 把 `this.m`（= `o()` 返回的 token 字典名）作为首项加入配置，再按开关追加英文 / 数字 / 快捷短语 token 字典；`p()` (`:221-243`) 与 `q()` (`:309-329`) 把这个列表写进引擎配置 proto。

> **[推断]** 双拼不是「先用映射表把 `k` 展开成 `kuai` 再交给全拼引擎」这种 Java 层预处理，而是**在 native 的 token dictionary 里把「双键序列 → 拼音 token」直接编码**：全拼 token 字典把 `k+u+a+i` 映射成音节 `kuai`，双拼 token 字典把 `k+<某键>` 映射成同样的音节 token。后续的词典 trie、n-gram LM、Viterbi 完全复用。
>
> 这对移植极友好：**只要把 token 层做成可替换的 trie，6 种双拼方案就是 6 份静态映射表**，不需要改解码器。

### 2.4 其它语种/输入方式 [观察]

- 繁体中文工厂 `defpackage/kuq.java:16` 只有 3 个引擎（注音 / 拼音 / 手写），无 shuangpin token 字典 → 双拼仅简体。
- 九宫格 `HmmPinyinT9DecodeProcessor` 用 `defpackage/hjs.java` 的 `qbc[][] a`（2→abc、3→def …）和 `float[][] b` 做键位展开，与双拼的 QWERTY token 字典是不同输入映射，但同样走 HMM 引擎。
- `libs/pinyin/PinyinGestureHandler` / `PinyinKeyboardLayoutHandler` 提供滑行输入时的键位映射（`AbstractPinyinKeyboardLayoutHandler` → `KeyMappingDef`）。

## 3. 移植清单（第二阶段）

需要为每种方案准备的数据：

1. **声母 / 韵母 → 键位映射表**（6 份）。映射表本身**不在 APK 里**（[观察] 全库搜索只有 token 字典名与显示名），但已随公开 hmmpack 拿到 6 份 `tokens_shuangpin_*`，实测每份是「23 个单字母 + 456–483 个双字母码」的 token 集合（`shuangpin_codes.tsv`）。本轮用公开方案键位表对 424 个共享音节生成编码并与 GBoard 码集合交叉校验，命中率 **98.6%–100%**，证明 GBoard 用的就是公开方案 —— **映射表可直接自建，无需复用 Google 数据**。产物 `01_inventory/modelpacks/shuangpin_keymaps.tsv` / `shuangpin_syllable_codes.tsv`。
   - **已作废**：`SHUANGPIN_MS_ZIGUANG` 状态位不代表微软与紫光共用键位表（实测码集合 462 vs 456 不同），只代表两者都需处理 `;`=ing 与零声母规则。
2. **token trie**：把 `(键序列 → 音节 token)` 编成与全拼同一套 trie；全拼与双拼共用后续 `static_dictionary` / `ngram` / `user_dictionary`。
3. **方案切换**：`pinyin_scheme` 持久化 + 热切换时重建 token dictionary（GBoard 通过 `qvt.Z(listener, 0x7f140a4e)` 监听设置变化，`ixj.c():138-145`）。
4. **与空间纠错的配合**：双拼每音节只有 2 键，按错一个键的代价比全拼大得多。需要为双拼单独标定「邻近键替换」代价（GBoard 的 `ixk.g()` 里对 9key 用 `-5.0f` 说明不同输入映射确实有独立参数）。
5. **零声母 / 单字母音节**：`ms` / `ziguang` 的 `;` 键（ing）与零声母约定需单独处理；6 套里 `abc` / `jiajia` / `ziranma` 的编码表也含 `;`，`flypy` 不含（见 `ForwardTokenDictionary` 的 custom-encoding proto）。

## 4. 本轮已解出与仍 [未知]

**已解出** [观察]（`11_core_algorithms.md` §3.2、`01_inventory/modelpacks/00_data_format_report.md` §2.3）：
- 6 份 `tokens_shuangpin_*` 的容器格式（外层 GBoard header + 内嵌标准 marisa-trie，magic 在 `0x30`）、key 数（480 / 486 / 507 等）与全部输入码；
- 6 套键位表内容 = 公开方案，经 98.6%–100% 交叉验证，`shuangpin_keymaps.tsv` 可直接用于第二阶段；
- `gesture_data_scheme` 里 6 条 type 28 注册 `token_id_table_shuangpin_*`（各含 409 个双字母码，用于滑行输入），与 `data_scheme` 的 type 4 token 字典成对。

**仍 [未知]**：
- `token_id_table_shuangpin_*` 尾部 960 B 高熵区（疑似压缩/完美哈希表）与 `ForwardTokenDictionary` 尾部 13 字节定长记录流（输入码 → 共享 token ID 的 join 表）未解出；
- `ziguang` 有 6 个码（`jc/lc/nc/qc/xc/yc`）由公开表生成但 GBoard 未收录，可能是公开表对紫光 `c` 键（v/ü）的记录偏差，未强行拟合；
- 双拼下音节切分的歧义处理（固定 2 键，切分比全拼简单，但 GBoard 是否仍走 BFS token decoder 未确认）；
- 双拼与滑行输入、模糊音的组合规则（`ixk.g()` 里 `-5.0f` 的具体含义）。
