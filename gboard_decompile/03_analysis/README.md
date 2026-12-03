# 第一阶段分析结论：问题清单与状态

本目录是 GBoard 18.5.9 静态逆向的**核心交付**。`README.md`（上层）记录对象、目录与复现方法；本文件记录「问题有没有答清楚、答案在哪、证据在哪」。

**证据等级**：`[观察]` APK 内可直接读到的事实 / `[推断]` 多观察拼合、未经运行时验证 / `[未知]` stripped native 与服务端数据。每条结论都必须能回溯到 `08_evidence_ledger.md` 的 E 编号或 `04_excerpts/` 的逐字摘录。

---

## 1. Q1–Q12 状态

> Q12 是「下一步实施方案」而非逆向问题，答案见 `12_next_step_plan.md`；下表 Q1–Q11 保持静态逆向问题的原有编号。

| # | 问题 | 状态 | 一句话结论 | 主文档 |
|---|---|---|---|---|
| Q1 | 触摸坐标如何进入解码器？键盘布局如何传递？ | ✅ 已答 | `SpatialModelMotionEventHandler` 把 (x,y) 与键盘几何算成 `ohe.b[] + ohe.g[]`；HMM 经 `ScoredInput[]` 入 native，Delight5 经 protobuf `yyv`/`KeyboardLayout` 入 native | `02_spatial_correction.md` §3、§5；`04_excerpts/07_handler_assembly.md`；E1/E2/E14/E17 |
| Q2 | 邻近键候选与分数如何生成？ | ✅ 已答（公式级） | 每键一个各向异性二维高斯（mm 坐标），`σx²=0.0075·(1.5W)²+1.68`、`σy²=0.0108·(1.5H)²+1.33`；邻居半径 `1.2×min(常见键宽,键高)`；默认不按分数差裁剪 | `02_spatial_correction.md` §3.3–3.6；E3/E4/E15 |
| Q3 | 候选如何进词典/LM、如何排序、如何触发自动纠错？ | 🟡 部分 | 链路与模块清楚（token trie → static dictionary → n-gram LM → Viterbi/lattice；featurepool → TriggerPredictor/RankPredictor）；具体分值、模型结构与组合公式未知 | `03_decoder_and_ranking.md`；E6/E7/E16 |
| Q4 | 如何避免「正确输入被纠错候选压到后面」？ | ✅ 设计原则已答 | literal candidate 全程一等公民 + 独立「是否替换」判定 + `dominate_threshold` / `min_lm_score_improvement` 优势约束 + 相邻键替换单独计数 | `03_decoder_and_ranking.md` §4；E8/E16 |
| Q5 | 中文全拼链路、音节切分、模糊音在哪一层？ | 🟡 部分 | Java 只交 `(字符, 分数)`；音节切分与切分代价在 native token dictionary / BFS decoder；模糊音是 12 个 token expansion dictionary | `04_pinyin_full.md`；E9/E10 |
| Q6 | 双拼是否支持？如何实现？ | ✅ 已答 | 支持 6 种（智能 ABC / 小鹤 / 拼音加加 / 微软 / 紫光 / 自然码），加默认全拼共 7 方案；**与全拼共用同一个 HMM 引擎**，只换 token dictionary / token_id_table | `05_shuangpin.md`；E11 |
| Q7 | 两套解码栈关系与切换？ | ✅ 已答（装配层面） | **两条按 IME 定义 XML 静态装配、从事件处理器层就互不相交的路径**：HMM 系 IME 装 `SpatialModelMotionEventHandler` 并产出 `ohe.b[]/ohe.g[]`，拉丁 Delight5 装纯 `Latin5` 栈、只拿主按键+坐标；切换即换 handler 栈（含同一 IME 的子键盘）。层次一「三条源码树」与层次二「两条消费路径」互补、都要保留 | `01_architecture.md` §2；`02_spatial_correction.md` §2、§3.1；`04_excerpts/07_handler_assembly.md`；E12/E14/E17 |
| Q8 | 可配置开关与默认值？ | ✅ 已答（清单） | 238 个 Delight5 Phenotype flag + 用户设置 + `fractions.xml` 的 1 个资源层开关（默认 0% 关闭邻近键过滤） | `07_config_and_flags.md`；E15 |
| Q9 | 词典 / LM 数据来源与优先级？ | 🟡 部分 | MDD / superpack 按语言下发；APK 内 `iZX.dict` 是 federated 纠错 ranker 的特征 schema，不是拼音词典。**中文 HMM 包的公开 URL 与版本已实测拿到并下载**（`hmmpack/2025090313` → `zh_CN_2025090307.zip`），格式头为 `MarisaTrie` / `DartsCloneTrie` / `BigramModel`；二进制布局仍未知 | `06_dictionary_data.md`；`10_model_reuse_decision.md` §1；E13/E16 |
| Q10 | 不复用 GBoard 模型时 iOS 能还原到什么程度？模型数据怎么拿？ | ✅ 已答 | 机制层约 90%（几何/事件/解码框架/双拼/模糊音/literal gate 均可复刻），效果瓶颈只在词典/LM 质量与量纲标定；小米备份受 4 MiB 配额限制拿不到模型，公开 CDN 直链已实测打通；Ghidra 全量分析完成（71,090 函数）并解出 `+ln2` 优势阈值等默认值 | `10_model_reuse_decision.md` |
| Q11 | GBoard 的所有核心算法是什么？换开源词库后还能保留多少？ | ✅ 已答（算法层） | **12 步流水线**：几何打分 → `ScoredInput`/`InputEdge`（4 种输入来源）→ token 化与 expansion → lattice 双类边 → 纠错边注入 → Viterbi/BFS + 剪枝 → 多层 LM → 多源候选 → 排序 / literal gate；`103` 条 HMM 源码路径 + RTTI 模板实例还原出完整组件层次。**机制层 100% 不依赖其词库，参数层须重标定，数据层可整体替换**；Viterbi 打分公式已从 native 伪代码解出为 `mode=0` 的 log 域概率混合（`logaddexp` + `p` clamp）与 `mode=1` 的线性相加（§5.4）；**主词典 470,451 个 UTF-8 明文词条实测为 2022–2023 快照**，6 套双拼键位经 98.6%–100% 验证为公开方案（§3.3） | `11_core_algorithms.md` |

