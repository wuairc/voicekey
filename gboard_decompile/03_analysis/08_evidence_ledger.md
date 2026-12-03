# 证据台账与问题清单状态

每条结论标注：**[观察]**（APK 内直接可读）/ **[推断]**（多证据拼合，未经运行时验证）/ **[未知]**（无法从静态证据确定）。证据格式：`路径:行号` 或字符串原文。

## 问题清单

| # | 问题 | 状态 | 结论摘要 |
|---|---|---|---|
| Q1 | 触摸坐标如何进入解码器？键盘布局如何传递？ | ✅ 已答 | 见下 E1/E2/E14/E17 |
| Q2 | 邻近键候选与分数如何生成？ | ✅ 已答（公式级） | 见下 E3/E4/E5/E15 |
| Q3 | 候选如何进词典/LM 解码、如何排序、如何触发自动纠错？ | 🟡 部分 | 链路清楚，具体分值/模型内容未知，见 E6/E7/E16 |
| Q4 | 如何避免「正确输入被纠错候选压到后面」？ | ✅ 设计原则已答 | literal 候选 + 独立触发判定 + 优势阈值，见 E8/E16 |
| Q5 | 中文全拼链路、音节切分、模糊音在哪一层？ | 🟡 部分 | Java 层链路确定；native 切分细节为推断，见 E9/E10 |
| Q6 | 双拼是否支持？如何实现？ | ✅ 已答 | 6 种方案，换 token 字典，见 E11 |
| Q7 | 两套解码栈关系与切换？ | ✅ 已答（装配层面） | 两条按 IME 静态装配、互不相交的路径；切换即换 handler 栈（含同一 IME 的子键盘）；运行时条件组合仍 [未知]，见 E12/E14/E17 |
| Q8 | 可配置开关与默认值？ | ✅ 已答（清单） | 238 个 flag + 用户设置 + fractions.xml 资源开关，见 `07_config_and_flags.md` |
| Q9 | 词典 / LM 数据来源与优先级？ | 🟡 部分 | 走 MDD/superpack，具体格式未知，见 E13/E16 |

## 证据条目

### E1 · 输入事件层把一次点击展开成带权候选键 [观察]

- `com/google/android/libraries/inputmethod/motioneventhandler/SpatialModelMotionEventHandler.java:75-223`；**`:194` `oheVarB.b = qbcVarArr`、`:206` `oheVarB.g = fArr`、`:207` `i()` 等长校验、`:210-214` `q(...)`/`n(...)` 写坐标、`p(qinVar.v)` 写 `qcp[]`、`:222` `qitVar.n(oheVarB)` 派发** —— `ohe.g` 的唯一赋值点
- `defpackage/ohe.java:20-36`：`public qbc[] b`、`public float[] g`、`m/n` 原始触摸坐标（`:171-174`）
- `defpackage/qbc.java`：`keyCode / intention / data(字符)`
- `defpackage/qbb.java`：只处理 `DECODE` 型键；非 `DECODE` 键在 `:92-97` 拿 `1.0f` 默认分数
- `02_decompile/resources/resources/res/xml/_0_resource_name_obfuscated_res_0x7f170903.xml:4-27`：`zh-CN` 键盘框架在 body 视图装配该处理器与 `PinyinGestureHandler` / `PinyinKeyboardLayoutHandler`
- 8 个引用该处理器的框架（`grep -rl` 实测）：`0x7f1704c7 / 0x7f1704cf / 0x7f170712 / 0x7f170713 / 0x7f1707f2 / 0x7f1707f3 / 0x7f170903 / 0x7f170ec0`
- `0x7f170ec0.xml:4-10`：`BasicMotionEventHandler(reverse_preference=true)` 与 `SpatialModelMotionEventHandler(reverse_preference=false)` 同时受 `0x7f140a1d = pref_key_auto_correction` 门控 → **该日文 Mozc 框架**关掉自动纠错即在 Java 事件层退回单键事件，是框架级 handler 互斥切换、**非全局开关**：`0x7f170903.xml:7` 的中文拼音框架处理器不带 `preference_key`，8 个 SpatialModel 框架中仅 `0x7f170ec0` 有此门控（E17），故「Java 多候选分数仅在自动纠错开启时产生」是错误推广；也不得据此推断拉丁侧或 native 决策层受同一开关控制
- `0x7f170712.xml` / `0x7f170713.xml`：`<if enable_korean_composition_mode="true">` 分支用 `.libs.latin5.handler.LatinMotionEventHandler`（不装空间模型），`<else>` 分支才装 `SpatialModelMotionEventHandler`
- `0x7f170493.xml`：`LatinPrimeKeyboard` 用 `.libs.latin5.handler.LatinMotionEventHandler`，**不装配**空间模型处理器
- `res/xml/setting_gesture.xml` 4 个键已反查：`0x7f14094e = enable_gesture_input`、`0x7f140999 = pref_gesture_preview_trail`、`0x7f14096a = enable_scrub_delete`、`0x7f14096b = enable_scrub_move`（`res/values/strings.xml:2093/2168/2121/2122`）
- **决定性结论（Q7 装配层面已闭环）[观察]**：`SpatialModelMotionEventHandler` **只装配在 HMM 系 IME**（中文全拼/双拼/注音/笔画/五笔/仓颉/速成/粤拼/耶鲁、韩文、日文 Mozc 框架），**拉丁 Delight5 全键盘不装配**。IME 定义 XML 是判据：`0x7f170448.xml:12,41` / `0x7f17044a.xml:12,32,49` / `0x7f17044d.xml:11,32,48` 带 `<extra_values value="hmm"/>`（全库 21 个 XML），`0x7f17044a.xml:32` 用 `<merge def="0x7f170903"/>` 装配含 SpatialModel 的拼音框架；英文 US 走 `0x7f170158 → 0x7f1707eb.xml:9 → 0x7f170493`（Latin5 handler 栈）
- **术语陷阱 [观察]**：`libs/latin5/LatinIme.java` 只是 IME 外壳类名。`0x7f170242.xml:5,48,57` 的韩文 HMM IME 同样用 `class="...libs.latin5.LatinIme"`（`language="ko"`、`KoreanKeyEventInterpreter`、`value="hmm"`、`HmmKoreanDecodeProcessor`）。判据是 processor / handler 栈 / `value="hmm"`，不是 class 名
- **同一 IME 内换栈 [观察]**：`0x7f1704ce` 同时 include `0x7f1707f2`（HMM 主键盘，装 SpatialModel）与 `0x7f170854`（ASCII 子键盘，Latin5 handler）
- **handler 实例化门控 [观察]**：`defpackage/pmm.java:247-264` `l()` 读 `MotionEventHandlerInfo.b`/`.c`，`:251-252` 无 `preference_key` 时 `zAm=true` 无条件启用，否则 `qvtVar.am(str,false,false)` 后按 `reverse_preference` 取反，`:264` 写 `t[i]`；`:176-181` `i(int)` 在 `!t[i]` 时跳过（完整方法至 `:214`）；`defpackage/qcj.java:103-115` 解析 XML 三属性；`defpackage/euv.java:3826-3827` 注册两种类名写法。逐字摘录见 `04_excerpts/07_handler_assembly.md`
- **自动纠错开关的真实范围 [观察]**：`grep -rl '0x7f140a1d' res/xml/` 仅命中 `0x7f170ec0.xml` / `setting_auto_correction.xml` / `setting_correction.xml`；`0x7f170ec0.xml:12` 带 `JapaneseKeyboardLayoutHandler`，引用它的 8 个 XML 均含 `Japanese` → handler 层门控**只作用于日文 Mozc 框架链**。中文拼音 `0x7f170903.xml:7` 无 `preference_key`（按 `pmm.l()` 的 `null → true` 始终启用）；拉丁 Delight5 不装配该处理器。不得写成「Java 多候选分数仅在自动纠错开启时产生」，也不得推广到拉丁侧
- **[未知]** 各 XML `<if>` 条件的设备/实验组/语言包运行时组合未穷举；布局 XML 原始资源名混淆不可还原（只能按 ID 检索）

