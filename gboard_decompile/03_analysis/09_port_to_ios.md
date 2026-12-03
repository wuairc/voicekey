# 第二阶段移植接口草案（VoiceKey iOS）

> **状态：仅设计，不实现。** 第一阶段只做静态逆向；本文件把结论翻译成第二阶段可执行的接口与验收标准，**本轮没有改动 `ios/` 下任何代码**。
>
> ⚠️ **实施前先读 `12_next_step_plan.md`**：本文是「完整移植」视角的接口草案；面向「自用好用的 iOS 拼音输入法」的**取舍与实施顺序**以 12 为准。本文 §4 参数表、§5「键位表不在 APK 内 / 微软紫光共用键位」、§9「LM 量纲公式未知 / 阈值无法确认」已被第一阶段后续成果推翻，逐条对照见 `12_next_step_plan.md` §11。§1.2 病根诊断、§3 接口、§6 双轨 gate、§8 验收用例仍然有效。
>
> 移植范围按用户限定：**拼音全拼 + 双拼**。T9 / 笔画 / 五笔 / 注音 / 拉丁 Delight5 不在范围内。
>
> 依据：`01_architecture.md`、`02_spatial_correction.md`、`03_decoder_and_ranking.md`、`05_shuangpin.md`、`06_dictionary_data.md`、`07_config_and_flags.md`；每条参数都能回溯到 `08_evidence_ledger.md` 的 E 编号。

---

## 1. 现状盘点（VoiceKey 工作区，含未提交改动）

### 1.1 现有引擎

| 位置 | 现状 |
|---|---|
| `ios/Pinyin/` | Swift 包 `Pinyin`，封装 librime C FFI（`RimeFFI`），`PinyinEngine.start()` / `PinyinSession` |
| `ios/Pinyin/Sources/Pinyin/PinyinSession.swift:4-18` | `PinyinLayout = .qwerty / .t9 / .shuangpin(String)`；schema 名 `vk_pinyin` / `vk_t9` / `vk_sp_<scheme>` |
| `ios/Pinyin/rime/` | `vk.dict.yaml`、`default.yaml`、`vk_pinyin.schema.yaml`、`vk_t9.schema.yaml` 与 **7 个双拼 schema**：`vk_sp_abc / flypy / jiajia / mspy / sogou / ziguang / zrm` |
| `ios/Pinyin/.cache/rime-ice-2026.06.30.zip` | 词库来源 rime-ice 雾凇拼音（GPL-3.0） |
| `ios/Keyboard/Typing.swift` | `PinyinLoader`（预热/会话缓存/邻键纠错开关 `setCorrection`）、`Composer`（`type(Character)` / `candidates` / `select`） |
| `ios/Keyboard/KeyboardViewController.swift:1117` | `keypad.onTrack = { b, key, phase, touch in ... }`，已能拿到 `UITouch` 与按键对象 |
| `ios/Keyboard/TypingViews.swift:94` | `onTrack: ((KeyButton, Key, UITouch.Phase, UITouch) -> Void)?` |
| `ios/Keyboard/KeyboardViewController.swift:1650` | 已有 `key.convert(key.bounds, to: view)` 取键矩形的做法 → **键几何不需要从零造** |

**结论**：触摸坐标、键矩形、双拼方案表这三样基础设施已经存在，缺的是「把一次点击变成带权候选」以及「让解码器消费带权候选」。

### 1.2 未提交补丁与副作用定位

`ios/Pinyin/patches/rime-adjacency-correction.patch`（187 行，librime 源码补丁）做了三件事：

1. `syllabifier.cc`：`kCorrectionCredibility` 从 `log(0.01)` 提到 `log(0.5)`，并按错键数给 50% / 20% / 10% / 5% 的可信度；`ToleranceSearch(prism, current_input, &corrections, 5)`。
2. `corrector.cc`：把静态邻键表从「左右各 1 个」扩成「每键 5–8 个邻居」。
3. `script_translator.cc`：追加两条护栏 —— 短输入（`segment.end - segment.start <= 2`，即双拼单字）不做邻键纠错；`HasCorrection()` 为真时不造句，避免「拿按错的字拼整句」。

> **[推断] 这正是「有些正常的按钮反而排在后面」的成因**：把「事后按编辑距离扩展输入串」的纠错候选，用一个**统一的可信度常量**塞回同一张候选表，再按总分排序。正确输入与纠错候选没有分层，邻居又是一视同仁的离散集合（没有连续的空间似然），高频词一旦被纠错路径命中就会挤掉原样输入。补丁里那两条护栏是症状级缓解，不是根因修复。

