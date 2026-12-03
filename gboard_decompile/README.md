# GBoard Android 输入法引擎逆向（第一阶段）

**目标**：弄清 GBoard 在全键盘快速输入时「按到邻近键也能智能纠错」的实现原理，以及中文**全拼 / 双拼**的引擎结构，为第二阶段在 VoiceKey iOS 端复刻提供依据。

**本阶段只做静态逆向与文档，不写移植代码。** 第二阶段的设计草案放在 `03_analysis/09_port_to_ios.md`。

---

## 1. 分析对象

| 项 | 值 |
|---|---|
| 应用 | Gboard - the Google Keyboard |
| 包名 | `com.google.android.inputmethod.latin` |
| 版本 | `18.5.9.993608717-release` (versionCode `176049982`) |
| 变体 | `arm64-v8a`, 120–480dpi, Android 12L+ |
| 发布 | 2026-11-05（APKMirror） |
| 文件 | `source_apk/com.google.android.inputmethod.latin_...apkm`（APKMirror 分包，46 MB） |
| `.apkm` SHA-256 | `aebb18d3979fa3efc8e0193a7f22171f0b4c31a80e5a204d0e51cee82aad6bdb` |
| `base.apk` SHA-256 | `201de03235fde4ab8cf8dc8343ff911c402cb06905cfbff22098a0656724c871` |
| `base.apk` 条目数 | 9145（解压后约 106 MB） |
| DEX | 4 个，`classes.dex` / `classes2.dex` / `classes3.dex` / `classes4.dex` |
| 主 native 库 | `lib/arm64-v8a/libintegrated_shared_object.so`（35 MB，stripped，但保留了 C++ 源码路径与 proto 名） |

---

## 2. 目录结构