### E2 · 拉丁侧触摸点 / 键盘布局走 protobuf 进 native [观察]

- `defpackage/gbk.java:44-53`：`yyv.e = oheVar.m` / `yyv.f = oheVar.n` —— 坐标来源由 [推断] 升级为 [观察]
- `libs/gestureui/AbstractGestureMotionEventHandler.java:574-575 / :641 / :645`：`getX/getY` → `yyv.e=x` / `yyv.f=y`；`yuj.d = yyu`（双证）
- `defpackage/qcp.java`：`MotionEventData(x,y,touchSize,pressure,relativeTimestampMs,orientation,touchMajor,touchMinor)`，`a(MotionEvent,int,long)` 采样；`ohe.t : qcp[]` 由 `SpatialModelMotionEventHandler` 写入 → `gbk.java:105-155` 展开成 `yyt[]` 挂到 `yyv.t`
- `com/google/android/keyboard/client/delight5/Decoder.java:182-184` `decodeNative(byte[])`、`:226` `getKeyboardLayoutNative()`、`:240` `getSpatialModelVersionNative()`、`:310` `performKeyCorrectionNative(byte[])`、`:998` `performKeyCorrection(yud)`
- `native_strings.txt`：`keyboard.decoder.KeyboardLayout`、`keyboard_layout.rawproto`、`AndroidDecoderWrapper::SetKeyboardLayout`、`"Parse keyboard layout protobuf."`
- `libs/hmm/HmmEngineInterfaceImpl.java:25` `nativeBulkInputTouchData(long, byte[], Range)`、`:171` `nativeSetKeyboardLayout(long, byte[])`
- `native_strings.txt`：`i18n_input.engine.hmm.proto.KeyboardLayoutSetting` / `TouchSpatialDecoderSetting`
- **键盘布局的第二条通道 [观察]**：`com/google/android/apps/inputmethod/libs/gestureui/AbstractKeyboardLayoutHandler.java:31-137` 的 `b()` 从 `SoftKeyboardView.E()` 的 `tjz` 几何数组（键宽/高/中心）+ `DisplayMetrics`（xdpi/ydpi）构建 protobuf 布局消息 `ysc`，`:128` 包成 `qbc(-10044, ...)`，`:132-137` 用 `ohe.w = 1` 经 `qitVar2.n(oheVar)` 走**普通按键同一条输入事件管线**下发；`:164-170` `n(SoftKeyboardView)` 在视图挂载时触发重建
- `com/google/android/apps/inputmethod/libs/pinyin/PinyinKeyboardLayoutHandler.java:17-19` 覆写 `a(KeyMappingDef)` 返回 `ixl`；`AbstractPinyinKeyboardLayoutHandler.java:18-23` 的 `gq()` 在 `9007199254740992L` 位变化（双拼方案状态）时 `b()` 重建布局
- **[推断]** 这是与 `nativeSetKeyboardLayout` 并列的布局通道；**[注意]** `9007199254740992L` 与 `SHUANGPIN_MS_ZIGUANG` 同位，但只能证明「布局随方案状态重建」，不能推断「布局表 = 双拼键位表」，两条线索不建立因果关联

> JNI 方法多数由 `JNI_OnLoad` 动态注册（`native_exports.txt` 只有 170 个 `Java_*` 导出符号，而单个 `Decoder.java` 就有 80+ native 方法）。

### E3 · 每键二维高斯的完整公式 [观察]

