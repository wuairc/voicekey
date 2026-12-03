# ★ 邻近键智能纠错：实现原理

> 这是本次移植最核心的一章。结论：**GBoard 并不是「先按错、再拿编辑距离去猜」，而是在按键那一刻就把一次物理点击展开成一组带权候选键 `(字符, 对数似然)`，再把这组带权输入交给解码器的 lattice 去和词典/语言模型联合求最优路径。**

> **本章最终修订（重要，取代此前所有中间表述）**：早期版本把「邻近键纠错」描述成「一个语言无关的公共输入层，两套解码器都拿到同一种带权候选」；中间版本改成「1 个共享 Java 几何前端 + 2 条消费路径 + 3 条源码树」。两条都**不够准确**。最终结论是：**两条按 IME 静态装配、从事件处理器层就互不相交的路径**——
> - **路径 A（HMM 系 IME，XML 带 `<extra_values value="hmm"/>`）**：框架 XML 装配 `SpatialModelMotionEventHandler` → `ohe.b[] + ohe.g[]` 多候选与分数 → `ScoredInput[]` → HMM native 的 `TouchSpatialDecoder`。
> - **路径 B（拉丁 Delight5）**：框架 XML 装配 `Latin5` handler 栈，**根本不装配** `SpatialModelMotionEventHandler` → `ohe` 只带主按键 + 坐标 + `qcp[]` → `gbk.b()` → protobuf `decodeNative(byte[])` → native `runtime5/keycorrection/*` 自己重算邻近键概率。
>
> 因此 `ohe.g` 不是「共享后被两条路径分别消费」，而是**只在路径 A 的 handler 栈里产生**。三条源码树（Java 框架几何 / HMM native / Delight5 native）仍是事实，但它们是两条路径各自的代码位置，不存在「共享 spatial 概念的一个前端」。详见 §2、§3.1、§5。

证据等级说明：[观察] = APK 内直接可读；[推断] = 由观察拼合；[未知] = stripped native 内部。

---

## 1. 一句话链路（5 层）

```
【按 IME 在框架 XML 里静态装配，两条路径从第一行就分叉】[观察]

路径 A  HMM 系 IME（XML 带 <extra_values value="hmm"/>：中文全拼/双拼/注音/笔画/五笔/仓颉/速成/粤拼/耶鲁、韩文、日文 Mozc）
  框架 XML → SpatialModelMotionEventHandler（qif/qhy 各向异性二维高斯）
    → ohe.b : qbc[]     多候选键动作（字符）
      ohe.g : float[]   与之等长的空间分数（log 似然）  ← 分数只在这条路径上产生
      ohe.m/n/o/p      原始触摸坐标；ohe.t : qcp[] MotionEvent 采样点
    → AbstractHmmChineseDecodeProcessor.W() → hip.L() → ScoredInput[] → nativeAppend()
    → native: touch_spatial_decoder + token trie + static dictionary + n-gram LM → Viterbi lattice

路径 B  拉丁 Delight5（英文 US 等，XML 走 Latin5 handler 栈，不装配 SpatialModel）
  框架 XML → .libs.latin5.handler.{LatinMotionEventHandler, LatinPreemptiveDecodeHandler,
              LatinKeyboardLayoutHandler}
    → ohe 只带主按键 + 坐标 + qcp[]（无多候选分数）
    → defpackage/gbk.b(ohe): ohe.b[0] → main key，ohe.m/n → yyv.e/f，ohe.t → yyt[]
    → Decoder.decodeNative(byte[]) → native keycorrection / spatial model / TFLite 自己重算邻近键概率

  ↓ 候选生成与重打分（各栈自己的词典 / LM / 特征池）
  ↓ 自动纠错触发与排序：literal candidate 全程保留，TriggerPredictor + RankPredictor
       + dominate threshold + min improvement 决定是否替换用户原样输入
  ↓ 候选条输出（可撤销、可回退）
```

> 「两套解码器切换」不只发生在 IME 之间：**同一 IME 内的不同子键盘也会换 handler 栈** —— wubi HMM 框架 `0x7f1704ce` 同时 include `0x7f1707f2`（HMM 主键盘，装 SpatialModel）与 `0x7f170854`（内嵌 ASCII 子键盘，用 Latin5 handler，不装 SpatialModel）。

> **移植要点**：VoiceKey 只需实现 ① 和路径 A（+ ④ 的轻量版）。路径 B 的 TFLite/联邦学习 ranker 明确不在范围内。

---

## 2. 两条互不相交的静态装配路径（取代早期「共享几何前端」表述）[观察]

框架 XML 决定一切：带 `<extra_values value="hmm"/>` 的 IME 定义把 HMM 系 processor 与 `SpatialModelMotionEventHandler` 一起装配；拉丁 Delight5 的 IME 定义装配 `Latin5` handler 栈，**同一个 `<motion_event_handler>` 列表里根本不出现空间模型处理器**。所以「共享空间模型 + 两条消费路径」应改写为「两条从事件处理器层就互不相交的路径」。

