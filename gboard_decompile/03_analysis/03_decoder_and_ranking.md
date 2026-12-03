# 候选生成、打分排序与自动纠错决策

> 这一章直接针对用户的问题：「改进纠错后，有些正常的按钮反而排在后面」。GBoard 的做法是**把「用户原样输入」保留为独立候选（literal candidate），再用一个专门的触发/排序模型决定要不要替换**，而不是把所有候选混在一起按分数取第一名。

## 1. 候选结果的数据结构 [观察]

| 类 / 字符串 | 证据 | 说明 |
|---|---|---|
| `yyd` | `libs/delight5/Delight5Facilitator.java:305` 回调 `List<nyd>`；`yyd.class` 被注册 | 解码结果 proto |
| `yzl` (建议条) | `yzl.a.n`；`com/google/android/apps/inputmethod/libs/nga/impl/...` | 建议条相关 |
| `SuggestedWordInfo` | `02_decompile/java/sources/.../defpackage/fbt.java:8` `mAutoCorrectionNotice`、`:4` `SuggestedWords`、`:5` `getWord()`、`SuggestedWordInfo.KIND_*` | 经典 LatinIME 候选结构仍在 |
| `SuggestedWords` | `defpackage/fbt.java:43` `mTypedWord`、`:8` `mAutoCorrectionNotice`、`:11` `isEmpty()`、`:12` `getWord()` | 候选列表容器，含「用户实际打出的词」 |
| `SuggestedWordInfo.KIND_*` | `defpackage/fbt.java:33` + `native_strings.txt` 中 `SuggestionRule`, `SuggestedWords` | 候选类型枚举 |
| `ywm.g()` | `suggestion_strip/suggestionbar/...` | 候选来源 |
| `native_strings.txt` | `decoder_state_auto_correction_literal_candidate`、`..._top_candidate`、`..._top_candidate_type`、`..._top_candidate_is_completion`、`..._decision`、`..._commit_text` | native 里明确区分「字面候选」与「最佳候选」，并记录最终 decision |

**[推断]** 候选至少携带：词文本、总分、来源类型（词典 / 补全 / 预测 / 用户历史 / 联系人 / 动态 LM）、是否自动纠错候选、是否被高亮。`SuggestedWords.mTypedWord` 是「用户原样输入」的保底位。

## 2. 打分/排序的多阶段结构 [观察 + 推断]

native 源码路径（`01_inventory/native_decoder_sources.txt`）显示这是一条流水线：

```
① 输入展开     inputprocess/* , runtime5/keycorrection/* , touch_spatial_decoder.cc
② 候选生成     fst/* , spelling/generator/* , neural_search_space/* , dual/*
③ 词典/LM 解码 lm/triemap/louds-ngram-trie.cc , fst/two-stage-decoder.cc ,
                nebulae/* , neural_decoder/*
④ 重打分       fst/multi-dynamic-rescoring-lm.cc , fst/dynamic-words-fst.h ,
                fst/compound-next-word-predictor.cc , decoder/dual/tflite_model.cc ,
                decoder/neural_decoder/multi_ctx_nsm.cc ,
                decoder/neural_decoder/neural_keyboard_decoder_models.cc
⑤ 特征/排序    featurepool/impls/*（66 个）, autocorrection/rank/* , gbm/*
⑥ 物化输出     fst/result-word-generator.cc , nebulae/nativematerializer/*
```

- **`two-stage-decoder.cc`** [推断]：第一阶段用主 LM 在 FST 上产生候选（快、宽松），第二阶段对 top-K 做重打分（动态 LM / 神经 LM / 用户历史 / 上下文特征），再定最终顺序。对应开关 `enable_two_stage_decoder`（`ifb.java`）。
- **特征生产者**（`featurepool/impls/`）[观察]：`candidate-list-feature-producer.cc`、`decoder-state-feature-producer.cc`、`main-lm-feature-producer.h`、`scores-delta-feature-producer.cc`、`word-form-feature-producer.h`、`spatial-distance-feature-producer.cc`（v3/v4）、`key-correction-feature-producer.cc`（v2）、`edit-distance-v2-feature-producer.cc`、`top-k-candidates-edit-distance-v3-feature-producer.cc`。
- **重打分模型** [观察]：`autocorrection/rank/impls/lr-rank-predictor.cc`、`federated-rank-predictor.cc`、`neural-rank-model.cc`、`rank-predictor-factory.cc`；`FPN8keyboard14autocorrection22RankPredictorInterfaceEPKNS0_26RankPredictorConfigurationEE`。
- **内置排序模型** [观察]：`res/iZX.dict` 解压后是 `TFL3`（TFLite）+ 一组特征名（见 `01_inventory/assets_inventory.md`），其中 `literal_candidate_*` 与 `top_candidate_*` 成对出现，正是「字面输入 vs 最佳纠错候选」的二分类/排序输入。

