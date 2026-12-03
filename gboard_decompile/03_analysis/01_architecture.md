# 整体架构：两条按 IME 静态装配、互不相交的解码路径

## 1. 结论先行

GBoard 18.5.9 里**至少有两套独立的解码引擎共存在同一个 `libintegrated_shared_object.so` 中**：

| 栈 | 负责 | Java 入口 | native 源码路径 | 与本次移植的关系 |
|---|---|---|---|---|
| **A. 中文 HMM 引擎** | 中文全拼 / 双拼 / 九宫格 / 笔画 / 五笔、注音、韩文、手写 | `libs/hmm/*`、`libs/chinese/ime/hmm/*`、`libs/pinyin/*` | `i18n/input/engine/hmm/**`（89 个源码路径） | ★ **本次要复刻的就是这一套** |
| **B. Delight5 拉丁解码器** | 英文等拉丁字母语言、滑行输入、自动纠错、下一词预测 | `com.google.android.keyboard.client.delight5.Decoder`、`libs/delight5/*`、`libs/latin5/LatinIme.java` | `inputmethod/keyboard/decoder/**`（约 513 个路径中的绝大多数） | 只作为设计参照，不移植 |

另有旁支：`i18n/input/engine/delight3/`（另一代解码器）、`i18n/input/engine/gesture/`（LSTM 手势）、`inputmethod/keyboard/decoder/tnt/`（TNT 键盘解码器）、`inputmethod/keyboard/decoder/dual/`（双解码器）、`third_party/mozc/`（日文）、`third_party/android/latinime/`（旧 AOSP LatinIME 残留）、`ondevicesmallllm/PostProcessor`（端侧 LLM 后处理）。

**[观察] 两套栈是按 IME 定义 XML 静态装配的，不是运行时按语言动态切换**：带 `<extra_values value="hmm"/>` 的 IME 定义（全库 21 个 XML）把 HMM 系 processor 与 `SpatialModelMotionEventHandler` 一起装配；英文 US 等拉丁 IME 走 `0x7f170158 → 0x7f1707eb → 0x7f170493` 链，装配 `Latin5` handler 栈，`<motion_event_handler>` 列表里根本不出现空间模型处理器。装配链与逐字证据见 `04_excerpts/07_handler_assembly.md`。

> **术语陷阱 [观察]**：`libs/latin5/LatinIme.java` 只是 **IME 外壳类名**，不能用来判断引擎归属。`0x7f170242.xml:5,48,57` 的韩文 IME 同样用 `class="...libs.latin5.LatinIme"`（`language="ko"`、`KoreanKeyEventInterpreter`），但带 `value="hmm"`、processor 是 `libs/korean/HmmKoreanDecodeProcessor`、框架里装的是 HMM 系 processor + 空间模型 handler。判据是 `<ime>` 下的 processor / `<motion_event_handler>` / `value="hmm"`。**条件性边界**：`:48`/`:57` 位于 `:36` `<if enable_korean_composition_mode="true">` 的 `<else>`（`:43-63`）分支内，`true` 分支只给 `value="SINGLE_VOWEL"`，故不能写成「韩文 IME 无条件装 HMM」（见 `04_excerpts/07_handler_assembly.md` 片段 5d-2）。

> **最终修订（取代此前所有中间表述）**：早期说「语言无关的公共输入层，两套解码器都拿到同一种带权候选」，中间改成「1 个共享 Java 几何前端 + 2 条消费路径 + 3 条源码树」，两者都不够准确。最终结论：**两条从事件处理器层就互不相交的路径**——HMM 系 IME 的 `ohe.b[] + ohe.g[]` 多候选与分数只在自己的 handler 栈里产生并经 `ScoredInput[]` 进 HMM native；拉丁 Delight5 的 `gbk.java:42` 只取 `ohe.b[0]` 主按键、`ohe.m/n` 坐标与 `ohe.t` 采样点，Java 的 `float[] ohe.g` 不出现在该桥接路径，native 自己重算 key correction。详见 §2 与 `02_spatial_correction.md`。

## 2. 输入通道：两条按 IME 静态装配、互不相交的路径 [观察]

