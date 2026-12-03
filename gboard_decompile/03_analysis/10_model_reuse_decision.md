# 10 · 模型复用决策：iOS 端可还原程度与数据获取路径

> 新增于 2026-11-15，属第一阶段静态逆向的延伸决策分析。**仍未写任何 VoiceKey iOS 代码。**
> 标记沿用 `08_evidence_ledger.md`：`[观察]` = APK / 设备 / 下载物直接可见；`[推断]` = 由证据推得、待 native 反编译确认；`[未知]` = 静态证据不足。

## 0. 结论速览

**不需要在「自研」和「复用」之间二选一。** 本轮实测证明：

1. 不复用 GBoard 模型，**机制层面可还原到约 90%**：高斯邻近键打分、事件结构、按 IME 静态装配、lattice 解码框架、literal candidate 保护、双拼/模糊音表、阈值结构全部有可读证据。
2. 真正决定「效果」的只剩两项：**词典 / 语言模型质量**，以及**空间分数与 LM 分数的量纲组合与阈值标定**。
3. 这两项现在**都能拿到可核验的实物**：GBoard 的中文 HMM 数据包是公开 CDN 直链，无需 root、无需备份、无需破解下载协议；包内含真实 `DecoderSetting` protobuf（浮点阈值）、6 套双拼表、12 个模糊音表、MarisaTrie 词典与 BigramModel。
4. 因此最优路径是：**用自有 rime-ice 数据实现主链路，把 GBoard 公开模型包当作离线「对标基准 + 参数标定集」；只有在 A/B 实测不达标时，才考虑引入其词典/LM 数据（且不建议随 App 分发）。**
5. 用户提出的小米备份路径**基本走不通**：备份配额硬编码 4 MiB，而中文 HMM 包 11 MB / 16.5 MB；设备未 root，`run-as` 不可用。备份能拿的是用户词典与设置，不是模型。
6. Ghidra 12.2 全量分析已完成（71,090 个函数），反编译 `FUN_012e32e0` **解出真实阈值默认值**：`dominate_threshold_for_advantage_over_other_candidates = +0.693149984 ≈ +ln2`、单词补全阈值 `−8.0` 等。这为 iOS 端 P0 的 literal gate 提供了可直接使用的初值，也把 §2.1 对「正常按钮排后面」的解释从推断坐实为数值证据（见 §4）。

---

## 1. 本轮新增可核验事实

| # | 事实 | 直接证据 | 等级 |
|---|---|---|---|
| 1 | Ghidra 12.2 headless 可用 | `/opt/homebrew/Cellar/ghidra/12.2/libexec/support/analyzeHeadless`（自带 JDK 25），参数含 `-analysisTimeoutPerFile` / `-max-cpu` / `-postScript` | [观察] |
| 2 | 连接的设备 | `2206123SC` / Android 15 / MIUI V816；GBoard `18.5.10.993608717`，`versionCode=176050038`；**比反编译样本 18.5.9 / 176049982 新一个小版本** | [观察] |
| 3 | 允许备份但拿不到模型 | `AndroidManifest.xml`：`allowBackup="true"`、`backupAgent=com.google.android.libraries.inputmethod.backup.BackupAgent`；`nfz.java:19` `public long c = 4194304`（4 MiB），`:31-34` 单文件超配额直接跳过；`nfv.java:90-111` 只把 `reserved_for_backup_files/backup_tmp_{data,file}` 交给 `FileBackupHelper`；`adb shell id` = `uid=2000(shell)`、`su` 不存在、`run-as` 报 `package not debuggable`、`/data/data/...` Permission denied、`/sdcard/Android/data/...` 不存在 | [观察] |
| 4 | 中文 HMM 包公开可下载 | Java 源码硬编码 `https://www.gstatic.com/android/keyboard/hmmpack/2025090313/metadata_2025090313.json` → HTTP 200；4 个 locale（zh_CN / zh_HK / zh_TW / ko）；`zh_CN_2025090307.zip` 直链 HTTP 200、11,153,813 B、约 17 MB/s，已落盘 | [观察] |
| 5 | 包内容 | 70 个文件、解压共 16,552,692 B；核心：`pinyin_bigram` 5.32 MB、`pinyin_system_dictionary` 4.89 MB、`wubi_system_dictionary` 2.33 MB、`chinese_hwr_model` 2.04 MB、`stroke_token_dictionary` 786 KB、6 × `tokens_shuangpin_*` + 6 × `token_id_table_shuangpin_*`、**13 个 `pinyin_fuzzy_expansion_*`（12 组可勾选模糊音 + 1 个 `default`）** | [观察] |
| 6 | 文件格式头 | `MarisaTrie`（开源 marisa-trie）、`DartsCloneTrie`（开源 Darts-clone）、`BigramModel`、`ForwardTokenDictionary`、`InMemoryTokenExpander`、`DirectMappingTokenExpander`；多处 `We love Marisa.` magic | [观察] |
| 7 | `data_scheme` 是资源注册表 | `decode_raw_proto.py` 解出 40+ 条 `{type, name, version, filename}`，逐条对应 `ixj.java` 的 7 个 token dictionary 名与 6 个双拼方案 —— **补齐了 `05_shuangpin.md` 中「双拼键位表不在 APK 内」的缺口：它们随 hmmpack 下载** | [观察] |
| 8 | `pinyin_qwerty_setting_scheme` 是 `DecoderSetting` protobuf | 1,034 B；含引擎名 `zh-t-i0-pinyin-x-f0-delight`、`BFSTokenDecoder`、`PinyinCorrectionModel`、字母表 `abcdefghijklmnopqrstuvwxyz`、模糊音对 `h↔f` / `l↔n` / `n↔l`，以及真实浮点参数 `-2.3`、`0.1`、`-0.7`、`3.0`、`-9`、`-8.5`、`-2`、`1e-5`、`0` | [观察] |
| 9 | native 侧 proto 名可对齐 | `01_inventory/native_strings.txt` 含 `i18n_input.engine.hmm.proto.DecoderSetting` / `TouchSpatialDecoderSetting` / `TokenDecoderSetting`，以及 `N10i18n_input6engine3hmm21PinyinCorrectionModelE`、lattice `InputEdge` / `ScoredEdgeComparator` / `LatticeBestPathToEndRecorder` 的 RTTI 签名 | [观察] |