```
gboard_decompile/
├── README.md                    ← 本文件：目标、身份、目录说明、复现方法、证据边界
├── .gitignore                   ← 大体积中间产物默认不入库（可 git add -f）
│
├── source_apk/                  ← 【输入】用户提供的原始 .apkm（保持只读）
│
├── 00_artifact/                 ← 【可再生成】拆包与解压产物
│   ├── base.apk, split_*.apk, info.json
│   ├── base_extracted/           ← res/ assets/ lib/ AndroidManifest.xml
│   ├── modelpacks/               ← 公开 CDN 下载的 hmmpack（zh_CN 解压数据）
│   └── ghidra/                   ← Ghidra 12.2 headless 项目
│
├── 01_inventory/                ← 【入库】清单、指纹、可检索的索引
│   ├── apk_identity.md           ← 版本、签名、split 说明
│   ├── base_apk_files.tsv        ← 9145 条：path / size / crc32 / sha256
│   ├── native_libs.md            ← 15 个 .so 的作用与导出符号
│   ├── assets_inventory.md       ← assets 与 res 大数据文件说明
│   ├── native_exports.txt        ← nm -D 全部导出符号
│   ├── native_strings.txt        ← 主 .so 全部可打印字符串（63k 行）
│   ├── native_correction_strings.txt  ← 纠错/空间/阈值相关字符串（筛选）
│   ├── native_decoder_sources.txt     ← native 库里 513 个解码器源码路径
│   ├── native_hmm_sources.txt         ← 中文 HMM 引擎源码路径（见下）
│   ├── builtin_autocorrect_model_strings.txt ← res/iZX.dict 解压后的特征名
│   ├── delight5_flags.tsv        ← 238 个解码器实验开关及默认值
│   ├── model_manifests/          ← 公开 hmmpack / dictionarypack manifest
│   ├── modelpacks/               ← 模型包文件清单、DecoderSetting / data_scheme 解码结果
│   ├── ghidra_*.txt / .tsv / .c ← Ghidra 导出：字符串 xref、阈值默认值、关键函数伪代码
│   └── resource_id_map.tsv       ← 资源 ID → 字符串值（5429 条，名称已被混淆）
│
├── 02_decompile/                ← 【可再生成】jadx 输出
│   ├── java/sources/             ← 21,804 个 .java
│   ├── resources/                ← 9,415 个解码后的 XML / 资源
│   └── raw/README.md             ← dexdump 交叉校验方法与结论（大 dump 不入库）
│
├── 03_analysis/                 ← 【入库·核心交付】分析结论
│   ├── README.md                ← 问题清单（checklist）与结论状态
│   ├── 01_architecture.md       ← 两条按 IME 静态装配、互不相交的解码路径；全链路与模块边界
│   ├── 02_spatial_correction.md ← ★ 邻近键纠错：公式、参数、代码路径
│   ├── 03_decoder_and_ranking.md← 候选生成 / 打分 / 自动纠错阈值
│   ├── 04_pinyin_full.md        ← 中文全拼：链路、音节切分、模糊音
│   ├── 05_shuangpin.md          ← 双拼：6 种方案与实现方式
│   ├── 06_dictionary_data.md    ← 词典 / 语言模型 / 数据来源
│   ├── 07_config_and_flags.md   ← 开关与参数清单
│   ├── 08_evidence_ledger.md    ← 证据台账 E1–E21（E18 native LM 打分、E19 多数据源位掩码、E20 词库词条与时效性、E21 native 链归属）
│   ├── 09_port_to_ios.md        ← 第二阶段移植草案（仅设计，不实现）
│   ├── 10_model_reuse_decision.md ← 模型复用决策、可还原程度、数据获取路径
│   ├── 11_core_algorithms.md    ← ★ 核心算法全景：12 步流水线、模块地图、算法/数据解耦矩阵
│   └── 12_next_step_plan.md     ← ★★ 下一步实施方案：面向「自用好用的 iOS 全拼/双拼输入法」的目标重锚、取舍、分阶段路线与止损清单
│
├── 04_excerpts/                 ← 【入库】7 份关键代码摘录，逐段标注来源路径与行号
│   ├── 01..05                    ← 输入事件 / Delight5 桥接 / HMM ScoredInput / 框架 XML / 双拼工厂
│   ├── 06_ranking_and_flags.md  ← 候选排序、阈值、配置开关与 native 纠错字符串
│   └── 07_handler_assembly.md   ← handler 装配链闭环（Q7 决定性证据）
├── 05_experiments/              ← 【入库】可复现的分析脚本与命令
│   └── scripts/
│       ├── inventory_apk.py / resolve_resource_ids.py    ← APK 清单、资源 ID 反查
│       ├── decode_raw_proto.py / parse_all_schemes.py / parse_proto_descriptors.py
│       │                          ← proto wire 解码、全部 scheme、字段矩阵与 descriptor 搜索
│       ├── parse_hmmpack.py / verify_lm_constants.py    ← 词库 trie 枚举、LM 常量 ELF 字节级核验
│       └── GboardCorrectionXrefs.java / GboardDecompileTargets.java /
│           GboardAlgorithmDeepDive.java / GboardAlgoVtables.java /
│           GboardAlgoCold.java / GboardAlgoFinal.java / GboardAlgoDefaults.java
│                                          ← 7 个 Ghidra 12.2 Java postScript
└── 06_reference/                ← 公开资料对照（AOSP LatinIME 等），仅作旁证
```

**取舍**：`00_artifact/`、`02_decompile/java/`、`02_decompile/resources/`、原始 `.apkm` 合计约 500 MB，默认由 `.gitignore` 排除；它们都能由 `source_apk/` 与 `05_experiments/` 中的命令完整重建。真正需要版本管理的是 `01_inventory/`、`03_analysis/`、`04_excerpts/`、`05_experiments/`。

---

## 3. 复现方法