| 判据 | 路径 A（HMM 系） | 路径 B（Delight5 拉丁） |
|---|---|---|
| IME XML 标记 | `<extra_values value="hmm"/>`（全库 21 个 XML） | 无，走 `0x7f170158` → `0x7f1707eb` → `0x7f170493` 链 |
| `<ime>` 外壳类名 | `LatinIme`（**只是外壳**，见下方术语陷阱）或 IME 基类 | `libs/latin5/LatinIme` |
| body handler 栈 | `SpatialModelMotionEventHandler` + 语言专属 Gesture/LayoutHandler | `LatinMotionEventHandler` / `LatinPreemptiveDecodeHandler` / `LatinKeyboardLayoutHandler` |
| 一次点击产出 | `ohe.b[] + ohe.g[]` 多候选与分数 | 单主按键 + 坐标 + `qcp[]` |
| JNI 入口 / 载荷 | `nativeAppend(ScoredInput[])` 等 | `decodeNative(byte[])` / `performKeyCorrectionNative(byte[])` |
| native 纠错实现 | `i18n/input/engine/hmm/internal/decoder/touch_spatial_decoder.cc` | `runtime5/keycorrection/*`、`dual/spatial_model_factory.cc`、TFLite |

> **术语陷阱 [观察]**：`com/google/android/apps/inputmethod/libs/latin5/LatinIme.java` 只是 IME 外壳类名，不是引擎归属判据。`0x7f170242.xml:5,48,57` 的**韩文 HMM IME** 同样用 `class="...libs.latin5.LatinIme"`（`language="ko"`、`KoreanKeyEventInterpreter`、带 `value="hmm"`、`HmmKoreanDecodeProcessor`），框架里装的却是 HMM 系 processor + 空间模型 handler。判断引擎必须看 `<ime>` 下的 processor / `<motion_event_handler>` / `value="hmm"`，**不能靠 IME class 名**。
>
> **条件性边界 [观察]**：上述 `value="hmm"`（`:48`）与 `HmmKoreanDecodeProcessor`（`:57`）都位于 `0x7f170242.xml:36` `<if enable_korean_composition_mode="true">` 的 `<else>` 分支（`:43-63`）内；`true` 分支（`:37-42`）只给 `value="SINGLE_VOWEL"`。同一 flag 在 `0x7f170712.xml:33-48`（Latin5 handler）/ `:49-62`（SpatialModel）同时切换 handler 栈。所以不能写成「韩文 IME 无条件装 HMM + 空间模型」，逐字证据见 `04_excerpts/07_handler_assembly.md` 片段 5d-2。

### 2.1 三条源码树（路径各自的代码位置，非「共享 spatial 概念」）

`spatial` 这个词在三个互不复用的实现里各自出现，**不能把 Java 层公式套到 native 行为上**：

| 源码树 | 位置 | 职责 | 关键硬证据 |
|---|---|---|---|
| **① 框架层 Java 几何模型** | `com/google/android/libraries/inputmethod/motioneventhandler/SpatialModelMotionEventHandler.java`、`defpackage/{qif,qhy,tjz,kbu}.java` | 把一次点击展开成 `ohe.b[] + ohe.g[]`；硬编码各向异性二维高斯 | `:194` `oheVarB.b = qbcVarArr`、`:206` `oheVarB.g = fArr`；`qif.java:66-96`、`qhy.java:11-15` |
| **② 中文 HMM native** | `i18n/input/engine/hmm/**` | 消费 `ScoredInput[]`，`TouchSpatialDecoder` 把带权输入展开成 lattice 输入边 | `native_strings.txt`：`N10i18n_input6engine3hmm19TouchSpatialDecoderE`、`i18n_input.engine.hmm.proto.TouchSpatialDecoderSetting`、`touch_spatial_decoder.cc`、`(J[L.../ScoredInput;I)I`(nativeAppend)、`nativeAddInputEdge`、`nativeBulkInputTouchData` |
| **③ 拉丁 Delight5 native** | `inputmethod/keyboard/decoder/**` | 只拿坐标与主按键，用 `dual/spatial_model_factory.cc`、`greco::MMapGaussianScorer<float>`、TFLite smartkeys/triggering 重算 | `dual/spatial_model_factory.cc`、`keyboard.spatial_model.AdapterSetting`、`runtime5/keycorrection/variable-keysize-gaussian-estimator.cc`、`getSpatialModelVersionNative()` |

`defpackage/ifb.java` 里那批 `kc_keycenter_*` / `key_gaussian_*` / `spatial_kernel_param` 属于树 ③ 的 Phenotype 参数，与树 ① 的 Java 硬编码 `0.0075 / 0.0108 / 1.68 / 1.33` 是**两套独立实现**，互不覆盖 [观察]。

---

## 3. 第一层：触摸点 → 带权候选键（Java，可直接复刻）

### 3.1 启用范围 [观察，已闭环]

**决定性结论：Java 几何空间模型只装配在 HMM 系 IME，拉丁 Delight5 全键盘不装配。** 这直接关闭了此前「拉丁全键盘是否也启用 Java 空间模型」的 [未知/部分]。

IME 定义 XML 是判据（不是 IME 外壳类名）：

| IME 定义 XML | language / 说明 | 关键装配 |
|---|---|---|
| `0x7f170448.xml:12,20-24,41` | `ime_zh_cn` | `<extra_values value="hmm"/>`，主框架 `0x7f1704c9` |
| `0x7f17044a.xml:12,31-33,49` | `ime_zh_cn_clariti` | `value="hmm"`，`<merge def="0x7f170903"/>`（含 SpatialModel 的拼音框架） |
| `0x7f17044d.xml:11,32,48,58-62` | `ime_zh_cn_wubi` | `value="hmm"`，`<merge def="0x7f1704ce"/>`，一串 `Chinese...Processor` |
| `0x7f170456.xml` / `0x7f170457.xml` 等 | 注音 / 仓颉 / 速成 / 粤拼 / 耶鲁 | `value="hmm"`（全库 **21** 个 XML 带此标记） |
| `0x7f170242.xml:5,48,57` | `language="ko"` 韩文 | `value="hmm"` + `libs/korean/HmmKoreanDecodeProcessor`，外壳类名却是 `LatinIme` |
| `0x7f170158.xml:...` | `language="en-US"` 英文 | `<include 0x7f1706c4 lang_def=0x7f170555>` → `0x7f1707eb` → `0x7f170493`（Latin5 handler 栈，**无 SpatialModel**） |