> 交叉验证：`key_correction_tflite_model_superpacks_manifest_url` 在 `ibg.java:23` 默认值是空串（由 Phenotype 下发），所以「照下载逻辑抓 TFLite 模型」需要抓包或读设备 Phenotype 配置；**但中文全拼/双拼路径用的是 HMM + TouchSpatialDecoder，不依赖这套 TFLite ranker**（见 `02_spatial_correction.md`），这个缺口对本次移植范围不阻塞。

---

## 2. 「不复用模型」能还原到什么程度

| 层 | 还原度 | 已有证据 | 剩余缺口 |
|---|---|---|---|
| 几何打分（各向异性二维高斯、邻键集合、`scoreMargin`） | **≈100%** | `qif.java` / `qhy.java` / `tjz.java`；`σx²=0.0075·(1.5W_mm)²+1.68`、`σy²=0.0108·(1.5H_mm)²+1.33`；`fractions.xml` `0x7f0a0003=0%` | 无。可直接按公式实现 `SpatialTapModel` |
| 事件结构与装配（一次点击 → `ohe.b[]/ohe.g[]`） | **≈100%** | `SpatialModelMotionEventHandler.java:194/206`、`pmm.java:247-264`、8 个框架 XML | iOS 侧触摸采样点 `qcp[]` 的映射需自己设计 |
| 解码框架（lattice、Viterbi/BFS、best-path） | **≈85%** | native RTTI：`Lattice<InputEdge, ScoredEdgeComparator, true>`、`BFSTokenDecoder`、`LatticeBestPathToEndRecorder`；`da_trie.cc` / `louds_ngram_model_reader.cc` | ~~`ScoredInput.score` 与 LM 分数组合公式~~ → 已解（§4.3 第 1 项 / `11_core_algorithms.md` §5.4）；残留：`score` 字段偏移对应关系、真机阈值标定 |
| 纠错 gate 策略（literal 一等公民、触发判定、优势阈值、撤销） | **≈80%** | `03_decoder_and_ranking.md`、`03_config_and_flags.md`、238 个 Phenotype flags | 阈值语义与默认值需 Ghidra + 真机标定 |
| 双拼 6 方案 / 模糊音 12 组 | **100%** | 本轮下载包内 `tokens_shuangpin_*` / `token_id_table_shuangpin_*` / `pinyin_fuzzy_expansion_*` + `data_scheme` | 二进制表结构（固定 header + 位图/uint32 数组），可用 Ghidra 或按 header 解 |
| 词典 + 语言模型 | **0% 等价** | 包内 `MarisaTrie` 4.89 MB + `BigramModel` 5.32 MB 是质量核心 | 必须替换为自有数据，或决定复用 |
| TFLite trigger/rank 模型 | **不需要** | 属拉丁 Delight5 路径（`inputmethod/keyboard/decoder/autocorrection/*`）；中文 HMM 链经 `ScoredInput[]` 进 `i18n/input/engine/hmm/**`，由 `PinyinCorrectionModel` / `AutoCorrector` 自行处理纠错，不走 TFLite trigger/rank | 无 |