> **Q7 的最终修正（取代此前所有中间表述）**：早期「邻近键纠错是语言无关的公共输入层，两套解码器都拿到同一种带权候选」、以及中间版「1 个共享 Java 几何前端 + 2 条消费路径」**都不准确**。决定性证据是框架 XML 的静态装配：`SpatialModelMotionEventHandler` 只装配在带 `value="hmm"` 的 HMM 系 IME（全库 8 个框架），英文 US 链 `0x7f170158 → 0x7f1706c4 → 0x7f1707eb → 0x7f170493` 是纯 `Latin5` handler 栈、根本不出现该处理器；`defpackage/gbk.java:42` 也只取 `ohe.b[0]`，全文无 `oheVar.g`。因此**不存在共享几何前端**，`ohe.g` 的多候选分数只在 HMM 路径产生。另注意 `libs/latin5/LatinIme` 只是 IME 外壳类名（韩文 HMM IME 也用它），不能据此判定引擎归属。
>
> **门控边界**：`ohe.b[]/ohe.g[]` 仅在 HMM 系 IME 产生；其中**仅日文 Mozc 链 `0x7f170ec0`** 额外受 `pref_key_auto_correction` 门控（关→Basic 不产生、开→SpatialModel 产生），中文拼音等其余 7 条链为裸声明、无条件产生，与自动纠错开关无关。已作废、不得写入：「仅在自动纠错开启时产生」「仅在 HMM 系 IME 且自动纠错开启时产生」。

---

## 2. 三条最值得带进第二阶段的结论