```
【框架 XML 决定装配哪条路径，从第一行就分叉】

路径 A  HMM 系 IME（带 <extra_values value="hmm"/>：中文全拼/双拼/注音/笔画/五笔/
        仓颉/速成/粤拼/耶鲁、韩文、日文 Mozc 框架）
  SoftKeyboardView（键矩形/中心，tjz.java）
    └─ SpatialModelMotionEventHandler（qif/qhy 各向异性二维高斯）
       + PinyinGestureHandler / PinyinKeyboardLayoutHandler（zh-CN，手势开关门控）
    └─ ohe : b=qbc[] 多候选、g=float[] 等长分数、m/n/o/p 坐标、t=qcp[] 采样点
    └─ AbstractHmmChineseDecodeProcessor.W() → hip.L() → ScoredInput[] → nativeAppend()
    └─ i18n/input/engine/hmm/internal/decoder/touch_spatial_decoder.cc
       → token trie + static dictionary + n-gram LM → Viterbi lattice

路径 B  拉丁 Delight5（英文 US 等；0x7f170158 → 0x7f1707eb → 0x7f170493 链）
  SoftKeyboardView
    └─ .libs.latin5.handler.{LatinMotionEventHandler, LatinPreemptiveDecodeHandler,
         LatinKeyboardLayoutHandler}   ← 无 SpatialModelMotionEventHandler
    └─ ohe：单主按键 + 坐标 + qcp[]（无多候选分数）
    └─ defpackage/gbk.b(ohe): ohe.b[0] + (x,y) + qcp[] → proto yyv / yuj
    └─ Decoder.decodeNative(byte[])
       → inputmethod/keyboard/decoder/runtime5/keycorrection/* 自己重算邻近键

  ↓ 各自候选生成/重打分 → 自动纠错触发与排序（literal 保底 + 优势阈值）→ 候选条
```

> **同一 IME 内也会换 handler 栈**：wubi HMM 框架 `0x7f1704ce` 同时 include `0x7f1707f2`（HMM 主键盘，装 SpatialModel）与 `0x7f170854`（内嵌 ASCII 子键盘，用 Latin5 handler）。所以「两套栈」不只是 IME 之间的区分。

- `defpackage/ohe.java:20-36` 定义字段，`:171-174` 的 `q(float,float)` 设置 `m/n`。
- `com/google/android/libraries/inputmethod/motioneventhandler/SpatialModelMotionEventHandler.java:194` `oheVarB.b = qbcVarArr`、`:206` `oheVarB.g = fArr`、`:207` `i()` 等长校验 —— **`ohe.g` 的唯一赋值点，且只存在于路径 A**。
- `defpackage/qbc.java`：键动作，`c=keyCode`、`d=intention(DECODE/COMMIT/...)`、`e=data(字符)`；`defpackage/qbb.java`：`DECODE / COMMIT / D / C` 四种 intention，空间模型只处理 `DECODE` 键。
- IME 定义与框架链：`0x7f170448.xml:41` / `0x7f17044a.xml:49` / `0x7f17044d.xml:48`（中文，均带 `value="hmm"`）、`0x7f17044a.xml:32`（`<merge def="0x7f170903"/>` 拼音框架）、`0x7f170242.xml:48,57`（韩文 HMM）、`0x7f170158.xml → 0x7f1707eb.xml:9 → 0x7f170493.xml`（英文 US，Latin5 handler 栈）。
- **handler 实例化门控 [观察]**：`defpackage/pmm.java:247-264` 的 `l()` 读 `MotionEventHandlerInfo.b`（preference key）与 `.c`（`reverse_preference`），`:251-252` 无 `preference_key` 时 `zAm = true`（无条件启用），否则 `qvtVar.am(str,false,false)` 后按 `.c` 取反，`:264` 写入 `this.t[i]`；`:176-181` `i(int)` 在 `!t[i]` 时跳过该 handler（完整方法到 `:214`）。`defpackage/qcj.java:103-115` 解析 XML 三个属性；`defpackage/euv.java:3826-3827` 注册 `SpatialModelMotionEventHandler` 的两种类名写法。逐字摘录见 `04_excerpts/07_handler_assembly.md`。
- **自动纠错主开关的作用范围（最终核验）[观察]**：全库 `grep -rl '0x7f140a1d' res/xml/` 只命中 `0x7f170ec0.xml`、`setting_auto_correction.xml`、`setting_correction.xml`。`0x7f170ec0.xml:12` 带 `JapaneseKeyboardLayoutHandler`，引用它的 8 个 XML 均含 `Japanese` —— 这是**日文 Mozc 框架片段**。所以 handler 层的自动纠错门控**只作用于日文 Mozc 框架链**：中文拼音框架 `0x7f170903.xml:7` 的空间模型处理器无 `preference_key`（按 `pmm.l()` 的 `str == null → zAm = true` 始终启用）；拉丁 Delight5 根本不装配该处理器。既不能写成「Java 多候选分数仅在自动纠错开启时产生」，也不能推广到拉丁侧。

### 2.1 两个互补层次：三条源码树 + 两类消费路径 + 多套 JNI 入口

**「三条源码树」与「两条路径」不矛盾，是不同层次的描述，两者都要保留。**