- `defpackage/qif.java:b()`：`:66-67` `25.4/xdpi`、`25.4/ydpi`；`:69-70` 搜索半径 `min(键宽,键高)²`；`:80-89` 键中心取 `tjz.f[i]/g[i]`；`:90-96` `σx² = 0.0075·(1.5·W_mm)² + 1.68`、`σy² = 0.0108·(1.5·H_mm)² + 1.33`、`e = log(1/(2π·σx·σy))`
- `defpackage/qhy.java:11-15`：`score = e − ½[c(x−μx)² + d(y−μy)²]`，`c=1/σx²`、`d=1/σy²`（几何高斯层由 [推断] 升级为 [观察]）
- `defpackage/tjz.java`：键矩形 left/top/width/height/centerX/centerY 与最常见键宽高 `h/i`
- `defpackage/kbu.java:125-128`：按分数降序排序
- `SpatialModelMotionEventHandler.java:143-163`：按 `主候选分数 − h` 裁剪；`h` 默认 0 → 全收所有邻近键
- 旁证：`native_strings.txt` 的 `variable-keysize-gaussian-estimator.cc`、`<sigma>`、`Failed to initialize Gaussian selection map/model`（属另一条源码树，只作思路印证）

> **[观察]** 三条源码树互不复用：① 框架层 Java（`SpatialModelMotionEventHandler`/`qif`/`qhy`）、② HMM native（`i18n/input/engine/hmm/`，`N10i18n_input6engine3hmm19TouchSpatialDecoderE`、`TouchSpatialDecoderSetting`、`touch_spatial_decoder.cc`）、③ Delight5 native（`dual/spatial_model_factory.cc`、`keyboard.spatial_model.AdapterSetting`、`greco::MMapGaussianScorer<float>`）。`ifb.java` 的 `kc_keycenter_*`/`key_gaussian_*` 属于树 ③，与树 ① 的硬编码常量不是同一实现。

### E4 · 邻近键范围 [观察]

- `qif.java:b()` 第二重循环：`dist² < 1.44 · j`，`j = min(mostCommonWidth_px, mostCommonHeight_px)²`
- `SpatialModelMotionEventHandler.java:123`：点击时再按 `qif.a(rect, x, y) < qifVar.j` 过滤
- 全库 `proximity` 关键词 **0 命中** → 内部术语是 `nearby key` / `spatial distance` / `key correction` / `spatial_score`

### E5 · 带权输入进中文 HMM 的 JNI 边界 [观察]

- `libs/chinese/ime/hmm/AbstractHmmChineseDecodeProcessor.java:850-889`：`ohe.b` / `ohe.g` → `W()` → `float[]` → `hip.L()`
- 同文件 `:906-910`：`W()` 默认一一保留分数
- `libs/pinyin/HmmPinyinQwertyDecodeProcessor.java:23-31`：追加 `f - 0.5f` 候选（数字混输，非邻近键纠错）—— **只是对已算好分数的二次调整，不是分数源头**
- `defpackage/hip.java:391-408`：`L()` → `ScoredInput[]` → `nativeAppend`
- `libs/hmm/ScoredInput.java`：`String inputString; float score`
- `libs/hmm/HmmEngineInterfaceImpl.java:19,21,25,31,171`：`nativeAddInputEdge` / `nativeAppend` / `nativeBulkInputTouchData` / `nativeBulkInputWithTargetWords` / `nativeSetKeyboardLayout`
- 完整链条：触摸 (x,y) → `SpatialModelMotionEventHandler`(qif/qhy 高斯) → `ohe.b/g` → `U()`/`W()` → `hip.L()` → `ScoredInput[]` → `nativeAppend` → `TouchSpatialDecoder`。`PositionBasedKeyEventInterpreter.java` 与触摸坐标无关（仅 30 行，走物理键盘 `KeyEvent.getScanCode()`→`KeyCharacterMap.get()`），**不是**分数来源

### E6 · 中文 HMM native 侧模块 [观察 = 路径存在；推断 = 职责]

`01_inventory/native_hmm_sources.txt`（103 条）。关键：
```
internal/decoder/touch_spatial_decoder.cc
internal/decoder/{bfs_token_decoder,bfs_dictionary_state_decoder,bulk_input_lattice_builder,
                  ngram_viterbi_decoder_delegate,lstm_viterbi_decoder_delegate,token_decoder}.cc
internal/corrector/{pinyin_correction_model,latin_correction_model,auto_corrector}.cc
internal/storage/{da_trie,louds_ngram_model_reader,token_dictionary_manager,
                  static_dictionary,mutable_dictionary,user_dictionary}.cc
lib/lattice/lattice_best_path_to_end_recorder.cc
```
`native_strings.txt`：`i18n_input.engine.hmm.proto.{TouchSpatialDecoderSetting,CorrectionModelSetting,TokenDecoderSetting,KeyboardLayoutSetting}`、`PinyinCorrectionModel`、`"GetNearestKeyIndexAndScores did not return nearby keys"`、`touch_spatial_tapped_code`。

### E7 · 打分/排序/自动纠错触发 [观察 = 路径与字符串；推断 = 流程]

- `01_inventory/native_decoder_sources.txt`（513 条），`featurepool/impls/*` 66 个、`autocorrection/{trigger,rank}/*` 15 个
- `res/iZX.dict` 解压后的特征名表（`01_inventory/builtin_autocorrect_model_strings.txt`），`TFL3` 魔数
- `native_correction_strings.txt`：`AutoCorrection.TriggeredByRule` / `RejectedByRule`、`dominate_threshold_for_advantage_over_other_candidates`、`edit_distance_between_raw_cooked_without_nearby_substitution`、`nearby_substitution_num_v2`
- `SuggestedWords.mTypedWord`（`defpackage/fbt.java:43`）、`decoder_state_auto_correction_literal_candidate`
- **[未知]** 阈值实际数值、TFLite 模型结构、空间分数与 LM 分数组合公式

### E8 · 「正确输入被挤到后面」的防护 [观察 = 机制存在；推断 = 设计意图]