### 2.1 `res/iZX.dict` 的定性（增量核验）[观察 + 推断]

- **文件** [观察]：`00_artifact/base_extracted/res/iZX.dict` 为 6,190,448 字节 XZ 压缩包，解压产物 `res/iZX.dict.dec` 为 9,264,824 字节。
- **`strings -n 6` 命中** [观察]：14 个 FeatureProducer 名（`CandidateScores` / `CandidateText` / `SpatialDistance` / `LanguageModelType` / `EditDistanceV2` / `KeyboardLayout` / `OovNum` / `CaseCorrection` / `TouchPointsDistance` / `CharNum` / `DynamicLm` / `Domain` / `CharSequence` / `CandidateType`），约 50 个特征名——`literal_candidate_*` 与 `top_candidate_*` 成对：`score`、`lm_score`、`sm_score`、`main_lm_score`、`text_length`、`distance_num/mean/stddev`、`is_in_user_history` / `is_in_personal_dict` / `is_in_contacts` / `is_in_dynamic_lms`、`lm_mask`、`oov_num`、`char_num`、`ngram_count_in_user_history`、`base_chars`；另有 `top_candidate_type`、`edit_distance_v2` 及 `omission/insertion/transposition/nearby_substitution/general_substitution_num_v2`、`user_history_stats_*`、`domain_id`、`touch_points_distance_mean/stddev`、`is_case_correction`、`most_common_key_width/height`。同批还命中字面 `federated`、`chat_DOMAIN` / `search_DOMAIN`、app 包名与邮箱域名白名单（`com.whatsapp`、`com.facebook.orca`、`com.android.chrome`、`com.google.android.googlequicksearchbox:search`、`gmail.com`、`outlook.com`）、FST 字符串（`unweighted_split_compact_olabel_lookahead`、`split_compactor_standard_unweight_comp_tropical`）。
- **[推断] 归属**：**联邦学习（federated）自动纠错 trigger/rank 模型的特征 schema 与领域配置包**，对应 native 字符串 `autocorrection/trigger/impls/federated-trigger-predictor.cc`、`autocorrection/rank/impls/federated-rank-predictor.cc`、`FederatedTriggerPredictorParams`、`FederatedRankPredictorParams`；**不是拼音词典、不是 LM 本体、不是 Java 展示层结果**。
- **[观察] 交叉印证**：同一批 `literal_candidate_*` / `top_candidate_*` 特征名在 native 运行时字符串（`01_inventory/native_strings.txt` NS:3003/3004/3008/9489/9499/9500/1065/2003/7115/15593/22525）与这个离线配置包**两处独立出现** → 正式 schema，不是临时日志字段。

> **关键补强** [观察 + 推断]：配置包里还有 `literal_candidate_score` / `top_candidate_score` 两个**绝对分数字段**（此前 native 字符串只见到 `score_delta_top_sec`、`lm_score_delta`、`candidate_ranks`），配合 `native_strings.txt` NS:3765 `dominate_threshold_for_advantage_over_other_candidates`，正是「纠错候选分数 − 字面候选分数 > 阈值」的直接输入，把 §4 的字面保底链从特征层接到阈值判定层（交叉引用见 §4 第 4 点）。

## 3. 自动纠错如何触发（不是「分数最高就替换」）[观察]