- 框架 XML 通过 `<motion_event_handler class=".motioneventhandler.SpatialModelMotionEventHandler"/>` 声明；**全库共 8 个 XML 引用它**（`grep -rl` 实测）：
  ```
  0x7f1704c7  0x7f1704cf  0x7f170712  0x7f170713
  0x7f1707f2  0x7f1707f3  0x7f170903  0x7f170ec0
  ```

- 处理器：`com/google/android/libraries/inputmethod/motioneventhandler/SpatialModelMotionEventHandler.java`。
- **`0x7f170903.xml:4-27`**（以及同构的 `0x7f1707f2` / `0x7f1707f3`）在 `body` 视图上直接装配该处理器，并在 `<if language="zh-CN">` 下追加 `PinyinGestureHandler` / `PinyinKeyboardLayoutHandler`（`0x7f14094e = enable_gesture_input` 门控）→ **中文拼音键盘确定走空间模型**，不是只有英文走。
- `0x7f1704cf` 是注音框架（`ZhuyinGestureHandler`），`0x7f170712` / `0x7f170713` 是韩文框架，说明该处理器覆盖多个非拉丁文字框架。
- **`0x7f170ec0.xml:4-10`（自动纠错主开关门控）[观察]**：
  ```xml
  <motion_event_handler class="...BasicMotionEventHandler"
      preference_key="@string/_0_..._0x7f140a1d" reverse_preference="true"/>
  <motion_event_handler class="...SpatialModelMotionEventHandler"
      preference_key="@string/_0_..._0x7f140a1d" reverse_preference="false"/>
  ```
  `0x7f140a1d = pref_key_auto_correction`（`res/values/strings.xml:2299`）→ **仅该日文 Mozc 框架**下，关掉自动纠错就在 Java 事件层退回 `BasicMotionEventHandler`、不再算邻近键；这是**框架级 handler 互斥切换**（`pmm.java:247-264` / `:176-181`），不是全局开关，也不能据此推断 native 决策层受同一开关控制。其余 7 个 SpatialModel 框架的声明均不带 `preference_key`，无条件实例化。
  > **作用范围（最终核验）**：`0x7f170ec0.xml:12` 带 `JapaneseKeyboardLayoutHandler`，且引用它的 8 个 XML（`0x7f1706e6/e7/e8/e9/eb/ec/ed/ee`）均含 `Japanese` —— 这是**日文 Mozc IME 的框架片段，不是全局框架**。全库 `grep -rl '0x7f140a1d' res/xml/` 只命中 3 个文件：`0x7f170ec0.xml`、`setting_auto_correction.xml`、`setting_correction.xml`，即**handler 实例化层面的自动纠错门控只作用于日文 Mozc 框架链**。
  >
  > 因此必须同时避免两种过度概括：①「Java 多候选分数仅在自动纠错开启时产生」——错，中文拼音框架 `0x7f170903.xml:7` 的 `SpatialModelMotionEventHandler` 不带 `preference_key`，按 `pmm.l()` 的 `str == null → zAm = true` 逻辑**始终启用**；②「拉丁全键盘也受此开关影响」——错，拉丁 Delight5 根本不装配该处理器。准确表述：**自动纠错开关在日文 Mozc 框架上决定 handler 栈；中文拼音的几何打分与它无关；拉丁侧无几何打分。**