```bash
cd /Users/ty/code/tool/voicekey/gboard_decompile

# 3.1 拆 APKMirror 分包
unzip -o -q source_apk/*.apkm -d 00_artifact/

# 3.2 全量清单（TSV）
python3 05_experiments/scripts/inventory_apk.py \
    00_artifact/base.apk 01_inventory/base_apk_files.tsv \
    '\.(so|dex|jar|bin|dict|dat|txt|json|xml)$'

# 3.3 jadx：Java 与资源分开跑（约 50 s，Java 侧 108 个类报错，见 §5）
jadx -r -j 4 --show-bad-code -d 02_decompile/java 00_artifact/base.apk
jadx -s -j 4            -d 02_decompile/resources 00_artifact/base.apk

# 3.4 资源 ID → 值（资源名被混淆，只能靠 ID 反查）
python3 05_experiments/scripts/resolve_resource_ids.py \
    02_decompile/resources/resources/res/values/strings.xml \
    01_inventory/resource_id_map.tsv

# 3.5 native 证据
nm -D --defined-only 00_artifact/base_extracted/lib/arm64-v8a/libintegrated_shared_object.so \
  | sed 's/@@VERS_1.0//' > 01_inventory/native_exports.txt
strings -a -n 6 00_artifact/base_extracted/lib/arm64-v8a/libintegrated_shared_object.so \
  > 01_inventory/native_strings.txt

# 3.6 关键类交叉校验（jadx 失真时用 DEX 字节码为准）
unzip -p 00_artifact/base.apk classes2.dex > /tmp/classes2.dex
$ANDROID_HOME/build-tools/35.0.0/dexdump -d /tmp/classes2.dex > /tmp/classes2.dump
```

工具链：jadx 1.5.6、OpenJDK 21（Zulu）、Android SDK build-tools 35.0.0 `dexdump`、Python 3.13、`nm`/`strings`。

---

## 4. 证据等级与边界

本阶段**只有静态证据**，没有真机运行、没有动态调试、没有网络抓包。因此：

- **[观察]** — APK 内可直接读到的事实：类名、方法签名、字符串、资源值、导出符号、源码路径、参数默认值。
- **[推断]** — 由多个观察拼出的算法流程/模块职责，未经运行时验证。
- **[未知]** — stripped native 代码内部实现、TFLite 模型内容、服务端下发的词典/模型、实际打分数值。

所有结论都必须标注等级并附可定位证据（文件路径 + 行号 / 字符串原文），见 `03_analysis/08_evidence_ledger.md`。

**重要限制**：

1. **代码高度混淆**：Google 自有逻辑大量落在默认包的短名类（`defpackage/*.java`），R8 还做了类合并（例如 `Lsrk;` 一个类有 24 个 `<init>` 构造器，语义上是很多「二元组 holder」被合并）。**不能只看类名/文件推断职责**，必须结合调用点；关键结论用 `dexdump` 校验。
2. **资源名被抹掉**：jadx 输出 `_0_resource_name_obfuscated_res_0x7f...`，需通过 `01_inventory/resource_id_map.tsv` 反查字符串值。
3. **native 库 stripped**：没有函数符号，只有 C++ 源码路径字符串、protobuf 消息名、日志字符串、TFLite 模型。算法常量无法从汇编直接确认。
4. **核心数据不在 APK 里**：主词典 / 语言模型 / TFLite 纠错模型通过 MDD（Mobile Data Download）superpack 下发；`assets`/`res` 里只有少量内置数据。移植时不能直接「搬数据」，需要用自己的词库（VoiceKey 已有 rime-ice 雾凇拼音）。
5. **许可**：GBoard 为专有软件，本目录仅记录**实现原理与设计思想**，不复制其代码、模型或词库；第二阶段应做独立实现。

---

## 5. 第一阶段问题清单（详细状态与证据见 `03_analysis/README.md`）