| 证据 | 内容 |
|---|---|
| `native_correction_strings.txt` | `AutoCorrection.TriggeredByRule`、`AutoCorrection.RejectedByRule`、`decoder_state_auto_correction_decision`、`decoder_state_auto_correction_label`、`decoder_state_auto_correction_commit_text` |
| `inputmethod/keyboard/decoder/autocorrection/trigger/` | `heuristic-trigger-predictor.cc`、`ranked-trigger-predictor.cc`、`neural-trigger-model.cc`、`lazy-neural-trigger-model.cc`、`gbm-trigger-predictor.cc`、`federated-trigger-predictor.cc`、`fake-trigger-predictor.cc`、`tensorflow/lite/trigger_predict.cc`、`trigger-predictor-factory.cc` |
| `native_strings.txt` | `FPN8keyboard14autocorrection25TriggerPredictorInterfaceEPKNS0_29TriggerPredictorConfigurationENS_7decoder14autocorrection12LanguageModeEE`；`Invalid trigger predictor type %d: %s`；`N8keyboard14autocorrection34LanguageModeE`；`ACTThresholdProcessor`、`act_threshold_processor_params required`、`adjusted_threshold`、`Current threshold not included.`；`KcThresholdProcessor`；`userfeaturecache/processor/kc_threshold_processor.cc`；`p13n/threshold_evaluator.h` |
| `decoder/metrics_aggregation/event_plugins/` | `key_correction_plugin.cc`、`post_correction_v2_plugin.cc`、`function_key_ignore_correction_plugin.cc` |
| `defpackage/yuq.java:53` | `PERFORM_KEY_CORRECTION(49)` 作为独立 native 操作码 |
| `defpackage/fzt.java` | `enable_pk_auto_correction_locales` 默认 `"en-US"` |
| `defpackage/ifb.java` | `enable_pk_auto_correction_trigger_predictor=false`、`enable_post_correction_trigger_predictor=false`、`enable_triggering_model`、`enable_tflite_triggering_model_on_all_keys`、`autocorrection_disabled_candidate_type_bitmask=8200`、`kc_trigger_threshold=0.0`、`kc_common_key_trigger_threshold=0.0`、`kc_spacebar_trigger_threshold=0.0`、`triggering_model_threshold=0.0`、`ac_threshold_sample_size=0`、`kc_threshold_sample_size=0` |

**[推断]** 流程是：解码器产出候选 → `TriggerPredictor` 判断「当前是否允许自动纠错」（依据候选类型、上下文、键盘语言模式、用户历史统计）→ `RankPredictor` / 排序模型给「字面候选 vs 纠错候选」打分 → 只有超过阈值且候选类型不在 `autocorrection_disabled_candidate_type_bitmask` 里，才把纠错候选设为高亮/自动提交。阈值还可通过 `ACTThresholdProcessor` / `KcThresholdProcessor` 按用户个性化。

> **[推断] 成对特征在 native 侧生成**：`defpackage/gbk.java:41-42` 把 `ohe` 转 Delight5 proto `yyv` 时**只取主候选 `ohe.b[0]`**，而 `SpatialModelMotionEventHandler.java:194/206` 才把多候选 `ohe.b`（`qbc[]`）与 `ohe.g`（`float[]` 分数）写入事件；因此 `literal_candidate_*` / `top_candidate_*` 这类成对特征更可能在 native 解码器 / ranker 侧（`featurepool/impls/*`、`autocorrection/rank/*`）生成，而非 Java 层算好下发。**边界**：`gbk.b()` 只是其中一条转换路径，不能排除其它路径下发更多候选，故仍标 [推断]。

> **[观察] 没有发现经典的 `pref_key_auto_correction_threshold` / `auto_correction_threshold` 数值设置**。用户可调的是「自动纠错开关 / 纠错级别 / 是否允许快速输入触发更激进的句子级纠错」，细粒度阈值走 Phenotype 与个性化模型，不是 Settings 里的滑块。

## 4. 「正确输入被挤到后面」的防护机制 [观察]

这是移植时最值得照抄的部分：