### 2.1 直接解释「正常按钮反而排在后面」

`09_port_to_ios.md` 记录过 VoiceKey 未提交补丁 `rime-adjacency-correction.patch`：把 `kCorrectionCredibility` 从 `log(0.01) ≈ -4.61` 提到 `log(0.5) ≈ -0.69`，并按错键数给 50% / 20% / 10% / 5%（≈ `-0.69 / -1.61 / -2.30 / -3.00`），同时把静态邻键表扩大、`ToleranceSearch(..., 5)` 放宽。

本轮解出的 GBoard `PinyinCorrectionModel` 参数是 `-9` / `-8.5` / `-2`（log 域），同一 `DecoderSetting` 里还有 `-2.3` / `-0.7` / `0.1` / `3.0`。**[推断]** 方向很清楚：GBoard 对「替换了按键」这一事实施加的是**很重的 log 域代价**，并且字面候选是一等公民、由独立优势阈值决定是否替换；而 VoiceKey 补丁把替换代价抬到接近「几乎不罚」，纠错候选自然容易压过原样候选。也就是说，用户遇到的排序倒挂**主要不是邻键表或几何分数的问题，而是 gate 与惩罚量纲的问题** —— 这一点即使完全不复用 GBoard 模型也能修。

建议修的顺序（与模型无关，P0 优先级最高）：

1. **P0**：literal / 原样输入作为独立候选全程保留，绝不和纠错候选混在一张分数表里取第一；是否替换由独立 gate 决定。
2. **P1**：高斯分数只作为「替换代价」进入 lattice，不直接决定展示顺序。
3. **P2**：引入 bigram 上下文（可从 rime-ice 语料离线统计，格式可参考 `BigramModel`），让「根据输入内容智能纠错」真正成立；只有 unigram 词频时，纠错 gate 缺少后验依据。
4. **P3**：阈值用真机 A/B 标定，先用 GBoard 公开参数做初始值与对照基线。

---

## 3. 如果效果不好，复用什么、怎么拿

| 路径 | 可行性 | 能拿到什么 | 结论 |
|---|---|---|---|
| 小米备份 / 恢复 | **低** | 用户词典、设置、少量 providers 指定文件（总配额 4 MiB） | 拿不到 11 MB 模型包；设备未 root、`run-as` 不可用；不划算 |
| 按 APP 下载逻辑自下载 | **已验证可行** | `hmmpack` 全量中文数据（词典、bigram、双拼表、模糊音表、setting scheme），以及 `dictionarypack` 890 个拉丁包 | **推荐**。manifest + zip 直链，HTTP 200，无需设备与授权 |
| Ghidra 反编译 `.so` | 可用（已启动） | 不产生数据，但能读出格式、量纲、阈值、proto 字段语义 | 与下载路径**互补**：下载给数据，Ghidra 给读法 |

复用对象分级（按风险从低到高）：

- **A 级（最推荐）**：只复用**参数与结构** —— `pinyin_qwerty_setting_scheme` 的浮点阈值、token 表布局、`BigramModel`/MarisaTrie 的组织方式。用于离线对标与自研实现标定，不把 Google 数据带进产品。
- **B 级**：把词典/LM 数据放在本地研究环境，做影子解码对比（同一批输入串，比较 GBoard 解码结果与 VoiceKey 结果），量化差距来源。
- **C 级（不建议）**：把 GBoard 词典/LM 打包进 VoiceKey 分发。这些是 Google 专有数据，manifest 里带版本号与校验值，存在明确的许可/版权风险，需自行做法务判断；本分析不构成使用授权。

---

## 4. Ghidra 实测结果（已完成，阈值默认值已解出）

