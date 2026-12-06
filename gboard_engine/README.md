# gboard_engine

按 GBoard Android 中文引擎的算法结构重新实现的拼音输入法引擎（纯 Swift，零第三方依赖），
支持 **全拼** 和 **小鹤双拼**，词库使用 **rime-ice 最新正式版 + 本地补充新词**。

iOS 键盘扩展（`ios/Keyboard/`）通过本包的 `PinyinEngine` / `TypingSession` 打字；算法依据见 `../gboard_decompile/03_analysis/`
（尤其是 `11_core_algorithms.md` 与 `02_spatial_correction.md`）。

## 1. 与 GBoard 的对应关系

| GBoard 组件 | 本引擎 | 说明 |
|---|---|---|
| `qhy.java` 各向异性高斯 + `qif.java` 参数 | `SpatialModel` | 公式与系数照搬（`0.0075 / 0.0108 / 1.68 / 1.33`，键尺寸 ×1.5，毫米归一化） |
| `ohe.b[]` 字面键 + 带权候选键 | `Tap.hitKey` + `[KeyAlternative]` | 字面键始终保留一个可比较的代价 |
| `BFSTokenDecoder` 音节切分 | `Decoder.buildLattice` | 全拼在音节 trie 上做 DFS；双拼按「声母键 + 韵母键」展开 |
| `ForwardTokenDictionary` 音节 token 表 | `PinyinTable` | 每个无声调音节一个 token id；词典以 token 序列为 key |
| `MarisaTrie` 系统词典（token-id key） | `PinyinDictionary` | 词条按 token 序列排序，用二分查找代替 trie 指针，加载后不复制 |
| `TokenExpander` 简拼 | 单字母 → 声母开头的全部音节 | 额外代价 `abbreviationCost` |
| `ViterbiDecoder` + `LatticeBestPathToEndRecorder` | 位置节点上的 Viterbi 组句 | 逐字母照搬作为兜底边，保证总有整句输出 |
| 字面候选保护 + 纠错优势门槛 | `Decoder.rank` | 含替换的候选加 `dominanceThreshold`；原样字母固定在第 2 位 |
| `PinyinCorrectionModel` 替换代价 | `substitutionCost` | 数值需按新词库重新标定（见 §4） |
| 中文引擎里的英文部分：`pinyin_system_english_dictionary` + 单字母 token 表，英文词和中文词用同一个语言模型比分数 | `EnglishDictionary` + `EnglishDecoder` | 不另起解码器，英文候选并进同一个候选列表排序，所以中英文可以混着输 |

## 2. 目录

```
gboard_engine/
├── Package.swift                      SwiftPM：库 GboardEngine + 命令行 gboard_cli + 测试
├── Sources/GboardEngine/
│   ├── SpatialModel.swift             空间模型、键盘布局（QWERTY）
│   ├── PinyinTable.swift              音节 token 表 + 小鹤码
│   ├── PinyinDictionary.swift         二进制词典（排序数组 + 二分查找 + 补全 top-k）
│   ├── Decoder.swift                  音节格、词格、组句、候选排序
│   ├── Engine.swift                   门面 PinyinEngine：一次解码
│   ├── TypingSession.swift            有状态的组字会话：逐键输入、退格、选词、分词符
│   ├── EnglishDictionary.swift        英文词频词典（字母序，前缀是连续区间）
│   ├── EnglishDecoder.swift           英文候选：字面词、纠错词、补全词
│   └── Resources/pinyin_table.tsv     构建工具生成的音节表
├── Sources/gboard_cli/main.swift      解码演示 + 抖动点击基准
├── Tests/GboardEngineTests/           单元测试（引擎 + 组字会话）
├── tools/build_data.sh                下载 rime-ice、补新词、调用 build_dict.py，产出词典
├── tools/build_dict.py                rime-ice 词表 → 二进制词典
└── build/                             构建产物：rime_ice_core.bin 等（已被仓库 .gitignore 忽略）
```

## 3. 构建与运行