- **韩文框架是条件装配 [观察]**：`0x7f170712.xml` / `0x7f170713.xml` 的 `body` 视图在 `<if enable_korean_composition_mode="true">` 分支用 `.libs.latin5.handler.LatinMotionEventHandler`（**不装**空间模型处理器），`<else>` 分支才装 `SpatialModelMotionEventHandler` + `KoreanGestureMotionEventHandler`。即同一布局在不同组合模式下会切换处理器链。
- **反例 [观察]**：`0x7f170493.xml` 的 `LatinPrimeKeyboard` 在 `body` 上装配的是 `.libs.latin5.handler.LatinMotionEventHandler` / `LatinPreemptiveDecodeHandler` / `LatinKeyboardLayoutHandler`，**没有** `SpatialModelMotionEventHandler`。
- **兄弟处理器的门控键 [观察]**：`res/xml/setting_gesture.xml` 的 4 个键已反查 —— `0x7f14094e = enable_gesture_input`、`0x7f140999 = pref_gesture_preview_trail`、`0x7f14096a = enable_scrub_delete`、`0x7f14096b = enable_scrub_move`（`res/values/strings.xml:2093/2168/2121/2122`）。它们门控 `PinyinGestureHandler` / `ZhuyinGestureHandler` / `ScrubDeleteMotionEventHandler` / `TriggerFreeCursorMotionEventHandler`，进一步说明框架 XML 的处理器链是条件化的。
- **handler 实例化门控的代码实现 [观察]**：`defpackage/pmm.java`（`MotionEventHandlerManager`）`:247-264` 的 `l(qvt,int,boolean)` 读 `KeyboardViewDef.MotionEventHandlerInfo.b`（preference key）与 `.c`（`reverse_preference` 位）；`:251-252` 无 `preference_key` 时 `zAm = true`（无条件启用），否则 `qvtVar.am(str,false,false)` 读偏好值后按 `.c` 取反，`:264` 写入 `this.t[i]`；`:176-181` 的 `i(int)` 在 `!this.t[i]` 时直接返回 `null` 跳过该 handler（完整方法至 `:214`）。`defpackage/qcj.java:103-115` 解析 XML 的 `class` / `preference_key` / `reverse_preference` 三个属性构造 `MotionEventHandlerInfo`（属性读取在 `:109-111`、构造在 `:115`）。`defpackage/euv.java:3826-3827` 把 `SpatialModelMotionEventHandler` 的全限定名与缩写名分别注册到 `qig` / `qih` factory，所以 XML 里两种写法都解析到同一个 handler 类。
- **同一 IME 内也会切换 handler 栈 [观察]**：wubi HMM 框架 `0x7f1704ce` 同时 include `0x7f1707f2`（HMM 主键盘，装 SpatialModel）与 `0x7f170854`（内嵌 ASCII 子键盘，用 `LatinMotionEventHandler` / `LatinKeyboardLayoutHandler`，不装 SpatialModel）。所以「两套栈切换」不只发生在 IME 之间，也发生在同一 IME 的不同子键盘。
- **结论（Q7 装配层面已闭环）**：`SpatialModelMotionEventHandler` 的启用范围 = 装配它的 HMM 系 IME（中文全拼/双拼/注音/笔画/五笔/仓颉/速成/粤拼/耶鲁、韩文、日文 Mozc 框架），**不含拉丁 Delight5 全键盘**；韩文 `enable_korean_composition_mode=true` 分支与 HMM 键盘里的 ASCII 子键盘是局部例外（改用 Latin5 handler）。逐字证据见 `04_excerpts/07_handler_assembly.md`。
- **[未知]** 仅剩两类：① 8 个布局 XML 的**原始资源名**被混淆、不可还原（只能按 ID 检索）；② 各 XML `<if>` 的设备/实验组/语言包运行时条件组合未逐一穷举，以及 stripped native 内部实现。这两项不影响上面的装配结论。

### 3.2 键盘几何数据 [观察]

`defpackage/tjz.java`（`SoftKeyboardView.E()` 的返回类型）为每个可解码的键保存：

| 字段 | 含义 |
|---|---|
| `b[i]` / `c[i]` | 键矩形 left / top（px） |
| `d[i]` / `e[i]` | 键宽 / 键高（px） |
| `f[i]` / `g[i]` | 键中心 x / y（px） |
| `h` / `i` | 出现次数最多的键宽 / 键高（px） |

只有 action 类型为 `DECODE` 的键参与（`qif.c()`：`actionDef.b().d == qbb.b`，`qbb.b = "DECODE"`，见 `defpackage/qbb.java`）；功能键（Shift/空格/删除等）被排除，落在这些键上的候选会拿到 `1.0f` 的默认分数（`SpatialModelMotionEventHandler.java:92-97`）。

### 3.3 每键一个二维高斯（**关键公式**）[观察]

`defpackage/qif.java:b()`（`:66-96`），坐标先换算成**毫米**：

```
mmPerPxX = 25.4 / xdpi                     (qif.java:66)
mmPerPxY = 25.4 / ydpi                     (qif.java:67)
μx = centerX_px * mmPerPxX ,  μy = centerY_px * mmPerPxY
W  = width_px  * mmPerPxX ,  H  = height_px * mmPerPxY

σx² = 0.0075 * (1.5 * W)² + 1.68          (qif.java:90-92)
σy² = 0.0108 * (1.5 * H)² + 1.33          (qif.java:93-96)
```

`defpackage/qhy.java` 存储 `a=μx, b=μy, c=1/σx², d=1/σy², e=log(1/(2π·σx·σy))`，其 `a(x, y)` 就是标准二维高斯的 **对数似然**：

```
score(k | x,y) = log( 1/(2π σx σy) ) − ½ · [ (x−μx)²/σx² + (y−μy)²/σy² ]
```

代码原文（`qhy.java:11-15`）：
```java
public final float a(float f, float f2) {
    float f3 = f - this.a;
    float f4 = f2 - this.b;
    return this.e - ((((this.c * f3) * f3) + ((this.d * f4) * f4)) * 0.5f);
}
```

> **[推断]** 方差随键尺寸增大而增大（大键更宽容），`1.68` / `1.33` 是方差下限（mm²），`0.0075` / `0.0108` 是经验系数；横向比纵向更宽容。`σx²` 系数更小 → 横向容忍度更高。与树 ③ 的 `variable-keysize-gaussian-estimator.cc`、`<sigma>` 等字符串只是**思路互相印证，不是同一份代码**。

### 3.4 邻近键集合 [观察]

`qif.java:b()` 第二重循环（`:103-125`）：对键 `i3`，遍历所有键 `i4`，用静态 `qif.a(left, right, top, bottom, x, y)`（`:37-47`）计算触摸点到键矩形的**平方距离**（点被 clamp 到矩形内），若

```
dist² < 1.44 * j ,  j = min(mostCommonWidth_px, mostCommonHeight_px)²
```

