# 06 · 公开资料对照（旁证）说明

> 本目录定位见 `../README.md` §2：`06_reference/ ← 公开资料对照（AOSP LatinIME 等），仅作旁证`。
> 第一阶段本目录**只放这一份说明**，未引入任何外部公开资料，也未联网抓取。

## 1. 第一阶段完全基于 APK 内静态证据

`03_analysis/*.md` 与 `04_excerpts/*.md` 里的每条结论，都只依赖从本次分析对象（`com.google.android.inputmethod.latin` 18.5.9.993608717-release，详见 `../README.md` §1）中直接读出的证据，具体包括：

- **jadx 反编译的 Java**：`02_decompile/java/sources/`（类、方法签名、字段、`/* JADX ... */` 生成注释）。
- **jadx 解码的资源**：`02_decompile/resources/resources/res/` 下的 `values/*.xml`、`xml/*.xml` 等；资源名被混淆，靠 `01_inventory/resource_id_map.tsv` 按 ID 反查。
- **native 二进制静态证据**：`nm -D`（`01_inventory/native_exports.txt`）、`strings -a`（`01_inventory/native_strings.txt` 及其筛选产物 `native_correction_strings.txt`、`native_decoder_sources.txt`、`native_hmm_sources.txt`）、`builtin_autocorrect_model_strings.txt`；`dexdump` 用于 jadx 失真类的交叉校验（方法见 `../README.md` §3.6、`02_decompile/raw/README.md`）。
- **清单与脚本产物**：`01_inventory/` 下 `base_apk_files.tsv`、`apk_identity.md`、`native_libs.md`、`assets_inventory.md`、`delight5_flags.tsv`、`resource_id_map.tsv`，以及 `05_experiments/scripts/` 中的可复现命令。

工具链与复现命令见 `../README.md` §3（jadx 1.5.6、OpenJDK 21、Android SDK build-tools 35.0.0 `dexdump`、Python 3.13、`nm`/`strings`）。

**为什么刻意不引用外部公开资料**：本阶段的任务是回答「这个特定版本 GBoard 的实现是什么」，证据等级 `[观察]` 必须能落到 APK 内可逐字复核的路径/行号/字符串。公开资料（AOSP 源码、论文、专利、平台文档）描述的是**另一套实现或通用原理**，若与静态观察混写，会把「旁证/背景」误当成「GBoard 18.5.9 的事实依据」，还可能把 `[推断]` 悄悄升级成 `[观察]`。因此第一阶段宁可留下 `[未知]`（如 native 内部代价公式、TFLite 模型结构、服务端下发的词典格式），也不借外部资料填空。证据等级与边界以 `03_analysis/08_evidence_ledger.md`、`../README.md` §4 为准。

## 2. 第二阶段可考虑的公开旁证方向（仅设计参照）

以下是**第二阶段独立实现时**可检索的公开资料方向，仅用于启发设计、对照算法思路，**不是第一阶段的证据**，也不改变 `03_analysis/` 中任何结论的证据等级：

1. **AOSP LatinIME 的邻近键与候选打分实现**：`ProximityInfo`（邻近键距离/概率计算）与 `Suggest`（候选生成与打分）等公开参考实现，可用来对照「几何邻近键 → 候选打分」这一类设计的一般做法。注意 AOSP LatinIME 与 GBoard 的 Delight5 解码栈不是同一套代码，不能据此断言 GBoard 用了相同公式或相同阈值。
2. **Google 已公开的拼音输入 / HMM 解码 / 联邦学习相关论文与专利**：作为「拼音 token 解码、n-gram/LM、端侧模型更新」等方向的算法背景。本说明**不列举任何具体论文标题、作者、年份或链接**——这些须在第二阶段实际检索、核实后逐条补入，禁止凭记忆填写。
3. **Android 键盘布局与屏幕密度文档**：`DisplayMetrics` 的 `xdpi`/`ydpi` 官方定义、密度无关像素与物理尺寸换算（对应本仓库 `defpackage/qif.java` 中 `25.4f / xdpi`、`25.4f / ydpi` 的像素→毫米换算），以及 Android 输入法键盘布局相关文档。可用于理解「为什么用物理毫米而不是像素」，不能用来反推 GBoard 的高斯系数取值。

## 3. 补入外部资料时的约束（第二阶段执行）

- 上述资料**只能作为设计参照，不能作为 GBoard 18.5.9 实现的事实依据**；任何「GBoard 如何如何」的表述仍须回到 `01_inventory/`、`02_decompile/`、`04_excerpts/` 的 APK 内证据。
- 若后续确需补入，须**单独标注来源与版本**：资料名称、发布方、版本/日期、检索到的出处、以及与本仓库分析对象的版本差异；并与 `[观察]` 证据分节存放，标题显式标注「旁证 / 设计参照」。
- 严禁把 AOSP/论文中的类名、公式、阈值写成 GBoard 的实现；严禁为 `[未知]` 项（native 代价公式、TFLite 结构、词典二进制格式）拼接外部结论。
- 本阶段**未联网抓取、未虚构任何链接或论文标题**；许可边界见 `../README.md` §4：仅记录原理与设计思想，不复制 GBoard 代码/模型/词库，第二阶段做独立实现。

## 4. 与其它目录的关系

- `03_analysis/08_evidence_ledger.md`：证据等级定义与 `[观察]/[推断]/[未知]` 边界的唯一准绳。
- `04_excerpts/*.md`：把 `03_analysis/` 的硬结论落到逐字可复核的代码片段；本目录不替代、也不覆盖这些摘录。
- `../README.md` §2、§3、§4：分析对象、复现方法、证据边界与许可说明。

## 5. 第一阶段收尾的范围决策（记录，便于第二阶段追溯）

- **已收录**：`04_excerpts/06_ranking_and_flags.md` 片段 5e 补入 `01_inventory/native_correction_strings.txt:1786-1793`（`:1789` `session/enable_auto_correction`），用的是本阶段摘录文件已在使用的纠错子集，逐字校验一致，不引入新证据源。
- **未收录（明确决定）**：`01_inventory/native_strings.txt` 全量 `strings -a` 中约 40 条补充行号索引（`two-stage-decoder.cc` L960、`FederatedTriggerPredictorParams` L1057、`DecodeAndMaybeAutoCommitLiteral` L23318、`FstModelParams.decoder_config ... neither single_decoder nor two_stage is set` L28162、一组 JNI 符号等），以及 `ifb.java` 的补充 flag 行号。它们与 `native_correction_strings.txt` 是**不同文件**（全量 63541 行 / 纠错子集 2046 行），属于索引扩充而非新结论，超出第一阶段已定的 6 组摘录范围；**本阶段不扩范围**，留作第二阶段按需要检索。此决定不改变 `03_analysis/` 任何结论，也不影响 `[未知]` 项清单。
- **口径提示**：XML 资源名全被混淆，语义只能靠 `res/values/strings.xml` 按 ID 反查；框架 XML 的 `<if>` 条件需运行时求值，故「装配」不等于「运行时一定生效」。详见 `03_analysis/08_evidence_ledger.md` 证据边界第 6 条与 E17。
