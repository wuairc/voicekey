# 11 · GBoard 中文 HMM 核心算法全景（算法层 / 数据层解耦）

> 本文件是第三阶段（算法深挖）的总纲。前两阶段的结论分别见 `01`–`09`（Java 事件装配 / 几何打分 / 排序配置）与 `10_model_reuse_decision.md`（模型复用决策、Ghidra 阈值表）。
> 本文件只回答一件事：**GBoard 的中文拼音「所有核心算法」是什么、彼此怎么串、哪些能脱离它自带词库独立复刻。**
> 证据等级沿用全库约定：`[观察]` = APK/数据/伪代码直接可验；`[推断]` = 由命名与结构合理推断；`[未知]` = 静态证据天花板。

---

## 0. 结论速览

**GBoard 中文输入不是「一个纠错算法」，而是一条 12 步流水线：带权输入 lattice + 多源词典 + 多层语言模型 + Viterbi/BFS 搜索 + 与打分解耦的字面保护 gate。**

算法与数据是可分离的三层，这直接决定了「能不能用开源词库」：

| 层 | 内容 | 是否依赖 GBoard 自带词库 | 用 rime-ice 等开源词库替换后 |
|---|---|---|---|
| **机制层** | 几何高斯打分、事件装配、token 化框架、lattice 双类边、Viterbi/BFS 搜索、剪枝、literal 保护、独立 gate、候选排序策略 | **完全不依赖** | 原样复刻，一行不改 |
| **参数层** | 替换代价 `-9/-8.5/-2`、LM 权重、beam 宽度、优势阈值 `+ln2`、数据源权重 | **与词库统计特性耦合** | 保留公式，数值必须重新标定 |
| **数据层** | `MarisaTrie` 系统词典、`BigramModel`、6 套双拼 token 表、12 组模糊音表、postprocess table | **就是词库本身** | 整体替换，格式无需复刻 |

> **对「数据现在有开源的、GBoard 中文词库也不一定最新」的回答 [观察 + 推断]**：
> 用户的直觉**已被实测证实**：`pinyin_system_dictionary` 的 470,451 个 key 可枚举为 UTF-8 明文词条，命中「微信 / 人工智能 / 新冠 / 元宇宙 / 具身智能」，但缺「ChatGPT / 大模型 / 新质生产力 / 低空经济 / 冰墩墩」，约为 **2022–2023 年快照、并非实时更新**（§3.3）。
> 用开源词库完全可行，且**机制层 100% 不受影响**——几何打分、lattice、Viterbi、literal gate 都是「怎么算」，不是「算什么」；双拼 6 套键位经 98.6%–100% 交叉验证确认就是公开方案，模糊音、音节表同样可自建。
> 真正需要付出代价的只有参数层：GBoard 的 `-9 / -8.5 / -2` 与 LM 混合权重 `p` 是在它自己的词库 + bigram 统计上标出来的 log 域量，换一套词频分布后必须重新 A/B 标定，否则会出现「正常按钮被挤到后面」或「该纠的不纠」。
> GBoard 公开包的价值因此从「要打包进产品的数据」降级为**离线对标基准 + 参数初值来源**，这正好绕开许可风险（见 `10_model_reuse_decision.md` §5）。

---

## 1. 模块地图：从 103 条 C++ 源码路径还原算法分层 [观察]

`01_inventory/native_hmm_sources.txt` 是主 `.so` 里残留的 C++ 源码路径，按职责分组后就是算法清单（路径前缀统一为 `i18n/input/engine/hmm/`，下表省略）：

| 层 | 源码模块 | 算法职责 |
|---|---|---|
| JNI 边界 | `android/jni/hmm_decoder.cc`、`android/jni/handwriting_helper.cc` | `ScoredInput[]` → native、session 生命周期 |
| 引擎装配 | `internal/decoder/hmm_engine.cc`、`hmm_engine_factory.cc`、`setting_manager.cc`、`data_manager.cc` | 按 `DecoderSetting` 组装解码器与数据集 |
| 输入解码 | `internal/decoder/input_decoder.cc`、`touch_spatial_decoder.cc`、`bulk_input_lattice_builder.cc` | 带权输入 → `InputEdge`、lattice 构建 |
| Token 解码 | `internal/decoder/token_decoder.cc`、`bfs_token_decoder.cc`、`bfs_dictionary_state_decoder.cc`、`state_decoder.cc`、`confident_state_decoder.cc`、`least_initial_filter.cc`、`korean_sm_bfs_token_decoder.cc` | 音节切分、BFS 状态扩展、置信路径、简拼初始过滤 |
| 纠错 | `internal/corrector/auto_corrector.cc`、`pinyin_correction_model.cc`、`latin_correction_model.cc`、`korean_correction_model.cc` | 替换边注入与代价 |
| 搜索 delegate | `internal/decoder/ngram_viterbi_decoder_delegate.cc`、`lstm_viterbi_decoder_delegate.cc`、`lib/viterbi/viterbi_decoder_impl.h` | Viterbi 最优路径、ngram / LSTM 打分 |
| 候选 | `internal/decoder/prediction_candidate_list.cc` | 候选与预测候选生成、排序容器 |
| 词典结构 | `internal/storage/marisa_trie_builder.cc`、`darts_clone_trie.cc`、`da_trie.cc`、`static_dictionary.cc`、`single_trie_static_dictionary.cc`、`encoded_single_trie_static_dictionary.cc`、`word_id_table.cc`、`static_dictionary_builder.cc` | 系统词典的 trie 检索与 word id 映射 |
| Token 结构 | `internal/storage/forward_token_dictionary.cc`、`token_dictionary.cc`、`token_dictionary_manager.cc`、`token_dict_utils.cc`、`token_coding_utils.cc`、`in_memory_token_expander.cc`、`direct_mapping_token_expander.cc`、`direct_token_dictionary.cc`、`simple_mapping_token_dictionary.cc`、`token_expander_manager.cc` | 音节 token 表、双拼映射、模糊音/简拼/再转换 expansion |
| 语言模型 | `internal/storage/bigram_model_reader.cc`、`array_bigram_model_reader.cc`、`louds_ngram_model_reader.cc`、`louds_reverse_ngram_model_reader.cc`、`class_ngram_model_reader.cc`、`composed_ngram_model_reader.cc`、`double_level_language_model_reader.cc`、`generation_model.cc`、`lstm_model.cc`、`tf_lite_lstm_language_model.cc`、`sentence_piece_model.cc`、`language_model_utils.h` | 多层 LM：bigram / LOUDS ngram / class ngram / 复合 / 双层 / LSTM / SentencePiece |
| 用户数据 | `internal/storage/user_dictionary.cc`、`mutable_dictionary.cc`、`mutable_dictionary_accessor.cc`、`mutable_dictionary_builder.cc`、`single_trie_mutable_dictionary*.cc`、`annotation_dictionary.cc`、`bloom_filter_blacklist.cc`、`base_polyphone_word_dictionary.cc` | 用户词典、联系人、快捷短语、黑名单、多音字 |
| 编码 / 杂项 | `internal/storage/unicode_block_encoding.cc`、`unicode_block_size256_encoding.cc`、`key_generator.cc`、`combination_generator.h`、`data_info.cc`、`postprocess`（`PostprocesseTable`） | 词 id 编码、组合生成、后处理 |

**结论 [观察]**：中文 HMM 侧根本不存在「一个纠错模型」，而是「输入解码器 / token 解码器 / 状态解码器 / 纠错器 / LM delegate / 候选列表」六个可替换组件，由 `SettingScheme` 里的 `DecoderSetting` 声明式装配。`pinyin_qwerty_setting_scheme` 里的 `10.53 = "BFSTokenDecoder"` 就是这种装配的直接证据。

---

## 2. RTTI 模板实例还原的真实算法组件 [观察]

主库虽 stripped，但 C++ 模板实例名以明文保留在 `01_inventory/native_strings.txt`。这些名字比源码路径更硬，直接给出类层次：

```
LatticeTraverseArbiter<i18n_input::engine::hmm::InputEdge, TokenDictionaryIterator*>
LatticeTraverseArbiter<i18n_input::engine::hmm::InputEdge, void*>
LatticeTraverseArbiter<i18n_input::engine::hmm::TokenEdge, GenerationModelInterface::TokenIterator*>
```

- **两类 lattice 边** [观察]：`InputEdge`（来自带权按键输入，配合 `TokenDictionaryIterator`）与 `TokenEdge`（来自生成模型，配合 `GenerationModelInterface::TokenIterator`）。这解释了为什么 `ScoredInput.score` 不会直接变成候选分数——它先成为 `InputEdge`，再经 token 化 / 生成模型转成 `TokenEdge`，两段各有代价。
- `TokenDecoder::InputLatticeMatcherDelegate` [观察]：token 解码器通过 delegate 匹配输入 lattice，是「按键串 → 音节串」的桥。
- `StateArbiter` / `TokenArbiter` / `TokenBuilder` / `InputDecoder` / `StateDecoder` / `TokenDecoder` / `AutoCorrector` [观察]：RTTI 里都是独立类，佐证 §1 的六组件结构。
- **剪枝** [观察]：`_GLOBAL__N_1::BFSPathPruner`、`_GLOBAL__N_1::LatinPathBasedStatePruner`、`_GLOBAL__N_1::ViterbiDelegate`。BFS 路径剪枝 + 拉丁路径状态剪枝 + Viterbi delegate，说明搜索不是全展开，而是「扩展即剪枝」。
- **Viterbi 搜索器的具体类型 [观察]**：`.so` 偏移 `0x2ad859` 附近的 mangled RTTI 名逐字含 `i18n_input::engine::lib::viterbi::ViterbiDecoder<i18n_input::engine::hmm::TokenState>` 与 `i18n_input::engine::hmm::TokenViterbiDecoderDelegate`，另有 `LatinCorrectionModel` / `PinyinCorrectionModel` 以及工厂签名 `std::function<CorrectionModelInterface*(const proto::CorrectionModelSetting&)>`。**中文 HMM 的搜索状态是 `TokenState`，Viterbi delegate 按 token 打分** —— 这比 `viterbi_decoder_impl.h` 的路径字符串更硬，也说明纠错模型是「按 `CorrectionModelSetting` 工厂注入」的可替换组件。
- **检索迭代器族** [观察]：`MarisaTrie::{PrefixIterator, ExactMatchIterator, BFSIteratorBase, BFSPrefixIterator, BFSExactMatchIterator}`、`DartsCloneTrie::{WildcardIterator, BFSIterator}`、`MergedIteratorBase<TokenDictionaryBFSIterator>`、`DictionaryIteratorWrapper`、`DictionaryBFSIteratorWrapper`、`CachedTokenStringProvider`。
  → 系统词典同时支持**前缀 / 精确 / BFS / 通配**四种遍历，且多个词典通过 `MergedIterator` 合并成单一视图；这是「一次输入同时查系统词库 + 用户词库 + 联系人 + 快捷短语」的实现基础。
