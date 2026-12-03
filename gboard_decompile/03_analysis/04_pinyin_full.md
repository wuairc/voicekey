# 中文全拼（QWERTY）实现

## 1. 确定结论

**[观察] GBoard 18.5.9 的中文拼音不是走 Delight5 拉丁解码器，而是走一套独立的 `i18n/input/engine/hmm` C++ HMM 引擎。** 全拼与双拼**共用同一个引擎实例**，差别只在装载哪一份 token dictionary（见 `05_shuangpin.md`）。

独立管线的三重佐证：

1. 中文侧：`HmmEngineInterfaceImpl` 的 `nativeAppend(long, ScoredInput[], int)` / `nativeAddInputEdge(...)` / `nativeBulkInputTouchData(...)`（`libs/hmm/HmmEngineInterfaceImpl.java`）。
2. 拉丁侧：`com/google/android/keyboard/client/delight5/Decoder.java` 的 `decode(yuj):yuk` / `decodeNative(byte[])`，全部载荷是 protobuf `byte[]`，与 `ScoredInput[]` 完全不同的接口。
3. 埋点层：`defpackage/hjw.java:394` 的 `o(aali,int)` 里有中文专属分支 —— `!str.startsWith("zh-CN") && !str.startsWith("zh-TW")` 时对事件码 3/4/5/6/22/41/87/25/26 走不同日志路径；同文件 `d(owu,int,boolean):66-127` 把 `owt` 候选类型映射为 `ysk` 枚举。说明中文候选有单独的分类/埋点层。

> **[观察] 引擎归属判据不是 IME 类名**：`com/google/android/apps/inputmethod/libs/latin5/LatinIme.java` 只是 **IME 外壳类名**，不是引擎归属判据。`res/xml/_0_resource_name_obfuscated_res_0x7f170242.xml:5` 的韩文 IME 同样用 `class="...libs.latin5.LatinIme"`（`:10 language="ko"`、`:9 KoreanKeyEventInterpreter`），但 `:48` 带 `<extra_values value="hmm"/>`、`:57` processor 是 `libs/korean/HmmKoreanDecodeProcessor`，框架里装的是 HMM 系 processor + `SpatialModelMotionEventHandler`（经 `0x7f170712` 装配）。中文 IME 定义（如 `0x7f170448.xml:41`、`0x7f17044a.xml:49`、`0x7f17044d.xml:48`）同样带 `value="hmm"`，且 `0x7f17044a.xml:32` 用 `<merge def="..._0x7f170903"/>` 装配含 SpatialModel 的拼音框架。
>
> **条件性精确化 [观察]**：`0x7f170242.xml` 的 `:48` `value="hmm"` 与 `:57` `HmmKoreanDecodeProcessor` 位于 `:36` `<if enable_korean_composition_mode="true">` 的 `<else>` 分支（`:43-63`），**不是顶层无条件配置**；`true` 分支（`:37-42`）只给 `value="SINGLE_VOWEL"`。同一 flag 在 `0x7f170712.xml:33-48` 用 Latin5 handler 栈、`:49-62`（`:50` 装 `SpatialModelMotionEventHandler`）用 HMM 栈，即**一个开关同时决定引擎归属与 handler 栈**；该条件性反而让「不能按 IME 类名判引擎」的结论更强。逐字证据见 `04_excerpts/07_handler_assembly.md` 片段 5d-2。
>
> **结论**：判断中文 / 拉丁引擎归属必须看 `<ime>` 下的 processor、`<motion_event_handler>` 栈与 `value="hmm"` 标记，**不能靠 IME class 名**；也不要把「中文 HMM 路径」写成「Delight5 的一个变体」——两套栈从框架 XML 静态装配起就互不相交。交叉引用 `01_architecture.md` §2 与 `04_excerpts/07_handler_assembly.md`。

## 2. 全链路 [观察]

```
键盘 framework XML (zh-CN)
  → SpatialModelMotionEventHandler      一次点击 → qbc[] + float[]
  → PinyinKeyboardLayoutHandler / PinyinGestureHandler（滑行时）
  → ohe 输入事件
  → HmmPinyinQwertyDecodeProcessor.o()  (继承 AbstractHmmPinyinDecodeProcessor →
                                          AbstractHmmChineseDecodeProcessor →
                                          AbstractHmmDecodeProcessor → BaseDecodeProcessor)
  → AbstractHmmChineseDecodeProcessor:850-889  W(qbc, score, listKeys, listScores, ...)
  → hip.L(qbc[], float[]) → ScoredInput[] → HmmEngineInterfaceImpl.nativeAppend()
  → native: touch_spatial_decoder → bfs_token_decoder / bfs_dictionary_state_decoder
           → token_dictionary(音节切分) → static_dictionary(词) → ngram/LSTM LM
           → Viterbi lattice 最优路径
  → nativeFillCandidateList / nativeGetCandidateString / nativeSelectCandidate
  → 候选条 UI
```