则把 `i4` 记为 `i3` 的邻居并预存进 `qif.c[i][]`（`:104` 事件处理器读取该表）。即「中心落在被点键周围约 1.2 个键宽范围内」的按键都算邻居。

`SpatialModelMotionEventHandler.o()` 里还有一次更紧的过滤（`:123`）：候选键必须满足触摸点到该键矩形距离 `< min(mostCommonWidth, mostCommonHeight)`。

### 3.5 组装输入事件（`ohe.g` 的唯一赋值点）[观察]

`SpatialModelMotionEventHandler.java:75-223`：

1. 被点键得分 `topScore = qhy[tappedIndex].a(x_mm, y_mm)`，加入 `arrayList3`（`:92-97`）。
2. 每个通过距离过滤的邻居，得分 `qhy[neighborIndex].a(x_mm, y_mm)`，加入候选表（`:126`）。
3. 按分数**降序**排序邻居（`:143` `Collections.sort(arrayList7, qifVar.g)`；`kbu.java:125-128` 的 `Float.compare(0.0f, score[i]-score[j])`）。
4. 若 `h > 0`，只保留 `score >= topScore - h` 的候选（`:145-156`）；`h` 来自 `R.fraction.0x7f0a0003`，默认 **`0%`** → 走 `:157-163` 的 else 分支，**默认不按分数差裁剪，全部邻近键都进输入事件**。
5. 构造 `ohe` 输入事件（`defpackage/ohe.java`），**`:194-206` 就是 `ohe.g` 的赋值点**：
   ```java
   oheVarB.b = qbcVarArr;                 // 多候选键动作数组
   ...
   oheVarB.g = fArr;                     // 与之等长的 float[] 分数
   oheVarB.i();                          // 等长校验
   oheVarB.q(qinVar.d, qinVar.e);        // 原始触摸 x/y → ohe.m/n
   oheVarB.n(qinVar.b, qinVar.c);        // → ohe.o/p
   oheVarB.p(qinVar.v);                  // MotionEvent 采样点 → ohe.t (qcp[])
   ```
6. `:222` `qitVar.n(oheVarB)` 派发给各 DecodeProcessor。
7. 若候选数 ≤ 1，退回普通单键事件路径。

> **[观察]** 至此「一次点击 = 一个 `(字符, log 似然)` 数组」，`ohe.g` 的分数**全部由 Java 框架层算好**，不是解码器里生成的。这是 GBoard 智能纠错与「事后模糊匹配」最大的区别，也是 VoiceKey 现有方案最缺的一层。

### 3.6 资源层阈值开关 [观察]

`02_decompile/resources/resources/res/values/fractions.xml` 是全库**唯一**一份（无 `values-*` 覆盖），4 个值：

```xml
<fraction name="_0_..._0x7f0a0000">0.4</fraction>
<fraction name="_0_..._0x7f0a0001">0.6</fraction>
<fraction name="_0_..._0x7f0a0002">0.1</fraction>
<fraction name="_0_..._0x7f0a0003">0%</fraction>
```

Grep 全 Java 源码确认**只有 `0x7f0a0003` 被代码读取**：`:36` 构造时 `getResources().getFraction(...)` → `:84` 传入 `f3` → `:145 if (f3 > 0.0f)` → `:146 主候选分数 - f3` → `:151` 低于阈值的邻居立即停止加入。默认 `0%` 即关闭过滤。这是**资源层（非 Phenotype、非 preference）的「邻近键过滤激进度」开关**，与 `0x7f140a1d` 的处理器级门控是两回事，不要混为一谈。

### 3.7 键盘布局如何送进解码器：第二条通道 [观察]

除 `nativeSetKeyboardLayout` / `KeyboardLayout` proto（§5）之外，中文 / 手势侧还有一条**走 `ohe` 事件管线**的布局传递路径：

- `com/google/android/apps/inputmethod/libs/gestureui/AbstractKeyboardLayoutHandler.java:31-128` 的 `b()`：从 `SoftKeyboardView.E()` 返回的 `tjz` 几何数组逐键取 `d[i]`（键宽）、`e[i]`（键高）、`f[i]/g[i]`（中心 x/y），加上键盘宽高、`DisplayMetrics` 里的 xdpi/ydpi（`:60-74`），构建 protobuf 布局消息 `ysc`（逐键子消息 `ysb`）。
- `:128` `abstractKeyboardLayoutHandler.b = new qbc(-10044, null, (ysc) aaliVarL.q(), Integer.MAX_VALUE)` —— 把布局包成一个特殊 `qbc` 键动作。
- `:132-137` 构造 `ohe` 事件、`oheVar.o(b)` 装入布局动作、`oheVar.w = 1`，再 `qitVar2.n(oheVar)` 走**和普通按键同一个派发通道**。
- `:164-170` `n(SoftKeyboardView)`：键盘视图挂载时把视图存进 `this.a`、清空缓存并触发 `b()`。
- `com/google/android/apps/inputmethod/libs/pinyin/PinyinKeyboardLayoutHandler.java:17-19` 只覆写 `a(KeyMappingDef)` 返回 `ixl`，说明中文侧有自己的键位映射构造器；`AbstractPinyinKeyboardLayoutHandler.java:18-23` 的 `gq(long,long)` 在 `9007199254740992L` 位状态变化时调用 `b()` 重建布局。