- `WordIDTable` / `PayloadEncoderV10` / `PayloadEncoderV21` / `DataManager` / `SettingManager` / `UserDictionary::KeyIterator` [观察]：词 id 编码与资源注册层。
- `LatticeBestPathFromStartRecorder` / `LatticeBestPathToEndRecorder` / `BestPathInspector` [观察]：最优路径双向记录器，配合 `best path: ` 日志字符串。

日志与 proto 名进一步给出可核对的锚点：`cannot build lattice from input`、`could not make lattice`、`Error converting scored input`、`tap_spatial_score_type is not supported.`、`touch_spatial_tapped_code`、`spatial_score_0/1`、`AndroidDecoderWrapper::DecodeAndMaybeAutoCommitLiteral`、`decoder_state_auto_correction_literal_candidate`。

`.so` 里核到 **45 个** `i18n_input.engine.hmm.proto.*` message 名（去重计数），其中与算法直接相关的：`DecoderSetting`、`SettingScheme`、`TouchSpatialDecoderSetting`、`CorrectorSetting`、`CorrectionModelSetting`、`TokenDecoderSetting`、`TokenDictionaryDataSetting`、`DictionaryDataSetting`、`DataScheme`、`DataInfo`、`CommonLanguageModelParams`、`ComposedNGramModelParams`、`DoubleLevelLanguageModelParams`、`ClassNGramModelMetadata`、`LoudsNGramModelMetadata`、`ForwardTokenDictionaryMetaData`、`TokenExpanderMetaData`、`GenerationModelSetting`、`SuggestionSetting`、`CandidateLimitByDataSource`、`CandidateSeparatorRule`、`KeyboardLayoutSetting`、`MutableDictionaryAccessorSetting`、`UserDictionaryMetaData`、`Seq2SeqInputDecoderSetting`、`GestureLstmModelSetting`、`PredictionNgramModelDataSetting`、`PredictionLstmModelDataSetting`、`RerankLstmModelDataSetting`、`SpmLstmLanguageModelDataSetting`。

---

## 3. 数据层：DataScheme 注册表与 70 个文件 [观察]

`00_artifact/modelpacks/zh_CN/data_scheme`（3,741 B）是资源注册表，每条 = `(type_id, 资源名, version, 文件名)`，解码全文在 `01_inventory/modelpacks/data_scheme_decode.txt`。它把 `DecoderSetting` 里引用的**逻辑资源名**映射到包内**物理文件**：

对 `data_scheme_decode.txt` 做结构化提取，得到 **43 条注册项 / 7 种 type_id**。每条注册是 `1: message`，其**内部 `field 3` 是装载格式标识**（pinyin 系 = 2、wubi 系 = 5）：`data_scheme` 中 41 条 = 2、wubi 两条 = 5，`wubi_data_scheme` 两条均 = 5，**并非全表恒为 2** [观察]。

| type_id | 条数 | 含义（由文件名/magic 交叉验证） | 具体文件 |
|---|---|---|---|
| 4 | 13 | `ForwardTokenDictionary` | `pinyin_token_v_2` / `v_3`、`pinyin_english_token_v_2`、`pinyin_digits_token_v_2`、**6 套 `tokens_shuangpin_*`**、`shortcuts_tokens`、`stroke_token_dictionary`、`wubi_token` |
| 5 | 22 | `InMemoryTokenExpander` / `DirectMappingTokenExpander` | **13 个 `pinyin_fuzzy_expansion_*`**（12 组可勾选 + 1 default）+ **4 个 `*_reverse_initial_*`** + **4 个 `*reconversion_expansion*`** + 1 个 `pinyin_initial_token_expansion` = 22 |
| 22 | 4 | 静态系统词典（`MarisaTrie`） | `pinyin_system_dictionary`、`_english_`、`_digits_`、`_emoji_` |
| 26 | 1 | **共享音节 token 表**（标准 marisa 头，424 个无调拼音音节） | `pinyin_token_bigram` |
| 34 | 1 | 后处理表（`PostprocesseTable`） | `pinyin_postprocess_table` |
| 1 | 1 | 五笔词典（`DartsCloneTrie`） | `wubi_system_dictionary` |
| 9 | 1 | 拼音 LM（`BigramModel` 头，内嵌 2 个 marisa 词表） | `pinyin_bigram`（58,091 中文 + 4,968 拉丁 unigram），逻辑注册名 `zh_t_i0_pinyin_android_bigram_model` |

**三处口径精确化** [观察]：

1. **13 个模糊音文件 ≠ 12 组开关**：`ixj.java:41-42` 注册的是 **12 个用户可勾选的模糊音对**（`z_zh / c_ch / s_sh / an_ang / en_eng / in_ing / l_n / f_h / r_l / k_g / ian_iang / uan_uang`），包里另有第 13 个 `pinyin_fuzzy_expansion_default` 作为默认 expansion。既有文档写「12 个 `*_fuzzy_expansion_dictionary`」指的是开关/字典资源名，与包内 13 个物理文件不矛盾，但描述「包内容」时应写 **12 组 + 1 个 default = 13 个文件**。
2. **type 9 的注册名已澄清**：`data_scheme_decode.txt:254-259` 明载该条为 `{1: 9, 2: "zh_t_i0_pinyin_android_bigram_model", 3: 2, 4: "pinyin_bigram"}`；`libpinyin_data_bundle.so` 出现在**顶层 field 2**，是 bundle 库名，不是这条注册项的名字。旧版把它写成「`pinyin_bigram` 的注册名」并据此 [推断]「早期独立 native bundle 装载方式」，**已撤回**。
3. **type 5 的 22 条分项**：13 fuzzy + 4 reverse_initial + 4 reconversion + 1 initial = 22；旧版写「5 个 reconversion」是计数错误。

**`type_id` 不是纯分类标签** [观察]：`ixj.java:68` 的 `nativeEnrollDataFile(..., "zh_t_i0_pinyin_android_postprocess_table", 34, path)` 与 `:77` 的 `G(strD, strD, 22, 0)` 证明这些数字就是 Java 传给 native 的**装载类型**（34 = postprocess、22 = 系统词典）；`ixj.java:35-36` 的 `t` / `u` 两表又把 5 个布局 id 映射到 5 份 setting scheme 文件名。详见 §4.4 与 `01_inventory/modelpacks/decoder_param_semantics.md` §4.4。

`01_inventory/modelpacks/zh_CN_hmmpack_files.tsv` 记录 70 个文件 / 16,552,692 B 的大小、头 magic 与 sha256。头 magic 本身就是格式自描述：`MarisaTrie`、`DartsCloneTrie`、`BigramModel`、`ForwardTokenDictionary`、`InMemoryTokenExpander`、`DirectMappingTokenExpander`、`DirectTokenDictionary`、`PostprocesseTable`。

`pinyin_bigram`（5.32 MB）与 `pinyin_system_dictionary`（4.89 MB）占包体 62%；**词典 + LM 是数据主体，算法代码全在 `.so` 里**，这正是可解耦的物理基础。

### 3.1 外层 header 布局 [观察]

所有数据文件统一采用 `[uint32 magic_len][magic ascii + \0 padding][尺寸字段][内嵌数据]`。**内嵌的是开源 marisa-trie**，标准 magic 为 `We love Marisa.\0`；本机已装 Python `marisa_trie`，可直接 `Trie().frombytes(b[magic_off:])` 加载并枚举 key。这是「数据层可替换」最硬的证据：GBoard 没有自造 trie，用的是公开格式。

```
pinyin_system_dictionary (4,891,680 B) —— 外层自定义头；marisa magic 在文件深处 0x105508
  0x00 u32 = 10                    "MarisaTrie" 长度
  0x04 "MarisaTrie\0\0"           12 B
  0x10 u64 = 0x450f8  = 282872     （与 0x28 恒差 1）
  0x18 u32 = 0x144    = 324
  0x1c u32 = 1
  0x20 u64 = 0xa4058  = 671832
  0x28 u64 = 0x450f7  = 282871
  0x30 u32 = 0x13     = 19
  0x34 起 其它数据段

pinyin_token_v_3 (9,888 B) / tokens_shuangpin_flypy (9,312 B)
  0x00 u32 = 22                    "ForwardTokenDictionary" 长度
  0x04 magic(22 B) + 6 B padding 到 0x20
  0x20 u64 = 4976 / 4824          内嵌段大小
  0x28 u64 = 0
  0x30 "We love Marisa.\0"        ← 标准 marisa-trie magic（实测偏移）
  0x40 u64 = 136 / 128
  0x48 起 trie 单元
```

`pinyin_system_english_dictionary`（294,488 B）与系统词典同构：`0x10=5336`、`0x18=276`、`0x20=10016`、`0x28=5335`、`0x30=15`，marisa magic 在 `0x5238`。各文件的 magic 偏移不同，解析时统一用 `b.find(b'We love Marisa')` 定位，不要硬编码。

### 3.2 实测枚举结果 [观察]

用 `marisa_trie` 从各文件内**标准 marisa blob 的正确起点**加载（主词典需用 `BinaryTrie`）后枚举到：