- `fst/fst-literal-finder.cc`、`spelling/generator/generator.h`、`inputminer/` + `postcorrection/revision`
- `ifb.java` 的 `always_populate_literal_candidate` / `populate_score_for_unmatched_literal_candidate` / `add_literal_hypothesis_for_post_correction` / `non_literal_penalty_mode` / `reject_nontrivial_postcorrections=true` / `enable_revert_auto_correct_on_pk=true` / `autocorrection_disabled_candidate_type_bitmask=8200`
- `post_correction_min_lm_score_improvement = 100.0`、`post_correction_min_improvement_for_nontrivial = 1.0`
- 设置项 `Allow fast typing to trigger more aggressive sentence-level correction`（`0x7f140b9c`）、`Undo auto-correct on backspace`、`Tap highlighted text to undo auto-correction`

### E9 · 全拼链路与引擎 ID [观察]

- `libs/pinyin/HmmPinyinQwertyDecodeProcessor.java:56-58`：`ixj.n(ctx).N("zh-t-i0-pinyin-x-f0-delight")`
- `defpackage/ixj.java:35` 五个引擎 ID、`:36` 设置 scheme、`:37-40` 数据/accessor scheme
- `libs/pinyin/AbstractHmmPinyinDecodeProcessor.java`、`libs/chinese/ime/hmm/AbstractHmmChineseDecodeProcessor.java`
- `defpackage/hjs.java` 九宫格键位展开表（2→abc …）与 `float[][] b`

### E10 · 模糊音是 token 扩展字典 [观察]

`ixj.java:41-42`（12 个 `*_fuzzy_expansion_dictionary`）、`:293-299`（按开关加入引擎配置）、`res/values/strings.xml:2154-2163`（`fuzzy_pinyin*`）、`libs/pinyin/fragment/FuzzyPinyinSettingFragment.java`。

### E11 · 双拼 6 方案，共用引擎 [观察]

- `res/xml/_0_resource_name_obfuscated_res_0x7f171240.xml`（`ListPreference` 绑定 `pinyin_scheme`）
- `res/values/arrays.xml:2321-2329 / :2452-2460`（显示项 7 条 / 值项 7 条，逐项对应）
- `res/values-zh/strings.xml:1337,1766-1771`（中文显示名）
- `ixj.java:43-44`（7 个方案字符串 ID ↔ 7 个 token 字典名）、`:208-219`（`o()` 切换逻辑）
- `ixk.java:13`（6 个 `*_token_id_table`）
- `qce.java:94` `SHUANGPIN_MS_ZIGUANG = 9007199254740992L`、`AbstractHmmPinyinDecodeProcessor.java:31-41`
- `defpackage/kuq.java:16`（繁体工厂无双拼 → 仅简体）
- **[推断]** 双拼键位映射编在 native token dictionary 里，而非 Java 层字符串预处理

### E12 · 两套栈互相独立 [观察]

- 中文：`HmmEngineInterfaceImpl.nativeAppend(ScoredInput[])` 与 `libs/hmm/*`
- 拉丁：`Decoder.decode(yuj):yuk` / `decodeNative(byte[])` 与 `libs/delight5/*`、`libs/latin5/LatinIme.java`
- 两者 Java 包路径、方法签名、埋点字段无重叠；`defpackage/hjw.java:394` 对 `zh-CN`/`zh-TW` 有独立埋点分支
- `native_strings.txt` 中 `i18n/input/engine/hmm/**` 与 `inputmethod/keyboard/decoder/**` 是两套独立源码树
- 加上框架层 Java，层次一准确说法是**三条不同源码树**（见 E3 末尾）；与层次二「两条按 IME 静态装配、互不相交的消费路径」（E14/E17）互补，不是二选一，参见 `01_architecture.md` §2.1
- **[未知]** 上层 IME 选择的总入口代码（按语言/实验组挑哪个 IME 定义）与各 XML `<if>` 的运行时条件组合；布局 XML 原始资源名被混淆不可还原。8 个框架 XML 与 HMM 系 IME 的对应关系**已解出**（E17），不再是未解决项
- **[注意]** `hjw.java` 的埋点分支与「可变词典/用户词典」是两条独立线索，**不建立因果关联**

### E13 · 数据走 MDD / superpack [观察]

- `Delight5Facilitator.java:345-347,373`（`delight` / `bundled_delight` / `delight_overrides` / `delight_apps`）
- `defpackage/hke.java:12` TAG = `com/google/android/apps/inputmethod/libs/hmm/superpacks/DownloadDictionaryDataProvider`
- `defpackage/ibg.java` `KeyCorrectionTfliteModelSuperpacksManager`
- `res/Kta.json` 890 条词典包 URL（无 `zh-CN`）
- `libs/hmm/DataManagerImpl.java` 的 `nativeEnrollDataFile` / `nativeEnrollMutableDictFd`
- **[未知]** 中文 superpack 的 URL、版本、二进制格式

### E14 · 两条按 IME 静态装配、互不相交的路径（最终结论）[观察]

