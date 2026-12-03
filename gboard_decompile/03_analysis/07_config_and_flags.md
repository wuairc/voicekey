# 配置开关与参数清单

## 1. 三类配置 [观察]

| 类别 | 载体 | 例子 |
|---|---|---|
| **用户设置** | `SharedPreferences`，key 是字符串资源 | `pinyin_scheme`、`fuzzy_pinyin*`、`pref_key_auto_correction`、`enable_gesture_input` |
| **服务端实验（Phenotype）** | `defpackage/okf.java` 的 `okf.a/b/c/e/h(name, default)`；元数据在 `assets/phenotype/*.binarypb` | `spatial_kernel_param`、`enable_two_stage_decoder`、`enable_tflite_smartkeys_model` |
| **资源常量** | `res/values/{bools,arrays,fractions,strings}.xml` | `fractions.xml`（全库唯一、无 `values-*` 覆盖）4 值 `0x7f0a0000=0.4` / `0x7f0a0001=0.6` / `0x7f0a0002=0.1` / `0x7f0a0003=0%`，仅 `0x7f0a0003` 被 Java 读取（空间分数余量阈值，默认 0 走 else 分支全收邻近键）、6 个双拼方案数组 |

`okf` 的类型（`defpackage/okf.java:14-45`）：`a`=boolean、`b`=double、`c`=long、`e`=String、`h`=protobuf bytes。

> `0x7f0a0003` 的代码链：`SpatialModelMotionEventHandler.java:36`（`getFraction`）→ `:143` 排序 → `:145 if (f3 > 0.0f)` → `:146` 主候选分数 `− f3` → `:151` 低于阈值即停止 → 默认 `0%` 走 else（`:157-163`）全收所有邻近键。详见 §5。

> ⚠️ **[推断] APK 里读到的是「默认值」**。大量 flag 默认 `false`/`0.0`，但 Phenotype 服务端会按版本、地区、实验组下发覆盖值；不能据此断言某功能在真机上关闭。`delight_overrides` / `delight_apps` 就是覆盖通道。

## 2. `defpackage/ifb.java`（Delight5 解码器 flag 集中定义）

`01_inventory/delight5_flags.tsv` 收录该文件 238 个 flag（107 boolean / 60 double / 46 long / 9 string / 16 proto）。与本次移植最相关的分组：

### 2.1 空间模型 / 高斯参数

```
spatial_kernel_param                         = 4.0        ← 空间分数核参数
language_kernel_param                        = 0.33       ← 语言模型核参数
key_gaussian_width_multiplier                = 1.0
key_gaussian_height_multiplier               = 1.0
tap_key_error_sigma / _mean / _var           = 0.0
gesture_key_error_sigma                     = 0.0
key_error_sigma_weight_adaptive_params       (proto)
override_spatial_score_scale                 = 1.0
default_sample_distance_in_key_widths       = 0.05
normalize_key_distance                      = false
wide_key_center                             = false
spatial_kernel_param / language_kernel_param  ← 两个核，说明空间分数与 LM 分数是分别加权再融合 [推断]
```

对应的 Java 层高斯参数（不在 Phenotype 里，是硬编码，见 `qif.java`）：`0.0075` / `0.0108` / `1.68` / `1.33` / `1.5`，邻居半径系数 `1.44`。

### 2.2 key correction / 触发

```
enable_tflite_smartkeys_model                 (boolean)
enable_triggering_model                      (boolean)
enable_tflite_triggering_model_on_all_keys / _on_function / _on_latin
enable_pk_auto_correction_trigger_predictor  = false
enable_post_correction_trigger_predictor     = false
enable_separate_kct / enable_flexible_category_kct
enable_load_key_correction_model_from_klp    = false
key_correction_speed_limit_millis           = 0
num_of_first_key_correction_predictions     = 0
kc_trigger_threshold / kc_common_key_trigger_threshold / kc_spacebar_trigger_threshold = 0.0
triggering_model_threshold                  = 0.0
kc_threshold_sample_size / ac_threshold_sample_size = 0
key_correction_ignore_fraction               = 0.8
key_correction_adaptation_params             (proto)
tap_spatial_rescore_params                   (proto)
key_disabled_for_kc                          (proto)
```