### 1.3 与 GBoard 的根本差异

| | VoiceKey 现有补丁 | GBoard（本次移植目标） |
|---|---|---|
| 纠错时机 | 输入串已经成型后，在 syllabifier 里做 `ToleranceSearch` 扩展 | 按键那一刻，把物理点击展开成带权候选键 |
| 邻键权重 | 静态邻接表 + 统一/按错键数的离散可信度 | 每次点击的**连续**各向异性高斯 log 似然 |
| 候选排序 | 所有候选混在一张表里按总分取前 | literal candidate 一等公民，**独立判定是否替换** |
| 替换条件 | 无独立 gate（靠护栏间接抑制） | TriggerPredictor + RankPredictor + `dominate_threshold` + `min_lm_score_improvement` |
| 双拼 | librime schema 的 `spelling` 规则 | 可替换的 token dictionary，与全拼共用同一解码器 |

---

## 2. 目标架构

```
┌─ iOS 键盘视图层（已有） ─────────────────────────────────┐
│  onTrack(KeyButton, Key, phase, UITouch)                  │
│  key.convert(key.bounds, to: view) → 键矩形                │
└──────────────────────┬───────────────────────────────────┘
                       │ (x, y) + 键矩形 + 屏幕 px→mm
                       ▼
┌─ M1  SpatialTapModel ────────────────────────────────────┐
│  每次点击 → [(Character, Float logLikelihood)]            │
│  高斯 / 邻居半径 / scoreMargin，全部参数化                  │
└──────────────────────┬───────────────────────────────────┘
                       ▼  WeightedTap
┌─ M2  PinyinDecoder（新引擎，替换 librime 核心） ──────────┐
│  token trie（方案可替换） → 音节切分（带权 BFS）           │
│  → static dictionary → n-gram/bigram LM → lattice/Viterbi │
│  → 候选列表（每个候选带：文本 / 分数 / 是否纠错 / 来源）    │
└──────────────────────┬───────────────────────────────────┘
                       ▼
┌─ M3  AutoCorrectGate ────────────────────────────────────┐
│  literal 候选固定保留在第一梯队                            │
│  独立判定：优势阈值 / 相邻键替换次数 / 用户词频 / 输入长度  │
│  → 决定是否把纠错候选提到 literal 之前（默认：不提）        │
└──────────────────────┬───────────────────────────────────┘
                       ▼
┌─ M4  ShuangpinScheme（数据层） ──────────────────────────┐
│  6–7 份键位映射表 → 生成 token trie 变体                  │
│  与全拼共用 M2 的词典 / LM / 用户词典                      │
└──────────────────────────────────────────────────────────┘
```

**明确不移植**：Delight5（`runtime5/keycorrection/*`、TFLite smartkeys / triggering / federated ranker）、TNT、Mozc、语音解码、神经网络 LM、端侧 LLM、Phenotype 实验框架、GBoard 的任何词典/模型数据。

---

## 3. 接口草案（签名示意，非实现）

### M1 `SpatialTapModel`

```swift
struct KeyRect { let ch: Character; let minX, minY, width, height: CGFloat }  // px, 视图坐标系
struct WeightedKey { let ch: Character; let logLikelihood: Float }

struct SpatialTapConfig {
    var mmPerPixelX: Float          // 25.4 / xdpi；iOS 用 UIScreen 的 points→mm 标定
    var mmPerPixelY: Float
    var sigmaXCoeff: Float = 0.0075 // qif.java:90-92  [观察]
    var sigmaYCoeff: Float = 0.0108 // qif.java:93-96  [观察]
    var sigmaXFloor: Float = 1.68
    var sigmaYFloor: Float = 1.33
    var keySizeScale: Float = 1.5
    var neighborRadius2: Float = 1.44  // × min(常见键宽,常见键高)²
    var scoreMargin: Float = 0.0       // fractions.xml 0x7f0a0003 = 0% → 默认全保留
    var enabled: Bool = true           // 对应 pref_key_auto_correction 主开关
}

protocol SpatialTapModel {
    /// 一次按下：返回按 log 似然降序的候选键；第 0 个必须是被点中的主按键
    func candidates(at point: CGPoint, keys: [KeyRect], config: SpatialTapConfig) -> [WeightedKey]
}
```

要点：
- 坐标先换算成毫米；每键独立 `σx²/σy²`（键越大越宽容）。
- 邻居集合可按布局**预计算**（`qif.c[i][]` 的做法），点击时只算分数与排序，不遍历全键表。
- 功能键（Shift/空格/删除）不参与，走原有单键路径。
- `scoreMargin = 0` 时**不裁剪**；若后续要裁剪，只保留 `score >= top - margin`。
- 输出保持 `(字符, log 似然)` 与原样输入**一一对应**：主按键始终在 `candidates[0]`，供 M3 当 literal 线索。