| 文件 | magic 偏移 | key 数 | key 内容 |
|---|---|---|---|
| `pinyin_token_v_3` | 0x30 | **517** | 全拼音节 `a, ai, an, ang, ao, b, ba, bai, ban, …` + `<unused_token>` |
| `tokens_shuangpin_flypy` / `ms` / `ziranma` | 0x30 | **480 / 486 / 507** | 两字母编码 token；`ms` 含 `;` 键 |
| `pinyin_system_english_dictionary` | 0x5238 | **30,504** | 明文英文词 `A, AA, ABAP, …` |
| `pinyin_system_digits_dictionary` | 0x3a8 | **4,969** | 数字串 |
| `pinyin_system_emoji_dictionary` | 0x1528 | **2,440** | 符号 / emoji 词，871 个含汉字 |
| `wubi_system_dictionary` | 0x1d1ab8 | **52,760** | 汉字 / 部件 |
| **`pinyin_system_dictionary`** | **0x105508** | **470,451** | **UTF-8 明文词条**，其中 **276,129 个含 CJK 基本区汉字**；开头为标点/表情词条（`:'(`、`:-)`…），中段有「语音识别」「语音库」，尾部为扩展汉字 |
| `pinyin_bigram` 内嵌 trie #1 / #2 | 0x68 / 0x499f68 | **58,091 / 4,968** | LM 中文 / 拉丁 unigram 词表 |
| `pinyin_token_bigram` | 0x38 | **424** | **共享 token 空间 = 424 个无调拼音音节**（`a…zuo`，字典序即 token ID 0..424） |
| `stroke_token_dictionary` | 0x30 | **101,320** | 笔画编码串 |

**共享 token 空间与可分离性** [观察]：`token_character` 是 1,318 行 `<音节><声调数字>,<代表汉字>`（覆盖 414 音节）；LM 中文词表 58,091 远小于系统词典中文词条 276,129 → **词典与 LM 是两套可独立替换的资产**。`data_scheme` 的 `type 26` 实为这张 424 音节 token 表（标准 marisa 头），`type 9` 才是 `pinyin_bigram`（`BigramModel` 头）；旧版把 26 标成 `BigramModel` 已更正。

**双拼机制闭环 + 键位公开性验证** [观察 + 推断]：6 套 `tokens_shuangpin_*` 存的是 480–507 个两字母编码 token，不是「键→声母/韵母」对照表；它们与 `token_id_table_shuangpin_*` 配合映射到全拼 517 音节。数据线用公开双拼键位表对 424 音节生成编码，再检查是否落在 GBoard 对应 token 字典中：

| 方案 | 生成码 | 命中 GBoard | 命中率 | GBoard 码集合 |
|---|---|---|---|---|
| flypy | 405 | 405 | **100%** | 456 |
| ziranma | 405 | 405 | **100%** | 483 |
| ms | 416 | 416 | **100%** | 462 |
| abc | 416 | 416 | **100%** | 456 |
| jiajia | 405 | 405 | **100%** | 480 |
| ziguang | 416 | 410 | **98.6%** | 456 |

[推断] ≥98.6% 命中证明 GBoard 用的就是这些**公开方案**，多出的码是额外注册的容错/扩展组合。因此 6 套双拼键位完全可自建，不需要复用 Google 数据；产物见 `01_inventory/modelpacks/shuangpin_keymaps.tsv` / `shuangpin_syllable_codes.tsv`。模糊音 `num_expansions` 计数亦经文件头校验（`en_eng=40` / `in_ing=24` / `ian_iang=22` / `uan_uang=38` 吻合），证明它是 token→token 映射表而非字符串替换，见 `fuzzy_expansion_maps.tsv`。

### 3.3 词库时效性：用户直觉已被实测证实 [观察 + 推断]

**先纠正本阶段早期的一个误判**：此前「主词典 key 是二进制编码、不是 UTF-8」「必须先解 `word_id_table` 反查才能枚举真实词条」「词库新旧应标 [未知]」三条结论**均已作废**。原因是早期用了 `marisa_trie.Trie()` 且未定位到正确的 marisa blob 起点，把文件前置表里的二进制 payload 当成了 trie key，于是 `iterkeys()` 报 UTF-8 解码错误；改用 **`BinaryTrie().frombytes(b[0x105508:])`** 即可直接枚举出 470,451 个 **UTF-8 明文词条**。开头那批 `b'\n', b'!', b'"'…` 也不是 id 序列，而是标点/表情词条按字典序的正常开头。此结论已由独立代码复核。

**实测新词命中测试**（对 `pinyin_system_dictionary` 做 key 精确查找，见 `01_inventory/modelpacks/dictionary_samples.txt`）：

| 词表 | 命中 | 代表命中词 | 未命中词 |
|---|---|---|---|
| 基础 / 老词 | **21/21** | 中国、计算机、粮票、人民公社、大哥大、寻呼机、软盘、因特网 | — |
| 2010s | **19/21** | 微信、支付宝、二维码、网红、直播、外卖、共享单车、高铁、人工智能、大数据、云计算、比特币、区块链、抖音、快手、拼多多、小程序、朋友圈、雾霾 | 移动支付、PM2.5 |
| 2020+ | **20/34** | 新冠、核酸、疫苗、健康码、方舱、元宇宙、内卷、躺平、双减、直播带货、露营、飞盘、村超、搭子、破防、大白、谷爱凌、生成式、具身智能、绝绝子 | 行程码、动态清零、显眼包、特种兵旅游、逆行者、冰墩墩、ChatGPT、大模型、低空经济、新质生产力、村BA、yyds、栓Q、芭比Q |

**结论 [推断，证据充分]**：含 2020–2022 疫情词与 2021–2023 部分网络词，但缺 2023 下半年之后的 `ChatGPT / 大模型 / 新质生产力 / 低空经济`，也缺 2022 热点「冰墩墩」——约为 **2022–2023 年快照，并非实时更新**。老词（粮票、人民公社）命中说明收词覆盖面广，**不等于陈旧**。

> **直接回答用户的判断**：「GBoard 中文词库也不一定是最新的」是**对的**，而且现在有字节级证据。这反过来强化了「用 rime-ice 等开源词库」的决策——开源词库可自行控制更新节奏，这份快照既不可控又带许可风险。GBoard 公开包的价值因此只剩「格式与参数对标」，不是「词库质量对标」。

**仍需保留的边界**：`word_explanation` 仍不是词库（7,589 行 / 6,800 唯一字的单字解释表）；主词典前置 1.07 MB / 尾部 2.16 MB payload、`BigramModel` 概率数组、`ForwardTokenDictionary` 的 13 字节定长记录流仍未解出 [未知]，但这些**不影响**词条枚举与时效性判断。

> 逐类二进制布局、双拼键位表、模糊音映射、词条样本与命中测试见 §10.3 与 `01_inventory/modelpacks/hmmpack_format_notes.md` / `dictionary_samples.txt`（由 `05_experiments/scripts/parse_hmmpack.py` 生成，可复现）。

---

## 4. 端到端算法链（12 步）

> 前 3 步已在 `02_spatial_correction.md` / `04_excerpts/03_hmm_scored_input.md` 逐字闭环，此处只列衔接点，不重复代码。

| # | 步骤 | 关键证据 | 等级 | 与词库耦合 |
|---|---|---|---|---|
| 1 | 触摸 `(x,y)` → 每键各向异性二维高斯 → `[(字符, log 似然)]` | `qif.java` / `qhy.java`；`ohe.b[]/ohe.g[]` 唯一赋值点 `SpatialModelMotionEventHandler.java:194/206` | [观察] | 否 |
| 2 | `AbstractHmmChineseDecodeProcessor.W()` 过滤候选；QWERTY 子类对数字混输追加 `f - 0.5f` | `:850-894` / `:906-910`；`HmmPinyinQwertyDecodeProcessor.java:22-31` | [观察] | 否 |
| 3 | `hip.L()` 构造 `ScoredInput[]{inputString, score}` → `HmmEngineInterfaceImpl.a()` → `nativeAppend(long, ScoredInput[], int)`；第三个参数是输入来源枚举（见 §4.1） | `hip.java:391-416`；`HmmEngineInterfaceImpl.java:195-197`；`defpackage/hjj.java` | [观察] | 否 |
| 4 | native 把 `ScoredInput[]` 转成 `InputEdge`（失败日志 `Error converting scored input`）；另有 `nativeAddInputEdge(long,int,int,ScoredInput,int)` 单条注入 | `.so` 字符串；JNI 签名 `(JIIL.../ScoredInput;I)I` | [观察=存在 / 推断=职责] | 否 |
| 5 | `TokenDictionaryIterator` 对输入串做前缀 / BFS / 精确匹配，生成音节 token（`ForwardTokenDictionary`） | RTTI `MarisaTrie::*Iterator`、`MergedIteratorBase<TokenDictionaryBFSIterator>` | [观察=组件 / 推断=流程] | **是（token 表）** |
| 6 | expansion 注入变体：12 组模糊音、简拼 initial / reverse initial、英文/数字 reconversion | `data_scheme` 注册表；`InMemoryTokenExpander` / `DirectMappingTokenExpander` | [观察] | **是（expansion 表）** |
| 7 | `BulkInputLatticeBuilder` 构建 lattice：`InputEdge` → `TokenEdge`，`StateArbiter` / `TokenArbiter` 管理状态 | 源码路径 + RTTI | [观察=组件 / 推断=流程] | 否 |
| 8 | 纠错边注入：`TouchSpatialDecoder` + `PinyinCorrectionModel` + `AutoCorrector`，把「按到邻键」变成带代价的替换边 | `touch_spatial_decoder.cc`；`DecoderSetting 10.51`；`GetNearestKeyIndexAndScores` | [观察=模块 / 推断=机制] | 否（但参数耦合） |
| 9 | 搜索：Viterbi / BFS 扩展 + `BFSPathPruner`、`LatinPathBasedStatePruner`、`beam_*`，`BestPathRecorder` 记录最优路径 | RTTI + `viterbi_decoder_impl.h` + `best path: ` | [观察] | 否（beam 参数耦合） |
| 10 | 打分：多层 LM（bigram / LOUDS ngram / class / composed / double-level / LSTM / SentencePiece）在 `NgramViterbiDecoderDelegate` / `LstmViterbiDecoderDelegate` 中给路径加 log 分数 | §1 存储模块表 + 37 个 proto 名 | [观察=模块 / 推断=组合] | **是（LM 本体）** |
| 11 | 候选：`nativeFillCandidateList` / `nativeFillPredictionCandidateList` / `nativeFillTokenCandidateList`，多数据源合并、按权重与 `CandidateLimitByDataSource` 限量 | JNI 声明；`DecoderSetting field 12` 权重表 | [观察] | **是** |
| 12 | 排序与字面保护：`AndroidDecoderWrapper::DecodeAndMaybeAutoCommitLiteral`；`nativeIsCandidateCorrected`；trigger/rank + `dominate_threshold` 决定是否替换字面候选 | `03_decoder_and_ranking.md`；`ghidra_threshold_defaults.tsv` | [观察] | 否（阈值参数耦合） |