分析已完成：545 秒全量自动分析成功（`/AARCH64` ELF，368 个外部符号未解析属正常），**从 stripped 库恢复 71,090 个函数**。Ghidra 12.2 默认未启用 PyGhidra，`.py` postScript 被拒，因此改用原生 Java 脚本（无需额外装包）：

```bash
# 首次：导入 + 全量分析（已完成，项目保存在 00_artifact/ghidra/gboard_1859）
analyzeHeadless <proj_dir> gboard_1859 -import <...>/libintegrated_shared_object.so \
  -overwrite -max-cpu 4 -analysisTimeoutPerFile 2400

# 后续：只读打开已保存项目跑 postScript
analyzeHeadless <proj_dir> gboard_1859 -process libintegrated_shared_object.so \
  -noanalysis -readOnly -scriptPath 05_experiments/scripts \
  -postScript GboardCorrectionXrefs.java
analyzeHeadless <proj_dir> gboard_1859 -process libintegrated_shared_object.so \
  -noanalysis -readOnly -scriptPath 05_experiments/scripts \
  -postScript GboardDecompileTargets.java
```

### 4.1 关键字符串的 xref 入口 [观察]

`01_inventory/ghidra_correction_xrefs.txt` 记录 11 处命中；多数字符串通过 `.data` 指针表间接引用（xref 数为 0–2），但已定位到几个可继续深挖的函数：

| 字符串 | 引用函数 / 位置 | 意义 |
|---|---|---|
| `dominate_threshold_for_advantage_over_other_candidates` | `FUN_012e32e0` @ `0x012e3b08` | **默认值表所在函数**（见 4.2） |
| `GetNearestKeyIndexAndScores did not return nearby keys` | `FUN_015e0450` | **拉丁 runtime5 空间模型**的邻近键取分（中文 HMM 侧另为 `TouchSpatialDecoder`，链归属见 E21） |
| `PinyinCorrectionModel` / `pinyin_correction_model.cc` | `_INIT_658` @ `0x012410f0` | 同一初始化单元，拼音纠错模型构造入口 |
| `literal_candidate_score` / `nearby_substitution_num_v2` | `0x022461c8` / `0x022462c8`（相邻） | 同一张 ranker 特征名表，佐证 `iZX.dict` 定性 |
| `i18n_input.engine.hmm.proto.TouchSpatialDecoderSetting` | `0x021ee8a0` | proto message 名锚点 |
| `AndroidDecoderWrapper::PerformKeyCorrection` | `0x0131d800` | 拉丁侧 key correction 入口 |

`.so` 里另外核到一批同包 proto 名：`CorrectorSetting`、`SubStateDecoderSetting`、`Seq2SeqInputDecoderSetting`、`GestureLstmModelSetting`、`CandidateLimitByDataSource`、`CorrectionModelSetting`、`LoudsNGramModelMetadata`。

### 4.2 阈值默认值表 [观察]

`FUN_012e32e0` 的伪代码里是一连串 `FUN_012f9b18(float_bits, cfg, "flag_name", len)`（读配置、缺省用传入的 float 位模式）。把位模式解成 IEEE-754 后得到 **20 条默认值（8 条 float）**，完整表见 `01_inventory/ghidra_threshold_defaults.tsv`：

| flag | 默认值 |
|---|---|
| `dominate_threshold_for_advantage_over_other_candidates` | **`+0.693149984 ≈ +ln2`** |
| `dominate_threshold_for_single_word_completions` / `..._predictions` | `−0.693149984 ≈ −ln2` |
| `threshold_for_single_word_completions` | `−8.0` |
| `threshold_for_single_word_predictions` | `−1.05` |
| `nwp_local_one_step_threshold` | `−1.38` |
| `nwp_threshold_for_two_words_*` | `−1.5` |
| `num_completions_threshold` | `4`（int） |

**这是本轮最有用的落地参数**：GBoard 的「优势阈值」就是自然对数域的 `ln2`，即 top 候选要比其它候选高出约 2 倍概率才允许 dominate；单词补全还要额外过 `−8` 的重罚。这与 `PinyinCorrectionModel` 的 `−9 / −8.5 / −2`、`DecoderSetting` 的 `−2.3 / −0.7` 属于同一 log 域量级。对照 VoiceKey 未提交补丁的 `log(0.5) ≈ −0.69`：**补丁把替换代价压到了「几乎不罚」，而 GBoard 是 `−8 ~ −9` 的重罚 + `+ln2` 的独立优势门槛**。§2.1 对「正常按钮排后面」的解释因此从 [推断] 升级为有数值支撑的强证据。