层次一 —— **同一个 `libintegrated_shared_object.so` 内的 native 源码目录**（`01_inventory/native_strings.txt` 实测路径数）：

| 源码树 | 路径 | 命中数 | 说明 |
|---|---|---|---|
| ① HMM 引擎 | `i18n/input/engine/hmm/**` | 89 | 中文拼音/注音/韩文等 |
| ② 旧 AOSP LatinIME 残留 | `third_party/android/latinime/**` | 4 | 工具类残留（`mmapped_buffer.cpp` 等） |
| ③ Delight5 解码器 | `inputmethod/keyboard/decoder/**`（含 `runtime5` / `tnt` / `fst` / `dual`） | 388 | 拉丁系主力 |

旁支：`i18n/input/engine/delight3/`（8）、`third_party/mozc/`（85，日文）、`i18n/input/engine/gesture/`、`ondevicesmallllm/PostProcessor`。

层次二 —— **Java → native 的消费链**（按 IME 静态装配、互不相交，见 §2）：

| 路径 | JNI 载荷 | 入口 |
|---|---|---|
| A. HMM 系 | `ScoredInput[]` | `HmmEngineInterfaceImpl.nativeAppend / nativeAddInputEdge / nativeBulkInputTouchData / nativeSetKeyboardLayout` |
| B. Delight5 | protobuf `byte[]` | `Decoder.decodeNative / performKeyCorrectionNative / getSpatialModelVersionNative`（80+ 个 native 方法由 `JNI_OnLoad` 动态注册） |

`SpatialModelMotionEventHandler`（`defpackage/{qif,qhy,tjz,kbu}.java`）是**路径 A 的 Java 框架层事件生产者**，不属于上面的 native 源码树。`ifb.java` 里 `kc_keycenter_*` / `key_gaussian_*` / `spatial_kernel_param` 属于树 ③ 的 Phenotype 参数，与这套 Java 硬编码常量互不覆盖。另有一条**与 native 布局接口并列的布局通道**：`AbstractKeyboardLayoutHandler.b()`（`:31-137`）把 `tjz` 几何 + `DisplayMetrics` 打包成 protobuf `ysc`，经 `qbc(-10044, ...)` 用 `ohe.w=1` 走普通输入事件派发（详见 `02_spatial_correction.md` §3.7）。

> **最终架构结论（Q7 装配层面已闭环）**：`SpatialModelMotionEventHandler` 只装配在 HMM 系 IME，**拉丁 Delight5 全键盘不装配**；`ohe.g` 的多候选分数不是「共享后被两条路径分别消费」，而是只在路径 A 产生。 VoiceKey 移植只需实现路径 A 的「点击 → 带权字符数组」前端 + 拼音（全拼/双拼）解码器，**不需要**复制 Delight5 的 native 空间模型 / TFLite ranker。剩余 [未知] 仅为：各 XML `<if>` 条件的运行时组合、布局 XML 原始资源名、stripped native 内部实现。

## 3. A 栈：中文 HMM 引擎的分层

```
libs/pinyin/HmmPinyinQwertyDecodeProcessor        全拼 QWERTY
libs/pinyin/HmmPinyinT9DecodeProcessor           九宫格 T9
libs/pinyin/HmmStrokeDecodeProcessor / HmmWubiDecodeProcessor   笔画 / 五笔
libs/zhuyin/*  libs/korean/*                    注音 / 韩文
        ↓ 继承
libs/chinese/ime/hmm/AbstractHmmChineseDecodeProcessor   输入事件→带权输入、候选管理
        ↓ 继承
libs/hmm/AbstractHmmDecodeProcessor / AbstractHmmIme
        ↓
libs/hmm/HmmEngineInterfaceImpl   ← JNI 边界（nativeAppend / nativeAddInputEdge / ...）
        ↓
i18n/input/engine/hmm/android/jni/hmm_decoder.cc
        ↓
internal/decoder/   touch_spatial_decoder / bfs_token_decoder / bfs_dictionary_state_decoder
                    ngram_viterbi_decoder_delegate / lstm_viterbi_decoder_delegate
                    token_decoder / state_decoder / prediction_candidate_list
internal/corrector/ pinyin_correction_model / latin_correction_model / auto_corrector
internal/storage/   da_trie / darts_clone_trie / marisa / louds_ngram_model_reader
                    static_dictionary / mutable_dictionary / user_dictionary
                    token_dictionary_manager / token_expander_manager
lib/lattice/        lattice_best_path_*_recorder
```

配置由 `defpackage/ixj.java`（`PinyinHmmEngineFactory`）与 `defpackage/ixk.java`（手势解码设置）通过 protobuf 设置 scheme 下发：