### 2.3 自动纠错 / 字面候选保护

```
enable_revert_auto_correct_on_pk            = true     ← 物理键盘可撤回自动纠错
reject_nontrivial_postcorrections           = true     ← 拒绝「非平凡」纠错
support_reject_post_correction              = true
suppress_apostrophe_correction              = true
suppress_hyphen_correction                  = false
always_populate_literal_candidate          = false
populate_score_for_unmatched_literal_candidate = false
add_literal_hypothesis_for_post_correction = false
use_unigram_scores_for_post_correction_literal = false
apply_early_literal_sentence_piece_lm_predictions = false
always_post_correct                        = false
ignore_post_correction_for_single_letter_word = false
non_literal_penalty_mode                    = 0
postcorrect_autocorrections_score_boost    = 0.0
autocorrection_disabled_candidate_type_bitmask = 8200   ← 禁止自动纠错的候选类型位掩码
auto_correction_p13n_params                 (proto)
backspace_correction_params                 (proto)
```

### 2.4 阈值 / 优势约束

```
dominate_threshold_for_advantage_over_other_candidates   (native 字符串，值未在 APK 出现)
dominate_threshold_for_single_word_completions / _predictions
post_correction_min_improvement_for_nontrivial  = 1.0
post_correction_min_lm_score_improvement       = 100.0
post_correction_language_score_threshold_offset / _slope = -100.0
post_correction_spatial_score_threshold_offset / _slope = -100.0
trivial_post_correction_language_score_threshold_offset / _slope = -100.0
threshold_for_candidates_from_user_history     = -2.0
literals_start_penalty_in_email_input_box     = 3.0
lattice_literals_start_penalty_in_email_input_box = 6.0
adaptive_language_switching_cost_max          = 8.0
ngram_language_switching_oov_word_score       = -15.0
default_lm_score_for_tap_key                  = 2.06E-9
default_lm_score_for_{comma,dot,emoji,globe}_key = -1.0
```

> `post_correction_min_lm_score_improvement = 100.0` 与 `reject_nontrivial_postcorrections = true` 一起读，说明「纠错候选必须比字面输入有显著 LM 优势才被采纳」——正是避免「正常按钮被挤到后面」的核心约束 [推断]。

### 2.5 解码器形态

```
decoder_is_tnt                    (boolean)
enable_two_stage_decoder          (boolean)
enable_nss_rescoring              (boolean)
enable_neural_otf_rescoring       (boolean)
disable_auxiliary_neural_decoder  (boolean)
enable_tnt_continuous_decoding    (boolean)
```

## 3. 中文拼音相关设置（用户可见）[观察]

全部来自 `res/values/strings.xml`，用 `01_inventory/resource_id_map.tsv` 反查：

| key | 值 / 说明 |
|---|---|
| `pinyin_scheme` (`0x7f140a4e`) | `quanpin` / `shuangpin_abc` / `shuangpin_flypy` / `shuangpin_jiajia` / `shuangpin_ms` / `shuangpin_ziguang` / `shuangpin_ziranma` |
| `fuzzy_pinyin` (`0x7f14098b`) | 总开关 |
| `fuzzy_pinyin_{z_zh,c_ch,s_sh,an_ang,en_eng,in_ing,l_n,f_h,r_l,k_g,ian_iang,uan_uang}` | 12 项独立开关 |
| `chinese_english_mixed_input` (`0x7f14090b`) | 中英混输 |
| `chinese_digits_mixed_input` (`0x7f14090a`) | 中文数字混输 |
| `enable_number_row` (`0x7f14095d`) | 数字行 |
| `enable_gesture_input` (`0x7f14094e`) | 滑行输入（同时门控 `PinyinGestureHandler` / `PinyinKeyboardLayoutHandler`） |
| `pref_key_new_words_file` / `pref_key_post_process_table_file` | 外部数据文件（debug/实验） |
| `pref_key_debug_chinese_shuangpin_state` | 双拼状态 debug |