```bash
cd gboard_engine

# 1) 生成词典与音节表（首次联网下载 rime-ice，版本与 sha256 固定在 tools/versions.env）
tools/build_data.sh

# 2) 编译（本机沙盒里 SwiftPM 的 manifest 沙盒不可用，需加 --disable-sandbox）
swift build --disable-sandbox -c release

# 3) 测试
swift test --disable-sandbox

# 4) 试一试
.build/release/gboard_cli --mode flypy   --keys nihc        # 你好（小鹤：ni + hc）
.build/release/gboard_cli --mode quanpin --keys nihao       # 你好（全拼）
.build/release/gboard_cli --mode quanpin --keys jintianwanshangchifan
.build/release/gboard_cli --mode flypy   --keys tigv        # 「提高」应为 tigc，故意按成邻键 v → 首屏仍纠正为 提高
.build/release/gboard_cli --mode flypy   --bench --sigma 1.0 --trials 10 --words 300
```

`build/rime_ice_core.bin` 是唯一需要的词典：rime-ice 的 base + ext + 8105 + others，加上本地 `extra` 新词，
共 89 万条、26 MB，按需分页加载，进程常驻内存约 23 MB。

rime-ice 另有一份 `tencent.dict.yaml`（约 98 万条长尾词），但它的列定义只有「词、权重」，没有注音，
无法按拼音检索，所以没有纳入。

## 4. 参数取值及其依据

全部参数在 `EngineConfig`，都是对数域代价（越小越好）。

| 参数 | 默认值 | 依据 |
|---|---|---|
| `spatial.*`（高斯系数、键尺寸缩放） | `0.0075 / 0.0108 / 1.68 / 1.33 / 1.5` | GBoard 逆向 [观察] 值，原样照搬 |
| `dominanceThreshold` | `ln 2 ≈ 0.693` | GBoard 拉丁侧默认值 [观察]；中文侧具体取值未知，用作初值 |
| `spatialWeight` | `0.5` | **本词库上的标定值**（见下方网格） |
| `substitutionCost` | `0.5` | **本词库上的标定值**。GBoard 自身的默认替换代价是 9.0，但那是与它自己的词典和 bigram 模型配套的量纲，不能直接套用 |
| `wordPenalty` | 自动 = `ln(Σ权重)` | 一元语言模型的归一化项，由词典实测（核心词典为 22.75） |
| `abbreviationCost` | `4.0` | 经验值：完整音节优先于简拼 |
| `completionCost` | `3.0` / 多出的音节 | 经验值 |
| `prefixLeftoverPenalty` | `3.0` / 剩余按键 | 标定值：完整覆盖输入的常用词排在只覆盖前缀的词之前；常用单字（飞、非）排在纠错词和补全词之前，逐字选词不用翻页 |
| `maxHomophonesPerEdge` | `500` | 一个读音的同音字全部保留（yi 有 124 个） |
| `maxPrefixCandidates` | `80` | 只覆盖输入前缀的候选最多留这么多，避免简拼得来的字挤掉当前读音的同音字 |
| `maxCandidates` | `600` | 候选总数上限；排序后才给入选词条生成文字，所以取大了也不慢 |
| `syllableBeam` | `16` | 音节格剪枝宽度 |

**替换代价与空间权重的标定网格**（小鹤双拼，300 个高频双字词 × 6 次抖动点击，σ 为每个坐标轴的抖动标准差；
键距约 5.3 mm）：

| 替换代价 | 空间权重 | σ=0mm Top1 / Top3 | σ=1.0mm Top1 / Top3 | σ=1.5mm Top1 / Top3 |
|---|---|---|---|---|
| 0 | 0.5 | 99.7 / 100.0 | 99.4 / 99.9 | 96.9 / 99.0 |
| **0.5（默认）** | **0.5** | 99.7 / 100.0 | 99.3 / 99.9 | 95.6 / 98.7 |
| 1 | 0.5 | 99.7 / 100.0 | 99.2 / 99.9 | 94.6 / 98.1 |
| 0 | 1.0 | 99.7 / 100.0 | 99.3 / 99.9 | 95.3 / 98.3 |
| 2 | 0.5 | 99.7 / 100.0 | 98.8 / 99.8 | 92.7 / 96.1 |

所有组合的「过度纠错率」（首屏是别的纠错词、而字面候选里明明有目标词）在低频词段（第 3000–3300 个高频双字词）
为 0–0.06%。选择 0.5 / 0.5 是在召回与安全余量之间的折中；如果希望更激进地纠错，把 `substitutionCost` 设为 0。