### 4.1 输入来源枚举与多路 append [观察]

`defpackage/hjj.java` 是 `nativeAppend` 第三个参数的枚举，四个值与 native 侧 `InputEdge` / `TokenEdge` 的区分一一对应：

| 枚举 | ordinal | 使用点 | 载荷 |
|---|---|---|---|
| `SOURCE_INPUT_UNIT` | 0 | `hip.java:405`（`hip.L()`，正常按键） | **整组** `ScoredInput[]`，分数来自 `ohe.g[]` |
| `SOURCE_TOKEN` | 1 | `AbstractHmmChineseDecodeProcessor.java:832`、`hip.java:280`（检查已有 token） | **单个** `ScoredInput[]`，分数 `oheVar.g[i]` |
| `TARGET_TOKEN` | 2 | `hip.java:85`（按 codepoint 逐字符灌入目标串） | 单字符 + **`0.0f`** |
| `GESTURE_TOKEN` | 3 | `hip.java:204`（手势路径回溯时判定） | 由 native 侧内部生成 |

`AbstractHmmChineseDecodeProcessor.U(ohe)` 里有两条互斥分支，条件是 `ohe.a()`（取 `ohe.b[0].c`，见 `ohe.java:114-120`）：

```java
// AbstractHmmChineseDecodeProcessor.java:813
if (oheVar.a() == -10046) {           // SOURCE_TOKEN
    // :822-845 逐个候选各调用一次 a(new ScoredInput[]{single}, hjj.b)
    ...
} else {
    // :850-894 W() 收集整组 → hip.L() → a(scoredInputArr, hjj.a)
}
```

`-10046` 的含义由 `defpackage/qcm.java:70` 逐字确认：`wneVar.e("SOURCE_TOKEN", -10046);`。同一张事件码表里还有几个与算法链直接相关的：

```
UPDATE_KEYBOARD_LAYOUT        -10044   ← 02_spatial_correction.md §3.7 的布局通道
SOURCE_TOKEN                  -10046
REVERT_AUTO_CORRECTION        -10076   ← 「撤销纠错」的一等公民事件
PREEMPTIVE_DECODE             -20003   ← 拉丁侧预解码
BOOST_CANDIDATE_PRIORITY      -10240
UPDATE_AUTO_COMPLETION        -30002
```

另有两条「零分数」注入路径值得注意 [观察]：`hip.java:380` 的 `nativeAddInputEdge(..., new ScoredInput(obj.toString(), 0.0f), hjjVar.ordinal())` 与 `hip.java:84` 的 `new ScoredInput(str.substring(i, i2), 0.0f)`。它们说明**空间分数不是必需字段**：手工/目标串/编辑类输入边用 `0.0f` 作为中性先验，只有真实触摸事件才带高斯 log 似然。

`hip.java:134-139` 的 `U(String str)` 用 `nativeGetDataSourceIndex(engine, str)` 把数据源名映射成整数后 `this.w.set(index)`（`BitSet`），是 §4 第 11 步「多数据源按名注册、位掩码启用」的 Java 侧证据；对应 native 查询有 `nativeGetCandidateDataSourceMask` / `nativeGetCandidatePrimaryDataSource` / `nativeIsCandidateFromSingleDataSource`。

### 4.2 数字混输的二次调整（不是纠错）[观察]

`defpackage/iwv.java` 的静态表把数字行 keyCode 映射到带数字的 `qbc`（`qbc(10,qbb.b,"3",...)` 等 10 项），`HmmPinyinQwertyDecodeProcessor.W()` 在 `list.size()==1` 时追加该候选并赋 `f - 0.5f`。这是**在已算好的空间分数上做固定惩罚**，与邻近键纠错无关（与 `04_pinyin_full.md` §7 一致）。

### 4.3 分数构成的旁证：`nebulae` 特征工程（旁支，中文移植不需要）[观察]

`inputmethod/keyboard/decoder/nebulae/**` 有 44 条源码路径，含 `nativematerializer/impls/` 下 20+ 个 materializer（`key-correction`、`ngram`、`p13n`、`bias`、`post-correction-v2`、`contextual-tap-typing`…）与 `metric/impls/`（`candidate-recall`、`typing-quality`…）。**它是把用户按键行为物化成联邦学习训练样本与质量指标的数据管线，不是解码器**，属拉丁 Delight5 / 个性化侧，中文 HMM 链不依赖它。第二阶段移植**不要**实现这一层。

但它留下的特征名表，是目前关于「空间分数与 LM 分数如何组合」最好的静态旁证：

```
candidate_score        spatial_score          spatial_score_0/1
spatial_model_score    spatial_kernel         spatial_dims_num
lm_score               main_lm_score          main_lm_scores
user_history_lm_score  lm_mask                lm_fst / ngram_fst
lm_score_delta         lm_score_ratio         lm_weight_discounter
ngram_count_in_user_history / ngram_timestamp_secs_in_user_history
user_history_stats_num_ngrams / num_unigrams / sum_unigram_counts
```

三条可直接引用的判断 [观察 = 名字存在 / 推断 = 语义]：

1. **分数是多路并列的，不是单表求和**：`spatial_score`、`main_lm_score`、`user_history_lm_score` 是三个独立量，另有 `candidate_score` 作为汇总。
2. **组合方式含比例与折扣**：`lm_score_delta`、`lm_score_ratio`、`lm_weight_discounter` 说明 LM 分数会做差/比/权重衰减，而不是与空间分数直接线性相加。这解释了为什么 `ScoredInput.score` 与 LM 的「量纲组合公式」不能从单一常量推算。
3. **用户历史是独立 LM 源**：`ngram_count_in_user_history` / `*_timestamp_secs_*` 表明个性化 ngram 带时间与计数衰减，与 `user_dict` / `contacts_dict` 的 `DecoderSetting field 12` 权重表是两个不同机制。

> **范围边界**：以上全部来自拉丁侧 `nebulae` 特征名，**不能当作中文 HMM 路径的实现证据**。本节的价值只在证明「GBoard 整体不存在一个把空间分数和 LM 分数简单相加的公式」；中文侧的真实组合方式见 §5.4。

### 4.4 多数据源候选的加权与限量 [观察 + 推断]

`DecoderSetting field 12`（232 B / 7 条）在 `qwerty / t9 / handwriting` 三布局中**字节完全一致**（sha256 `3585ed4959fa81e7…`），是布局无关的全局配置 [观察]。四种字段编码并存：`2` 整数值、`4` 浮点值、`3` / `7` 额外字段。**语义约束**：旧版把 `3` / `7` 直接称作「限量」属 [推断]，现降级为 **[未知]**；`2` / `4` 是否同一量纲也 [未知]。能确定的是 `field 12` 里的数据源名与 Java `ixj.java:37` / `gfy.java:12` 完全对应（E19）。

- **可变 / 用户词典**（`contacts_*`、`user_*`、`shortcuts_*`、`system_optional_*`）带大整数权重（2000 → 100000 → 510000 → 25500000 递增），`shortcuts_*` 另带 `3 = 1024`；`user_dict_3_3_english` 独用 `4 = 1e-5`。
- **静态系统词典**无 `2`，只有 `7 = 50`。
- `.so` 含 `i18n_input.engine.hmm.proto.CandidateLimitByDataSource`@`0x1d59d5`，紧邻 `TouchSpatialDecoderSetting`@`0x1d599e`，证明存在「按数据源限制候选数」的专用 proto [观察]。

**Java 侧把这套机制从 [推断] 升级为 [观察]**（本轮新增，源码已逐条核验）：

| 环节 | 代码 | 事实 |
|---|---|---|
| 数据源名表 | `ixj.java:37` `v={system_optional_dict_3_3, contacts_dict_3_3, user_dict_3_3, shortcuts_dict_3_3}`；`gfy.java:12` `d={null, contacts_dict_3_3_english, user_dict_3_3_english, shortcuts_dict_3_3_english}` | 正是 `field 12` 里出现的那批名字 |
| 名 → 整数索引 → BitSet | `hip.java:134-139` `U(String)`：`nativeGetDataSourceIndex(name)` → `w.set(idx)`；`hip.java:774-777` `s()`：`nativeRefreshData` 后 `w.clear()` 再逐个重注册 | 引擎按整数索引组织数据源，Java 用 `BitSet` 记录本次启用集合 |
| 候选自带掩码 | `hix.java:66/70/78/95`：`nativeGetCandidatePrimaryDataSource` / `nativeIsCandidateFromSingleDataSource` / `nativeGetCandidateDataSourceMask`，过滤条件 `primary>=0 && w.get(primary) && singleSource`，结果写入 `owrVar.q`；`hip.java:643` 的 prediction 版同样取 `nativeGetPredictionCandidateDataSourceMask` | 每个候选携带 `dataSourceMask`，可按源过滤 |
| 硬上限 | `hip.java:626` `Math.min(nativeGetPredictionCandidateCount(...), 50)`；`.so` 另有 `Too many lexicons. Reducing to ` 日志串 | 候选总量与词典数量都有封顶 |

即 **「数据源名 → 整数索引 → 位掩码」是引擎的原生组织方式**，与 `.so` 的 `CandidateLimitByDataSource` 互证。