其它相关：`SHUANGPIN_MS_ZIGUANG = 9007199254740992L`（`defpackage/qce.java:94`，内部位标志，非用户设置）。

## 4. 自动纠错相关设置 [观察]

`res/xml/setting_auto_correction.xml`（文件名未混淆）+ `AutoCorrectionSettingsFragment.java`：

```
pref_key_auto_correction                             主开关
pref_key_auto_correction_levels_auto_correction
pref_key_latin_auto_correction_levels
pref_key_auto_correction_levels_words_and_sentences   句子级纠错级别
pref_key_pk_auto_correction                          物理键盘
Auto-correction levels / Auto-correct words only / Auto-correct words and sentences
Allow fast typing to trigger more aggressive sentence-level correction
  (0x7f140b9c)                                      ← 与「快速输入」直接相关
Manage sentence-level auto-correction (0x7f14078b)
pref_key_post_correction_trigger_times / _undo_or_edit_times / _undo_times
Undo auto-correct on backspace / Tap highlighted text to undo auto-correction
pref_key_clear_all_corrected_words
```

`defpackage/fzt.java` 还有 `enable_pk_auto_correction_locales`（默认 `"en-US"`）与 `enable_key_correction_debug_visualizer`。

> **[观察] 没有发现 `pref_key_auto_correction_threshold` 之类的数值阈值设置**；细粒度阈值由 Phenotype flag、TFLite trigger/rank 模型和 `ACTThresholdProcessor` / `KcThresholdProcessor` 个性化决定。

### 4.1 主开关只在日文 Mozc 框架链上做 handler 级门控 [观察]

`res/xml/_0_resource_name_obfuscated_res_0x7f170ec0.xml:3-10` 是 `<framework>` 顶层片段（**无 `<keyboard>`**），其中 `BasicMotionEventHandler`（`:4-6`，`reverse_preference="true"`）与 `SpatialModelMotionEventHandler`（`:7-10`，`reverse_preference="false"`）都由 `0x7f140a1d = pref_key_auto_correction` 门控；`AutoCorrectionSettingsFragment.java` 注册的也是同一个键。含义：**仅在引用该片段的框架里**，关掉自动纠错会在 Java 事件层退回单键事件、不再产生 `ohe.b[]/ohe.g[]`。这是框架级 handler 互斥切换（`pmm.java:247-264` / `:176-181`），不是跨层单一开关，也不能据此推断 native 决策层受同一开关控制。

**边界（必须随结论转述）**：`0x7f170ec0.xml:12` 带 `JapaneseKeyboardLayoutHandler`；该片段只被 `0x7f1706e6` / `0x7f1706e7` / `0x7f1706e8` / `0x7f1706e9` / `0x7f1706eb` / `0x7f1706ec` / `0x7f1706ed` / `0x7f1706ee` 这 8 个**日文布局 XML** 以 `<include>` 引用（实测共 9 处 `<include>`，`0x7f1706ee` 含 2 处），**不是全局共享框架**；全库另外 7 个直接声明 `SpatialModelMotionEventHandler` 的框架（`0x7f1704c7/04cf/0712/0713/07f2/07f3/0903`）都不 include 它，且均为不带 `preference_key` 的裸声明，`0x7f170903.xml:7` 的 zh-CN 拼音处理器亦然。代码依据：`pmm.java:251-252` 无 key 即 `zAm=true` 无条件实例化。全库 `grep -rl '0x7f140a1d' res/xml/` 只命中 `0x7f170ec0.xml` / `setting_auto_correction.xml` / `setting_correction.xml`。所以正确表述是「**`ohe.b[]/ohe.g[]` 仅在 HMM 系 IME 产生，其中仅日文 Mozc 链额外受 `pref_key_auto_correction` 门控**；zh-CN 拼音链无条件产生、与开关无关；拉丁 Delight5 不装配该 handler」，**不能**写成「Java 侧多候选分数仅在自动纠错开启时产生」或「仅在 HMM 系 IME 且自动纠错开启时产生」（两版均已作废）。交叉引用 `02_spatial_correction.md` §3.1、`03_decoder_and_ranking.md` §5 与 `08_evidence_ledger.md` E14/E17。