### M2 `PinyinDecoder`

```swift
struct WeightedTap { let keys: [WeightedKey]; let timestamp: TimeInterval }

protocol PinyinDecoder {
    func append(_ tap: WeightedTap) -> Void          // 对应 nativeAppend(ScoredInput[])
    func removeLast() -> Void
    func candidates(limit: Int) -> [DecodedCandidate]
    func select(_ index: Int) -> String
    func reset() -> Void
}

struct DecodedCandidate {
    let text: String
    let score: Double
    let isCorrection: Bool        // 是否由非主按键路径解出
    let literalRaw: String        // 原样拼音串（供 M3 保底）
    let source: CandidateSource   // dictionary / userDict / prediction / completion
}
```

要点：
- **输入是「每次点击的一组带权字符」，不是单个字符** —— 这是与现有 `Composer.type(Character)` 最大的接口变化。
- token trie 按方案替换（M4），后续词典 / LM / 用户词典**完全复用**。
- 音节切分用带权 BFS：路径代价 = 各输入字母的空间分数 + token 代价；相邻键替换与一般替换使用**不同代价**（见 §6）。
- 候选必须携带 `isCorrection` 与 `literalRaw`，否则 M3 无法做字面保护。

### M3 `AutoCorrectGate`

```swift
struct CorrectionPolicy {
    var literalAlwaysPresent: Bool = true
    var minLMAdvantage: Double = /* 需行为标定 */   // 对应 post_correction_min_lm_score_improvement
    var minAbsoluteImprovement: Double = /* 需标定 */ // post_correction_min_improvement_for_nontrivial = 1.0 作起点
    var maxNearbySubstitutions: Int = 1
    var minInputLengthForCorrection: Int = 3        // 双拼 ≤2 字母不做纠错（沿用现有补丁护栏，但改为显式策略）
    var exemptUserDict: Bool = true                  // 用户词典/历史命中则不替换
}

protocol AutoCorrectGate {
    /// 输入 M2 的候选表，输出最终展示顺序；保证 literal 不被挤到纠错候选之后，除非判定通过
    func reorder(_ candidates: [DecodedCandidate], raw: String, policy: CorrectionPolicy) -> [DecodedCandidate]
}
```

### M4 `ShuangpinScheme`

```swift
struct ShuangpinScheme {
    let id: String                                  // flypy / zrm / mspy / abc / ziguang / jiajia / sogou
    let initialToKey: [String: Character]           // 声母 → 键
    let finalToKey: [String: Character]             // 韵母 → 键
    let zeroInitialRule: ZeroInitialRule            // 零声母 / 单字母音节
}
// 由 ShuangpinScheme 生成 M2 的 token trie 变体；切换方案只需重建 trie，不重建词典/LM
```

---

## 4. 参数初值（哪些能直接抄，哪些必须标定）

| 参数 | 初值 | 来源 | 置信度 |
|---|---|---|---|
| `sigmaXCoeff / sigmaYCoeff` | `0.0075 / 0.0108` | `qif.java:90-96` | [观察] 可直接用 |
| `sigmaXFloor / sigmaYFloor` | `1.68 / 1.33` (mm²) | 同上 | [观察] 可直接用 |
| `keySizeScale` | `1.5` | 同上 | [观察] |
| `neighborRadius2` | `1.44` | `qif.java:103-125` | [观察] |
| `scoreMargin` | `0.0`（不裁剪） | `fractions.xml:0x7f0a0003 = 0%` | [观察] |
| 主开关门控 | 关闭自动纠错即退回单键 | `0x7f170ec0.xml` 的 `0x7f140a1d = pref_key_auto_correction` | [观察] **仅该框架成立**：zh-CN 拼音框架 `0x7f170903.xml:7` 不受门控；VoiceKey 建议收敛成「一个开关同时关掉 M1 与 M3」，这是设计选择而非照抄 |
| `minLMAdvantage` / `minAbsoluteImprovement` | 从 `1.0` / `100.0` 起步 | `ifb.java` 的 Delight5 flag（**不同栈，仅作量级参考**） | [推断] 必须自行标定 |
| 邻近键替换代价 vs 一般替换代价 | 前者显著更小 | `nearby_substitution_num_v2` 与 `general_substitution_num_v2` 分开计数 | [观察]=机制存在 / [未知]=数值 |
| 空间分数 ↔ LM 分数量纲对齐 | 未知 | stripped native | [未知] 必须行为标定 |