**[观察] 机制 + [推断] 数值语义**：多词典分别取候选 → 按源加权/偏置使可比 → 每源按 `3=1024` / `7=50` 限量（防止 shortcuts / 用户词典刷屏）→ 全局 `10.13=1024` 收敛。仍 [未知]：权重方向、`7=50` 确切含义、整数与浮点权重是否同量纲，以及 `field 12` 的 2/4/7 三种编码如何精确对接这套掩码机制。需反编译 `hmm_engine.cc` / `prediction_candidate_list.cc` 的消费点。详见 `01_inventory/modelpacks/decoder_param_semantics.md` §4 / §4.4。

> **巧合，不是同一参数** [推断]：`hip.java:626` 的 `50` 与 `field 12` 的 `7=50` 数值相同，但无字节证据表明二者是同一配置，**不得等同**。

> **解码器启发式的已知误判** [观察]：`decode_raw_proto.py` 把 field 12 末条显示为 `"\n(zh_t_i0_pinyin_android_system_dictionary82"`，实为 `{1: 名称, 7: 50}`——末尾 `38 32` 是 field 7 的 varint 50，不是 ASCII `82`。引用该行时以 `decoder_param_semantics.md` §4.1 的逐字节解析为准。

**最关键的结构性结论 [观察]**：`ScoredInput.score` 不是候选分数，而是**输入边的先验代价**。它先和 token 化代价、纠错替换代价、词典词频、LM 分数在同一 log 域里累加，再由 Viterbi 取最大路径。这解释了为什么 VoiceKey 那个「事后按编辑距离扩展输入串」的补丁会失衡——它在**结果层**改排序，而 GBoard 在**输入层**就把不确定性建模进 lattice 了。

---

## 5. 参数总表（已解出的硬数值）

### 5.1 中文侧 `pinyin_qwerty_setting_scheme`（1,034 B，`DecoderSetting`）

全文见 `01_inventory/modelpacks/pinyin_qwerty_setting_decode.txt`。引擎 ID `zh-t-i0-pinyin-x-f0-delight`；`field 10` 是主解码设置：

| 字段 | 值 | 备注 |
|---|---|---|
| `10.13 / 14 / 15 / 16` | `1024 / 32 / 128 / 400` | 容量 / 限制类整数，语义待 descriptor 确认 |
| `10.21` | `float -2.3` | 与 `10.35.5` 同值（两处复用） |
| `10.35` ×2 | 子 message（`-2.3`、`255`、`22:1` 等） | 疑似分层解码器设置 |
| `10.36 / 37 / 40` | `0.1 / -0.7 / 3.0` | 浮点参数 |
| `10.41 / 42 / 43` | `100 / 16 / 1` | 整数参数 |
| `10.51` | `PinyinCorrectionModel` | 内含 `float -9`、26 字母表、`h↔f` / `l↔n` / `n↔l` 模糊音对、`float -8.5`、`float -2` |
| `10.53` | `BFSTokenDecoder` | token 解码器声明式装配 |
| `12` | 数据源权重表（232 B / 7 条） | `contacts_dict_3_3=2000`、`contacts_dict_3_3_english=100000`、`system_optional_dict_3_3=100000`、`shortcuts_dict_3_3=510000(+limit 1024)`、`shortcuts_dict_3_3_english=25500000(+limit 1024)`、`user_dict_3_3_english=1e-5`(float)、`…_system_dictionary` 仅 `7=50` |
| `28` | `bigram_model` + `float 0` | bigram 权重偏置 |

#### 5.1.1 五个布局的横向对比与字段语义推断 [观察 = 数值 / 推断 = 命名]

`01_inventory/modelpacks/decoder_setting_field_matrix.tsv` 把 `qwerty / t9 / handwriting / stroke / wubi` 五份 `DecoderSetting` 按 field number 对齐。共通项与差异项揭示了哪些参数是布局专属：

| field | qwerty | t9 | handwriting | stroke | wubi | 语义推断 [推断] |
|---|---|---|---|---|---|---|
| `13` | 1024 | 1024 | 1024 | 96 | 1024 | 候选 / 容量上限 |
| `14` | 32 | 32 | 32 | 32 | **5** | **beam 宽度 / 活跃状态数** |
| `15` | 128 | 128 | 128 | 128 | **25** | lattice 容量 |
| `16` | 400 | 400 | 300 | **1000** | 300 | 最大解码步数 / token 数 |
| `21` | **-2.3** | **-2.3** | **-2.3** | — | — | 纠错 / 空间代价阈值，**仅拼音系布局有** |
| `36` | 0.1 | 0.1 | 0.1 | 0.1 | **0.2** | **空间分数缩放系数** |
| `37` | -0.7 | -0.7 | -0.7 | -0.7 | **0** | **空间分数偏置 / 惩罚** |
| `40` | 3 | 3 | **10** | 3 | **7** | 空间距离 / 阈值 |
| `41` | 100 | 100 | 100 | 100 | 100 | 全布局恒定的限额 |
| `51` | **`PinyinCorrectionModel`** | — | — | — | — | **纠错模型设置，只有 QWERTY 全键盘配置** |
| `53` | `BFSTokenDecoder` | 同 | 同 | 同(+field2=1) | 同 | token 解码器，5/5 布局共通 |

**三条可直接用于移植的判断**：

1. **`10.51` 只在 QWERTY 全键盘出现** [观察]：`PinyinCorrectionModel`（含 `-9 / -8.5 / -2` 与 h↔f / l↔n 模糊音对）**只装在拼音全键盘**；T9 / 手写 / 笔画 / 五笔都不装纠错模型。这与「用户要移植的是全键盘快速输入智能纠错」完全对齐——第二阶段只需实现 QWERTY 这一套配置。
2. **`10.36=0.1` / `10.37=-0.7` / `10.40=3` 是空间打分参数** [推断]：三个拼音布局取值一致，五笔不同（0.2 / 0 / 7），手写 `40` 放宽到 10。它们与 Java 层高斯分数如何串接尚 [未知]，但从命名与取值族看属于「空间分数缩放 / 偏置 / 距离阈值」。
3. **`10.14=32` 的 beam 宽度与 `10.13/15/16` 的容量上限** [推断]：换开源词库后这些值需按新词库规模重定，属于 §6 参数层。

> **硬天花板** [观察]：`.so` 里**不存在**业务 `FileDescriptorProto`（`decoder_setting.proto` 0 命中；`protodesc_cold` 段只含 protobuf 运行时自身 descriptor）。45 个 `i18n_input.engine.hmm.proto.*` 全名是 `.rodata` 字符串池里的 C 字符串，不是序列化 descriptor。**因此所有 `proposed_name` 都是 [推断]，不是字节验证过的字段名**；完整逐字段证据见 `01_inventory/modelpacks/proto_field_names.tsv` 与 `descriptor_search_report.txt`。本表数值**只作初值参考，不得直接写死进实现**。

### 5.2 阈值默认值（Ghidra `FUN_012e32e0`）

`01_inventory/ghidra_threshold_defaults.tsv`，共 20 条（8 条 float）：

| flag | 默认值 | 意义 |
|---|---|---|
| `dominate_threshold_for_advantage_over_other_candidates` | `+0.693149984 ≈ +ln2` | top 候选需高出约 2 倍概率才能 dominate |
| `dominate_threshold_for_single_word_completions/predictions` | `−0.693149984` | 单词补全/预测的优势门槛 |
| `threshold_for_single_word_completions` | `−8.0` | 补全重罚 |
| `threshold_for_single_word_predictions` | `−1.05` | 预测门槛 |
| `nwp_local_one_step_threshold` | `−1.38` | next-word prediction |
| `nwp_threshold_for_two_words_*` | `−1.5` | 二元预测 |
| `num_completions_threshold` | `4` | 补全数量 |

> **范围边界（必须随结论转述）**：这组默认值来自拉丁 Delight5 排序侧，**不能直接代入中文 HMM 路径**。两侧量纲一致（都是 log 域），但取值不同：中文侧看 `PinyinCorrectionModel` 的 `-9 / -8.5 / -2`。`+ln2` 适合作为 iOS `AutoCorrectGate` 的**初值**，再用真机 A/B 标定。

### 5.3 用户痛点对应的量纲对照 [观察 + 推断]

| | 替换 / 纠错代价 | 是否有独立优势门槛 | 字面候选 |
|---|---|---|---|
| GBoard 中文 | `-9 / -8.5 / -2`（重罚） | 有（`+ln2` 量级） | 全程一等公民，独立 gate |
| VoiceKey 未提交补丁 | `kCorrectionCredibility = log(0.5) ≈ -0.69`（几乎不罚） | 无 | 与纠错候选混排 |
| 后果 | 纠错边几乎零成本，Viterbi 自然优先走替换路径 → **正常按钮排到后面** | | |

这把 `10_model_reuse_decision.md` §2.1 的推断升级为有数值支撑的结论。**修复不需要任何 GBoard 数据**：P0 做 literal 一等公民 + 独立 gate，P1 让高斯分数只作为替换代价，P2 再补上下文 LM。

### 5.4 LM 分数组合公式（已从 [未知] 升级为 [观察，结构层已解]）

上一轮 `10_model_reuse_decision.md` §4.3 列为「仍未解出」的第 1 项，现已由 `01_inventory/ghidra_algo_decompile.c` 的伪代码直接读出。三个函数的日志字符串都把源码路径写进了断言：

| 函数 | 源码路径:行 | 职责 |
|---|---|---|
| `FUN_0120e018` | `i18n/input/engine/hmm/internal/decoder/ngram_viterbi_decoder_delegate.cc:0x83` | **打分主函数**（decompile.c:2679-2753） |
| `FUN_0120dcf0` | `ngram_viterbi_decoder_delegate.cc:0x36` | 权重初始化（:2759-2820） |
| `FUN_0120ccdc` | `lstm_viterbi_decoder_delegate.cc:0x5b` | LSTM delegate 的同构初始化（:2826-2883） |

**打分主函数逐字还原** [观察]：