> **[推断]** 这是与 §5 的 protobuf 布局接口并列的第二条通道：键盘几何（含 px→mm 所需的 xdpi/ydpi）也通过输入事件下发，因此解码器两端都能拿到键位信息；双拼方案状态变化会触发布局重建。
>
> **[注意]** `gq()` 里的 `9007199254740992L` 与 `qce.java:94` 的 `SHUANGPIN_MS_ZIGUANG` 是同一个位标志，但这里只能证明「布局会随方案状态变化而重建」，**不能**据此推断「布局表内容就是双拼键位表」。两条线索各自独立，不建立因果关联。

---

## 4. 路径 A：带权输入进中文 HMM 解码器 [观察]

| 步骤 | 位置 | 动作 |
|---|---|---|
| 1 | `libs/chinese/ime/hmm/AbstractHmmChineseDecodeProcessor.java:850-889` | 从 `ohe.b` / `ohe.g` 取出键数组与分数数组，逐个调用 `W(qbc, float, listKeys, listScores, z)` |
| 2 | 同文件 `:906-910` | `W()` 默认实现：`list.add(qbc); list2.add(Float.valueOf(f))` —— 一一对应地保留分数 |
| 3 | `libs/pinyin/HmmPinyinQwertyDecodeProcessor.java:23-31` | QWERTY 全拼覆写 `W()`：在特定条件下**再追加一个候选键**，分数为 `f - 0.5f`（固定惩罚 0.5），用于「数字行关闭但允许中英/数字混输」时补一个数字候选；**这是对已算好分数的二次调整，不是分数源头** |
| 4 | `AbstractHmmChineseDecodeProcessor.java:883-889` | `tls.n(list2)` 转 `float[]`，调用 `hip.L(qbc[], float[])` |
| 5 | `defpackage/hip.java:391-408` | `L()` 构造 `ScoredInput[]`，每个元素 `new ScoredInput(字符, score)`，再 `HmmEngineInterfaceImpl.a(scoredInputArr, hjj.a)` → `nativeAppend` |
| 6 | `libs/hmm/ScoredInput.java` | 只有两个字段：`String inputString`、`float score` |
| 7 | `libs/hmm/HmmEngineInterfaceImpl.java` | native 边界：`nativeAppend(long, ScoredInput[], int)`、`nativeAddInputEdge(long, int, int, ScoredInput, int)`、`nativeBulkInputTouchData(long, byte[], Range)`、`nativeSetKeyboardLayout(long, byte[])`、`nativeIsCandidateCorrected(long, int)` |

完整链条（分数源头在上游）：

```
触摸 (x,y) → SpatialModelMotionEventHandler(qif/qhy 高斯) → ohe(qbc[] + float[] g + 坐标)
  → U()/W() → hip.L() → ScoredInput[] → nativeAppend → TouchSpatialDecoder
```

> 早期误猜的 `PositionBasedKeyEventInterpreter.java` 与此无关：该文件仅 30 行，走物理键盘 `KeyEvent.getScanCode() → KeyCharacterMap.get()`，不碰触摸坐标。**不要把它当作分数来源。**

**[观察] native 侧对应模块**（`01_inventory/native_hmm_sources.txt`）：

```
i18n/input/engine/hmm/internal/decoder/touch_spatial_decoder.cc
i18n/input/engine/hmm/internal/decoder/bfs_token_decoder.cc
i18n/input/engine/hmm/internal/decoder/bfs_dictionary_state_decoder.cc
i18n/input/engine/hmm/internal/decoder/bulk_input_lattice_builder.cc
i18n/input/engine/hmm/internal/decoder/ngram_viterbi_decoder_delegate.cc
i18n/input/engine/hmm/internal/decoder/lstm_viterbi_decoder_delegate.cc
i18n/input/engine/hmm/internal/decoder/token_decoder.cc
i18n/input/engine/hmm/internal/corrector/pinyin_correction_model.cc
i18n/input/engine/hmm/internal/corrector/auto_corrector.cc
i18n/input/engine/hmm/internal/corrector/latin_correction_model.cc
i18n/input/engine/hmm/lib/lattice/lattice_best_path_to_end_recorder.cc
i18n/input/engine/hmm/internal/storage/da_trie.cc / louds_ngram_model_reader.cc / token_dictionary.cc ...
```

**[观察] 相关 proto 与字符串**（`native_strings.txt`）：

```
N10i18n_input6engine3hmm19TouchSpatialDecoderE
i18n_input.engine.hmm.proto.TouchSpatialDecoderSetting
i18n_input.engine.hmm.proto.CorrectionModelSetting / TokenDecoderSetting / KeyboardLayoutSetting
PinyinCorrectionModel / LatinCorrectionModel / KoreanCorrectionModel
keyboard.decoder.KeyboardLayout / keyboard_layout.rawproto
"Parse touch spatial decoder setting failed."
"touch_spatial_tapped_code"
"primary_key_index < keyboard_layout_.keys_size()"
"GetNearestKeyIndexAndScores did not return nearby keys"
"*touch_point" / "Found empty touch points"
FPN10i18n_input6engine3hmm24CorrectionModelInterfaceERKNS1_5proto22CorrectionModelSettingEE
```

**[推断]** `ScoredInput.score` 作为 lattice 输入边的代价/先验进入 `bfs_token_decoder` 与 `ngram_viterbi_decoder_delegate`；`touch_spatial_decoder.cc` 负责把「一次点击的多个候选」展开成带权输入边，`pinyin_correction_model.cc` 负责拼音层面的替换/插入/删除代价（例如把 `zh` 打成 `z`/`h` 相邻键），最后由 Viterbi 在「词典 trie + n-gram LM」上选最优路径。**具体代价公式无法从 stripped 二进制确认 [未知]。**