- **装配判据 [观察]**：`SpatialModelMotionEventHandler` 只装配在带 `<extra_values value="hmm"/>` 的 HMM 系 IME；英文 US 链 `0x7f170158.xml:7,9` → `0x7f1706c4.xml:16` → `0x7f1707eb.xml:9` → `0x7f170493.xml:23-38` 是纯 `Latin5` handler 栈（全文无 SpatialModel）。全库仅 8 个 XML 引用该处理器，全部映射到 HMM 系 IME，详见 E17 与 `04_excerpts/07_handler_assembly.md`
- `defpackage/gbk.java:41-42`：`public static yyv b(ohe oheVar, boolean z) { qbc qbcVar = oheVar.b[0]; ... }` —— **只取主候选**
- `grep -n 'oheVar\.' defpackage/gbk.java` 全部命中：`b[0]、m、n、o、p、i、j、k、t`，**无 `oheVar.g`** → Java 多候选分数不下发 Delight5
- `gbk.java:44-63` `oheVar.m/n/o/p` → `yyv.e/f/q/...`；`:105-155` `oheVar.t (qcp[])` → `yyt[]` → `yyv.t`
- 对照：`SpatialModelMotionEventHandler.java:194/206` 才把 `ohe.b[]` / `ohe.g[]` 写进事件；`AbstractHmmChineseDecodeProcessor.java:850-889` → `hip.L()` → `ScoredInput[]` → `nativeAppend` 是唯一消费多候选分数的路径
- 结论：**不存在「共享几何前端」**。`ohe.b[]/ohe.g[]` 多候选与分数只在路径 A（HMM 系 IME）的 handler 栈里产生，经 `ScoredInput[]` 进 HMM native（`TouchSpatialDecoder`）；路径 B（拉丁 Delight5）从事件处理器层就不装配该 handler，只把主按键 + 坐标 + `qcp[]` 经 protobuf `yyv`/`yuj` 送进 native，由 `runtime5/keycorrection/*` 自己重算 key correction。两条路径**按 IME 定义 XML 静态装配、互不相交**，不是同一份几何输出被两条消费链分别取用
- **自动纠错开关的作用范围 [观察]**：`ohe.b[]/ohe.g[]` 仅在 HMM 系 IME 产生；其中**仅日文 Mozc 链 `0x7f170ec0`** 额外受 `pref_key_auto_correction` 门控（`pmm.java:251-252` 无 `preference_key` 即 `zAm=true` 无条件实例化，`:176-181` 被禁用才不实例化；8 个框架中仅 `0x7f170ec0.xml:8-9` 带 `preference_key`），中文拼音等其余 7 条链无条件产生、与开关无关；拉丁侧根本无几何打分。**已作废、不得写入**：「仅在自动纠错开启时产生」与「仅在 HMM 系 IME 且自动纠错开启时产生」两版旧口径
- **[推断]** `literal_candidate_*` / `top_candidate_*` 成对特征因此更可能在 native 解码器 / ranker 侧生成，而非 Java 层算好下发；边界：`gbk.b()` 只是其中一条转换路径

### E15 · 资源层「邻近键过滤激进度」开关 [观察]

- `02_decompile/resources/resources/res/values/fractions.xml` 全库唯一一份（无 `values-*` 覆盖），4 个值：`0x7f0a0000=0.4`、`0x7f0a0001=0.6`、`0x7f0a0002=0.1`、`0x7f0a0003=0%`
- Grep 全 Java 源码确认**仅 `0x7f0a0003` 被读取**：`SpatialModelMotionEventHandler.java:36` `getFraction(...)` → `:84` 传入 `f3` → `:143` 排序 → `:145 if (f3 > 0.0f)` → `:146 主候选分数 - f3` → `:151` 低于阈值停止加入；默认 0% 走 `:157-163` else 分支全收
- 修正原表述「bools.xml/integers.xml 资源名混淆，无法对应纠错参数」→ **「bools/integers 仍不可读，但 fractions.xml 有 1 个可读且被代码引用的纠错激进度开关」**；这是资源层开关，既非 Phenotype 也非 preference
- 与 `0x7f140a1d = pref_key_auto_correction` 的**处理器级**门控（`0x7f170ec0.xml`）是两回事，不构成因果链；后者只在**该框架**上切断 Java 空间打分链（`BasicMotionEventHandler` 反向偏好），zh-CN 拼音框架 `0x7f170903.xml:7` 不受此门控
- `res/xml/setting_gesture.xml` 4 个键已反查（`enable_gesture_input` / `pref_gesture_preview_trail` / `enable_scrub_delete` / `enable_scrub_move`），说明框架 XML 的处理器链是条件化装配，原始 XML 名仍不可还原 [未知]

### E16 · `res/iZX.dict.dec` 定性为 federated trigger/rank 特征 schema [推断 + 观察]

- 位置 `00_artifact/base_extracted/res/iZX.dict.dec`：9,264,824 字节；源 `res/iZX.dict` 为 6,190,448 字节 XZ 压缩包
- `strings -n 6`：14 个 FeatureProducer 名（含 `SpatialDistance` / `TouchPointsDistance` / `EditDistanceV2` / `CandidateScores` / `CaseCorrection` 等）、约 50 个特征名（`literal_candidate_*` 与 `top_candidate_*` 成对）、字面 `federated`、`chat_DOMAIN` / `search_DOMAIN`、app 包名与邮箱域名白名单、FST 字符串
- 对应 native 字符串：`autocorrection/trigger/impls/federated-trigger-predictor.cc`、`autocorrection/rank/impls/federated-rank-predictor.cc`、`FederatedTriggerPredictorParams`、`FederatedRankPredictorParams`
- **[观察]** 同一批 `literal_candidate_*` / `top_candidate_*` 特征名在 native 运行时字符串（NS:3003/3004/3008/9489/9499/9500/1065/2003/7115/15593/22525）与此离线配置包两处独立出现 → 正式 schema，不是临时日志字段
- **[观察]** 关键补强：包内含 `literal_candidate_score` / `top_candidate_score` 两个**绝对分数字段**（此前 NS 只见到 `score_delta_top_sec`、`lm_score_delta`、`candidate_ranks`），配合 NS:3765 `dominate_threshold_for_advantage_over_other_candidates`，正是「纠错候选分数 − 字面候选分数 > 阈值」的直接输入，把 E8 的字面保底链从特征层接到阈值判定层
- **[推断]** 归属：联邦学习自动纠错 trigger/rank 模型的特征 schema 与领域配置包；**不是拼音词典、不是 LM 本体、不是 Java 展示层结果**。仍 [未知]：TFLite 模型结构、张量与权重

### E17 · handler 装配链闭环（Q7 装配层面的决定性证据）[观察]