1. **纠错发生在「按键那一刻」，不是事后模糊匹配**：在 HMM 系 IME 上，一次点击 = 一组 `(字符, log 似然)`，分数由 Java 框架层算好注入 `ohe.g`（`SpatialModelMotionEventHandler.java:194/206`），解码器把每组候选当 lattice 输入边与词典/LM 联合求最优路径。拉丁 Delight5 不装配该 Java 几何层、在 native 里自己重算；VoiceKey 全拼/双拼属于前者，只需复刻这一条前端。
2. **字面输入必须是一等公民**：不要把「原样拼音串解出的候选」和「纠错候选」混在一个分数表里排序取第一；用独立的触发/优势阈值决定是否替换（VoiceKey 现有补丁的副作用正源于此）。
3. **双拼不需要第二个引擎**：全拼/双拼共用 `zh-t-i0-pinyin-x-f0-delight`，只换 token dictionary。6 份方案就是 6 份静态键位映射表，VoiceKey 已有 7 份 `vk_sp_*.schema.yaml` 可直接作为数据来源。

---

## 3. 仍未解决（静态证据的天花板，留给第二阶段的真机行为标定）

- ~~`ScoredInput.score` 与 n-gram LM 分数的量纲对齐、组合方式~~ → **已解（结构层）[观察]**：`FUN_0120e018` 给出可配置的 `lm_score_combining_mode`；`FUN_0120d5c4` 证实为数值稳定的 `logaddexp`，所以 `mode=0` 是 `score = base + third + log(p·exp(edge) + (1−p)·exp(lm))`，`p = clamp(p, 1e-4, 0.9999)`；`mode=1` 为线性相加且仅 ngram delegate 支持。ngram 与 LSTM delegate 同构。三个查表常数已字节级核实（`log2e` / `383.0` / `ln2`）。仍 [未知]：`ScoredInput.score` 落在 `sA/sB/sC` 哪一项、`p` 的真实取值；`FUN_015e0450` 归属已澄清为拉丁 runtime5（E21），见 `11_core_algorithms.md` §5.4。
- `pinyin_correction_model.cc` 的代价表、`TouchSpatialDecoderSetting` 参数 → **数值已解、语义仍 [推断]**：`DecoderSetting` 给出 `-9 / -8.5 / -2` 三档纠错代价（`10.51.4.*`，仅 qwerty），但 lite runtime 无字段名，只能靠跨布局矩阵推断。
- ~~中文 HMM superpack 的 URL / 版本、6 份双拼 token 字典的实际键位表内容~~ → **已拿到实物、格式与词条均已解出**（见 `10_model_reuse_decision.md` §1、§7、`11_core_algorithms.md` §3）：外层 GBoard 自定义 header + 内嵌标准开源 marisa-trie；`BinaryTrie` 从 `0x105508` 枚举出 470,451 个 **UTF-8 明文词条**（276,129 含汉字），6 套双拼键位经 98.6%–100% 交叉验证确认就是公开方案。仍 [未知]：主词典前置 1.07 MB / 尾部 2.16 MB 词条 payload、13 字节定长 join 表、`BigramModel` 概率数组、`token_id_table_shuangpin_*` 尾部 960 B；`DecoderSetting` 字段精确命名受 lite runtime 限制不可恢复。
- ~~`TriggerPredictorConfiguration` / `RankPredictorConfiguration` 的阈值数值~~ → **部分已解**：Ghidra 反编译 `FUN_012e32e0` 得到 20 条 flag 默认值（含 `dominate_threshold_for_advantage_over_other_candidates = +0.693149984 ≈ +ln2`、单词补全阈值 `−8.0`），见 `10_model_reuse_decision.md` §4.2 与 `01_inventory/ghidra_threshold_defaults.tsv`；**边界**：这组值主要属拉丁 Delight5 排序侧，中文 HMM `DecoderSetting` 的字段语义仍未映射。`iZX.dict` 内 TFLite 模型结构、张量与权重仍 [未知]。
- 8 个布局 XML 的**原始资源名**被混淆不可还原（只能按资源 ID 检索）；各 XML `<if>` 的设备/语言包/实验组条件组合需真机求值；上层 IME 选择的总入口代码未定位。注：「拉丁全键盘是否启用 Java 空间模型」**已关闭（否）**，不再是未解决项（见 E17）。
- ~~双拼键位表数据~~ → 已随 hmmpack 拿到 6 × `tokens_shuangpin_*` 与 6 × `token_id_table_shuangpin_*`，并实测枚举 `flypy=480` / `ms=486`（含 `;`）/ `ziranma=507` 个两字母编码；仍 [未知]：`postprocess_table` / type 34 / `yxu.c=-5.0f` 含义、音节切分具体算法、简拼机制。
- **`field 12` 多数据源的数值语义**：机制已由 Java 侧坐实（E19：数据源名 → 整数索引 → 位掩码、候选带 `dataSourceMask`、`Math.min(...,50)` 封顶），但权重方向、`7=50` 语义、整数 `2` / 浮点 `4` 是否同量纲仍 [未知]。
- ~~GBoard 中文词库是否最新~~ → **已解出 [推断，证据 [观察]]**：约为 **2022–2023 年快照、非实时更新**。基础/老词 21/21、2010s 19/21、2020+ 20/34 命中；含「微信 / 人工智能 / 新冠 / 元宇宙 / 具身智能」，缺「ChatGPT / 大模型 / 新质生产力 / 低空经济 / 冰墩墩」。用户「不一定最新」的直觉被实测证实，换 rime-ice 等开源词库因此更可控（见 `11_core_algorithms.md` §3.3）。早期「key 是二进制编码、时效性 [未知]」的口径**已作废**。
- Phenotype 服务端下发后各 flag 的**实际生效值**（APK 里只有默认值）。