> **范围边界**：`FUN_012e32e0` 属于 native 侧候选排序/自动纠错配置（与 `03_decoder_and_ranking.md` 讨论的是同一组 flag），主要服务拉丁 Delight5 路径；**不能直接当作中文 HMM 路径的参数**。中文侧的真实配置在 `pinyin_qwerty_setting_scheme`（`−9 / −8.5 / −2 / −2.3` 等），两者量纲一致但取值不同。iOS 实现可把 `+ln2` 作为 gate 初值，再用真机 A/B 标定。

### 4.3 仍未解出的 4 项

1. ~~`ScoredInput.score` 与 LM 分数的量纲组合公式~~ → **已解（结构层）[观察]**：`FUN_0120e018`（`ngram_viterbi_decoder_delegate.cc:0x83`）给出 `score = third + base + combine(lm, edge, mode)`；`FUN_0120d5c4` 证实为数值稳定的 `logaddexp`（`ghidra_algo_decompile4.c:91-121`），因此 `mode=0` 是 `score = base + third + log(p·exp(edge) + (1−p)·exp(lm))`，其中 `p = clamp(p, 1e-4, 0.9999)`（4 个常量实测值见 `ghidra_algo_final.txt:5-8`）；`mode=1` 是线性相加且仅 ngram delegate 支持。ngram 与 LSTM delegate 共享同一套权重逻辑。`log2e` / `383.0` / `ln2` 三个查表常数也已从 ELF 字节核实。仍 [未知] 的只剩：`ScoredInput.score` 对应 `sA/sB/sC` 中哪一项、`p` 在配置里的真实取值——均不影响公式结构。`FUN_015e0450` 归属已由 E21 澄清为拉丁 runtime5 侧。详见 `11_core_algorithms.md` §5.4。
2. `DecoderSetting` / `TouchSpatialDecoderSetting` 的 **field number → 字段名映射**：`decode_raw_proto.py` 目前只给出编号（如 `10.21 = -2.3`）；`.so` 里能找到 message 全名，但没找到完整的 `FileDescriptorProto` 明文（未命中 `decoder_setting.proto`）。
3. `MarisaTrie` / `DartsCloneTrie` / `BigramModel` / `ForwardTokenDictionary` 的二进制布局（B 级影子解码的前置条件）。
4. `touch_spatial_decoder.cc`、`PerformKeyCorrection` 的引用落在 `.data` 指针表而不在已识别函数内，需要按指针表反向定位真实实现函数。

**能力边界**：Ghidra 恢复了函数边界、xref、常量池与伪代码，但不会凭空恢复变量名、模板实例化语义或被 strip 的符号名；以上 4 项仍需按 4.1 的入口继续做定点分析，而非重跑全量。

---

## 5. 建议的决策 gate

| 阶段 | 做法 | 判定指标 | 不达标时 |
|---|---|---|---|
| M1 | 自研 `SpatialTapModel` + literal gate + rime-ice，完全不复用模型 | 正常键首位率、误纠率、快速连打串的整句正确率 | 先调 gate 惩罚量纲（见 §2.1），不要急着换数据 |
| M2 | 加自统计 bigram，用 GBoard `DecoderSetting` 参数作初始值与基线 | 与 GBoard 同输入的候选 Top1/Top3 一致率、排序倒挂率 | 进入 B 级影子解码，定位差距是数据还是公式 |
| M3 | 仅当 M2 差距主要来自数据，才评估引入其词典/LM | 本地 A/B 与许可评估 | 优先扩充自有语料，而非打包 Google 数据 |

> **本轮新增的硬依据（把 M3 的优先级进一步压低）**：主词典 470,451 个词条已可枚举为 UTF-8 明文，实测是 **2022–2023 年快照、非实时更新**——命中「微信 / 人工智能 / 新冠 / 元宇宙 / 具身智能」，缺「ChatGPT / 大模型 / 新质生产力 / 低空经济 / 冰墩墩」（基础/老词 21/21、2010s 19/21、2020+ 20/34，见 `11_core_algorithms.md` §3.3 与 E20）。因此 M3 即便许可上可行，也会把一份**停更于 2023 前后**的词库带进产品；rime-ice 可自行控制更新节奏。用户「GBoard 中文词库也不一定最新」的直觉已被实测证实，**默认路径就是 M1 → M2**。