- **8 个 SpatialModel 框架全部映射到 HMM 系 IME**：`grep -rl 'SpatialModelMotionEventHandler' res/xml/` 实测命中 `0x7f1704c7 / 0x7f1704cf / 0x7f170712 / 0x7f170713 / 0x7f1707f2 / 0x7f1707f3 / 0x7f170903 / 0x7f170ec0`；对应 `ime_zh_cn`(0x7f170448)、`ime_zh_cn_clariti`(0x7f17044a)、`ime_zh_cn_wubi`(0x7f17044d)、`ime_zh_tw/{cangjie,quick,zhuyin}`、`ime_zh_hk/{cangjie,quick,jyutping,cantonese,yale}`（均带 `value="hmm"`）、韩文 `0x7f170242.xml`、日文 Mozc `0x7f1706e6/e7/e8/e9/eb/ec/ed/ee`
- `0x7f1704c7.xml` 只被 4 个中文 IME 当 `main_def`（`0x7f170456/44e/452/458.xml:26`，繁体仓颉/速成），**不是通用主键盘框架**；`0x7f170ec0.xml:12` 带 `JapaneseKeyboardLayoutHandler`，引用它的 8 个 XML 均含 `Japanese`，**是日文 Mozc 专属片段、不是全局 `<framework>`**
- **英文/拉丁 QWERTY 不装配**：`0x7f170158.xml:7,9`（`ime_english_united_states`、`language="en-US"`、`LatinIme`）→ `:12-29` `lang_def=0x7f170555` → `0x7f1706c4.xml:13-17` `<merge def="0x7f1707eb"/>` → `0x7f1707eb.xml:9` include `0x7f170493` → `0x7f170493.xml:21-38` 纯 `Latin5` handler 栈，全程无 SpatialModel
- **用户开关直达 handler 实例化的代码链**：`defpackage/qcj.java:103-115` 解析 `class` / `preference_key` / `reverse_preference` 三属性并构造 `MotionEventHandlerInfo`；`defpackage/pmm.java:247-264` 的 `l()` 中 `:251-252` 无 key 即 `zAm=true`（无条件启用），否则 `qvtVar.am(str,false,false)`（实现见 `qvt.java:735-741`）再按 `.c` 取反，`:264` 写 `this.t[i]`；`:176-181`（完整方法至 `:214`）`i(int)` 在 `!t[i]` 时直接返回 `null` 不实例化；`defpackage/euv.java:3826-3827` 注册两种类名写法到 `qig`/`qih` factory
- **门控只作用于日文链**：8 个框架中仅 `0x7f170ec0.xml:8-9` 的空间模型声明带 `preference_key="0x7f140a1d"`；其余 7 个（`04cf:52`、`04c7:10`、`0903:7`、`07f2:7`、`07f3:39`、`0712:50`、`0713:56`）为裸声明。`grep -rl '0x7f140a1d' res/xml/` 仅命中 `0x7f170ec0.xml`、`setting_auto_correction.xml`、`setting_correction.xml`
- **同一 flag 同时切换引擎与 handler 栈（韩文）**：`0x7f170242.xml:36` `<if enable_korean_composition_mode="true">` 分支只给 `value="SINGLE_VOWEL"`（`:37-41`），`:43-63` `<else>` 才有 `value="hmm"`（`:48`）与 `HmmKoreanDecodeProcessor`（`:57`）；`0x7f170712.xml:33-48` 的 `true` 分支用 Latin5 handler、`:49-62` 的 `<else>` 才装 `SpatialModelMotionEventHandler`（`:50`）。即 `LatinIme` 只是 IME 外壳类名，判据是 processor / handler 栈 / `value="hmm"`
- **同一 IME 内也可换栈**：wubi 框架 `0x7f1704ce` 同时 include `0x7f1707f2`（HMM 主键盘）与 `0x7f170854`（内嵌 ASCII 子键盘，Latin5 handler）
- 逐字摘录：`04_excerpts/07_handler_assembly.md`（片段 1a–1c、4d、5d-2、7a）。**边界**：装配 = 静态事实；`<if>` 条件的设备/实验组/语言包运行时组合仍需真机求值；布局 XML 原始资源名全被混淆，只能按资源 ID 检索

### E18 · Viterbi LM 分数组合公式（native 打分核心）[观察]