关键类：

| 类 | 位置 | 职责 |
|---|---|---|
| `HmmPinyinQwertyDecodeProcessor` | `libs/pinyin/` | 全拼 QWERTY 处理器；`s()` 返回引擎 `ixj.n(ctx).N("zh-t-i0-pinyin-x-f0-delight")` (`:56-58`)；`g()` 构造 `hki` 手势包装 (`:34-36`) |
| `AbstractHmmPinyinDecodeProcessor` | `libs/pinyin/` | 拼音公共逻辑：方案选择、按键过滤、手势过滤、模糊音设置接入 |
| `AbstractHmmChineseDecodeProcessor` | `libs/chinese/ime/hmm/` | 输入事件 → 带权 ScoredInput；候选选择；`W()` 默认一一保留分数 (`:906-910`) |
| `defpackage/hip.java` | HMM 解码核心 | `L(qbc[], float[])` → `ScoredInput[]` → `nativeAppend` (`:391-408`)；`K()` → `nativeAddInputEdge` (`:380`) |
| `HmmEngineInterfaceImpl` | `libs/hmm/` | 全部 JNI 入口与候选读取 |
| `ScoredInput` | `libs/hmm/` | `String inputString; float score` —— 带权输入单元 |
| `defpackage/ixj.java` | `PinyinHmmEngineFactory` | 引擎 ID / 设置 scheme / token 字典 / 模糊音字典 / 可变词典 的全部注册 |
| `defpackage/ixk.java` | 手势解码设置 | 双拼 token id table、滑行解码参数 |

## 3. 音节切分在哪里 [推断]

**[观察]** Java 层只把「字符 + 分数」交给 native，没有任何拼音音节切分代码；native 里有 `token_dictionary.cc`、`direct_token_dictionary.cc`、`forward_token_dictionary.cc`、`token_dictionary_manager.cc`、`token_expander_manager.cc`、`direct_mapping_token_expander.cc`、`in_memory_token_expander.cc`、`da_trie.cc` / `darts_clone_trie.cc` / `marisa_trie_builder.cc`、`bulk_input_lattice_builder.cc`、`bfs_token_decoder.cc`。

**[推断]** 音节切分是 **token dictionary（DA trie / 双数组 trie）上的前缀匹配**：把用户键入的字母序列（含每个位置的带权候选字母）在拼音 token trie 上做 BFS，得到所有可能的音节切分（`ni'hao` / `nihao`）；每个切分方案的代价 = 各输入字母的空间分数 + token 代价，再进入词的 lattice。这与「拼音纠错」是同一过程，不需要单独写一套编辑距离。

> **[未知]** trie 内部结构、切分代价数值、是否允许跨音节模糊匹配。

## 4. 拼音纠错 / 容错 [观察 + 推断]

- native 有专门的 `i18n/input/engine/hmm/internal/corrector/pinyin_correction_model.cc` 与 `auto_corrector.cc`、`latin_correction_model.cc`、`korean_correction_model.cc`，以及 proto `CorrectionModelSetting`、字符串 `PinyinCorrectionModel`、`FPN10i18n_input6engine3hmm24CorrectionModelInterfaceERKNS1_5proto22CorrectionModelSettingEE`。
- `i18n/input/engine/hmm/internal/decoder/touch_spatial_decoder.cc` + proto `TouchSpatialDecoderSetting` + 字符串 `"Parse touch spatial decoder setting failed."`、`touch_spatial_tapped_code`、`primary_key_index < keyboard_layout_.keys_size()`。
- 拉丁侧 `Decoder.performKeyCorrection(yud)` 是**另一条**纠错管线（TFLite smartkeys / triggering model），中文侧没有对应 Java 调用。

> **[推断]** 中文拼音的「按到邻近键」由两层共同解决：① 输入层的带权候选字母（高斯）让解码器同时考虑 `n`/`b` 等邻居；② `pinyin_correction_model` 给「合法音节的近似拼写」额外代价调整。二者都在 HMM lattice 内完成，因此**不会出现「先按错一个字母，再对整个拼音串做字符串模糊匹配」的粗暴纠错**。这正是不把正确候选挤掉的原因。

## 5. 模糊音（fuzzy pinyin）[观察]

`defpackage/ixj.java:41-42` 注册 12 个模糊音开关与对应字典：