| # | 问题 | 状态 |
|---|---|---|
| Q1 | 触摸坐标从哪里进入解码器？键盘布局如何传递？ | ✅ 已答 |
| Q2 | 邻近键候选字符与其分数如何生成（公式、阈值）？ | ✅ 已答（公式级） |
| Q3 | 候选如何进入词典/LM 解码，如何打分排序与触发自动纠错？ | 🟡 部分（链路清楚，具体分值/模型未知） |
| Q4 | 如何避免「用户原样输入」被纠错候选压到后面？ | ✅ 设计原则已答 |
| Q5 | 中文全拼链路、音节切分、模糊音、拼音纠错在哪一层？ | 🟡 部分 |
| Q6 | 双拼是否支持？方案有哪些？如何实现？ | ✅ 已答（6 种方案，共用引擎换 token 字典） |
| Q7 | 两套解码栈（Latin/Delight5 与 中文 HMM）的关系与切换？ | ✅ 已答（装配层面）：两条按 IME 静态装配、互不相交的路径；运行时 `<if>` 条件组合仍未知 |
| Q8 | 可配置开关与默认值清单？ | ✅ 已答（清单） |
| Q9 | 词典 / 语言模型数据来源与优先级？ | 🟡 部分（公开 hmmpack 已下载并识别格式，见 `10_model_reuse_decision.md`） |
| Q10 | 不复用 GBoard 模型时 iOS 能还原到什么程度？模型数据怎么拿？ | ✅ 已答：机制层约 90%；小米备份受 4 MiB 配额限制不可行；公开 CDN 直链已实测打通（见 `10_model_reuse_decision.md`） |
| Q11 | GBoard 的所有核心算法是什么？换成开源词库后还能保留多少？ | ✅ 已答（算法层）：12 步流水线已分层还原；Viterbi 打分公式解出为**可切换的 log 域概率混合**（`logaddexp`，`p` clamp 到 `[1e-4, 0.9999]`）；机制层 100% 不依赖其词库，参数层需重标定，数据层整体替换。另实测主词典 470,451 个 UTF-8 明文词条为 **2022–2023 快照**、非实时更新，6 套双拼键位经 98.6%–100% 验证是公开方案（见 `11_core_algorithms.md` §5.4 / §3.3） |
| Q12 | 对照「自用好用的 iOS 全拼/双拼输入法」这个目标，下一步该做什么？ | ✅ 已答（规划）：**停止逆向、转向实现**；第一步不重写解码引擎，先做「加权按键前端 + 双轨 literal 门控」罩在现有 librime 上修掉「正常按钮反而排后面」，P0–P3 路线、4 项体验指标、参数初值、止损清单见 `12_next_step_plan.md` |

**核心结论一句话**：GBoard 在按键那一刻用各向异性二维高斯把一次点击展开成 `(字符, log 似然)` 数组；但这套 Java 几何模型**只装配在 HMM 系 IME**（中文拼音/双拼、注音、笔画、五笔、韩文、日文 Mozc 框架），`ohe.b[]/ohe.g[]` 经 `ScoredInput[]` 进 HMM native；拉丁 Delight5 走另一套 `Latin5` handler 栈，只拿主按键 + 坐标，在 native 里自己重算。字面输入全程作为一等公民保留，是否替换由独立的触发/优势阈值决定。

> **最终修订提醒**：早期「邻近键纠错是语言无关的公共输入层，两套解码器拿到同一种带权候选」、以及中间版「1 个共享 Java 几何前端 + 2 条消费路径」的说法都不准确。准确表述是**两条按 IME 定义 XML 静态装配、从事件处理器层就互不相交的路径**，详见 `03_analysis/01_architecture.md` §2、`03_analysis/02_spatial_correction.md` §2 与 `03_analysis/08_evidence_ledger.md` E14/E17。

---

## 6. 本阶段交付范围

- ✅ APK 拆包、清单、Java/资源反编译、native 字符串与源码路径索引
- ✅ Q1–Q9 分析文档（`03_analysis/01`–`08`）、证据台账 E1–E21（E17 handler 装配闭环、E18 native LM 打分公式、E19 多数据源位掩码、E20 词库词条与时效性、E21 native 链归属）、关键代码逐字摘录（`04_excerpts/` 共 7 份）
- ✅ 第二阶段移植接口草案（`03_analysis/09_port_to_ios.md`）、模型复用决策（`03_analysis/10_model_reuse_decision.md`）、**面向目标的下一步实施方案**（`03_analysis/12_next_step_plan.md`）——**均为设计/分析**
- ✅ 中文 HMM 数据包的公开下载路径已实测打通（manifest + zip，70 个文件 / 16.55 MB），格式头与 `DecoderSetting` 浮点参数已归档
- ✅ Ghidra 12.2 全量分析完成（71,090 个函数），导出关键字符串 xref、6 个目标函数伪代码，并解出 20 条阈值默认值（`+ln2` 优势阈值等），见 `03_analysis/10_model_reuse_decision.md` §4
- ⛔ 未写任何 VoiceKey iOS 代码、未做真机运行 / 动态调试 / 网络抓包；GBoard 词典/LM 二进制布局与参数字段语义仍未解出
- ⛔ 未提交 git commit；`gboard_decompile/` 目前仍是未跟踪目录，工作区里用户原有的 `ios/` 未提交改动保持原样