```c
float score(long cfg, long edge, long is_last) {
    float base  = *(float *)(E + 0x24);                  // 边自带的基础分
    if (LM == NULL) return base + *(float *)(E + 0x28); // 无 LM：两项直接相加
    float third = *(float *)(E + 0x30);                  // 第三项（上下文/额外代价）
    float lm    = (*LM.vtable)(...);                     // LM 打分（ngram 或 LSTM）
    int   mode  = *(int *)(cfg + 0x58);                  // lm_score_combining_mode
    if (mode == 1) {                                     // 线性相加
        lm = lm + *(float *)(cfg + 0x10) + *(float *)(E + 0x28);
    } else if (mode == 0) {                              // log 域概率混合
        lm = FUN_0120d5c4( *(float *)(E + 0x28) + *(float *)(cfg + 0x10),
                           lm                + *(float *)(cfg + 0x14) );
    } else {
        LOG_FATAL("Unknown LM score combining mode: "); // 只接受 0 / 1
    }
    return third + base + lm;
}
```

**权重来源与 `p` 的裁剪** [观察]：配置来自 `param_2 + 0xfc`（mode 整数）与 `param_2 + 0x58`（混合概率 `p`）。`01_inventory/ghidra_algo_final.txt:5-8` 已读出 4 个常量的实际值，伪代码（`ghidra_algo_decompile.c:2806-2818`）的逻辑随即可完整确定：

| 常量 | 类型 / 值 | 用途 |
|---|---|---|
| `DAT_002f7cd8` | double `1e-4` | `p` 下界比较 |
| `DAT_002f75b0` | double `0.9999` | `p` 上界比较 |
| `DAT_00301190` | float `1e-4` | 越下界时写回的 `p` |
| `DAT_00300bb8` | float `0.9999` | 越上界时写回的 `p` |

```c
// FUN_0120dcf0, mode 0 分支，逐字还原
float p = *(float *)(param_2 + 0x58);
if      (1e-4 <= (double)p && (double)p <= 0.9999) { /* keep */ }
else if (1e-4 >  (double)p)                        p = 1e-4f;
else                                               p = 0.9999f;
cfg->w1 = logf(p);        // cfg + 0x10
cfg->w2 = logf(1.0f - p); // cfg + 0x14
```

即 **`p = clamp(p, 1e-4, 0.9999)`**，目的是避免 `logf(0)` 产生 `-inf`。`FUN_0120ccdc`（LSTM delegate，`:2862-2873`）是同样的 clamp + `logf(x)` / `logf(1−x)`，但**只支持 mode 0**，见到 mode 1 直接 `LOG_FATAL`（`:2874-2881`）。

**`FUN_0120d5c4(a,b)` 已解出 = 数值稳定的 log-sum-exp** [观察]：`01_inventory/ghidra_algo_decompile4.c:91-121` 显示它先算 `(a−b)*DAT_00301050`，若 `ABS(...) > 126.0` 直接 `return max(a,b)`，否则用查表法算 `max(a,b) + log1p(exp(−|a−b|))`。这是 `logaddexp` 的典型软件实现（查表式 `exp`/`log`，Cephes 风格），不是加权和、也不是 `max`。

于是 **mode 0 的完整打分公式** [观察 + 推断] 为：

```text
score = base + third + logaddexp( edge + log(p),  lm + log(1−p) )
      = base + third + log( p·exp(edge) + (1−p)·exp(lm) )
```

含义是：把「来自空间/纠错边的假设」与「来自语言模型的假设」当作**两个互斥的 log 概率**，按先验 `p` 做混合，而不是 `p·A + (1−p)·B` 的线性插值。`mode=1`（`ghidra_algo_decompile.c:2776-2795`）则取 LM 基准分 `lm_base`，令 `w1 = −lm_base`、`w2 = 0`、并存 `p = expf(−lm_base)`，退回 §5.4 打分主函数里的单路线性相加 **（仅 ngram delegate 支持）**。

**这彻底推翻了「空间分数与 LM 分数简单相加」的假设** [观察]：GBoard 中文 HMM 的 Viterbi delegate 是**可切换的 log 域概率混合**，ngram 与 LSTM 两种 LM 共享同一套权重逻辑。

**native 侧空间距离及其链归属已澄清** [观察 + 推断]：`ghidra_algo_decompile4.c:210-248` 的 `FUN_00981e5c` 把触摸点 clamp 到键矩形（中心 ± 半宽/半高）后算 `dx² + dy²`，并在 `param_3+0xc4 != 0` 且存在 σx/σy 时先做 `d/σ` 归一化；`FUN_00ac83b0` 引用默认 `-9.0` 给出 `score = −((dx²+dy²)·scale²)` 且带下界 clamp，说明空间分是**负的 log 域量**，与 Java `qhy.java` 的高斯二次型同构。

`FUN_00981e5c` 的调用者 `FUN_00981bc4` 的 `__FILE__` 是 `inputmethod/keyboard/decoder/runtime5/keycorrection/key-correction-spatial-model.cc`，故它属**拉丁 Delight5 runtime5 的 native 空间模型**，不是中文 HMM 链的第二个实现，而是「两条路径各自实现等价高斯」的证据（`01_inventory/ghidra_algo_notes.md` §2.1 / §2.3）。中文侧空间分由 Java `SpatialModelMotionEventHandler` 预算后经 `nativeAppend`（JNI `0x11ca7b8`）进入 lattice；native `TouchSpatialDecoder`（vtable `0x2104ac8`、设置解析 `zfun_12426a0`）另用 `KeyboardLayoutSetting` 做 `25.4/xdpi` 毫米归一化并预存 `min(w,h)²` 距离门限。

[观察] 拉丁侧邻近键是**按键索引静态预存**（每键 0x20 字节 vector），裁剪条件为「归一化平方距离 < 门限 `config[0x68/0x6c]`」，分数与键索引打包成 8 字节 `(uint32 idx, float score)`——与 Java 侧「按 `1.44·min(w,h)²` 预计算邻键 + 高斯打分」结构同构。

**`logaddexp` 三个查表常量的字节级核验** [观察]：直接读 `00_artifact/base_extracted/lib/arm64-v8a/libintegrated_shared_object.so`（Ghidra 虚拟地址 = 文件偏移 + `0x100000`，用 `protodesc_cold` 的 `0x58e5f8 ↔ 0x48e5f8` 校准）：

| 常量 | 文件偏移 | raw bytes | float | 含义 |
|---|---|---|---|---|
| `DAT_00301050` | `0x201050` | `3baab83f` | `1.44269502` | `log2(e) = 1/ln2` |
| `DAT_00300e60` | `0x200e60` | `0080bf43` | `383.0` | `127+256`，软件 `exp2` 的位模式偏置（把 `x·log2e + 383` 拆成查表索引与指数） |
| `DAT_003009d8` | `0x2009d8` | `1872313f` | `0.693147182` | `ln2`，把 log2 结果换回自然对数 |

三值同时命中理论预期，故 `FUN_0120d5c4 = logaddexp` 为 **[观察] 字节级确认**，不再只是 [推断]。同批还确认 `0x2f7918` = double `25.4`（mm/inch，几何用）、`0x301108` = float `1e-6`。

**更精确的字段表达** [观察]（`01_inventory/ghidra_algo_notes.md` §1.4）：设 `sA = *(float*)(edge+0x24)`、`sB = *(float*)(edge+0x28)`、`sC = *(float*)(edge+0x30)`，则

```text
final = sC + sA + logaddexp( sB + log w ,  LM + log(1−w) )
```

即**只有 `sB` 参与概率混合**，`sA` / `sC` 是直接相加的边分数；ngram 与 LSTM delegate 共用同一组合器。

> **现在仍未解出的只剩 1 项**：`ScoredInput.score`（Java 高斯 log 似然）落到 `sA` / `sB` / `sC` 哪一项 [推断]（若落在 `sB` 则它被混合，否则是纯加性）。`FUN_015e0450` 的归属已由 `__FILE__` 与 xref 澄清为拉丁 runtime5 侧（§10.1），不再悬空。这一项不影响公式结构，只影响落地时的数值代入。

**对移植的意义**：iOS 侧 `PinyinDecoder` 的路径分数应实现成 **`score = base + third + combine(lm, edge, mode)`**，`combine` 是可切换策略（mode 0 用 `logaddexp`、mode 1 用线性相加）、权重来自配置且必须 clamp，而不是把高斯分数与词频硬编码相加。这也从公式层面解释了为什么换开源词库后必须重新标定——`p` 与 LM 输出的量纲绑定在具体词频分布上。

---

## 6. 算法 / 数据解耦矩阵（用开源词库时的处置）

| 算法 | 依赖 GBoard 哪份数据 | 换成开源词库后 | 需要重标定的参数 |
|---|---|---|---|
| 几何高斯打分 `qif/qhy` | 无（只用键盘矩形 + xdpi/ydpi） | **原样复刻** | 无 |
| `ohe` 事件装配 / handler 静态装配 | 无 | **原样复刻** | 无 |
| `ScoredInput[]` / `InputEdge` | 无 | **原样复刻** | 无 |
| Token 化（音节切分） | `pinyin_token_v_3` | 换成开源拼音音节表；切分算法（前缀/BFS + Viterbi）保留 | token 表规模影响 beam |
| 双拼 6 方案 | `tokens_shuangpin_*` + `token_id_table_*` | **可直接复用公开的键位规则**（小鹤/微软/自然码等是公开方案，非 Google 专有） | 无 |
| 模糊音 12 组 | `pinyin_fuzzy_expansion_*` | 按公开规则自建 expansion 表 | 无 |
| 词典检索 trie | `pinyin_system_dictionary` (`MarisaTrie`) | 换成自有词库 + 自有索引；**BFS/前缀迭代器的算法思想保留** | 词频 → log 代价的映射系数 |
| Bigram / ngram LM | `pinyin_bigram`、`pinyin_token_bigram` | 用 rime-ice 词频或自统计语料训练 | **LM 权重、`-2.3` 类组合系数** |
| 纠错模型 | 无（参数是配置） | 公式保留 | **`-9/-8.5/-2`、优势阈值、beam** |
| Viterbi / BFS / 剪枝 | 无 | **原样复刻** | beam 宽度、剪枝阈值 |
| 候选多源合并 / 限量 | 数据源清单（contacts/shortcuts/user dict） | 自有数据源，权重重定 | `field 12` 权重、`CandidateLimitByDataSource` |
| literal 保护 / gate | 无 | **原样复刻（P0）** | `+ln2` 初值 → 真机标定 |
| 后处理 / 再转换 / 简拼 | `pinyin_postprocess_table`、reconversion expansion | 按开源规则自建 | 无 |