> **不要**把 `spatial_kernel_param=4.0` / `language_kernel_param=0.33` 等 Delight5 Phenotype 值套到中文解码器上：那是另一条源码树（E3/E14）。

---

## 5. 双拼方案映射

| GBoard（6 种 + 全拼） | VoiceKey 已有 schema | 处理 |
|---|---|---|
| `quanpin` | `vk_pinyin.schema.yaml` | 全拼 token trie 基准 |
| `shuangpin_abc` | `vk_sp_abc` | 直接复用 |
| `shuangpin_flypy` | `vk_sp_flypy` | 直接复用 |
| `shuangpin_jiajia` | `vk_sp_jiajia` | 直接复用 |
| `shuangpin_ms` | `vk_sp_mspy` | 名称不同，语义对应微软双拼 |
| `shuangpin_ziguang` | `vk_sp_ziguang` | GBoard 用 `SHUANGPIN_MS_ZIGUANG` 位标志暗示微软/紫光共用键位状态（`qce.java:94`），可交叉核对两者键位表是否一致 |
| `shuangpin_ziranma` | `vk_sp_zrm` | 名称不同，语义对应自然码 |
| — | `vk_sp_sogou` | VoiceKey 多出的一份，保留即可，不属于 GBoard 范围 |

- GBoard 的键位表**不在 APK 里**（由 MDD 下发），只能用 VoiceKey 自己的 schema 生成（见 `05_shuangpin.md` §3、`06_dictionary_data.md` §5）。
- 双拼每音节只有 2 键，按错一个键的代价远大于全拼 → **为双拼单独标定邻近键替换代价**；`ixk.g()` 里对 9key 用 `-5.0f` 说明不同输入映射确实有独立参数 [推断]。
- 零声母 / 单字母音节需要按方案单独处理（微软/紫光的状态位是提示）。

---

## 6. 排序与字面保护：针对用户痛点的具体处方

这是第二阶段最该先落地的部分，也是替换 `rime-adjacency-correction.patch` 的判据：

1. **双轨候选表**：M2 输出时把「用主按键序列解出的候选」标为 `literal`，把「用到任何邻近键解出的候选」标为 `correction`，两者**不合并成一个分数表**。
2. **literal 固定占位**：`literal` 候选始终出现在第一梯队；`AutoCorrectGate` 只在判定通过时，才把某个 `correction` 候选**提升**到它前面，而不是靠排序自然挤出。
3. **独立判定条件**（全部满足才提升）：
   - `correction.score - literal.score >= minLMAdvantage` 且 `>= minAbsoluteImprovement`；
   - 相邻键替换次数 ≤ `maxNearbySubstitutions`，且**不**包含一般替换/漏字/换位；
   - 输入长度 ≥ `minInputLengthForCorrection`（双拼 ≤2 字母直接不纠错）；
   - `literal` 不在用户词典 / 高频历史里，或虽在但优势极大。
4. **可撤销**：被提升的候选标记「自动纠错」，空格/标点提交或退格可回退到 literal（对应 GBoard 的 `Undo auto-correct on backspace` / `enable_revert_auto_correct_on_pk`）。
5. **相邻键替换单独计价**：不要复用一个「错键数 → 可信度」的常量表；用 M1 给出的连续 log 似然做代价，越靠近键中心的邻居越便宜。
6. **删除静态邻接表补丁**：M1 上线后，`corrector.cc` 的扩展邻键表与 `ToleranceSearch(..., 5)` 应整体停用，避免两套纠错机制叠加。
7. **单一主开关**：把「自动纠错」做成一个开关，关闭时**同时**停用 M1（退回单键事件）与 M3（不做任何替换），而不是只调阈值。GBoard 在 `0x7f170ec0` 框架上正是这个语义（`pref_key_auto_correction` 决定用 `Basic` 还是 `SpatialModel` 事件处理器）；但它是框架级门控、不是全局（zh-CN 拼音框架不受控），VoiceKey 统一成一个开关更好用。对应现有 `PinyinLoader.setCorrection(_:)` 的位置，语义从「切换 librime 纠错」改为「切换整条加权链」。

---

## 7. 数据与词库

- **不复制 GBoard 数据**（专有、且主数据不在 APK 内）。用 VoiceKey 自有 `rime-ice` 雾凇拼音（GPL-3.0）转换出：
  1. token trie：输入字母序列 → 音节 token（全拼 1 份 + 双拼 6–7 份）；
  2. static dictionary：词 → token 序列；
  3. n-gram / bigram 统计：从词库词频起步，配合平滑；
  4. mutable dictionary：用户词、历史词频单独维护。
