# 词典、语言模型与数据来源

## 1. 先说最重要的判断

**[观察] GBoard 的拼音词库、语言模型、纠错 TFLite 模型都不在 `base.apk` 里。** APK 内只有：
- `res/iZX.dict`（6,190,448 字节 XZ 压缩包 → 解压 `res/iZX.dict.dec` 9,264,824 字节）：**[推断] 联邦学习（federated）自动纠错 trigger/rank 模型的特征 schema 与领域配置包**，含 `TFL3`（TFLite）与特征名表（`literal_candidate_*` / `top_candidate_*` 成对、14 个 FeatureProducer、字面 `federated`、`chat_DOMAIN` / `search_DOMAIN` 等，完整表见 `01_inventory/builtin_autocorrect_model_strings.txt`）；**不是拼音词典、不是 LM 本体**。定性依据见 `03_decoder_and_ranking.md` §2.1。
- `res/Kta.json`（356 KB）：890 条**拉丁系**词典包元数据（无 `zh-CN`）；
- `assets/emoji_en_us_*.zip`、`assets/decision_rules.bin`、`assets/phenotype/*` 等小文件。

**[推断]** 主数据通过 Google MDD（Mobile Data Download）/ superpack 按需下发，按语言、按版本、按实验组分发。因此**移植时不能「搬 GBoard 的数据」**，只能复刻数据结构与解码算法，数据用自己的（VoiceKey 已有 rime-ice 雾凇拼音，GPL-3.0）。

## 2. 拉丁侧数据通道 [观察]

| 位置 | 内容 |
|---|---|
| `libs/delight5/Delight5Facilitator.java:345-347` | 注册 4 个 MDD 组：`delight` / `bundled_delight` / `delight_overrides` / `delight_apps` |
| 同文件 `:373` | `fxeVar.h("bundled_delight", 2026092900)` —— 内置 delight 包版本号 |
| 同文件 `:1187` | `h().b(list, w, ...)` 装载主语言模型；`:1235` `"next-word-predictor"` / `"tflite-nwp-"` |
| `res/Kta.json` | 890 条：`https://www.gstatic.com/android/keyboard/dictionarypack/prod/<locale>_d3_<version>_<hash>main.dict`，带 `filesize / checksum / md5_checksum / originalFileSize` |
| `defpackage/ibg.java` | `KeyCorrectionTfliteModelSuperpacksManager`：`key_correction_tflite_model_superpacks_manifest_url`、`..._version = 2020062001` |
| `defpackage/gaq.java` | `KeyCorrectionTfliteModelLoader`：`yxi.TFLITE_KEY_CORRECTION` / `TFLITE_COMMON_KEY_CORRECTION` 两类模型 |
| `native_strings.txt` | `en-us_fst.dict`、`lm.fst`、`ngram.model`、`lstm_lm.model`、`speech.training_cache.dict`、`Failed to mmap spatial model features from `、`spatial_model_features` |
| `inputmethod/keyboard/lm/triemap/` | `louds-ngram-trie.cc`、`triemap-lexicon.cc` → LOUDS 表示的 n-gram trie |
| `inputmethod/keyboard/decoder/fst/` | `dynamic-words-fst.h`、`multi-dynamic-rescoring-lm.cc`、`compound-next-word-predictor.cc` → 动态 LM / 重打分 |

## 3. 中文 HMM 侧数据通道 [观察]

`defpackage/ixj.java`（`PinyinHmmEngineFactory`）把数据分成几组，全部以**名字**注册，实际文件由 `DataManagerImpl` 提供：

```
:35  引擎 ID    zh-t-i0-pinyin-x-f0-delight / ...-t9key / -handwriting / -stroke / -wubi
:36  设置 scheme pinyin_qwerty_setting_scheme / pinyin_t9_setting_scheme / ...
:37  数据 scheme system_optional_dict_3_3 / contacts_dict_3_3 / user_dict_3_3 / shortcuts_dict_3_3
:39  accessor   pinyin_mutable_dictionary_accessor_setting_scheme (×3) /
               shortcuts_mutable_dictionary_accessor_setting_scheme / ..._secondary
:40  accessor 名 zh_t_i0_pinyin_new_words_dictionary_accessor /
               ..._contacts_dictionary_accessor / ..._user_dictionary_accessor /
               ..._shortcuts_dictionary_accessor
:42  模糊音字典 12 个 *_fuzzy_expansion_dictionary
:44  token 字典  全拼 1 + 双拼 6（见 05_shuangpin.md）
:93/96/99      英文 / 数字 / 快捷短语 token 字典
:255-257/269-281/330-355 系统英文词典、系统数字词典、系统 emoji 词典
:56-83         外部文件：pref_key_post_process_table_file →
               nativeEnrollDataFile(..., "zh_t_i0_pinyin_android_postprocess_table", 34, path)
               pref_key_new_words_file → G(str, str, 22, 0)
```