---

## 4. 交付物索引

| 文件 | 内容 |
|---|---|
| `01_architecture.md` | 两条按 IME 静态装配、互不相交的解码路径；三条源码树/两类消费路径的互补层次；模块边界与移植范围 |
| `02_spatial_correction.md` | ★ 邻近键高斯公式、参数、8 个框架 XML 的 IME 归属、两条路径的桥接证据 |
| `03_decoder_and_ranking.md` | 候选结构、多阶段打分、自动纠错触发、字面保护、`iZX.dict` 定性 |
| `04_pinyin_full.md` | 全拼链路、音节切分、模糊音、易误解点澄清 |
| `05_shuangpin.md` | 6 种双拼方案、共用引擎、token dictionary 切换 |
| `06_dictionary_data.md` | 词典 / LM / MDD / superpack 数据来源与移植约束 |
| `07_config_and_flags.md` | 238 个 flag、用户设置、资源常量、建议保留的可调参数 |
| `08_evidence_ledger.md` | 结论 ↔ 证据 ↔ 置信度台账（E1–E21；E17 handler 装配闭环、E18 native LM 打分、E19 多数据源位掩码、E20 词库词条与时效性、E21 native 链归属）与证据边界 |
| `09_port_to_ios.md` | 第二阶段 VoiceKey iOS 移植接口草案（**仅设计，不实现**） |
| `10_model_reuse_decision.md` | 模型复用决策：不复用时的可还原程度分层、三种数据获取路径实测对比、Ghidra 目标清单、M1–M3 决策 gate |
| `11_core_algorithms.md` | ★ 核心算法全景：103 条 HMM 源码路径分层、RTTI 组件、端到端 12 步、4 种输入来源、参数总表、**算法 / 数据解耦矩阵** |
| `12_next_step_plan.md` | ★★ **下一步实施方案**：把目标重锚为「自用好用的 iOS 全拼/双拼输入法」，给出体验指标、目标↔现状对照、「先不重写引擎」的决策、P0–P3 路线、参数初值、可复用产物、**停止逆向清单**与待拍板事项。`09_port_to_ios.md` 与之冲突时以本文为准 |
| `../04_excerpts/` | 7 份关键代码逐字摘录（含 `06_ranking_and_flags.md`、`07_handler_assembly.md`），标注源文件与行号 |
| `../01_inventory/` | 可检索的清单（native 字符串、源码路径、flag、资源 ID 映射） |
| `../05_experiments/` | 可复现脚本与命令 |

---

## 5. 边界重申

- 本阶段**只有静态证据**：无真机运行、无动态调试、无网络抓包。
- GBoard 为专有软件：本目录只记录**实现原理与设计思想**，不复制其代码、模型或词库。第二阶段是独立实现，词库用 VoiceKey 自有的 rime-ice 雾凇拼音（GPL-3.0，注意许可兼容）。
- **第二阶段尚未开始**：用户明确「第二阶段再在 VoiceKey 里复刻 iOS 版」；本轮没有改动任何 `ios/` 代码。