- **打分主函数**：`01_inventory/ghidra_algo_decompile.c:2679-2753` 的 `FUN_0120e018`，日志字符串把源码锁定为 `i18n/input/engine/hmm/internal/decoder/ngram_viterbi_decoder_delegate.cc:0x83`；`score = third + base + combine(lm, edge, mode)`，`mode` 取自 `cfg+0x58`，只接受 0 / 1，其余值 `LOG_FATAL("Unknown LM score combining mode: ")`
- **mode 0 = log 域概率混合**：`FUN_0120d5c4`（`01_inventory/ghidra_algo_decompile4.c:91-121`）是数值稳定的 `logaddexp`（`|a−b|·log2e > 126` 直接 `max(a,b)`，否则查表算 `max + log1p(exp(−|a−b|))`）；权重由 `FUN_0120dcf0`（`ghidra_algo_decompile.c:2806-2818`）把 `p` clamp 到 `[1e-4, 0.9999]` 后存 `logf(p)` / `logf(1−p)`。故 `score = base + third + log(p·exp(edge) + (1−p)·exp(lm))`，**不是** `p·A + (1−p)·B` 的线性插值，也不是两路分数简单相加
- **字节级核验**：`05_experiments/scripts/verify_lm_constants.py` 读 `libintegrated_shared_object.so` 得 `DAT_00301050 = 1.44269502`（`log2e`）、`DAT_00300e60 = 383.0`（软件 `exp2` 位偏置）、`DAT_003009d8 = 0.693147182`（`ln2`），9/9 常量命中；`01_inventory/ghidra_algo_final.txt:5-8` 另给出 4 个 clamp 常量（double `1e-4` / `0.9999`，float `1e-4` / `0.9999`）
- **mode 1 = 线性相加**：`ghidra_algo_decompile.c:2776-2795` 令 `w1 = −lm_base`、`w2 = 0`，并存 `p = expf(−lm_base)`；**仅 ngram delegate 支持**。`FUN_0120ccdc`（LSTM delegate，`:2862-2881`）只实现 mode 0，遇 mode 1 直接 `LOG_FATAL`
- **native 空间距离与链归属**：`FUN_00981e5c`（`ghidra_algo_decompile4.c:210-248`）把触摸点 clamp 到键矩形后算 `dx²+dy²`，可选按 σx/σy 归一化，与 Java `qhy.java:11-15` 一致。其调用者 `FUN_00981bc4` 的 `__FILE__` 是 runtime5 `key-correction-spatial-model.cc`，故属**拉丁 Delight5 native 空间模型**（[推断]，见 E20），不是中文链的第二个实现；`FUN_00ac83b0` 引用默认 `-9.0` 给出 `score = −((dx²+dy²)·scale²)` 并带下界 clamp，说明空间分是负 log 域量。中文侧 `TouchSpatialDecoder`（vtable `0x2104ac8`）另做 `25.4/xdpi` 毫米归一化与 `min(w,h)²` 门限。
- **边界**：`ScoredInput.score` 对应 `sA / sB / sC` 哪一项仍 [未知]；`p` 在 `pinyin_qwerty_setting_scheme` 中的真实取值、中文 HMM 是否复用 `FUN_015e0450` 的部分 helper 仍 [未知]。`FUN_015e0450` 归属已澄清为拉丁 runtime5（E20）。函数与字段名均为 Ghidra 生成，语义归属依据 `__FILE__` / 日志字符串 / xref / RTTI，不是符号表事实。详见 `11_core_algorithms.md` §5.4

### E19 · 多数据源候选的「名 → 索引 → 位掩码」机制 [观察]

把 `11_core_algorithms.md` §4.4 从纯 [推断] 升级为「机制 [观察] + 数值语义 [推断]」，全部 Java 代码已逐行核验：

- `ixj.java:35-36` `t` / `u` 两表把 5 个布局 id 映射到 5 份 setting scheme 文件名；`ixj.java:37` `v={system_optional_dict_3_3, contacts_dict_3_3, user_dict_3_3, shortcuts_dict_3_3}` 与 `gfy.java:12` `d={null, contacts_dict_3_3_english, user_dict_3_3_english, shortcuts_dict_3_3_english}` 正是 `DecoderSetting field 12` 里的数据源名。
- `ixj.java:68` `nativeEnrollDataFile(..., "zh_t_i0_pinyin_android_postprocess_table", 34, path)`、`:77` `G(strD, strD, 22, 0)` → **data_scheme 的 type_id 就是传给 native 的装载类型**（34 = postprocess、22 = 系统词典），不是纯分类标签。
- `hip.java:134-139` `U(String)`：`nativeGetDataSourceIndex(name)` → `w.set(idx)`（BitSet）；`:774-777` `s()`：`nativeRefreshData` 后 `w.clear()` 并逐个重注册。
- `hix.java:66/70/78/95`：`nativeGetCandidatePrimaryDataSource` / `nativeIsCandidateFromSingleDataSource` / `nativeGetCandidateDataSourceMask`，过滤条件 `primary>=0 && w.get(primary) && singleSource`，掩码写入 `owrVar.q`；`hip.java:643` prediction 版同样有 `nativeGetPredictionCandidateDataSourceMask`。
- `hip.java:626` `Math.min(nativeGetPredictionCandidateCount(...), 50)`；`.so` 另有 `i18n_input.engine.hmm.proto.CandidateLimitByDataSource`@`0x1d59d5` 与 `Too many lexicons. Reducing to ` 日志串互证。

**结论**：引擎原生按「数据源名 → 整数索引 → 位掩码」组织候选，Java 用 BitSet 记录启用集合，候选对象自带掩码，按源限量。仍 [未知]：`field 12` 的 2/4/7 三种数值编码与该机制的精确对接、权重方向、`7=50` 语义、整数与浮点权重是否同量纲。`hip.java:626` 的 `50` 与 `field 12` 的 `7=50` 数值相同但**无字节证据表明同一参数**，只记 [推断] 巧合，不得等同。详见 `01_inventory/modelpacks/decoder_param_semantics.md` §4.4。

### E20 · 主词典真实词条与词库时效性（用户直觉被实测证实）[观察 + 推断]

**先记录一次自我纠正**：早期「主词典 470,451 个 key 是二进制编码、不是 UTF-8」「必须先解 `word_id_table` 反查才能枚举词条」「词库是否最新应标 [未知]」三条结论**均已作废**。原因是早期用了 `marisa_trie.Trie()` 且未定位到正确的 marisa blob 起点，把前置表的二进制 payload 当成 trie key 而报 UTF-8 解码错误。独立复核（team-lead 亲自执行 `BinaryTrie().frombytes(b[0x105508:])`）确认：