`libs/hmm/DataManagerImpl.java` 的 native 接口：`nativeEnrollDataFile`、`nativeEnrollMutableDictFd`、`nativeEnrollEmptyMutableDict`、`nativeCreateDataManager`、`nativeRefreshData` 等（数据通过文件描述符注册进 native）。

`defpackage/hke.java` 的类 TAG 是 **`com/google/android/apps/inputmethod/libs/hmm/superpacks/DownloadDictionaryDataProvider`** —— 直接证明中文词典走 superpack 下载。

`defpackage/hio.java`（`AbstractHmmEngineFactory`）负责把 provider 里的数据装配成引擎（`:200` "Missing data for engine %s"、`:320` "Create hmm engine with data %s successfully"）。

### 词典/LM 的 native 结构 [观察]

`01_inventory/native_hmm_sources.txt`：

```
storage/da_trie.cc / darts_clone_trie.cc / marisa_trie_builder.cc / louds_trie.h
storage/static_dictionary.cc / single_trie_static_dictionary.cc
storage/mutable_dictionary.cc / user_dictionary.cc / mutable_dictionary_accessor.cc
storage/token_dictionary.cc / direct_token_dictionary.cc / forward_token_dictionary.cc
storage/token_dictionary_manager.cc / token_expander_manager.cc
storage/louds_ngram_model_reader.cc / louds_reverse_ngram_model_reader.cc
storage/bigram_model_reader.cc / array_bigram_model_reader.cc / class_ngram_model_reader.cc
storage/double_level_language_model_reader.cc / composed_ngram_model_reader.cc
storage/generation_model.cc / prediction_candidate_list.cc
storage/tf_lite_lstm_language_model.cc / lstm_model.cc / sentence_piece_model.cc
storage/word_id_table.cc / bloom_filter_blacklist.cc / annotation_dictionary.cc
```

**[推断]** 数据层次：
```
token dictionary（输入字母→音节 token，双拼可替换）
  → static dictionary（词 → token 序列，DA/MARISA trie）
  → n-gram LM（LOUDS trie / bigram / class n-gram / 双层 LM）
  → 可选 TFLite LSTM LM / SentencePiece LM（重打分）
  → mutable dictionary（用户词、联系人、快捷短语、新词）
```

## 4. 数据来源优先级 [推断，依据字符串与装载顺序]

1. **内置 / bundled**：`bundled_delight`、`system_optional_dict_3_3`、`system_*_dictionary`
2. **MDD 下载主包**：`delight`、`zh_CN` 对应的 HMM superpack
3. **实验覆盖**：`delight_overrides`、`delight_apps`、Phenotype flag
4. **用户个性化**：`user_dict_3_3` / `contacts_dict_3_3` / `shortcuts_dict_3_3` / `user_dictionary_accessor_for_ime`、`user_history`、`personal_dict`
5. **动态 LM / 上下文**：`DynamicLm`、`dynamic-words-fst.h`、`multi-dynamic-rescoring-lm.cc`、`userfeaturecache/*`（`SpatialStatsProcessor` / `ACTThresholdProcessor` / `KcThresholdProcessor`）

`res/iZX.dict` 特征名里 `literal_candidate_is_in_user_history / _is_in_personal_dict / _is_in_contacts / _is_in_dynamic_lms`、`user_history_stats_num_unigrams / _num_ngrams / _sum_unigram_counts` 说明这些来源都参与最终排序。

## 5. 对移植的约束

- **不能复制 GBoard 的词典与模型**（专有数据、且不在 APK 内）。
- VoiceKey 现有 `ios/Pinyin/rime/` 已有雾凇拼音词库（`rime-ice`，GPL-3.0）与 7 个双拼 schema（`vk_sp_*.schema.yaml`，工作区里未提交）。第二阶段应：
  1. 把现有词库转成自己的 `token trie + static dictionary + n-gram` 表示；
  2. 双拼方案从已有的 `vk_sp_*.schema.yaml` 生成映射表，不依赖 GBoard 数据；
  3. 用户词频/历史单独维护（对应 `mutable_dictionary`）。
- GBoard 的n-gram 分数是私有训练的；移植时可用自己的词频统计 + 简单的 bigram/Trigram 平滑起步，通过行为测试逐步标定。

## 6. 未解决 [未知]

- 各 `.dict` / superpack 的二进制格式仍未知；但 `res/iZX.dict` 已解到 XZ + TFL3 + 特征名表（存于 `01_inventory/builtin_autocorrect_model_strings.txt`）并**基本定性为 federated trigger/rank 特征 schema 与领域配置包 [推断]**；仍未知的是其内嵌 TFLite 模型结构与权重。
- 中文 HMM superpack 的下载 URL / 版本 / 校验方式。
- n-gram 阶数、平滑方式、OOV 处理、SentencePiece/LSTM 模型是否默认启用。
- `zh_t_i0_pinyin_android_postprocess_table`（`nativeEnrollDataFile` type `34`）的内容与作用。