## 5. 当前效果（Release 构建）

| 指标 | 全拼 | 小鹤双拼 |
|---|---|---|
| 零误差输入时字面候选 Top1（零倒挂） | 100% | 100% |
| σ=1.0mm：目标词 Top1 / Top3 | 99.6% / 99.9% | 99.3% / 99.9% |
| σ=1.5mm：目标词 Top1 / Top3 | 98.1% / 99.6% | 95.6% / 98.7% |
| 过度纠错率 | 0% | 0% |
| 单次解码耗时（300 个双字词） | 约 0.6 ms | 约 0.9 ms |
| 26 键长句解码 | 约 6 ms | 约 8 ms |

测试口径：300 个权重最高的双字词，每次按键在键中心叠加正态抖动，命中键按落点所在矩形判定。
单元测试 8 个全部通过，其中包括「零误差输入 200+ 个高频词，第一名必须是字面候选」。

## 6. iOS 键盘里的接入

- `ios/project.yml` 把本包作为本地依赖加进键盘扩展，`build/rime_ice_core.bin` 与 `pinyin_table.tsv` 作为资源文件随扩展打包。
- `ios/Keyboard/Typing.swift` 的 `PinyinLoader` 在键盘出现时后台加载词典，`Composer` 包一个 `TypingSession`：
  把字母键的位置（`KeyRect`）和每次按键的落点交给引擎，候选接到候选栏。
- 选词、退格、分词符 `'`、原样上屏的规则都在 `TypingSession` 里，由 `swift test` 覆盖。
- 「邻键纠错」设置对应 `PinyinEngine.correction`；关闭后每次按键只当作按到的那个键。

## 7. 尚未实现
- **二元语言模型（bigram）**：现在只有一元模型，同音词按词频排序，整句里的字词组合不够准
## 英文候选与中英文混输

GBoard 的中文拼音引擎没有为英文另起一套解码器：英文词表和「一个字母一个 token」的 token 表接在同一个解码网络上，
英文词和中文词用同一套语言模型分数竞争。本引擎照这个思路做了简化版：

- **数据**：`tools/data/en_50k.txt`（hermitdave/FrequencyWords 的 OpenSubtitles 2018 英文词频前 5 万词），
  `tools/build_english.py` 编译成 `build/english.bin`（46,717 个纯小写字母的词，683 KB）。
- **三种英文候选**：字面词（打的字母正好是一个词）；纠错词（和打的字母只差一处：邻键替换按落点算代价，
  漏打、多打、相邻打反按固定代价；只打了一两个字母时不纠）；补全词（以打的字母开头的更长单词）。
- **计价**：英文词频按「占各自总权重的比例」换算到中文词典的量纲，再加固定代价 `englishCost`（默认 2.0）。
  标定结果：`hello`、`good`、`china` 在小鹤双拼下排第一，`ok` 第二；同时也是拼音的短词（`he`、`ma`、`ni`，
  全拼的 `man`、`she`）仍然中文在前。
- **中文状态**：英文候选和中文候选在同一个列表里，选英文词和选中文词一样整段上屏。
- **英文状态**：`PinyinEngine.decodeEnglish` 只出英文候选；字母原样上屏，候选栏给联想，点候选替换刚打的字母；
  按空格时如果打的字母不是词、而排第一的是一个只差一处的词（`teh` → `the`）就顺手改掉，补全词不自动替换。

命令行：`gboard_cli --keys hello` 看混输候选，`gboard_cli --english-keys teh` 只看英文候选。

  （例如「讨论吧 / 讨论把」）。rime 的 `zh-hans-t-essay-bgw.gram` 是现成的 bigram 数据，需要单独解析。
- **用户词典与自学习**、**模糊音**（GBoard 的 12 组开关）、**繁体 / OpenCC**、**词库更新后重新标定参数**。
- 模拟基准用的是理想化的高斯抖动，真实的快速打字误差分布要靠真机数据校准。

## 8. 许可提示

rime-ice 词库是 GPL-3.0。个人自用没有问题；如果将来要分发含有这份词库的构建，需要评估与仓库 Apache-2.0 许可的兼容性。