- 保留现有 `PinyinEngine` 的用户词典持久化与会话生命周期做法，避免重复踩 leveldb / 键盘扩展挂起时的文件锁问题（见 `PinyinLoader.suspend()`）。
- 许可：新增代码与词库的 GPL-3.0 兼容性需要单独确认（第一阶段不处理）。
- **算法 / 数据解耦的定量结论见 `11_core_algorithms.md` §6**：换开源词库后，机制层（几何打分、lattice、Viterbi/BFS、剪枝、literal gate）一行不改；只有参数层（替换代价、LM 权重、beam、优势阈值、数据源权重）必须重新 A/B 标定。GBoard 的 `DecoderSetting` 数值（`-9/-8.5/-2` 等）只能作初值，不能写死。

---

## 8. 实施顺序与验收

建议按可回滚的小步推进，每步都能与现有 librime 路径 A/B 对比（用开关切换，最终再移除旧引擎）：

| 步骤 | 内容 | 验收 |
|---|---|---|
| 2.0 基线 | 固定一组真机输入用例（含快速连打、按偏、双拼单字、用户词），记录现有候选顺序 | 有可复跑的对照表 |
| 2.1 M1 | 实现 `SpatialTapModel`，接入 `onTrack` 的触摸点与键矩形 | 单次点击产出 2–8 个带权候选，主按键恒为第 0 个；分数随偏移单调下降 |
| 2.2 M2 | 新解码器消费 `WeightedTap`，先做全拼 | 正确拼音串的候选顺序与 librime 基线一致；注入「按偏 1 键」时能给出正确词 |
| 2.3 M4 | 6–7 份双拼 token trie，复用词典/LM | 7 个方案切换不改解码器代码；双拼单字不被纠错抢位 |
| 2.4 M3 | literal 保护 + 优势阈值 | **回归用例**：用户原样输入的常用字/词始终在前 3，且不出现「正常按钮反而排在后面」 |
| 2.5 标定 | 用真机对比 GBoard 输出，标定 §4 中 [推断]/[未知] 参数 | 阈值有可复现的依据，不是拍脑袋常数 |

**关键验收用例**（直接对应用户抱怨）：
- 快速连打 `nihao` 时把 `n` 按到 `b`/`h`、`i` 按到 `u` 附近 → 仍能给出「你好」且排在合理位置。
- 原样输入 `shi` / `wo` / `de` 等高频单字 → 不得被任何纠错候选挤到后面。
- 双拼单字（≤2 键）→ 不触发邻键纠错。
- 用户词典里的词 → 不被替换。
- 关闭「自动纠错」开关 → 完全退回单键行为。

---

## 9. 风险与未知

- **静态证据天花板**：空间分数与 LM 分数的组合公式、`DecoderSetting` 各字段语义仍无法从静态证据确认。阈值数值已**部分**解出（Ghidra `FUN_012e32e0` 的 20 条拉丁侧默认值 + 中文 `pinyin_qwerty_setting_scheme` 的浮点参数），但拉丁侧与中文侧不可互相套用，落地仍须靠行为标定（见 `10_model_reuse_decision.md` §4、`11_core_algorithms.md` §5）。
- **替换引擎的代价**：用户计划完全放弃现有引擎；新 M2 需要自己处理用户词典、词频、简拼、中英混输等现有 librime 已覆盖的能力。建议保留 A/B 开关直至 2.4 通过，再移除旧路径。
- **范围外功能**：T9、笔画、五笔、注音不在本次范围；若保留现有 T9 路径，需要明确它继续走 librime 还是后续再迁。
- **iOS 坐标系**：GBoard 用 `xdpi/ydpi` 把 px 换 mm；iOS 拿到的是 points 与 `@2x/@3x` 缩放，需要自己标定 `mmPerPixel`，不能照抄常数。
- **许可**：GBoard 专有；rime-ice GPL-3.0；第二阶段实现必须是独立代码，不复制反编译产物。

---

## 10. 本阶段没有做的事

- 没有写任何 `ios/` 代码，没有提交任何 commit。
- 没有把 GBoard 的词典 / 模型打包进 VoiceKey；公开 hmmpack 仅作离线对标与参数初值来源（见 `10_model_reuse_decision.md` §5）。双拼键位表等二进制数据的解析现状见 `11_core_algorithms.md` §10 与 `01_inventory/modelpacks/`。
- 没有做真机运行、动态调试或网络抓包。
- 没有开始第二阶段实现；本文件只是接口草案，实施前应由用户确认范围与优先级。