| 开关（`res/values/strings.xml`） | 字典名 |
|---|---|
| `fuzzy_pinyin_z_zh` | `zh_t_i0_pinyin_android_z_zh_fuzzy_expansion_dictionary` |
| `fuzzy_pinyin_c_ch` | `..._c_ch_fuzzy_expansion_dictionary` |
| `fuzzy_pinyin_s_sh` | `..._s_sh_...` |
| `fuzzy_pinyin_an_ang` | `..._an_ang_...` |
| `fuzzy_pinyin_en_eng` | `..._en_eng_...` |
| `fuzzy_pinyin_in_ing` | `..._in_ing_...` |
| `fuzzy_pinyin_l_n` | `..._l_n_...` |
| `fuzzy_pinyin_f_h` | `..._f_h_...` |
| `fuzzy_pinyin_r_l` | `..._r_l_...` |
| `fuzzy_pinyin_k_g` | `..._k_g_...` |
| `fuzzy_pinyin_ian_iang` | `..._ian_iang_...` |
| `fuzzy_pinyin_uan_uang` | `..._uan_uang_...` |

机制：`ixj.java:133` 读总开关 `fuzzy_pinyin`，`:293-299` 在构建引擎配置时，把被勾选的 `*_fuzzy_expansion_dictionary` 加入配置列表。即**模糊音是「token 扩展字典」**，在 token 层把 `z` 与 `zh` 等互相展开，而不是在最终候选字符串上做替换。

设置 UI：`libs/pinyin/fragment/FuzzyPinyinSettingFragment.java`。

## 6. 与全拼共存的其它中文输入方式 [观察]

`ixj.java:35` 列出 5 个引擎 ID，共用同一个 `PinyinHmmEngineFactory`：

| 引擎 ID | 处理器 | 输入映射 |
|---|---|---|
| `zh-t-i0-pinyin-x-f0-delight` | `HmmPinyinQwertyDecodeProcessor` | QWERTY 全拼 / 双拼 |
| `zh-t-i0-pinyin-x-l0-t9key` | `HmmPinyinT9DecodeProcessor` | 九宫格；`defpackage/hjs.java:a` 把 2–9 键展开成 `abc/def/ghi/...` 多候选，并有 `float[][] b` 分数表 |
| `zh-t-i0-handwriting` | `HmmHandwritingIme` | 手写 |
| `zh-t-i0-stroke` | `HmmStrokeDecodeProcessor` | 笔画 |
| `zh-t-i0-wubi` | `HmmWubiDecodeProcessor` | 五笔 |

`ixk.g()`（`:37-...`）：当选择了双拼方案且当前是 9key 布局时，把某个配置值设为 `-5.0f`（对 9key 路径的惩罚/阈值）。注音（zh-TW）走 `defpackage/kuq.java` 的独立工厂，只有 `zh-hant-t-i0-und-x-i0-bopomofo` / `zh-hant-t-i0-pinyin` / `zh-hant-t-i0-und-x-i0-handwriting` 三个引擎，**没有双拼**——双拼是简体方案。

## 7. 两个容易误解的点

1. **`HmmPinyinQwertyDecodeProcessor.W()` 追加的 `f - 0.5f` 候选不是邻近键纠错**（`:23-31`）：触发条件是 `!enable_number_row && chinese_digits_mixed_input`（`:49-52`），查表 `iwv.a.get(keyCode)` 得到的是数字候选，用于「数字行隐藏时也能打数字」。真正的邻近键候选来自 `SpatialModelMotionEventHandler` 的 `ohe.b`。
   **关键澄清** [观察]：分数**源头不在 `W()`**，而在上游 `SpatialModelMotionEventHandler`（`ohe.g` 即 `float[]` 分数，`:206` 写入）；`W()` 的形参 `f` 来自 `U()` 里 `ohe.g[i]`（`AbstractHmmChineseDecodeProcessor.java:828` / `:866`），`f - 0.5f` 只是对**已算好分数**的二次调整/追加。完整链条：触摸 `(x,y)` → `SpatialModelMotionEventHandler`（`qif`/`qhy` 高斯）→ `ohe.b`/`ohe.g` → `U()`/`W()` → `hip.L()` → `ScoredInput[]` → `nativeAppend`。此前误猜的 `PositionBasedKeyEventInterpreter.java` 与触摸坐标无关（该文件仅 30 行，走物理键盘 `KeyEvent.getScanCode()`→`KeyCharacterMap.get()`），**不得作为分数来源**。
2. **`AbstractHmmPinyinDecodeProcessor.J()` 里的 `aH(9007199254740992L, z)`**（`:31-41`）：`z` = 当前方案是 `shuangpin_ms` 或 `shuangpin_ziguang`；`9007199254740992L` 是 `qce.java:94` 定义的 `SHUANGPIN_MS_ZIGUANG` 位标志 —— 微软/紫光双拼共用一个键位布局状态，需要特殊处理（推测是零声母/单字母音节规则 [推断]）。