---

## 6. 证据边界与未解决项

- **版本差**：静态分析样本 18.5.9 / 176049982，设备 18.5.10 / 176050038，hmmpack `zh_CN` 版本 `2025090307`。模型格式与参数可能随版本变化，落地前需用设备同版本复核。
- `decode_raw_proto.py` 只解 wire format，`10.21 = -2.3` 这类数值的**字段语义仍 [未知]**；Ghidra 在 `.so` 里核到了 `TouchSpatialDecoderSetting` / `CorrectorSetting` 等 message 全名，但未找到完整的 `FileDescriptorProto` 明文（未命中 `decoder_setting.proto`）。
- `PinyinCorrectionModel` 的 `-9/-8.5/-2` 与 VoiceKey 补丁 `log(0.5)` 的对比：Ghidra 已解出 native 侧 `dominate_threshold_for_advantage_over_other_candidates = +ln2`、`threshold_for_single_word_completions = -8`，**量纲一致、方向坐实**；但两者分属不同路径（拉丁 Delight5 排序侧 vs 中文 HMM `DecoderSetting`），不是等价参数，不可直接互相代入。
- 数据格式**大部分已解出**（容器头、内嵌标准 marisa-trie blob 偏移/长度、424 共享音节、6 套双拼码集、expander 头部计数、主词典 470,451 个 UTF-8 明文词条与 2022–2023 快照结论；见 `01_inventory/modelpacks/00_data_format_report.md` 与 E20）。仍 [未知] 的只剩主词典前置 1.07 MB / 尾部 2.16 MB payload、13 字节定长 join 表、`BigramModel` 概率数组、`token_id_table_shuangpin_*` 尾部 960 B、`PostprocesseTable` 语义——这些不影响「换开源词库」的可行性判断。
- TFLite key-correction 模型的 manifest URL 由 Phenotype 下发、本地默认空串，本阶段未抓包；对中文移植范围不阻塞。
- 许可与分发合规需用户自行判断，本文档只做技术可行性分析。
- **本阶段仍未写任何 VoiceKey iOS 代码，未 commit。**

---

## 7. 本轮新增交付物

| 路径 | 内容 |
|---|---|
| `01_inventory/model_manifests/hmmpack_metadata_2025090313.json` | 中文/韩文 HMM 包公开 manifest（4 条） |
| `01_inventory/model_manifests/dictionarypack_metadata_2026082418.json` | 拉丁词典包 manifest（890 条，无 zh） |
| `01_inventory/modelpacks/zh_CN_hmmpack_files.tsv` | 70 个模型文件：大小、header magic、SHA-256 前 16 位 |
| `01_inventory/modelpacks/pinyin_qwerty_setting_decode.txt` | `DecoderSetting` 全字段（134 行，含浮点参数） |
| `01_inventory/modelpacks/data_scheme_decode.txt` | 资源注册表全字段 |
| `05_experiments/scripts/decode_raw_proto.py` | 零依赖 protobuf wire-format 解码器（可复现） |
| `01_inventory/ghidra_correction_xrefs.txt` | Ghidra 导出的 11 处关键字符串 xref 与 proto 邻域候选名 |
| `01_inventory/ghidra_threshold_defaults.tsv` | 反编译 `FUN_012e32e0` 得到的 20 条 flag 默认值（8 条 float） |
| `01_inventory/ghidra_key_functions.c` | 6 个目标函数的 Ghidra 伪代码（2,808 行 / 123 KB） |
| `05_experiments/scripts/GboardCorrectionXrefs.java` / `GboardDecompileTargets.java` | 可复现的 Ghidra headless postScript（Java，无需 PyGhidra） |
| `05_experiments/scripts/ghidra_export_correction_xrefs.py` | Python 版 postScript 草稿；Ghidra 12.2 默认未启用 PyGhidra 故**未执行**，保留供启用 PyGhidra 的环境参考 |
| `00_artifact/modelpacks/` | 下载的 zip 与解压数据（`.gitignore` 已排除） |
| `00_artifact/ghidra/` | Ghidra 项目与 headless 日志（`.gitignore` 已排除） |

交叉引用：`01_architecture.md` §2、`02_spatial_correction.md` §3–§5、`03_decoder_and_ranking.md` §5、`05_shuangpin.md`、`06_dictionary_data.md`、`09_port_to_ios.md`。