---

## 5. 路径 B：拉丁 Delight5 只拿「坐标 + 主按键」[观察]（关键修正）

`defpackage/gbk.java:41-163` 是 `ohe → Delight5 proto yyv` 的桥接（`:10` 打 `Decoder.TAG`）。**逐字段核验结果**：

```java
public static yyv b(ohe oheVar, boolean z) {
    qbc qbcVar = oheVar.b[0];      // :42  只取主候选，忽略 b[1..] 与 float[] g
    float f  = oheVar.m;  ... yyvVar.e = f;    // :44-48  x
    float f2 = oheVar.n;  ... yyvVar2.f = f2;  // :49-53  y
    float f3 = oheVar.o;  ... yyvVar3.q = f3;  // :54-58
    float f4 = oheVar.p;  ...                  // :59-63
    ...
    qcp[] qcpVarArr = oheVar.t;                // :105  MotionEvent 采样点
    for (qcp qcpVar : qcpVarArr) { ... yyvVar13.t.add(yytVar9); }  // :106-155 → yyt
}
```

`grep -n 'oheVar\.' defpackage/gbk.java` 的全部命中为 `b[0]、m、n、o、p、i、j、k、t` —— **没有任何 `oheVar.g`**（也没有 `b.length > 1` 的遍历）。即：

> **[观察] 在 `gbk.b()` 这条转换路径上**，Java 层算好的多候选与分数没有下发 Delight5，拉丁侧靠 `(x, y)` 与 `qcp[]` 在 native 里用 `runtime5/keycorrection/*`、`dual/spatial_model_factory.cc`、TFLite smartkeys / triggering model 自己重算邻近键概率。
>
> **[推断] 边界**：`gbk.b()` 只是 `ohe → Delight5` 的其中一条桥接，不能排除其它 Delight5 客户端有下发更多候选的通道；`ohe.g` 是框架层为所有键盘统一产出的，所以「多候选分数**只**走 HMM 路径」应表述为「已确认的唯一消费路径是 HMM 的 `ScoredInput[]`，Delight5 的已确认桥接不消费」。这是三条源码树结论里最需要保留余地的一处。

`defpackage/qcp.java`：8 个字段 `x / y / touchSize / pressure / relativeTimestampMs / orientation / touchMajor / touchMinor`，由 `a(MotionEvent, int, long)` 从 `MotionEvent.getX/getY/getSize/getPressure/getEventTime/getOrientation/getTouchMajor/getTouchMinor` 采样；`gbk.java:105-155` 把它们逐个转成 `yyt` 挂到 `yyv.t`。

其余 protobuf 通道 [观察]：

```
com/google/android/apps/inputmethod/libs/gestureui/AbstractGestureMotionEventHandler.java
  :574-575  motionEvent.getX(i) / getY(i)
  :641/:645 yyv.e = x ; yyv.f = y
  yuj.d = yyu（触摸点序列）→ Decoder.decode(yuj) / decodeNative(byte[])
Decoder.performKeyCorrection(yud)（Decoder.java:998）里 yud.c / yud.d 同样是两个 float 坐标
getKeyboardLayoutNative() / setKeyboardLayoutNative() + keyboard.decoder.KeyboardLayout proto
  + keyboard_layout.rawproto → 键盘布局（键中心/边界）作为 protobuf 下发到 native
```

> JNI 方法多数不是 `Java_*` 导出符号，而是 `JNI_OnLoad` 里动态 `RegisterNatives` 注册（`native_exports.txt` 只有 170 个导出符号，但 `Decoder.java` 里就有 80+ 个 native 方法）。所以「导出符号少」不代表 native 功能少。

### 5.1 两条路径对照

| | 路径 A 中文 HMM | 路径 B 拉丁 Delight5 |
|---|---|---|
| IME 静态装配 | `value="hmm"` 的 IME + `SpatialModelMotionEventHandler` | 英文 US 等 IME + `Latin5` handler 栈（**无** SpatialModel） |
| Java 侧载荷 | `ohe.b[]` 多候选 + `ohe.g[]` 分数 | `ohe.b[0]` 主按键 + `ohe.m/n` 坐标 + `ohe.t` 采样点 |
| 桥接类 | `AbstractHmmChineseDecodeProcessor` / `hip.L()` | `defpackage/gbk.b()` |
| JNI 载荷 | `ScoredInput[]` | protobuf `byte[]`（`yyv` / `yuj`） |
| 邻近键概率在哪算 | Java 框架层算好，native 消费 | native 自己重算 |
| native 模块 | `i18n/input/engine/hmm/internal/decoder/touch_spatial_decoder.cc` | `inputmethod/keyboard/decoder/runtime5/keycorrection/*`、`dual/spatial_model_factory.cc` |

### 术语提醒 [观察]

全库 `proximity` **0 命中**。GBoard 内部统一用 `nearby key` / `spatial distance` / `key correction` / `spatial_score` / `spatial model`。后续检索（以及第二阶段读代码）不要只搜 proximity。

---

## 6. 拉丁侧 native 空间模型（旁证与对照）[观察]

拉丁字母键盘走另一套更重的解码器，思路相同但**不是同一份实现**：