**一句话**：换词库要动的是「数据 + 参数」，不是「算法」。因此本阶段的工作对第二阶段是**完全保值**的。

---

## 7. 复现命令

```bash
cd /Users/ty/code/tool/voicekey/gboard_decompile

# 资源注册表 / DecoderSetting 解码
python3 05_experiments/scripts/decode_raw_proto.py \
  00_artifact/modelpacks/zh_CN/data_scheme 4
python3 05_experiments/scripts/decode_raw_proto.py \
  00_artifact/modelpacks/zh_CN/pinyin_qwerty_setting_scheme 10

# LM 组合公式的 9 个常量字节级核验（应输出 9/9 constants verified）
python3 05_experiments/scripts/verify_lm_constants.py \
  00_artifact/base_extracted/lib/arm64-v8a/libintegrated_shared_object.so

# Ghidra 定点分析（只读打开已保存项目，不重跑全量分析）
/opt/homebrew/Cellar/ghidra/12.2/libexec/support/analyzeHeadless \
  00_artifact/ghidra gboard_1859 -process libintegrated_shared_object.so \
  -noanalysis -readOnly -scriptPath 05_experiments/scripts \
  -postScript GboardCorrectionXrefs.java
```

---

## 8. 证据边界与未解决项

1. **必随结论转述**：`01_inventory/native_hmm_sources.txt` 是**源码路径字符串**，证明模块存在与命名，不证明运行时一定被启用；某个 decoder 是否被装配要看 `DecoderSetting` 与具体 IME 定义 XML。
2. RTTI 模板实例能证明类层次与迭代器类型，**不能**恢复模板内部实现；「两类 lattice 边如何组合代价」需 Ghidra 定点反编译确认。
3. **`DecoderSetting` 的 field number → 字段名映射存在硬天花板** [观察]：ELF 有专门的 `protodesc_cold` 段（文件偏移 `0x48e5f8`、大小 `0x4a5c`），但 dump 后确认里面只有 protobuf **运行时自身**的 descriptor（`descriptor.proto` / `cpp_features.proto` / `cpp_file_options.proto` / `internal_options.proto` / `json_enumvalue_options.proto`），657 个可打印串中零个业务字段名；全库也搜不到 `decoder_setting.proto` 一类业务 `.proto` 文件名，只有 `i18n_input.engine.hmm.proto` 这个 package 名。**结论 [推断，强]**：GBoard 业务 proto 用了 lite runtime、`FileDescriptorProto` 被裁剪，字段名无法从 `.so` 恢复。因此 `-2.3 / 0.1 / -0.7 / 3.0 / -9 / -8.5 / -2` 只能靠「setting scheme 横向对比 + 代码上下文」推断语义，一律标 `[推断/未知]`，不得当作已确认常量写进实现。可继续利用的字符串锚点：`0x1da225` 的 `Parse touch spatial decoder setting failed.`、`0x1bed71` 的 `Parse keyboard layout setting failed.`、`0x160881` 的 message 全名表。
4. `01_inventory/ghidra_threshold_defaults.tsv` 属拉丁排序侧，禁止直接代入中文路径。
5. 设备上的 GBoard 是 **18.5.10**，反编译样本是 **18.5.9**，hmmpack 是 `2025090307` 版；跨版本参数可能漂移，落地前需同版本复核。
6. 本阶段**未写任何 VoiceKey iOS 代码**，未做真机运行 / 动态调试 / 网络抓包，未 commit。

### 本轮定点深挖的 4 项（结果见 §10 对应文件）

| # | 目标 | 状态 |
|---|---|---|
| 1 | `ScoredInput.score` 与 LM 分数的量纲组合公式 | **✅ 结构已解**：`FUN_0120e018` 打分主函数 + `FUN_0120d5c4 = logaddexp` + `p` clamp 常量 + `sA/sB/sC` 精确表达式（§5.4）。残留：`ScoredInput.score` 落在哪一项；`FUN_015e0450` 归属已澄清为拉丁 runtime5 |
| 2 | `DecoderSetting` / `TouchSpatialDecoderSetting` 的 field number → 字段名 | **⚠️ 触及硬天花板**：业务 `FileDescriptorProto` 不存在（lite runtime），字段名只能 [推断]；但 5 份 scheme 的数值矩阵、跨布局一致性与字段语义对照已全部解出 |
| 3 | `MarisaTrie` / `DartsCloneTrie` / `BigramModel` / `ForwardTokenDictionary` 二进制布局与真实词条 | **✅ 内外层均已解**：GBoard 自定义 header + 标准开源 marisa-trie；`BinaryTrie` 从 `0x105508` 直接枚举 470,451 个 **UTF-8 明文词条**（276,129 含汉字），另解出 LM 的 2 个内嵌词表、424 音节共享 token 表、6 套双拼键位、模糊音计数。残留：前置 1.07 MB / 尾部 2.16 MB payload、13 字节定长记录流、`BigramModel` 概率数组 |
| 4 | 双拼键位表、模糊音映射内容、GBoard 中文词库规模与时效性 | **✅ 已解（结论 [推断]、证据 [观察]）**：词库约 **2022–2023 年快照、非实时更新**——2010s 词 19/21、2020+ 词 20/34 命中，缺 `ChatGPT / 大模型 / 新质生产力 / 低空经济 / 冰墩墩`。用户「不一定最新」的直觉被实测证实（§3.3）；双拼键位经 98.6%–100% 交叉验证确认是公开方案 |

> **已作废的早期口径**：「主词典 key 是二进制编码、不是 UTF-8」「必须先解 `word_id_table` 反查才能枚举词条」「词库时效性 [未知]」「`FUN_015e0450` 是中文邻近键打分主逻辑」——四条均已被本轮字节级证据推翻，全文不再采用（纠正过程见 §3.3、§5.4、§10.1）。

---

## 9. 与既有文档的分工

| 文档 | 覆盖 | 本文件不重复的部分 |
|---|---|---|
| `02_spatial_correction.md` | Java 几何高斯公式、两条静态装配路径 | 第 1–3 步代码逐字证据 |
| `03_decoder_and_ranking.md` | 拉丁侧候选结构、trigger/rank、literal 保护 | 排序策略细节 |
| `04_pinyin_full.md` / `05_shuangpin.md` | 全拼链路、6 套双拼装配逻辑 | XML / 工厂方法证据 |
| `06_dictionary_data.md` / `07_config_and_flags.md` | 数据通道、flags 与资源常量 | 配置项清单 |
| `09_port_to_ios.md` | 第二阶段接口草案 | Swift 签名 |
| `10_model_reuse_decision.md` | 复用 vs 自研决策、Ghidra 阈值表 | 许可与决策 gate |
| **本文件** | **native 算法分层、端到端 12 步、算法/数据解耦** | — |

---

## 10. 本轮深挖结果索引

三条并行线：**Ghidra 定点**（native 算法）/ **proto 配置**（参数）/ **数据格式**（词库）。下表的 `[观察]` 级结论已回写 §4–§6。

### 10.1 Ghidra 定点线（native 算法）

| 产物 | 内容 |
|---|---|
| `01_inventory/ghidra_algo_xrefs.txt` | 段表 + 41,463 个定义字符串的 xref 两跳链；`protodesc_cold` 起止 `0x58e5f8–0x593053` |
| `01_inventory/ghidra_algo_decompile.c` | 12,092 行首轮伪代码：`FUN_0120e018`（打分主函数）、`FUN_0120dcf0` / `FUN_0120ccdc`（权重初始化）、`FUN_015e0450` |
| `01_inventory/ghidra_algo_vtables.txt` | RTTI 重建 11 个算法类 vtable：`TouchSpatialDecoder` / `PinyinCorrectionModel` / `BFSTokenDecoder` / `LatticePathIteratorFactory` 等 |
| `01_inventory/ghidra_algo_decompile2.c` / `3.c` | 冷函数重建与反编译（函数边界由 RTTI vtable 推出，非 Ghidra 原始定义） |
| `01_inventory/ghidra_algo_decompile4.c` | 最终定点 pass（18 个函数）：**`FUN_0120d5c4 = logaddexp`**、`FUN_00981e5c` 点—键矩形归一化距离平方 |
| `01_inventory/ghidra_algo_final.txt` | 9 个 `DAT` 常量实测值（`:3-11`）+ 嵌入默认参数表/xref。**注意**：其 TABLE 段把文件偏移误当 Ghidra 地址，读出的 float 全为垃圾值，已由 `GboardAlgoDefaults.java` 修正 |
| `01_inventory/ghidra_algo_defaults.txt` / `ghidra_algo_decompile5.c` | 修正地址后的默认参数表：`0x2193a78..0x2193ac0` = `1.0, 1.0, 5, 500, 25, -9.0, +3.0, +6.0, -100.0×4, 0, 1.0, 1.0, 8.0, -100.0, -100.0` |
| **`01_inventory/ghidra_algo_notes.md`** | **346 行定点线最终结论**：JNI 入口、`TouchSpatialDecoder` vtable、空间高斯、LM 组合公式、`GetNearestKeyIndexAndScores` 归属、`PinyinCorrectionModel` 纠错核心 |
| **`01_inventory/ghidra_algo_findings.md`** | 定点线正式报告：`logaddexp` 字节级核验、`sA/sB/sC` 完整式（符号已与本总纲 §5.4 统一）、runtime5 链归属判定、默认参数表、未解项清单 |
| `05_experiments/scripts/GboardAlgorithmDeepDive.java` / `GboardAlgoVtables.java` / `GboardAlgoCold.java` / `GboardAlgoFinal.java` / `GboardAlgoDefaults.java` | 5 个可复现 Ghidra 12.2 Java postScript |
| `05_experiments/scripts/verify_lm_constants.py` | **9 个常量的 ELF 字节级核验**，运行输出 `9/9 constants verified` |