- `pinyin_system_dictionary` 的 `We love Marisa.\0` 在 `0x105508`，枚举出 **470,451 个 UTF-8 明文词条**，其中 276,129 个含 CJK 基本区汉字；开头 `b'\n'` / `b'!'` / `b'"'` 是标点/表情词条按字典序的正常开头，不是 id 序列。
- 抽样：`语音识别` / `微信` / `人工智能` / `新冠` / `核酸` / `元宇宙` / `内卷` / `具身智能` / `粮票` / `人民公社` 全部 HIT；`ChatGPT` / `大模型` / `新质生产力` / `低空经济` / `冰墩墩` 全部 MISS。
- 系统性命中测试（`01_inventory/modelpacks/dictionary_samples.txt`）：基础/老词 **21/21**、2010s **19/21**、2020+ **20/34** → **约 2022–2023 年快照、非实时更新** [推断]。老词命中说明覆盖面广，不等于陈旧。
- 其余词表：`pinyin_bigram` 内嵌 58,091 中文 + 4,968 拉丁 unigram；`pinyin_token_bigram` = 424 个无调拼音音节（共享 token 空间）；emoji 2,440；笔画 101,320；英文 30,504；数字 4,969；五笔 52,760。
- 6 套双拼公开键位生成码对 GBoard token 字典命中率 **98.6%–100%**（`shuangpin_syllable_codes.tsv`），证明键位是公开方案、可自建；`SHUANGPIN_MS_ZIGUANG` 状态位**不代表**微软与紫光共用键位表（码集合 462 vs 456 不同），旧推断已作废（已同步修正 `05_shuangpin.md`）。
- **词典与 LM 可分离**：LM 中文词表 58,091 << 系统词典中文词条 276,129，输入编码层与词库内容解耦。

**结论**：用户「GBoard 中文词库也不一定是最新的」判断正确且有字节级证据，这强化了「用 rime-ice 等开源词库」的决策。仍 [未知]：主词典前置 1.07 MB / 尾部 2.16 MB payload、13 字节定长 join 表、`BigramModel` 概率数组、`PostprocesseTable` 语义。详见 `01_inventory/modelpacks/00_data_format_report.md`、`11_core_algorithms.md` §3.3。

### E21 · native 几何/纠错核心与两条路径的链归属 [观察 + 推断]

产物：`01_inventory/ghidra_algo_notes.md`（346 行）、`01_inventory/ghidra_algo_findings.md`，以及 5 个 Ghidra 12.2 Java postScript。

- **JNI 入口** [观察]：`RegisterNatives` 表 `0x20fd2b0` 恢复出 `nativeAppend` @ `0x11ca7b8`（`(J[L...ScoredInput;I)I`）、`nativeAddInputEdge` @ `0x11cab0c`；`nativeAppend` 先把 Java 数组转 native vector 再虚调用 `(*engine+0x38)` → **Java 高斯 log 似然确实进入 native lattice**。
- **中文侧** [观察]：`TouchSpatialDecoder` RTTI → typeinfo `0x2104af8` → vtable `0x2104ac8`（4 个虚方法）；`zfun_12426a0` 用 `DAT_002f7918 = 25.4`（mm/inch）把布局归一化到毫米并预存 `min(w,h)²` 截断门限。
- **拉丁侧** [观察]：`FUN_00981bc4` 的 `__FILE__` = runtime5 `key-correction-spatial-model.cc`；邻近键按索引静态预存（每键 0x20 字节 vector），裁剪条件为归一化平方距离 < `config[0x68/0x6c]`，结果打包成 `(uint32 idx, float score)`；`FUN_015e91e0` 构建 TFLite 输入 `serving_default_firstframeellipse_input:0` 等。
- **链归属结论 [推断]**：`FUN_015e0450` / `FUN_00981bc4` / `FUN_00981e5c` 属**拉丁 Delight5 runtime5**，中文 HMM 侧是 `TouchSpatialDecoder`。这**印证而非推翻** E14/E17 的「两条互不相交路径」：中文链由 Java 预算分数经 `nativeAppend` 传入，拉丁链在 native 现算。旧版把 `FUN_015e0450` 标为「中文邻近键打分主逻辑」已更正。
- **纠错核心** [观察]：`PinyinCorrectionModel` vtable `0x2104908`；`zfun_123e0d4` 用位图白名单门 + `model+0x50` 常量加性施加到两个分数字段 + expansion + 以「相对增量」把替换边加入 lattice。内嵌默认参数表 `0x2193a78..0x2193ac0` = `1.0, 1.0, 5, 500, 25, -9.0, +3.0, +6.0, -100.0×4, 0, 1.0, 1.0, 8.0, -100.0, -100.0`（`GboardAlgoDefaults.java` 修正了首轮把文件偏移误当 Ghidra 地址的错误）。
- **仍 [未知]**：`TouchSpatialDecoder` 主解码循环、中文 HMM 是否复用 `FUN_015e0450` 的部分 helper（未穷举全量 caller xref）、`ScoredInput.score` 的字段偏移、`p` 的真实取值。

## 证据边界（必须随结论一起转述）

1. 本阶段**无运行时观测**：所有「流程」性结论都是静态推断，没有真机、没有动态调试、没有网络抓包。
2. native 库 **stripped**：函数名、字段名、业务 proto 字段名均不能从符号表恢复；源码路径 / 日志字符串 / xref / RTTI 可证明模块存在并定位函数，Ghidra 反编译**已能还原部分函数体的控制流与常量**（见 E18），但「某函数属于哪条链」仍靠旁证判定，不是符号级事实。业务 `FileDescriptorProto` 不存在（lite runtime），`field number → 字段名` 一律 [推断]。
3. **R8 类合并**：`defpackage/*.java` 的类级语义不可靠（如 `Lsrk;` 有 24 个 `<init>`，已用 `dexdump` 核实），关键结论都对照了调用点。
4. **资源名混淆**：靠 `01_inventory/resource_id_map.tsv` 反查。
5. **Phenotype 默认值 ≠ 线上生效值**。
6. **框架 XML 只证明「装配了哪个处理器」，不证明运行时一定生效**：`preference_key` / `reverse_preference` / `<if>` 条件与具体语言、布局、实验组的组合未在静态证据中 fully 解出。但「拉丁全键盘是否启用 Java 空间模型」**已关闭（否）**：en-US 链见 `02_spatial_correction.md` §3.1；8 个 SpatialModel 框架全部映射到 HMM 系 IME（E17）。残余 [未知] 仅为运行时生效性、布局 XML 原始资源名与上层 IME 选择入口。
7. **许可**：本目录只记录原理，不复制 GBoard 代码/模型/词库；第二阶段为独立实现。