- 引擎 ID：`zh-t-i0-pinyin-x-f0-delight`（全拼 QWERTY）、`zh-t-i0-pinyin-x-l0-t9key`、`zh-t-i0-handwriting`、`zh-t-i0-stroke`、`zh-t-i0-wubi`（`ixj.java:35`）
- 设置 scheme：`pinyin_qwerty_setting_scheme` 等（`ixj.java:36`）
- 数据 scheme：`system_optional_dict_3_3`、`contacts_dict_3_3`、`user_dict_3_3`、`shortcuts_dict_3_3`（`ixj.java:37-38`）

## 4. B 栈：Delight5 拉丁解码器（仅作对照）

```
libs/latin5/LatinIme.java                       IME 主逻辑
com.google.android.keyboard.client.delight5.Decoder   JNI 包装（80+ native 方法）
libs/delight5/Delight5Facilitator.java         生命周期、语言模型/superpack 装载
        ↓
inputmethod/keyboard/decoder/
   runtime5/keycorrection/   key-correction-manager / -spatial-model /
                             -tflite-smartkeys-model / -tflite-triggering-model /
                             variable-keysize-gaussian-estimator
   fst/                      two-stage-decoder / spatial-model-features /
                             fst-literal-finder / result-word-generator
   lm/triemap/               louds-ngram-trie / triemap-lexicon
   autocorrection/trigger/   heuristic / ranked / neural / gbm / federated trigger
   autocorrection/rank/      lr / federated / neural rank predictor
   featurepool/              66 个特征生产者
   spelling/generator/       拼写候选生成
   nebulae/                  FST 神经搜索空间 / 候选物化
```

`Decoder.java` 的关键 native 方法（[观察]）：`decodeNative(byte[])`、`onKeyPressNative`、`performKeyCorrectionNative`、`getSpatialModelVersionNative`、`setKeyboardLayoutNative`、`loadLanguageModelNative`、`createOrResetDecoderNative`。所有跨 JNI 载荷都是 **protobuf 字节数组**。

## 5. 数据通道 [观察 + 推断]

- `assets/phenotype/*.binarypb` → Phenotype 服务端实验开关（`defpackage/ifb.java` 里 238 个 `okf.*(name, default)`）。
- `Delight5Facilitator.java:345-347` 注册 4 个 MDD 数据包组：`delight` / `bundled_delight` / `delight_overrides` / `delight_apps`；`:373` 里 `bundled_delight` 版本 `2026092900`。
- `defpackage/ibg.java`：`key_correction_tflite_model_superpacks_manifest_url` / `_version` → TFLite 纠错模型也是 superpack 下发。
- `res/Kta.json`：890 条拉丁系词典包元数据（无 `zh-CN`）。
- `libs/hmm/DataManagerImpl`：`nativeEnrollDataFile` / `nativeEnrollMutableDictFd` / `nativeEnrollEmptyMutableDict`，数据由外部文件描述符注册进 native（`ixj.java:56-83` 的 `pref_key_post_process_table_file` / `pref_key_new_words_file` 是示例）。

> **[推断]** 中文词库 / 语言模型同样通过 MDD 下发，APK 内不含完整数据；`res/iZX.dict`（XZ → `iZX.dict.dec` 9.26 MB）是内置的**联邦学习自动纠错 trigger/rank 模型的特征 schema 与领域配置包**（含 `literal_candidate_*` / `top_candidate_*` 成对特征、`federated`、领域白名单），**不是拼音词库、不是 LM 本体**。移植时必须使用自有词库（VoiceKey 已有 rime-ice 雾凇拼音），不能依赖 GBoard 数据。见 `03_decoder_and_ranking.md`。

## 6. 移植边界（给第二阶段）

需要复刻的只有：

1. 路径 A 专属的几何前端：`点击坐标 + 键盘几何 → [(字符, log 似然)]`（`qif.java` / `qhy.java` 的 Java 公式，见 `02_spatial_correction.md` §3）—— GBoard 里它只挂在 HMM 系 IME 上，VoiceKey 全拼/双拼正好属于这一系
2. A 栈的解码核心：`带权输入 → 拼音 token → 词典 trie → n-gram LM → Viterbi/lattice 最优路径 → 候选`
3. token 字典的双拼变体（见 `05_shuangpin.md`）
4. 自动纠错决策：保留 literal 候选 + 独立触发判定 + 优势阈值（见 `03_decoder_and_ranking.md`）

明确不需要：树 ③ 的 Delight5 key correction / TFLite smartkeys / 联邦 ranker、TNT、Mozc、语音解码、神经网络 LM、emoji/表情、端侧 LLM、Phenotype 实验框架。具体接口草案见 `09_port_to_ios.md`。