**已解出** [观察]：
- Viterbi 打分主函数、mode 0 / 1 策略、`logaddexp`、`p = clamp(p, 1e-4, 0.9999)`、`final = sC + sA + logaddexp(sB + log w, LM + log(1−w))`（§5.4）。
- **JNI 入口**：`nativeAppend` @ `0x11ca7b8` 把 `ScoredInput[]` 转 native vector 后虚调用 `(*engine+0x38)`；`nativeAddInputEdge` @ `0x11cab0c`。确认 Java 高斯 log 似然进入 native lattice。
- `TouchSpatialDecoder` vtable `0x2104ac8`、4 个虚方法；`zfun_12426a0` 用 `25.4/xdpi` 做毫米归一化并预存 `min(w,h)²` 门限。
- `PinyinCorrectionModel` 纠错核心 `zfun_123e0d4`：位图白名单门 + `model+0x50` 常量加性施加到两个分数字段 + expansion + 以「相对增量」把替换边加入 lattice。
- 拉丁 runtime5 侧：邻近键按索引静态预存（0x20 字节/键），归一化平方距离 < 门限才入选，打包成 `(uint32 idx, float score)`；`FUN_015e91e0` 构建 TFLite 输入 `serving_default_firstframeellipse_input:0` 等。

**链归属已澄清** [推断]：`FUN_015e0450` / `FUN_00981bc4` / `FUN_00981e5c` 的 `__FILE__` 是 runtime5 `key-correction-spatial-model.cc`，属**拉丁 Delight5**；中文 HMM 侧是 `TouchSpatialDecoder`。这**印证而非推翻**「两条互不相交路径」：中文链由 Java 预算分数经 `nativeAppend` 传入，拉丁链在 native 现算。旧版把 `FUN_015e0450` 标为「中文邻近键打分主逻辑」已更正。

**仍 [未知]**：`ScoredInput.score` 对应 `sA/sB/sC` 哪一项；中文 HMM 是否复用 `FUN_015e0450` 的部分 helper（未找到 xref）；`w` 在 `pinyin_qwerty_setting_scheme` 中的具体取值（无字段名映射，不能坐实 `0.1`）。

### 10.2 proto / 配置线（参数）

| 产物 | 内容 |
|---|---|
| `01_inventory/modelpacks/all_setting_schemes.txt` | 全部 setting / data scheme 的 wire 字段树 |
| `01_inventory/modelpacks/decoder_setting_field_matrix.tsv` | 5 份 `DecoderSetting`（qwerty/t9/handwriting/stroke/wubi）按 field number 对齐 |
| `01_inventory/modelpacks/proto_field_names.tsv` | field number → proposed name / semantics / 证据等级 |
| `01_inventory/modelpacks/decoder_param_semantics.md` | 字段语义、跨布局对比、`field 12` 多数据源权重表（`field7=50` 逐字节纠正）、新增 §4.4 Java 侧机制证据 |
| `01_inventory/modelpacks/descriptor_search_report.txt` | 证明业务 `FileDescriptorProto` **不存在**：FDP 起始扫描命中 **5 个**且全部落在 `protodesc_cold`（`cpp_features` / `descriptor` / `cpp_file_options` / `internal_options` / `json_enumvalue_options`），247 个 `FieldDescriptorProto` 命中全聚在 `0x48e000–0x49a000`；另含 45 个 `i18n_input.engine.hmm.proto.*` 全名表与 9 个邻域 dump |
| `01_inventory/modelpacks/pinyin_qwerty_setting_decode.txt` / `data_scheme_decode.txt` | 中文全键盘配置与 43 条数据注册表原始解码 |
| `05_experiments/scripts/parse_all_schemes.py` / `parse_proto_descriptors.py` / `decode_raw_proto.py` | 可复现解析脚本（后者已修 FDP 检测 bug：长度字节 `0x31` 曾被正则吞进文件名，漏掉第 5 个 proto） |

**硬天花板** [观察]：业务 proto 用 lite runtime，`FileDescriptorProto` 被裁剪，`field number → 字段名` 全部只能 `[推断]`，不能字节验证。
**已确认数值**：`10.21=-2.3`、`10.36=0.1`、`10.37=-0.7`、`10.40=3`、`10.51.4.*=-9/-8.5/-2`（仅 qwerty，即 `PinyinCorrectionModel` 只装全键盘）；`field 12` 在 qwerty/t9/handwriting 三布局字节完全一致 = 布局无关的全局多数据源配置。
**机制升级 [观察]**：Java 侧 `ixj.java:35-37/68/77`、`gfy.java:12`、`hip.java:134-139/626/643/774-777`、`hix.java:66/70/78/95` 坐实「数据源名 → 整数索引 → 位掩码」的候选组织方式（E19、§4.4）。
**三处字节级修正**：type 5 的 22 条 = 13 fuzzy + **4** reverse_initial + **4** reconversion + 1 initial（旧版误写 5）；`field 1.3` 是装载格式标识（pinyin=2 / wubi=5），**非全表恒为 2**；type 9 逻辑注册名为 `zh_t_i0_pinyin_android_bigram_model`，`libpinyin_data_bundle.so` 是顶层 field 2 的 bundle 库名（旧版「早期独立 native bundle」推断已撤回）。
**仍 [未知]**：`field 12` 权重方向、`field7=50` 语义、整数与浮点权重是否同量纲、2/4/7 三种编码如何对接掩码机制。

### 10.3 数据格式线（词库）

| 产物 | 内容 |
|---|---|
| `01_inventory/modelpacks/zh_CN_hmmpack_files.tsv` | 公开包 70 个文件的大小 / 头 magic / sha256 前 16 位 |
| **`01_inventory/modelpacks/00_data_format_report.md`** | **24 KB 总报告**：逐格式字节布局、词典/LM 可分离性、替换后失效参数、词库时效性、6 项 [未知] 卡点 |
| `01_inventory/modelpacks/hmmpack_format_notes.md` / `hmmpack_containers.tsv` | 逐文件容器头、marisa blob 偏移/长度/keys 数（71 行） |
| `01_inventory/modelpacks/pinyin_syllables.tsv` | 424 个共享音节 token + `token_character` 各声调代表汉字 |
| `01_inventory/modelpacks/shuangpin_keymaps.tsv` / `shuangpin_syllable_codes.tsv` / `shuangpin_codes.tsv` | 6 套公开键位表、音节→双拼码推导 + `in_gboard` 校验位、7 套 token 字典全部输入码 |
| `01_inventory/modelpacks/fuzzy_expansion_maps.tsv` | 12 组模糊音 / reconversion expander 头部计数与推导映射（494 行） |
| **`01_inventory/modelpacks/dictionary_samples.txt`** | **各词典词条样例 + 新词时效性命中测试** |
| `05_experiments/scripts/parse_hmmpack.py` | 624 行可复现解析脚本（`marisa_trie.BinaryTrie`，唯一三方依赖 `marisa-trie`） |

**已实测** [观察]：
- 主词典 `pinyin_system_dictionary`：`BinaryTrie` 从 `0x105508` 枚举 **470,451 个 UTF-8 明文词条**，其中 276,129 个含汉字；`pinyin_bigram` 内嵌 58,091 中文 + 4,968 拉丁 unigram 词表；`pinyin_token_bigram` = 424 个共享音节；emoji 词典 2,440 条；笔画词典 101,320 条。
- 6 套双拼公开键位生成码对 GBoard token 字典命中率 **98.6%–100%** → 键位可自建；模糊音 expander 头部计数与规则推导吻合（`en_eng=40` / `in_ing=24` / `ian_iang=22` / `uan_uang=38`），是 token→token 映射。
- `word_explanation` 是 7,589 行 / 6,800 唯一字的单字解释表，不是词库；`data_scheme` 的 type 26 是 424 音节 token 表、type 9 才是 `BigramModel`。

**词库时效性 = 2022–2023 年快照** [推断，证据 [观察]]：基础/老词 21/21、2010s 19/21、2020+ 20/34 命中；缺 `ChatGPT / 大模型 / 新质生产力 / 低空经济 / 冰墩墩`。**早期「key 是二进制编码」「时效性 [未知]」口径已作废**，纠正过程见 §3.3。

**仍 [未知]**：主词典前置 1.07 MB / 尾部 2.16 MB payload、`ForwardTokenDictionary` 与 expander 的 13 字节定长记录流、`token_id_table_shuangpin_*` 尾部 960 B、`BigramModel` 概率数组、`PostprocesseTable` 语义。

### 10.4 对「数据有开源的、GBoard 词库也不一定最新」的回答

**用户的两个判断都对，而且现在都有字节级证据。**

1. 「数据现在有开源的」→ 70 个文件里绝大多数是公开规则或开源格式：内嵌的是标准 marisa-trie / darts-clone，6 套双拼键位经 98.6%–100% 交叉验证就是公开方案，12 组模糊音可按规则重建，424 音节表可直接用。
2. 「GBoard 中文词库也不一定是最新的」→ 实测约 **2022–2023 年快照**：命中「微信 / 人工智能 / 新冠 / 元宇宙 / 具身智能」，缺「ChatGPT / 大模型 / 新质生产力 / 低空经济 / 冰墩墩」（§3.3）。

按「是否必须来自 Google」切两半：

| 类别 | 文件 | 处置 |
|---|---|---|
| **公开规则，可自建** | 424 共享音节、517 全拼码、6 套双拼键位、12 组模糊音、postprocess 规则、拼音切分 | 用 rime-ice / 公开双拼表自建，**不需要 GBoard 数据** |
| **Google 专有统计资产** | `pinyin_system_dictionary`（470,451 条，2022–2023 快照）、`pinyin_bigram`（58,091 中文词概率表，5.3 MB） | 换成开源词频 / 自统计语料；格式不必复刻 |

而且 **词典与 LM 可分离**：LM 中文词表 58,091 远小于系统词典中文词条 276,129，输入编码层（音节 / 双拼 / 模糊音 / 纠错模型 / `BFSTokenDecoder`）与词库内容完全解耦，可原样保留。

因此结论不是「Gboard 词库可能不新所以凑合用」，而是 **「根本不需要复用」**：机制层（§6）一行不改，数据层整体用开源词库替换，参数层按新词频重新标定 `p` 与 `-9/-8.5/-2`。GBoard 公开包只保留「离线对标基准 + 参数初值」两个用途，顺带绕开许可风险（见 `10_model_reuse_decision.md` §5）。