1. **literal 候选一等公民**
   - `inputmethod/keyboard/decoder/fst/fst-literal-finder.cc` / `fst-literal-finder-utils.h`
   - `inputmethod/keyboard/decoder/spelling/generator/generator.h`（生成字面候选）
   - `inputmethod/keyboard/decoder/inputminer/` + `postcorrection/revision`（`RevisionSearchOptions` / `RevisionSearchState` / `autocorrection::Revision`）
   - `SuggestedWords.mTypedWord`、`decoder_state_auto_correction_literal_candidate`
2. **专门的开关族**（`defpackage/ifb.java`，默认值）：
   ```
   always_populate_literal_candidate = false
   populate_score_for_unmatched_literal_candidate = false
   add_literal_hypothesis_for_post_correction = false
   use_unigram_scores_for_post_correction_literal = false
   apply_early_literal_sentence_piece_lm_predictions = false
   non_literal_penalty_mode = 0
   postcorrect_autocorrections_score_boost = 0.0
   ```
3. **拒绝/回退机制**：
   ```
   reject_nontrivial_postcorrections = true
   support_reject_post_correction = true
   enable_revert_auto_correct_on_pk = true
   ignore_post_correction_for_single_letter_word = false
   suppress_apostrophe_correction = true
   always_populate_literal_candidate / literal candidate 独立打分
   AutoCorrection.RejectedByRule
   ```
   以及设置项：`pref_key_clear_all_corrected_words`、`Undo auto-correct on backspace`、`Tap highlighted text to undo auto-correction`。
4. **纠错幅度约束**（`native_correction_strings.txt`）：
   ```
   dominate_threshold_for_advantage_over_other_candidates
   dominate_threshold_for_single_word_completions
   dominate_threshold_for_single_word_predictions
   post_correction_min_improvement_for_nontrivial = 1.0
   post_correction_min_lm_score_improvement = 100.0
   edit_distance_between_raw_cooked
   edit_distance_between_raw_cooked_without_nearby_substitution
   edit_distance_ratio_between_raw_cooked_without_nearby_substitution
   nearby_substitution_num_v2 / general_substitution_num_v2
   omission_num_v2 / insertion_num_v2 / transposition_num_v2
   ```
   即：只有「纠错候选相对字面输入的优势足够大」才允许替换；且**相邻键替换单独计数**，不会被当成「拼写完全不对」而重罚。

   **交叉引用（§2.1）** [观察]：配置包 `res/iZX.dict` 中的 `literal_candidate_score` / `top_candidate_score` 两个绝对分数字段，正是上面 `dominate_threshold_for_advantage_over_other_candidates`（`native_strings.txt` NS:3765）阈值判定的直接输入——「纠错候选分数 − 字面候选分数 > 阈值」由此从特征层闭环到决策层。
5. **`res/iZX.dict` 的特征集**还显式包含 `literal_candidate_is_in_user_history / _is_in_personal_dict / _is_in_contacts / _is_in_dynamic_lms`、`literal_candidate_oov_num`、`top_candidate_oov_num` —— 如果用户打的字在个人词典/历史里出现过，模型会倾向于保留它。

> **[推断] 针对 VoiceKey 问题的处方**：不要只在「候选字符串相似度」上加纠错分；应当把「原样拼音串解码出的候选」固定保留在第一梯队，并用一个独立的「是否纠错」判定（考虑 LM 优势、相邻键替换次数、用户词频、候选类型）来决定是否把纠错候选提到它前面。

## 5. 用户可调设置 [观察]

`res/xml/setting_auto_correction.xml` 与 `res/values/strings.xml`（通过 `resource_id_map.tsv` 反查）：

| 键 / 文案 | 值 |
|---|---|
| `pref_key_auto_correction` | 主开关 |
| `pref_key_auto_correction_levels_auto_correction` / `pref_key_auto_correction_level_words_and_sentences` / `pref_key_latin_auto_correction_levels` | 纠错级别 |
| `Auto-correction levels` / `Auto-correct words only` / `Auto-correct words and sentences` | UI 文案 |
| `pref_key_pk_auto_correction` / `Auto-correction on physical keyboard` | 物理键盘 |
| `Allow fast typing to trigger more aggressive sentence-level correction`（`0x7f140b9c`） | **与「快速输入」直接相关** |
| `enable_llm_pc_flow_mode` | 句子级纠错标记（由 spatial-analyst 定位） |
| `pref_key_post_correction_trigger_times` / `_undo_or_edit_times` / `_undo_times` | 记录用户撤销次数，用于个性化阈值 |
| `Undo auto-correct on backspace` / `Tap highlighted text to undo auto-correction` | 纠错可撤销 |
| `Manage sentence-level auto-correction` | 句子级纠错管理 |