| 证据 | 内容 |
|---|---|
| `com/google/android/keyboard/client/delight5/Decoder.java` | `private static native byte[] getSpatialModelVersionNative()` (`:240`)、`performKeyCorrectionNative(byte[])` (`:310`)、`public String getSpatialModelVersion()` (`:774`)、`public yue performKeyCorrection(yud)` (`:998`) |
| `libs/delight5/Delight5Facilitator.java:1304` | `return this.k.g.a.getSpatialModelVersion();` |
| `inputmethod/keyboard/decoder/runtime5/keycorrection/` | `key-correction-manager.cc`、`key-correction-spatial-model.cc`、`key-correction-tflite-smartkeys-model.cc`、`key-correction-tflite-triggering-model.cc`、`variable-keysize-gaussian-estimator.cc` |
| `inputmethod/keyboard/decoder/fst/` | `spatial-model-features.cc`、`two-stage-decoder.cc`、`fst-literal-finder.cc` |
| `inputmethod/keyboard/decoder/featurepool/impls/` | `spatial-distance-feature-producer.cc`（及 v3/v4）、`key-correction-feature-producer.cc`（及 v2）、`edit-distance-v2-feature-producer.cc`、`top-k-candidates-spatial-distance-feature-producer.cc` |
| `defpackage/ifb.java` | `spatial_kernel_param = 4.0`、`language_kernel_param = 0.33`、`key_gaussian_width/height_multiplier = 1.0`、`tap_key_error_sigma*`、`default_lm_score_for_tap_key = 2.06E-9`、`key_correction_ignore_fraction = 0.8` |
| `defpackage/ibg.java` | `KeyCorrectionTfliteModelSuperpacksManager`：`key_correction_tflite_model_superpacks_manifest_url` / `_version` → **TFLite 纠错模型是服务端下发的** |

**[推断]** 拉丁侧在几何高斯之外，还叠加了 TFLite「smart keys」模型与「triggering model」，用 `spatial_kernel_param`/`language_kernel_param` 把空间分数与语言模型分数融合；中文 HMM 侧看起来更依赖纯几何分数 + 拼音纠错模型。两者都把「用户按了哪个键」变成概率分布，而不是硬编码字符。

`res/iZX.dict.dec`（9.26 MB）是这条路径上**联邦学习 trigger/rank 模型的特征 schema 与领域配置包** [推断]，含 `SpatialDistanceFeatureProducer`、`TouchPointsDistanceFeatureProducer`、`literal_candidate_score` / `top_candidate_score` 等成对特征，是「几何距离 → ranker 特征」的证据；**不是拼音词典、不是 LM 本体**。详见 `03_decoder_and_ranking.md`。

---

## 7. 对用户痛点的直接回答

用户提到「VoiceKey 未提交的改进导致有些正常的按钮反而排在后面」。VoiceKey 现有尝试（`ios/Pinyin/patches/rime-adjacency-correction.patch`）是在 librime 里**扩大静态邻键表 + 把纠错可信度从 `log(0.01)` 提到 `log(0.5)` + `ToleranceSearch(..., 5)`**，属于「事后按编辑距离扩展输入串」；补丁自身不得不追加两条护栏（双拼 ≤2 字母不做邻键纠错、有纠错边时不造句）来压住副作用。GBoard 的做法有两点更值得照搬：

1. **正确输入永远作为独立候选保留**（`literal candidate`）：`res/iZX.dict` 里的特征名成对出现 `literal_candidate_*` / `top_candidate_*`，还有 `always_populate_literal_candidate`、`add_literal_hypothesis_for_post_correction`、`populate_score_for_unmatched_literal_candidate` 等开关；自动纠错由一个专门的 trigger/rank 模型决定「是否替换」，而不是简单按分数排序后取第一个。详见 `03_decoder_and_ranking.md`。
2. **不靠编辑距离硬猜**：相邻键替换有独立计数（`nearby_substitution_num_v2`）和独立代价，与「一般替换 / 漏字 / 多字 / 换位」区分开；且空间分数是**每次点击的连续 log 似然**，不是「所有邻居一视同仁的固定惩罚」。这样「按错一个邻近键」的代价远小于「打了一个完全不同的词」，正确输入不会被无理由挤掉。

---

## 8. 复刻时需要的最小参数集（第二阶段）

- 键矩形（px）与屏幕 xdpi/ydpi → mm
- 每键二维高斯：`σx² = 0.0075·(1.5W)² + 1.68`、`σy² = 0.0108·(1.5H)² + 1.33`
- 邻居半径：`1.2 × min(常见键宽, 常见键高)`；点击时再按 `< min(...)` 过滤
- 分数余量阈值：`res/values/fractions.xml:0x7f0a0003`，默认 0（全保留）
- `ScoredInput(字符, log 似然)` 数组 → 解码器输入边
- 独立维护「字面输入」候选，与纠错候选分开打分；「是否替换」由独立判定 + 优势阈值决定

> **[未知]** native 里 `score` 是作为加法先验还是乘法概率、与 n-gram 分数的量纲如何对齐、`pinyin_correction_model.cc` 的具体代价表，以及各 XML `<if>` 条件的运行时组合（设备/实验组/语言包）；布局 XML 的原始资源名不可还原。**「哪些 IME 装配 Java 空间模型」已闭环，不再列为未知。** 其余参数需要通过行为实验（第二阶段用真机对比 GBoard 输出）来标定，不能凭静态证据断言。