### 4.2 手势 / 滑行相关偏好键（资源名混淆反查结果）[观察]

`res/xml/setting_gesture.xml` 共 4 个键，均已通过 `01_inventory/resource_id_map.tsv` 与 `res/values/strings.xml` 反查：`0x7f14094e = enable_gesture_input`（`strings.xml:2093`）、`0x7f140999 = pref_gesture_preview_trail`（`:2168`）、`0x7f14096a = enable_scrub_delete`（`:2121`）、`0x7f14096b = enable_scrub_move`（`:2122`）。它们是与 `SpatialModelMotionEventHandler` 同处 `body` 视图的兄弟处理器（`PinyinGestureHandler` / `ZhuyinGestureHandler` / `ScrubDeleteMotionEventHandler` / `TriggerFreeCursorMotionEventHandler`）的门控键，说明**框架 XML 里的处理器装配是条件化的**。至此 `setting_gesture.xml` 的 4 键不再列为「未反查 / 未映射」未解决项。

> **[未知]** 引用 `SpatialModelMotionEventHandler` 的 8 个布局 XML，其**原始资源名仍不可还原**（资源名已混淆，只能按资源 ID 如 `0x7f170903` / `0x7f170ec0` 检索），不要虚构文件名。

## 5. 资源常量

| 资源 | 值 | 作用 |
|---|---|---|
| `0x7f0a0000` / `0x7f0a0001` / `0x7f0a0002` (`fractions.xml`) | `0.4` / `0.6` / `0.1` | Grep 全 Java 源码未命中，无代码读取 |
| `0x7f0a0003` (`fractions.xml`) | `0%` | `SpatialModelMotionEventHandler.h`：邻近键分数余量阈值，默认 0 → 不裁剪 |
| `0x7f03003d` / `0x7f030054` (`arrays.xml`) | 7 项 | 拼音方案显示名 / 值 |
| 高斯系数 | `0.0075 / 0.0108 / 1.68 / 1.33 / 1.5 / 1.44` | `defpackage/qif.java:b()` 硬编码 |

`02_decompile/resources/resources/res/values/fractions.xml` 是**全库唯一一份**（无 `values-*` 覆盖），共 4 个值（`0x7f0a0000=0.4` / `0x7f0a0001=0.6` / `0x7f0a0002=0.1` / `0x7f0a0003=0%`）。Grep 全 Java 源码确认**只有 `0x7f0a0003` 被代码读取**，读取链在 `SpatialModelMotionEventHandler.java`：`:36` 构造时 `getFraction(...)`、`:143` 邻近键按分数排序、`:145 if (f3 > 0.0f)`、`:146` 主候选分数 `− f3`、`:151` 低于阈值即停止加入；默认 `0%` 走 else 分支（`:157-163`）全收所有邻近键。这是 [观察] 级、**资源层（非 Phenotype、非 preference）的「邻近键过滤激进度」开关，默认关闭过滤**，作用于几何输入层而非 ranker；交叉引用 `02_spatial_correction.md`、`03_decoder_and_ranking.md` §5.1。

> **修正**：`bools.xml` / `integers.xml` 因资源名混淆仍不可读，但 `fractions.xml` 已定位 **1 个可读且被代码引用的纠错激进度开关**（`0x7f0a0003`）。

## 6. 移植时建议保留的可调参数（第二阶段）

```
keyGaussianXCoeff   = 0.0075      keyGaussianYCoeff   = 0.0108
keyGaussianXFloor   = 1.68        keyGaussianYFloor   = 1.33
keySizeScale        = 1.5         neighborRadius2     = 1.44
scoreMargin         = 0.0         （默认全保留；来源 res/values/fractions.xml:0x7f0a0003 = 0%）
literalKeepWeight   = ?           （需行为标定）
nearbySubCost       = ?           （相邻键替换代价，需行为标定）
generalSubCost      = ?           （一般替换代价）
omission/insertion/transpositionCost = ?
autoCorrectLMAdvantageThreshold   = ?
```

> 只有前 6 个能从 APK 直接确定；后面几个 GBoard 用模型/服务端参数，移植时必须自己通过行为实验标定 [未知]。