`AutoCorrectionSettingsFragment.java` 只加载 `R.xml.setting_auto_correction`，并注册主开关 `0x7f140a1d = pref_key_auto_correction`。

### 5.1 资源层的「邻近键过滤激进度」开关 [观察]

`02_decompile/resources/resources/res/values/fractions.xml` 是**全库唯一一份**（无 `values-*` 覆盖），4 个值：`0x7f0a0000=0.4`、`0x7f0a0001=0.6`、`0x7f0a0002=0.1`、`0x7f0a0003=0%`。Grep 全 Java 源码确认**只有 `0x7f0a0003` 被代码读取**，读取链在 `SpatialModelMotionEventHandler.java`：`:36` 构造时 `getFraction(...)` 载入字段 `h`、`:143` 邻近键按分数排序、`:145 if (f3 > 0.0f)`、`:146` 主候选分数 `− f3` 作下限、`:151` 低于阈值即停止加入；默认 `0%` 走 else 分支（`:157-163`）全收所有邻近键。

这是 [观察] 级、**资源层（非 Phenotype、非 preference）的「邻近键过滤激进度」开关，默认关闭过滤**；作用在几何输入层而非 ranker，交叉引用 `02_spatial_correction.md`（§2.4 分数余量阈值）。

> **修正** [观察]：此前「资源层无法对应纠错参数」一类说法应修正为——`bools.xml` / `integers.xml` 因资源名混淆仍不可读，但 `fractions.xml` 已定位 **1 个可读且被代码引用的纠错激进度开关**（`0x7f0a0003`）。

> **主开关的真实作用范围（最终核验）** [观察]：`0x7f140a1d = pref_key_auto_correction` 在 `0x7f170ec0.xml:3-10` 上决定「用 `BasicMotionEventHandler` 还是 `SpatialModelMotionEventHandler`」，属于 **Java 事件层的框架级 handler 互斥切换**，不是跨层单一开关、也不控制 native 决策层阈值。`0x7f170ec0.xml:12` 带 `JapaneseKeyboardLayoutHandler`，且只被 8 个日文布局 XML（`0x7f1706e6/e7/e8/e9/eb/ec/ed/ee`）include —— 这是**日文 Mozc IME 专属片段，不是全局共享框架**；zh-CN 拼音框架 `0x7f170903.xml:7` 的空间模型声明不带 `preference_key`，按 `pmm.java:251-252` 的 `str == null → zAm = true` 无条件实例化。结论：`ohe.b[]/ohe.g[]` 仅在 HMM 系 IME 产生，其中**仅日文 Mozc 链**额外受该开关门控，其余 7 条链与开关无关；拉丁 Delight5 不装配该 handler。详见 `08_evidence_ledger.md` E17 与 `04_excerpts/07_handler_assembly.md`。

## 6. 未解决 / 需运行时验证 [未知]

- `TriggerPredictorConfiguration` / `RankPredictorConfiguration` 的具体字段与阈值数值（proto 定义在 native，未随 APK 以明文形式暴露）。
- `res/iZX.dict` 已基本定性为 federated trigger/rank **特征 schema 与领域配置包**（[推断]，见 §2.1）；仍未知的是其内嵌 TFLite 模型结构、输入输出张量与权重。
- 空间分数（log 似然）与 n-gram LM 分数的量纲对齐方式、组合公式。
- `two-stage-decoder` 两个阶段的精确分工。
- Phenotype 服务端下发后各 flag 的**实际生效值**（APK 里只有默认值，默认 `false` 的开关很可能在服务端被打开）。
- 中文 HMM 侧的 `pinyin_correction_model.cc` 代价表与 `TouchSpatialDecoderSetting` 参数。
