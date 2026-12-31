# 小鹿记账 · iOS 设计系统

> **从账本认出空间，从金额读懂结果，从回执确认动作。**
>
> 适用范围为 [FamilyLedger](ios/project.yml) 的 iPhone 界面，最低 iOS 17.0。本次按 `c055fa1` 后的 P0、P1 修订更新组件，历史证据与本轮回归分开记录，见[设计审计](#audit)。

## 快速上手 · Design System Quick Start

| 你正在做什么 | 先选什么 | 提交前检查 |
|---|---|---|
| 新增一页 | [页面模式](#pages) → `.ledgerScene()` → 系统 List 或 ScrollView。先核对空间权限，再确定账本、周期和方向 | 切换身份后旧内容能否立即撤下？最后一行能否滚出底栏？ |
| 展示金额 | [金额排版](#type) → 整分金额先转 Decimal → `LedgerMoney.display` → 等宽数字。先取[本页可见性](#privacy) | 需要遮蔽时，同步移除数字、构成图、读屏值与动画副本。编辑原文单独保留 |
| 摆放内容 | 汇总用 `.ledgerHero(_:)`，普通分组用 `.ledgerPanel()`，流水用 `LedgerRowBackground` | 一屏先看到一个主金额。能用对齐分组时不再加卡 |
| 选颜色 | [语义色](#semantics) → `LedgerStyle`。账本用 `CoverDesign.tone(for:)`，分类用 `LedgerCategory.appearance` | 封面改色后，餐饮、收入、超支仍有原来的含义 |
| 新增操作 | [组件表](#components) → 主按钮、分段、系统工具栏。编辑优先复用 `editorActions` | 写入中防重，结果未明可核对，失败保留草稿。图标有名称，触控目标至少 44 × 44 pt |
| 加反馈 | [动效](#motion)只绑定离散变化。手指、光标、系统滚动直接跟随输入 | 关掉动画仍能得到同一结果。涉及钱先读[液态金额](#liquid) |
| 做评审 | [审计与证据](#audit) → [验收清单](#check) | 标明所测设备、外观、输入方式、失败与未测项 |

**查找路径**　设计师按场景读第 01、10、11 节。工程师从 [Token 索引](#tokens) 或 [组件索引](#catalog) 跳到表格与源码。AI 接手时先读第 12、13 节，再打开对应文件。示例使用项目内部符号。

[01 理念](#principles) · [02 色彩](#color) · [03 字体与金额](#type) · [04 布局](#layout) · [05 形状与层次](#shape) · [06 材质](#materials) · [07 图形](#icons)

[08 动效](#motion) · [09 液态金额](#liquid) · [10 组件](#components) · [11 页面](#pages) · [12 无障碍与隐私](#privacy) · [13 AI 协作](#ai) · [14 审计与维护](#audit)

[参考取舍](#reference) · [验证记录](#evidence) · [Token 索引](#tokens) · [组件索引](#catalog) · [验收清单](#check)

### 如何读这份规范

| 标记 | 证据边界 |
|---|---|
| 已实现 | 在所链接源码的声明或调用点存在。未说明时，表中 Swift 符号、数值和分支均属此类 |
| 已验证 | 本次运行、截图观察或独立计算，范围见[验证记录](#evidence)。一次截图只能证明该帧 |
| 已有设计要求 | 来自[小鹿设计](.agents/skills/xiaolu-design/SKILL.md)、[液态金额](.agents/skills/xiaolu-liquid/SKILL.md)与其参考。本文的验收约束按此理解 |
| 已归纳 | 从多个调用提炼的用法和示例组合。点号名用于查阅，具体 Swift API 见实现列 |
| 建议新增 | 尚待实施，不能直接当作组件调用 |
| 待确认 | 环境、实测或设计依据不足，有冲突时保留两方证据 |

**组织选择**　方案一按页面各自维护颜色、尺寸和状态，查单页方便，但收支隐藏、选中底片和金额输入会有多份定义。本文采用方案二，按下图分层。页面只负责选择组合、持有状态与说明例外。新增页面不再复制参数表。

```text
基础值 base.*                    原始色对、材质参数、尺寸、时长
  ↓ 按含义取值
语义 color.* / type.* / space.* / size.* / radius.* / material.* / motion.*
  ↓ 组合并声明局部参数
组件 component.*                结构、可用状态、交互、例外
  ↓ 由页面提供数据、作用域、焦点与返回路径
场景                            例如 Book → MonthlyCard → BalanceBreakdown
```

- **命名与单位**　正式 Token 为定义表首列的点号名，一行一个。具名色对、参数组算一个结构值。深浅值均按浅色、深色顺序。单值表示参数相同，实际颜色仍随引用解析。几何用 pt，透明度和比例无单位，时间用 ms 或 s，图片原始尺寸才用 px。
- **来源与优先级**　同一决策只在定义处列值。表中的简写 `ink` 指 `LedgerStyle.ink`，`.blue` 等封套枚举指 `LedgerTone`。点号名称供检索，实际调用以 Swift 列及对应符号为准。业务页面的局部参数保留在调用点。历史截图、参考像素和录屏时长均不覆盖源码。

<a id="principles"></a>
## 01　产品设计理念

| 原则 | 设计动作 | 评审时看什么 |
|---|---|---|
| 认得正在记的账 | 用账本名、封面符号和当前标记建立身份。欢迎页、书架、月卡复用封面 | 同类封面可以同色。即使去掉颜色，仍能选对账本 |
| 先给结论，再给依据 | 本月支出最大，收入与结余次之，日期小计在明细之前。点开再看构成 | 一眼能回答“哪一期、花了多少”。筛选结果与整月总额边界清楚 |
| 让密集信息安静 | 纸面承托文字，靠基线、字重和留白分组。明细连续排列 | 连扫多笔时符号和小数清楚，行高可随备注变化 |
| 让可操作物体有形 | 书脊固定在左，封套下图案柔焦，打开显出纸页。玻璃只给悬浮控件 | 缩略图还认得图案，前景文字从不跟随磨砂失焦 |
| 让小鹿出现在合适的时刻 | 读书小鹿出现在家庭封面、记一笔和今日办完的反馈 | 删去插画不丢数据或动作。宽度不足先撤插画 |
| 让钱可核对 | 面积表达剩余量，等大圆表达归属。每个图形有文字或列表解释 | 关闭动画、只看列表，也能复算整笔、分项、还款与结余 |

<a id="reference"></a>
### 从参考到小鹿的设计决策

[视觉规范](.agents/skills/xiaolu-design/references/visual.md)、[封面局部](.agents/skills/xiaolu-design/references/cover-and-detail.jpg)与[网格局部](.agents/skills/xiaolu-design/references/library-and-glass.jpg)是仓库内的设计依据。下表左列为外部素材观察，中列为结合现有实现归纳的选用规则。参考画面中的选框、演示光标和镜头移动不属于产品交互。

| 参考观察 | 在小鹿中如何使用 | 如何验收 |
|---|---|---|
| 《设计参考.jpeg》的六种淡彩封套，边缘比正面更深 | [六组色对](#tones)已有源码定义。封面用原色，月卡取同一色相的[纸面渐变](#materials)，流水保留稳定底面 | 切换账本只改变物件身份。相同分类、金额方向与预算状态仍可辨认 |
| 《清爽UI.mp4》约 2.7 s，蓝粉柔光向白底消散 | 借鉴颜色由局部过渡到留白的方式。使用 `material.paper` 承载汇总，页面仍用 `color.canvas` | 深色降低染色强度。列表不铺双色环境光，长金额经过最深的渐变端仍清晰 |
| 约 22.3 s，单柱强调、分段与图文汇总 | 用[趋势图](#charts)的游标和精确读数突出当前点。用分段切换观察口径，图旁保留文字 | 其余数据仍可比较。切换折线和柱图保留选点，清单可核对每一期 |
| 画面里较大的汇总轮廓与较小的选择控件 | 按内容层级选[圆角](#shape)。月卡、普通面板、选中胶囊各用自己的形状 | 压缩月卡时同步减小圆角。内层读数靠对齐和间距分组，避免层层套圆角 |

<a id="color"></a>
## 02　色彩系统

### 基础色板

[LedgerStyle](ios/App/DesignSystem/LedgerStyle.swift) 的 `adaptive` 通过 UIKit trait 选择两端，`color(_:)` 将 RGB 各通道除以 255。以下均为实色 Color。先按下方[语义](#semantics)选色，再查数值。禁止在页面抄写 HEX。

| 基础 Token | 浅色 | 深色 | SwiftUI | 角色 |
|---|---|---|---|---|
| `base.paper` | #F2F2F6 | #101014 | `LedgerStyle.paper` | 雾白底纸 |
| `base.surface` | #FFFFFF | #212127 | `LedgerStyle.surface` | 承载白 |
| `base.ink` | #0B0B0D | #F8F8FA | `LedgerStyle.ink` | 墨色 |
| `base.secondary` | #606067 | #BCBCC6 | `LedgerStyle.secondary` | 说明灰 |
| `base.accent` | #1D1D1D | #F4F4F8 | `LedgerStyle.accent` | 主按钮炭色 |
| `base.onAccent` | #FFFFFF | #131317 | `LedgerStyle.onAccent` | 按钮反色 |
| `base.well` | #E8E8EE | #313139 | `LedgerStyle.well` | 浅槽 |
| `base.track` | #CECED2 | #53535E | `LedgerStyle.track` | 轨道灰 |
| `base.signal` | #F84E39 | #FF7865 | `LedgerStyle.signal` | 亮珊瑚 |
| `base.rim` | #FFFFFF | #55555F | `LedgerStyle.rim` | 迎光边 |
| `base.shadow` | #30304E | #000000 | `LedgerStyle.shadow` | 投影底色 |
| `base.tangerine` | #AC4C16 | #FFAF77 | `LedgerStyle.tangerine` | 橘 |
| `base.berry` | #B13763 | #FF9ABD | `LedgerStyle.berry` | 莓 |
| `base.lake` | #285DA6 | #92BEFF | `LedgerStyle.lake` | 湖蓝 |
| `base.violet` | #6F40A5 | #D5A9FF | `LedgerStyle.violet` | 紫 |
| `base.teal` | #086C68 | #80DFD1 | `LedgerStyle.teal` | 青绿 |
| `base.mint` | #207044 | #83DFA6 | `LedgerStyle.mint` | 绿 |
| `base.chestnut` | #81552E | #E8BD8A | `LedgerStyle.chestnut` | 栗 |
| `base.coral` | #B63224 | #FF9483 | `LedgerStyle.coral` | 深珊瑚 |

<a id="tones"></a>
### 封套色对

每项为两个 Color。来源为 [LedgerMaterials](ios/App/DesignSystem/LedgerMaterials.swift) 的 `LedgerTone.<色名>.face` 与 `.edge`，映射来自 [BookCover](ios/App/Features/Ledger/Books/BookCover.swift) 的 `CoverDesign.choices`。两端在深浅模式下均为表中原值。降低纸面染色强度由[材质](#materials)处理。封套色适合辨识物件，不直接作为正文、盈亏或危险操作色。

| 基础 Token | 名称 | face | edge | 封面与 SF Symbol |
|---|---|---|---|---|
| `base.cover.blue` | 雾蓝 | #99BFF4 | #397CEB | 家庭 house.fill、生意 briefcase.fill |
| `base.cover.honey` | 奶黄 | #FDD7A0 | #F49924 | 旅行 airplane、礼金 gift.fill |
| `base.cover.peach` | 蜜桃 | #FEC2A9 | #F86E3A | 育儿 teddybear.fill、婚礼 heart.fill |
| `base.cover.ice` | 冰蓝 | #91E0F9 | #10ADD8 | 装修 paintbrush.fill、汽车 car.fill |
| `base.cover.mint` | 薄荷 | #BAEEC4 | #3BB974 | 日常 book.closed.fill、学习 graduationcap.fill |
| `base.cover.lilac` | 丁香 | #E7CDF6 | #B066E4 | 宠物 pawprint.fill、运动 figure.run |

封面按符号取色，未知符号回落 `.blue`。名称、排序、金额、是否归档均不改变映射。`LedgerTone.mint.face` 与 `LedgerStyle.mint` 分属物件和数据，不能互换。

<a id="semantics"></a>
### 语义色与选用边界

下表为已归纳的 Color 角色。简写对应上表同名 `base.*` 与 `LedgerStyle` 属性。状态分支按所在组件选择，无全局的成功、危险或收支颜色 API。

| 语义 Token | 取值与实现 | 用在哪里 | 避免 |
|---|---|---|---|
| `color.canvas` | paper，`ledgerScene()` | 根底、空白区、后台遮罩 | 让整页按分类着色 |
| `color.surface` | surface，`LedgerRowBackground` | 数据、表单、无透色的玻璃替代层 | 认为正文底一定纯白 |
| `color.text.primary` | ink | 标题、已结算金额、正文 | 覆盖主按钮反色文字 |
| `color.text.secondary` | secondary | 时间、作者、辅助说明 | 当作统一的系统 `.secondary` |
| `color.action.primary` | accent，在 `LedgerKey` 过渡至 ink | 主操作、黑色选中块、全局 tint | 用亮珊瑚铺满主按钮 |
| `color.action.onPrimary` | onAccent | 实心主按钮文字、选中符号 | 固定白字跨模式 |
| `color.action.disabled` | secondary / well，`LedgerPrimaryStyle` | 主按钮禁用。其他系统按钮由 `disabled` 控制 | 仅降低透明度却仍可点 |
| `color.track` | well 底、track 边，`ledgerRail` | 轨道、未达成段。分隔用系统 `Divider()` | 用低对比边线独自表示已选 |
| `color.highlight` | signal，`AnalysisTrend`、`LedgerNavigation.entry` | 走势、加号弧线、勾选底 | 正文、警告小字 |
| `color.income` | teal，`EntryRow` 的 `+` | 流水收入 | 把每个正值都染绿 |
| `color.expense` | ink，`EntryRow` 的 `−` | 流水支出 | 用危险红替换所有支出 |
| `color.balance` | ink，`MonthlyCard`、`AssetCard` | 净值保留符号。展开时两端 mint / coral | 省略负号或拿绝对值充净值 |
| `color.debt` | `AssetAmount` 沿用上下文前景，负值加“欠款”。资产趋势债务 coral | 余额、债务与预计抵扣见[金额关系](#liquid) | 仅凭信用卡图标判欠款 |
| `color.category` | `LedgerCategory.appearance`，见[图标表](#icons) | 明细图标、分类环图与排行同色 | 按排行序号取色 |
| `color.account` | `AssetKind.appearance` | 类型图标、资产构成 | 用封面色改变账户含义 |
| `color.budget` | `BudgetUsage.tone` 按使用率切换 mint、tangerine、coral，阈值见[预算](#liquid) | 进度与剩余圆 | 使用率封顶后隐去真实百分比 |
| `color.success` | `TodoCircle` 用 mint，`LedgerConfirmation` 用 onAccent / 主按钮底色 | 分别配勾、文字与读屏反馈 | 把排队当成成功 |
| `color.warning` | tangerine 表示接近限额、还款后正余额。`SessionNotice` 用 honey 纸面 | 配具体原因和处理动作 | 用奶黄色小字 |
| `color.danger` | coral 为校验、超支提示。删除与放弃用系统 `role: .destructive` | [EditorControls](ios/App/Features/Ledger/Controls/EditorControls.swift)、[BudgetView](ios/App/Features/Ledger/Budgets/BudgetView.swift) | 用 signal 代替可读文字，或省略后果 |
| `color.cover` | `CoverDesign.tone(for:)` → [封套色对](#tones) | 书架、预览、月卡 | 按列表索引随机赋色 |

<a id="contrast"></a>
### 实色对比度 · 已验证

按 sRGB 线性化计算。归一化通道 c ≤ 0.04045 时取 c/12.92，否则取 ((c+0.055)/1.055)^2.4。亮度 L 为线性 RGB 与 (0.2126, 0.7152, 0.0722) 的点积。比值为 (亮 L+0.05)/(暗 L+0.05)。评审采用普通文字 4.5∶1、大字及必要图形 3∶1 的筛查线。以下仅针对 100% 不透明色块，保留两位小数。

| 前景 / 背景 | 浅 | 深 | 使用判断 |
|---|---:|---:|---|
| ink / paper | 17.61 | 17.90 | 正文可用 |
| ink / surface | 19.66 | 15.10 | 核心金额可用 |
| secondary / paper | 5.59 | 10.08 | 说明可用，另加透明度须重测 |
| secondary / surface | 6.24 | 8.50 | 说明可用 |
| secondary / well | 5.11 | 6.84 | 主按钮禁用文案可读 |
| onAccent / accent | 16.86 | 16.89 | 主操作实色端点 |
| teal / surface | 6.26 | 10.21 | 收入可用 |
| coral / surface | 6.05 | 7.48 | 错误可用 |
| signal / surface | 3.42 | 6.20 | 浅色不作普通文字 |
| onAccent / signal | 3.42 | 7.17 | 分类与账户勾选。增强对比时底色改用 accent |
| onAccent / mint | 6.06 | 11.53 | 待办完成勾，包括移动中的实色端点 |
| onAccent / secondary | 6.24 | 9.84 | 跳过符号 |

[图表](ios/App/Features/Ledger/Analysis/AnalysisCharts.swift)叠在有色纸面上，`LedgerMetric` 标签默认不透明度见 [type.amount.metric](#type)。需分别取渐变两端和文字下方最不利的实际合成色。玻璃要滚过留白、彩色卡和密集文字再测。图片按实际裁切核对。上表不能证明这些组合合格。

<a id="type"></a>
## 03　字体与数字排版

字体基础值保留平台 TextStyle。表中没有 pt 的字号由内容大小类别决定，浅深相同。未标字重、行距或基线偏移处沿用系统。SwiftUI 的 `.system(.headline, design: .rounded, weight: .semibold)` 与 `.headline` 不能混为同一字体。金额、图表按列对读时加 `.monospacedDigit()`，不要整段中文用等宽字体。

| Token | 中文角色与字体值 | Swift 调用依据与边界 |
|---|---|---|
| `base.text` | 系统 `largeTitle / title / title2 / title3 / headline / body / subheadline / footnote / caption / caption2` | SwiftUI Font 与 UIKit 对应 TextStyle。避免换成固定 px |
| `base.weight` | `regular / medium / semibold / bold`，局部图形可用 heavy | [LedgerAssistantIcon](ios/App/Features/Ledger/Overview/LedgerAssistantIcon.swift) 的 heavy 只画硬币符号 |
| `type.page` | 页标题 `.largeTitle.bold()` | [Welcome](ios/App/Features/Family/Welcome.swift)、[Book](ios/App/Features/Ledger/Overview/Book.swift) 非明细页。Sheet 用系统行内标题 |
| `type.book` | 明细页账本名 `.title.bold()`，其他页 `.subheadline.weight(.semibold)` | `Book.titleBar`，单行中截、最低 0.72，长按预览 `.title2.bold()` |
| `type.section` | 组标题 `.headline` | `Book.controls`、`LedgerEmptyState`。有结构含义时加 `.isHeader` |
| `type.body` | 正文 `.body`，流水分类 semibold | [EntryRow](ios/App/Features/Ledger/Entries/EntryRow.swift)。长备注独立，避免挤掉金额 |
| `type.secondary` | 作者、说明 `.subheadline`，字段标签可 medium | `EntryRow`、`Welcome.field`。空态说明额外行距 3 |
| `type.hint` | 校验、说明 `.footnote` 或 `.caption` | [EntryEditor](ios/App/Features/Ledger/Entries/EntryEditor.swift) 主金额错误 caption，[AssetEditors](ios/App/Features/Ledger/Assets/AssetEditors.swift) 用 footnote。欢迎恢复提示与隐私正文行距分别 4、5 |
| `type.label` | 指标名 `.caption.weight(.medium)`，小图标说明 `.caption2` | [MonthlyCard](ios/App/Features/Ledger/Overview/MonthlyCard.swift)、`EntryEditor.splitButton`。避免以小字代替金额 |
| `type.action` | 主按钮 `.headline`，短分段 `.subheadline.weight(.semibold)` | [LedgerComponents](ios/App/DesignSystem/LedgerComponents.swift)。编辑收支分段是 headline，选中 bold、未选 medium |
| `type.tab` | 导航 `.caption`，选中 bold、未选 medium，最低缩放 0.8 | [LedgerNavigation](ios/App/Features/Ledger/Overview/LedgerNavigation.swift)，紧凑态仅保留图标 |
| `type.amount.hero` | 主金额 largeTitle、rounded、bold、等宽数字 | 月支出、剩余预算、净资产。每张主卡优先一个 |
| `type.amount.row` | 流水及月卡次金额 headline、rounded、semibold、等宽数字 | `EntryRow`、`MonthlyCard.metric`。行金额优先级 1，最低 0.6 |
| `type.amount.metric` | 通用 title3、rounded、semibold，标签 subheadline | `LedgerMetric` 数字等宽，默认间隔 6，标签 ink × 0.76。图表总额覆写为 title、rounded、bold |
| `type.chart` | 刻度 caption2，读数 subheadline、semibold、等宽数字 | [AnalysisCharts](ios/App/Features/Ledger/Analysis/AnalysisCharts.swift)。环图最大占比为 title、rounded、bold，日记轴字固定 11 属局部例外 |
| `type.input.main` | 主输入 largeTitle、bold，优先 rounded，左对齐 | [AnimatedAmountInput](ios/App/Features/Ledger/Controls/AnimatedAmountInput.swift) 的 `Style.main`。记一笔、预算、转账还款 |
| `type.input.balance` | 余额输入 title2、semibold，优先 rounded，左对齐 | `AssetMoneyField`，期初和调账，正负另选 |
| `type.input.split` | 份额输入 body、regular，右对齐 | `Style.split`，支出拆分及预算分配，不请求圆体 |

**金额从哪里来**　[LedgerSummary](ios/App/Features/Ledger/Overview/LedgerSummary.swift) 的 `LedgerMoney` 负责解析和显示，[Entry](ios/App/Features/Ledger/Entries/Entry.swift) 定义单笔上限。三种输入样式都按当前 trait 取 `UIFont.preferredFont` 的点数，构造 `monospacedDigitSystemFont`，最小字号为原值 × 0.55。文字垂直居中，编辑动画前缀和末位共享同一中线。书架名称按 [BookManager](ios/App/Features/Ledger/Books/BookManager.swift) 的 `BookTitleLine` 对齐。金额与单位尽量同行，别手调单个数字基线。

| 阶段 | 契约 | 验收例 |
|---|---|---|
| 编辑 | `String` 保留尾零、点或逗号，外置 ¥。`0.00` 是占位，空串不报语法错 | `60.`、`60,5`、`60.50` 显示原文，末两者提交均为 6050 分 |
| 校验 | 去首尾空白，整数 1–10 位 ASCII 数字，至多一个分隔符，小数 0–2 位。单笔上限 999,999,999,999 分。通常须大于零，余额可 `allowZero` | `60.501` 保留待修正，禁止静默四舍五入。编辑串不含分组符、货币或正负号 |
| 回填与结算 | 非负整分回填用 `input(_:)` 两位小数。显示用 `display(_:)` 将 Decimal 分除以 100，交 `zh_CN` 的 CNY currency 处理分组、符号、两位小数 | 收入加 `+`、支出加 `−`。净值让格式器处理正负。欠款用“欠款”加绝对值，超预算用“已超出”加绝对值 |
| 尺寸不足 | 月卡先 `ViewThatFits` 隐去封面，再纵排次指标，长额最低 0.5 并给放大入口。图表汇总可到 0.45，预算余额与账户行到 0.5 | 放大弹层内可选中复制，过长金额可横滚。辅助字号只用大弹层，内容可纵滚。该入口仅对明确提供的组件成立，其他页面不能假定有放大兜底 |

<a id="layout"></a>
## 04　布局与间距

下列 CGFloat 值来自布局调用点，均为已归纳的文档名。系统 List 的 inset、安全区及键盘高度随环境变化，不另加固定常数抵消。

| Token | 数值或规则 | 使用依据与限制 |
|---|---|---|
| `base.gap` | 常用 0、2、3、4、5、6、8、10、12、14、16、18、20、22、24 | `spacing:` 样本见[审计](#audit)。允许有目的的局部值，不能强行取整到网格 |
| `space.page` | 横 18、纵 8 | [AnalysisView](ios/App/Features/Ledger/Analysis/AnalysisView.swift)、[BudgetView](ios/App/Features/Ledger/Budgets/BudgetView.swift) 主滚动区与 `Book.titleBar`。避免再套一层 List 边距 |
| `space.welcome` | 内容最大宽 460，横 22，顶 18，聚焦顶 8 | `Welcome`，聚焦时主间隔 22 → 12，撤欢迎图与本机入口 |
| `space.group` | 16 | 趋势页、预算页纵向模块，主卡内部组间 14 |
| `space.panel` | 16 或 18 | 分类、成员面板内 16，主汇总内 18。`ledgerPanel` 不代加内边距 |
| `space.row` | 图标与文字 12，标题到作者 3，整行纵向各 6 | `EntryRow`，备注及拆分入口前缩 54 = 42 + 12，辅助字号归零 |
| `space.inline` | 2–4 紧邻、6–8 同组、10–12 不同控件 | 分段 2，分类图文 6，空态 8，金额行 10，欢迎字段 12。相邻按钮要有独立触区 |
| `size.hit` | 至少 44 × 44 | 已有设计要求。`HideKeyboardButton`、月切换键为例。图形可小，`contentShape` 需覆盖目标，单设 minHeight 不保证宽度 |
| `size.icon` | 42 × 42 | `CategoryIcon`、`AssetKindIcon` 视觉容器。由外层行或按钮补触区 |
| `size.bar` | 垂直尺寸类别为 compact 时最大宽 720，其余 500。高度紧凑或无写入权限时最小高 60，其余 118。外层横 14、纵 6 | `LedgerNavigation.bar` 使用底部安全区插入。竖屏收起后保留展开时高度，避免最后一行回位时被盖住 |

- **重排顺序**　先撤插画、减少无意义留白，再把对读关系改为纵排，最后才做有下限的缩放。`DynamicTypeSize.ledgerRow` 在辅助字号改为左对齐 VStack。`EntryRow`、`AssetActionStrip`、`TransferForm`、趋势读数和双列书架更早，在 `xxLarge` 起切换。
- **滚动与键盘**　[Book](ios/App/Features/Ledger/Overview/Book.swift) 顶部 `safeAreaInset` 固定标题和最高优先级通知，底部按 `hasLoadedEntries && !searchFocused` 决定是否显示。搜索聚焦才让出底栏，搜索模式本身压缩月卡。编辑页交互式收键盘，`SplitEditor` 按完整路径把焦点行滚至中央。为短屏保留显式收键盘键。不要禁用全局安全区来腾空间。
- **密度**　流水主体 minHeight 44，备注、份额和原生行内边距另计。横排金额、类别、日期各有稳定对齐列。不能用固定行高裁掉长备注或辅助字号。

<a id="shape"></a>
## 05　形状、圆角与空间层次

用连续圆角区分内容面，圆形承载独立动作，胶囊承载等高选择或浮动工具。系统 Sheet、普通 RoundedRectangle 与自绘封面各有轮廓。项目没有“内圆角一律减固定数”的规则。

| Token | 类型和值 | 来源、使用边界 |
|---|---|---|
| `base.round` | CGFloat 组 14、16、18、20、22、24、26、28、30、32 | [TransferPicker](ios/App/Features/Ledger/Assets/TransferPicker.swift)、[LedgerMaterials](ios/App/DesignSystem/LedgerMaterials.swift)、[LedgerComponents](ios/App/DesignSystem/LedgerComponents.swift) 及下列调用。禁止当成可任意互换的尺寸菜单 |
| `radius.inset` | 14 / 16 | 转账搜索槽 14，选项与 [EntryRow](ios/App/Features/Ledger/Entries/EntryRow.swift) 展开详情 16。普通输入字段不统一另加底框 |
| `radius.notice` | 18 / 22 | `SyncFailureNotice`、编辑核对条用 18，`SessionNotice` 和首页预算入口用 22 |
| `radius.panel` | 20 | `ledgerPanel(radius:)` 默认。欢迎字段和明细搜索显式传 22 |
| `radius.paper` | 24 | 裸 `LedgerPaper` 默认，仅在未传半径时生效 |
| `radius.hero` | 26 | `ledgerHero`。转账选层同为 26，使用玻璃，职责独立 |
| `radius.actionStrip` | 28 | [AssetView](ios/App/Features/Ledger/Assets/AssetView.swift) 的 `AssetActionStrip`，内边距 6，无外投影 |
| `radius.month` | 常规 30，搜索 20 | [MonthlyCard](ios/App/Features/Ledger/Overview/MonthlyCard.swift) 实值。视觉规范中的约 24 是早期建议 |
| `radius.sheet` | 32 | `ledgerSheet()` 调用 `presentationCornerRadius`，仅修饰采用它的弹层 |
| `radius.cover` | 初始 0.17w，内缩 i 后 max(0, 0.17w−i) | `CoverOutline`，指槽半径 0.112w+i。w 见[封面剖面](#jacket) |
| `base.bevel` | LinearGradient 从左上至右下，rim → clear → shadow × 0.09 | `ledgerBevel`，内侧细描边形成倒角感。无全局内阴影 API |
| `base.elevation` | `base.shadow` 取色，参数按下表 | 投在承载物轮廓上。避免给整棵文字子树做重影 |

**投影查表**　[LedgerMaterials](ios/App/DesignSystem/LedgerMaterials.swift)、[BookCover](ios/App/Features/Ledger/Books/BookCover.swift)、[EntryMotion](ios/App/Features/Ledger/Entries/EntryMotion.swift)、[LiquidAmounts](ios/App/Features/Ledger/Controls/LiquidAmounts.swift)。括号为（不透明度，模糊半径，横偏，纵偏）。光从左上落下，等级由物体与纸面距离决定。

| 承载物 | 参数 | 限制 |
|---|---|---|
| 普通纸 / 染色纸 | (0.045, 7, 0, 3) / (0.11, 12, 0, 7) | `raised == false` 为 clear。无 tone 时强度再大也不会得到彩色封套 |
| 悬浮玻璃 / 主按钮 / 未选圆片 | (0.13, 10, 0, 5) / (0.19, 7, 0, 4) / (0.09, 4, 0, 2) | 选中圆片复用主按钮投影。不要在外层再补同方向投影 |
| 封面整体 / 翻盖 | (0.18, 0.068w, 0, 0.067w) / 黑色 (0.15p, 0.045w, −0.045wp, 0.035wp) | p 为展开进度 0…1。盖板贴合时阴影消失 |
| 飞行分类 / 液态轮廓 | (0.16, 6, 0, 4) / (0.09, 5, 0, 3) | 前者是临时副本，后者在遮罩之后、文字之前 |

**遮挡顺序**　页面底纸 → 内容与图形 → 可读文字 → 局部浮层与回执 → 系统弹层。`TransferForm` 中选择器 zIndex 1，飞行副本 2，透明点击层关闭时立即失效。底栏角标在胶囊裁切外。后台遮罩由应用入口独立控制。

<a id="materials"></a>
## 06　材质系统

以下为 View / ViewModifier 配方。共用 [LedgerMaterials](ios/App/DesignSystem/LedgerMaterials.swift)，行背景和选择见 [LedgerComponents](ios/App/DesignSystem/LedgerComponents.swift)，投影统一查[上表](#shape)。配方按从底到面绘制，调用者在前景添加内容。

| Token | 实现与绘制顺序 | 选择及降级 |
|---|---|---|
| `material.paper` | `LedgerPaper` 连续圆角填 surface → 左上至右下三色渐变 → rim × 0.8 内描 1 → 内缩 1 的 bevel，普通宽 0.5、染色宽 2 → 投影 | 面板、卡片，底层本身不响应点击。增强对比度再描 secondary 宽 1 |
| `material.row` | `LedgerRowBackground` 的 surface → 可选水平 clear 到 tone.face，浅 0.36、深 0.14 | 同组列表纵向相接。默认无染色，不逐行升起 |
| `material.glass` | `LedgerGlass(shape:)` 的 thinMaterial → surface × 0.22 → rim × 0.86 宽 0.8 → 投影 | 搜索键、转账选择、旧版底栏。降低透明度或高对比用 surface 实底。高对比另换 secondary 宽 1 |
| `material.navigation` | `NavigationGlass` 在 iOS 26+ 且正常透明度、正常对比度时用 `.glassEffect(.regular, in: Capsule())` | 仅底栏分组。其余情况回到 `material.glass`，包括 iOS 17、18。图文绘于其上 |
| `material.key` | `LedgerKey(shape:)` 从上到下 accent → ink，bevel 内描 0.65 → 投影 | 实心主按钮、选中圆片、回执。用 onAccent 承载文字 |
| `material.disc` | `ledgerDisc` 圆形 surface → tone × 0.13 → bevel 内描 1 → 投影 | tone 默认 clear。选中替换为圆形 key。滚动列表避免逐行采样玻璃 |
| `material.rail` | `ledgerRail` 胶囊 well → track × 0.65 内描 1 | 包住选项组。`ledgerSelection` 仅给选中项加 key，未选用 secondary |
| `material.choice` | `ledgerChoice` 选中为胶囊 key 与 onAccent，未选为半径 22 的纸面与 ink | 适合离散月份、年份。与共享滑块的分段区别使用 |
| `material.sheet` | `ledgerSheet` 应用 `radius.sheet`、paper 背景、可见拖动指示、accent tint | 高度、交互关闭、核对与取消由调用者决定。不能代替草稿保护 |

**渐变强度**　`LedgerPaper` 默认 `strength = 0.35`，当前月卡显式传 0.78。设 a 为浅色 strength 或深色 strength × 0.38。三站为 wash × 0.28a、wash × a、edge × 0.65a。wash 取 tone.face，缺省 surface。edge 取 tone.edge，缺省 well。这里的乘法表示透明度。实现未另设 strength 限幅。没有直接修改通用背景的主题服务。

<a id="jacket"></a>
### 账本封面剖面

[BookCover](ios/App/Features/Ledger/Books/BookCover.swift) 的 `BookCover` 宽高比 0.86，w = 布局宽 × 0.94。图层从后向前如下。

```text
底板  edge 实底 ─ 内收 0.028w 的白纸与渐显内页图案
                └ 右侧指槽处露白、面色、薄荷、丁香珠光书签
封套  左侧铰链 ─ 白 → face → edge 斜渐变
                ├ 柔焦图案和薄色层、左上角清晰符号
                └ 书脊高光、外轮廓、内倒角
前景  书架另绘当前勾选、标题、更多入口和金额
```

- 图案为 3 道半圆弧，直径 w × (0.77−0.15i)，i 取 0、1、2，线宽 0.061w，edge 不透明度 0.23+0.1i。家庭图案用 `ReadingDeer`，宽 0.69w、饱和度 0.65、下移 0.08w。其他符号为 0.48w 方框，取 edge 色，下移 0.06w。书签宽 0.20w、高 0.34w，横移 0.46w。
- p < 0.61 时显示封面图案和角标。仅当 w > 62 且允许透明、非增强对比时，家庭图案模糊 0.009w，其他 0.018w，再覆 face × 0.28。其余情况两项均归零。白色纸页和封套原色在深色下仍保留。角标大小 0.105w、黑色 × 0.74。
- 书脊为白色 × 0.45，宽 max(1, 0.016w)，横移 −0.43w。外描白色 × 0.93、宽 max(0.6, 0.009w)。内描缩进 0.023w，宽 0.018w，白 × 0.75 → clear → edge × 0.75。开合轨迹见[动效](#motion)。

<a id="icons"></a>
## 07　图标与插画

[资源目录](ios/App/Assets.xcassets)中，[AppIcon](ios/App/Assets.xcassets/AppIcon.appiconset/AppIcon.png) 是 1024 × 1024 px 的黄色底应用图标。[ReadingDeer](ios/App/Assets.xcassets/ReadingDeer.imageset/ReadingDeer.png) 是 1254 × 1254 px 的界面插画，保留原比例。不要把启动图标底色扩散到内容区。小鹿在封面中的比例见[剖面](#jacket)，导航内为 33 × 33，今日完成态为 52 × 51。

### 图标和颜色查表

[LedgerStyle](ios/App/DesignSystem/LedgerStyle.swift) 中 `LedgerCategory.appearance` 取分类根路径，`AssetKind.appearance` 取账户类型。下表顺序一一对应。色名引用[基础色板](#color)。

| 业务 | SF Symbols | LedgerStyle |
|---|---|---|
| 餐饮、购物、交通、居家 | `fork.knife`、`bag.fill`、`car.fill`、`house.fill` | tangerine、berry、lake、mint |
| 育儿、医疗、娱乐、其他 | `teddybear.fill`、`cross.case.fill`、`gamecontroller.fill`、`square.grid.2x2.fill` | chestnut、coral、violet、secondary |
| 工资、奖金、红包 | `banknote.fill`、`medal.fill`、`gift.fill` | mint、tangerine、coral |
| 现金、储蓄卡、电子钱包 | `banknote.fill`、`building.columns.fill`、`wallet.pass.fill` | mint、lake、tangerine |
| 微信、支付宝、自定义类型 | `bubble.left.and.bubble.right.fill`、`qrcode`、`wallet.pass.fill` | mint、lake、teal |
| 投资理财、应收款、信用卡、贷款、其他账户 | `chart.line.uptrend.xyaxis`、`person.crop.circle.badge.plus`、`creditcard.fill`、`calendar.badge.clock`、`tray.fill` | violet、teal、violet、berry、secondary |
| 明细、图表、预算、资产 | `list.bullet.rectangle`、`chart.bar`、`chart.pie`、`wallet.pass` 的 fill 变体 | 默认 ink 单色。选中 lake 与 honey.edge 调色板，另有底片和选中语义 |

- **自定义分类**　没有专属映射时使用 `square.grid.2x2.fill`。根名称经规范预组合后按 UTF-8 字节折叠，初值 0，每步 (上值 × 31 + 字节) mod 7，依序取 teal、tangerine、berry、lake、violet、mint、chestnut。子项沿用根色，不能用每次启动会变化的顺序染色。
- **图像优先级**　分类先查当前收支方向的完整路径图标，再查根图标，最后用上表。账户通过 `store.accountIcon` 查找。[CatalogArtwork](ios/App/Features/Ledger/Settings/CatalogArtwork.swift) 的 `CatalogMark` 优先显示已解码照片，其次取当前系统识别的符号，再回落业务符号。照片按方向缩采样至最大边 384 px，居中裁成 96 × 96 px JPEG，≤ 9216 字节。默认显示直径 36。
- **功能与装饰**　分类符号 18 semibold，账户 headline，放入 `size.icon` 与 `material.disc`。增强对比时普通符号改 ink，选中用 onAccent。照片保留图像内容。网格另有勾选和 `.isSelected`。容器自带标题则隐藏重复装饰。独立图标按钮必须有可读动作名，使用稳定的测试标识。

### AI 圆牌的局部颜料

仅供 [LedgerAssistantIcon](ios/App/Features/Ledger/Overview/LedgerAssistantIcon.swift) 与 [LedgerNavigation](ios/App/Features/Ledger/Overview/LedgerNavigation.swift) 的图案使用，以下固定色不跟随外观。禁止复用到财务状态。

| Token | 类型与值 | 位置 |
|---|---|---|
| `base.art.face` | Color 组 #0C0D0F、#373D47、白、黑 | 正面、侧边、眼白、瞳孔 |
| `base.art.coin` | Color 组 #FFD11A、#D99303、#E7A400、#975700 | 背面、侧边、圈线、`dollarsign` 图形。货币输入仍为人民币 |
| `base.art.badge` | Color #F32932、白描边 2 | 直径 15，距顶 2、尾 4。预览角标，不是消息数据 |

基准画布 48，按可用宽度 / 48 缩放。眼白 11.5 × 15、间隔 2.6，瞳孔 4.7 × 6.2。金色背面圈线 1.8、内缩 4，符号 26 heavy rounded。角标不拦触摸也不播报。按钮当前只显示“功能开发中”，不写已读。

<a id="motion"></a>
## 08　动效系统

### 共用节奏

[LedgerMotion](ios/App/DesignSystem/LedgerMotion.swift) 定义 `LedgerMotion.animation(reduceMotion:)`，参数为 true 时十种节奏一律返回 nil。时间为 SwiftUI 声明的时长参数，不保证物理动画在某一显示帧完全静止。建议按职责选枚举，禁止在页面拼凑相同秒数。浅深共用。

| Token | 类型与值 | 实际符号、触发与表现 |
|---|---|---|
| `base.smooth` | SwiftUI `.smooth(duration:)` | 下列平滑节奏，未额外设置弹跳 |
| `base.snappy` | SwiftUI `.snappy(duration:extraBounce:)`，extraBounce −0.1 | 仅共用选中节奏 |
| `motion.press` | smooth 90 ms | `.press`，启用且按下时 opacity 1 → 0.78，scale 1 → 0.98。仅变换标签 |
| `motion.feedback` | smooth 140 ms | `.feedback`，松手、取消恢复。`ledgerReplacement` 淡换文字，`ledgerSymbol` 替换符号 |
| `motion.selection` | snappy 190 ms | `.selection`，分段底片移动，`LedgerChevron` 在 0° 和 180° 间旋转 |
| `motion.change` | smooth 220 ms | `.change` 是 `ledgerMotion(value:)` 默认。结算读数、列表更新、底栏收展 |
| `motion.reveal` | smooth 240 ms | `.reveal`，辅助区与回执。`ledgerReveal` 从下移 6、透明进入，退出只淡出 |
| `motion.accountPanel` | smooth 300 ms | `.accountPanel`，从转账端点展开账户面板 |
| `motion.accountFlight` | smooth 360 ms | `.accountFlight`，账户选择与两端对调的图标轨迹 |
| `motion.liquid` | smooth 400 ms | `.liquid`，关系展开、轮廓合分、分类吸附、回执图标 |
| `motion.openBook` | smooth 560 ms | `.openBook`，从同一张管理 Sheet 中拿起选中的封面 |
| `motion.closeBook` | smooth 420 ms | `.closeBook`，进入书架时将选中封面从半开合到关闭 |

`ledgerCheck` 是 0.82 缩放与透明度过渡，时间取调用处事务。`ledgerPressed` 在减少动态效果下仍立即改变透明度，取消缩放和悬停。`ledgerNumber` 只拿 Double 近似值决定滚动方向，显示串按 Decimal 格式化。nil 与非 nil 切换禁动画。避免给整页加隐式弹簧。

<a id="transitions"></a>
### 动作与状态交接

| 触发与源码 | 起点 → 途中 → 终态 | 反向、可访问性与提交时机 |
|---|---|---|
| 点分段或切页，[LedgerComponents](ios/App/DesignSystem/LedgerComponents.swift)、[LedgerNavigation](ios/App/Features/Ledger/Overview/LedgerNavigation.swift) | 同一 Namespace 的 `selection` 或 `tab` 通过 `matchedGeometryEffect` 移动，selection 节奏。页面本身 feedback 淡换，切页触感 selection | 绑定即刻变更，跨过的项不触发请求。快速连点追踪最后选择。减少动态效果直接落位 |
| 主列表主动上滑 | iOS 18+ 仅 `.interacting`。比较 `Int(max(0, offsetY + topInset) / 32)`，增大收、减小展。change 节奏，标签与待办淡出，记一笔下沉，当前页和 AI 留两侧 | 停止交互后 1.4 s 复展，新拖动取消旧计时。点当前图标只展开。隐藏或切页重置。紧凑高度、VoiceOver、减动不触发滚动收折，iOS 17 常展 |
| 眨眼与翻币，[LedgerAssistantIcon](ios/App/Features/Ledger/Overview/LedgerAssistantIcon.swift) | 前台等待 1.2 s，每 3.2 s 触发。眼睛 Cubic 90 ms 压到 0.06，再 110 ms 回 1。角度轨并行静止 850 ms，偶数拍 Cubic 860 ms 转 4π，首尾速度 0 | 横向压缩为 abs(cos θ)，侧面偏移为 2.6 sin θ，cos θ < 0 露背。非活跃或减动静止，视图移除取消任务。无业务提交 |
| 点账本，[BookManager](ios/App/Features/Ledger/Books/BookManager.swift)、[BookCover](ios/App/Features/Ledger/Books/BookCover.swift) | 按 ID 取 `CoverPositions`。`CoverLift` 从源框移至 (0.68W, 0.42H)，宽 min(0.48W, 0.52H)，纸底淡入。p 从 0 到 1，绕左侧 Y 轴 −148°p，透视 0.33，执行 openBook | `choose` 先选成功，完成只关面板。归档项有写权限才进编辑。源丢失、减动直接关闭。转场中锁重复点选。进入书架才用 closeBook，p 从 0.45 至 0。未实现跨 Sheet 的拖动反转 |
| 月卡横移或换月 | [MonthlyCard](ios/App/Features/Ledger/Overview/MonthlyCard.swift) 的 `TabView` 只在封面分页，页点宽 4 → 10，高 4，selection。月份标题 feedback，数值 change | 系统分页不指定时长。选中活跃账本 ID 生效，忙时禁用。换月清放大态。点月选择器才提交年/月，取消保留原月份 |
| 备注与账单，[EntryRow](ios/App/Features/Ledger/Entries/EntryRow.swift) | 长备注限制两行 → reveal 展开。账单以左上角 0.85 和透明度进入，liquid 变行高，仍展开时再以 change 请求定位 | 可反向收起，无写入。隐藏禁止旧金额插值。报表和首页的定位能力有差异，见[审计](#audit) |
| 趋势图，[AnalysisCharts](ios/App/Features/Ledger/Analysis/AnalysisCharts.swift) | 点按 feedback，横拖满 12 且水平位移大于垂直位移时直接更新游标。折线与柱图只淡换图形 | 点同一读数可清除，零值保留读数。图形切换共享选点，换账本、周期、方向重建标识。竖拖留给列表 |
| 选择、对调账户，[TransferForm](ios/App/Features/Ledger/Assets/TransferForm.swift)、[TransferPicker](ios/App/Features/Ledger/Assets/TransferPicker.swift) | accountPanel 从端点锚点缩放 0.12 加淡入，文字延迟 100 ms 后 feedback。关闭用 change。换向箭头转 180°，图标沿下述弧线 accountFlight 飞行 | 点对端等同交换，先更改草稿。退出遮罩立即放行，焦点回端点。减动跳过自定义轨迹。转账只在保存核实后生效 |
| 选分类与保存，[EntryMotion](ios/App/Features/Ledger/Entries/EntryMotion.swift)、[EntryEditor](ios/App/Features/Ledger/Entries/EntryEditor.swift) | 手动点选从格子中心到金额区 (minX+12, midY)。新增确认且弹层退出后另从 (0.5W, 0.68H) 到可见封面中心，找不到时到 (0.5W, 32)。均为 liquid，缩至 0.6 并淡出 | 两层各自解析锚点。按 flight.id 清理，隐藏、减动跳过。编辑只有更新消息，取消、失败、回填不产生新增飞行 |
| 拆分与构成 | [SplitEditor](ios/App/Features/Ledger/Entries/SplitEditor.swift) 通过 [EntryMotion](ios/App/Features/Ledger/Entries/EntryMotion.swift) 的 `splitSource` 与 `splitDestination`，在 iOS 18+ 可用 `matchedTransitionSource` 和系统 zoom，进入目标时 selection。分类和成员按身份 liquid 展开，数额变化用 `AmountPulse` 的 Cubic 100 ms 至 0.955、220 ms 回 1 | iOS 17 或减动保留原生呈现。展开仅改展示。输入、移除、撤销以最新草稿为准，提交见[第 09 节](#liquid) |

**账户路径**　`AccountArc` 取动画进度 t∈[0,1]、端点差 (dx,dy)，f = R × 4t(1−t) / max(hypot(dx,dy),1)。位置为起点 + t(dx,dy) + f(dy,−dx)。选择时 R=24，缩放 0.86+0.14t。对调时 R=34，大小不变，两端反向绕开。缺坐标时保留真实选择。

<a id="timing"></a>
### 局部动效与停留时间

| Token | 触发、数值与轨迹 | 打断、降级与结果 |
|---|---|---|
| `motion.digit` | [AnimatedAmountInput](ios/App/Features/Ledger/Controls/AnimatedAmountInput.swift) 仅末尾新增或删除单个数字、点、逗号。d=min(12, 0.35×字号)，分隔符再乘 0.32。新增从下移 d、缩放 0.72、透明至原位，easeOut 淡入 110 ms、归位 220 ms。删除反向淡出 130 ms、位移 150 ms | 先同步原文。右对齐前缀横移一个末位宽，左对齐前缀不动。首位/删空占位向上离开/回位，UIKit 默认 130 ms。新按键先销毁旧层，回调只清同一副本 |
| `motion.todoFlight` | [TodoMotion](ios/App/Features/Todos/TodoMotion.swift) 中 `TodoFlightView` 历时 510 ms。前 27% 先填圆画勾，其后沿弧线缩到 0.27。210 ms 释放原行，另等 305 ms 清飞行层。撤销等待 95 ms 取坐标后反向 | [TodoBoard](ios/App/Features/Todos/TodoBoard.swift) 仅当日、非跳过、进度槽纵距 < 430 才飞向目标，否则原地淡出，跳过向右 36。减动清副本。排队反馈可回滚，不宣告已落账 |
| `motion.todoSeal` | `TodoMeter` 达成且允许庆祝时，等 165 ms，smooth 150 ms 合段。再等 150 ms，smooth 240 ms 右收至 0.02 并淡出。再等 160 ms，smooth 140 ms 点头 7°，等 145 ms 后 smooth 160 ms 复位 | 以 complete 任务取消旧节奏。已完成初显、减动直接落位。`TodoBillMark` 在核实账目后才由勾换为分类，liquid 中从 0.52 淡入 |
| `motion.receipt` | `LedgerConfirmation` 以 reveal 出入，默认停 2 s，首页按新回执 ID 触发成功触感。预算覆写 3 s，`AssetReceipt` 5 s，待办回执和 [Book](ios/App/Features/Ledger/Overview/Book.swift) 中的 `store.bookNotice` 提示 6 s | 普通回执按 UUID 重启计时和播报。资产撤销需确认，待办根据 request 和撤销框状态决定清理，不能给可操作回执套穿透点击 |
| `motion.wait` | [Store](ios/App/Application/Store.swift) 受控任务启动即锁 busy，350 ms 后显示慢操作反馈。[Book](ios/App/Features/Ledger/Overview/Book.swift) 在 VoiceOver 开启、搜索或筛选中，组词完成且结果稳定 650 ms 后播报 | 这两个时间是提示阈值。读写不等待。任务结束取消计时，搜索变化重启等待 |

**输入回退**　[金额输入参考](.agents/skills/xiaolu-design/references/amount-input.md)。`AmountEdit.resolve` 要求原文本长度不超过最大金额回填串，且由 ASCII 金额字符组成。未在末尾、组合输入、粘贴、多字符替换、自动回填、字宽加 4 超过可用宽、辅助字号、禁用或减动均交给原生字段。选区改变、失焦、窗口或尺寸变化、移除时释放装饰。不得把光标画到副本上。

**待办路径**　设正向 p = clamp(经过秒数 / 0.51, 0, 1)，撤销用 1−p。u = max(0,(p−0.27)/0.73)，t = u²(3−2u)。有落点时弧高 h=min(56,0.4×abs(Δy))，左弯 b=min(22,0.2×abs(Δy))，无落点二者为零。相对起点偏移为 (Δx·t²−4t(1−t)b, Δy·t−4t(1−t)h)。进度槽按段中心定位，超过 8 项取连续进度终点。飞行与同步各自独立。

<a id="liquid"></a>
## 09　液态金额交互

> 先确定物体代表哪笔钱，再决定能否用大小比较。图形只能消费已核对的数据。任何时刻都不能由半径、进度或动画结束回调反推金额。

```text
选择或输入 → 编辑草稿 → 校验 → 发起写入 → 确认或读回核实 → 更新账本与回执
                ↑             ├─ 失败，保留输入和恢复入口
                └─────────────└─ 结果不明，核对原请求，禁止盲目重记
视觉层        根据当前投影绘制，随时可移除，回调仅清理或交接界面
```

### 图形的计算契约

[LiquidAmounts](ios/App/Features/Ledger/Controls/LiquidAmounts.swift) 实现 `Drop`、`DebtShape`、`ClusterShape` 和 `LiquidCluster`。下列为 Shape 参数组，浅深同构，颜色沿用语义色。

| Token | 公式和触发 | 阅读规则 |
|---|---|---|
| `base.bridge` | 相邻半径 a、b > 0，圆心距 d，间隙 g=d−a−b，可达距离 r=0.95min(a,b)。d>abs(a−b) 且 g<r 才尝试连接。角度 1−max(0,g/r) 弧度，切点横距为正时控制柄长为该距 × 0.45 | 只连接相邻圆。轮廓独立遮罩，切勿模糊金额或用连接面积算钱 |
| `base.cluster` | n 为可见项数，上限 `LiquidItem.visibleLimit` = 4。直径 D=min(98,max(0,W)/max(1,1.1n))。水平中心距 1.07D，多个时上下交错 8。展开高度 124，收起 0 | 等径表达身份。D≥76 才画图标/首字，文字宽 0.89D、最低缩放 0.65。列表保留全部。收起移除交互与朗读 |
| `base.debt` | 有效欠款 B>0，输入 P≥0，q=P/B。曲面 106 × 62，单位半径 k=0.47H/√max(1,q)。左半径 k√min(1,q)，右半径 k√abs(1−q)，间隙 0.32 倍小半径 | 两圆面积按抵扣与余欠/正余额成比例，超额时共同缩放。两圆圆心位于水平中线，横坐标分别为 midX−右半径−间隙/2 和 midX+左半径+间隙/2。颜色过渡中心 0.5+(左半径−右半径)/W，两侧各 0.08，透明度 0.82 |
| `base.reserve` | [BudgetAllocation](ios/App/Features/Ledger/Budgets/BudgetAllocation.swift) 的 `BudgetReserve` 直径 48，线宽 2、透明度 0.3。r=已用/正限额，圆的线性缩放为 √max(0,1−min(1,r)) | 面积表达剩余比例。r<0.8 用 mint，0.8≤r<1 用 tangerine，r≥1 用 coral 留环与叹号。仅余额 < 0 才写“已超出” |

`ClusterShape.drop` 的初始聚点为 (21,−22)，半径 21。令序号 i 从 0 起，生长量 g=clamp(n−i,0,1)，展开进度 s、拖入目标进度 t 均为 0…1。终点 x=midX+(i−(n−1)/2−(1−g))×1.07D，y=midY±8min(1,n−1)+6t，偶数项取正。中心由聚点向终点按 s 线性插值，半径为 (21+(D/2−21)s+3t)g。底面 surface 上叠项目色水平渐变 × 0.17，降低透明度时该层归零。文字从父图标或水平中线进入，始终清晰。

### 按业务选择模型

| 场景与入口 | 图形、操作与精确口径 | 何时改变数据及退出方式 |
|---|---|---|
| [还款](ios/App/Features/Ledger/Assets/AssetEditors.swift) | [AssetBalance](ios/App/Features/Ledger/Assets/AssetBalance.swift) 仅未归档信用卡/贷款、余额为负且绝对值在单笔上限内、资产可见时提供全额。有效来源、无输入错误等条件满足才挂 `DebtLiquidPreview`。抵扣 min(B,P) 绿、余欠 max(B−P,0) 珊瑚、正余额 max(P−B,0) 橘。等额显示预计还清 | 空输入可展示初始欠款，非法值不算预览。填入绑定账户与当时欠款，变动须重核，超额要确认。只记账户变动，不执行真实支付 |
| [分类构成](ios/App/Features/Ledger/Analysis/CategoryBreakdown.swift) | 一级行查全组，箭头展开子项。有多个子项、未隐藏金额且非辅助字号时，圆组从父级展开。历史直接记在一级的份额为“未细分”，查 `exact`。账单 `Entry.share(in:exact:)` 按份额核算 | 只筛选。编辑进入整笔，分项与父总计不能重复相加 |
| [支出拆分](ios/App/Features/Ledger/Entries/SplitEditor.swift) | 有效释放或点选加完整路径，点圆聚焦，移除回流。非零差额占首位，其余展示最近加入的路径。`EntrySplit.valid` 要求 2–32 个不重复的正整分份额、和等于总额 | “完成”仅回主草稿，“取消”丢子表变化，主表保存一次扣款。均分按选择顺序分余分，186.40 元 → 62.14、62.13、62.13。移除购物、交通填余款后 62.14+124.26=186.40 |
| [预算](ios/App/Features/Ledger/Budgets/BudgetSummary.swift) | 待分配=总额−已分配，剩余消费=总额−已用。设父限额时子项只占父级，未设则直接占总额。可留余款。子项或总额超配不可保存。均分需至少两项、整分足够、无嵌套余额 | `SplitEditor` 的预算分支整批保存差量，移除限额要确认。[BudgetAllocation](ios/App/Features/Ledger/Budgets/BudgetAllocation.swift) 校验原周期、账本及当前限额。不确定时读回核对。日均可用按剩余天数向下取整到分，超支取零 |
| 月结余、净资产 | [BalanceBreakdown](ios/App/Features/Ledger/Analysis/BalanceBreakdown.swift) 的等径两端分别表示收入−支出、总资产−总负债，列出完整等式。字号 ≥ xxLarge 或任端 ≥ 100,000,000 分换文字列表 | 只展开。月度点入对应方向流水，资产只列计入的对应符号账户。隐藏时撤构成 |
| [成员支出](ios/App/Features/Ledger/Analysis/MemberBreakdown.swift) | 仅共享空间支出。按原记账人 ID 归组，重名附 ID 末 6 位，缺标识时提示按昵称。头像展开，拆分仍按整笔计一次 | 点成员查其流水。隐藏时不展示金额、份额或圆组，保留姓名与笔数 |
| 分类吸附、落账与回查 | `EntryFlightLayer` 传递所选分类。`EntryRow` 展开整笔、账户、日期和各份额 | 仅新增且已核实才播落账飞行。编辑、恢复、失败均不触发，回执不改变账本 |
| [生活待办](ios/App/Features/Todos/TodoStore.swift) | 按期次与 request 隔离。`stageTodo` 先形成界面投影，`TodoBillMark` 随确认结果展示分类。仅完成、跳过、新记与复用原账目必须可区分 | 等待态标同步中。失败撤投影、保留可重试输入。撤销核对保留或删除关联账目，保留后再次完成复用。通知只定位，不直接记账 |

**已有设计要求与实现差异**　[液态交互要求](.agents/skills/xiaolu-liquid/SKILL.md)给出融合 220–320 ms、分裂 350–450 ms 的调试范围。当前圆组的展开、项目增减共用 `motion.liquid`。分类用系统 `.draggable` 跟手，`.dropDestination` 只在收到单个可加入路径时更新草稿。悬停时切换池的色相，圆组按 `base.cluster` 下移并放大，未按手指来向定向拉伸。取消不应增加份额。没有独立 AA 付款入口，金额圆也不作循环漂浮装饰。

<a id="components"></a>
## 10　组件库

**统一读法**　每行是一个 Component Token，类型为界面配方，首列为文档名，第二列给出职责、实际实现和用例。私有类型只标宿主及内部位置。第三列引用上层 Token 并列局部实值。第四列为适用状态和交互，末列给出无障碍与误用边界。各行默认沿[语义色](#semantics)切换深浅，素材固定色及例外已在对应配方标明。`ledgerPress()` 均遵守 [press / feedback](#motion)，系统控件保留系统反馈。行内未列的状态不推定存在。

<a id="controls"></a>
### 操作和编辑

| 组件 Token | 职责、实现和调用示例 | 结构与 Token | 状态与交互 | 无障碍和边界 |
|---|---|---|---|---|
| `component.primary` | [LedgerComponents](ios/App/DesignSystem/LedgerComponents.swift) `Button("完成", action: finish).ledgerPrimaryButton()` | type.action，横 18，最小高 50，胶囊 material.key | 启用反色，按压与松手，禁用 color.action.disabled | 标签保留动作名。全宽由调用方设置，不叠第二种 ButtonStyle |
| `component.secondary` | [Welcome](ios/App/Features/Family/Welcome.swift) `Button("从本机备份恢复", …)` 等次要操作 | 文本或 Label，系统 tint，最小高 44 | 默认、禁用由调用处提供，无统一次按钮样式 | 文字说清后果。不要再放一个同等醒目的主按钮 |
| `component.iconButton` | [Book](ios/App/Features/Ledger/Overview/Book.swift) `titleBar` 搜索或设置 | Label 图标模式，44 方形，圆形 material.glass | 有记录才显示搜索，忙碌按标题栏规则禁用 | 读动作名。不要把图标名直接当业务名称 |
| `component.segments` | [LedgerComponents](ios/App/DesignSystem/LedgerComponents.swift) `LedgerSegments(title:choices:selection:label:)` | 等宽胶囊，间距 2、外填 3，选项最小高 44，单行最低 0.72，material.rail | `.ledgerSelection` 与 motion.selection 跟随同一 Binding | 加 `.isSelected`，辅助字号改系统菜单。长选项不要强塞 |
| `component.shortcut` | [AssetView](ios/App/Features/Ledger/Assets/AssetView.swift) `AssetActionStrip` 组合 `AssetShortcut`，如转账还款 | radius.actionStrip，图标 34、丁香圆片，默认竖排内容高至少 72，紧凑横排至少 48 | 点击打开相应操作，ledgerPress。xxLarge 起操作组纵排 | 标题允许换行。不要把整组作为一个无区分按钮 |
| `component.field` | [Welcome](ios/App/Features/Family/Welcome.swift) `field` 组合 TextField / SecureField | 图标列宽 24，间隔 12，type.secondary 标签，输入最小高 44 | 聚焦让位、错误就地显示，切模式清敏感输入 | 标签独立、图标隐藏。无全局自绘输入框组件 |
| `component.amount` | [EditorControls](ios/App/Features/Ledger/Controls/EditorControls.swift) `EditorAmountField` 包 [AnimatedAmountInput](ios/App/Features/Ledger/Controls/AnimatedAmountInput.swift) | 外置 ¥，横距 10，最小高 52，type.input.main。转账最小高 48，余额最小高 44，拆分至少 90 × 44 | 聚焦出现收键盘键。motion.digit。输入错误留原串且禁止保存 | 单位交给字段朗读。不得替换系统键盘或用已格式化文本驱动编辑 |
| `component.categoryGrid` | [EditorControls](ios/App/Features/Ledger/Controls/EditorControls.swift) `EditorCategoryGrid`，记账或预算选类 | `CategoryIcon`、size.icon、名称，4 列、行距 16，图文距 6 | 选中材质、右下 `LedgerSelectionMark` 直径 16、位移 (2,1)，与账户类型共用、selection 触感，主类带出子类 | 辅助字号 2 列，勾和已选特征并存。图标来自完整路径 |
| `component.period` | [AnalysisView](ios/App/Features/Ledger/Analysis/AnalysisView.swift) `PeriodControls`，分析传 `budget: false`，预算传 true | material.rail，周期按钮最小高 44，前后圆片 33、触区 44，标题居中 | 图表日周月年，预算月年，偏离当前周期才给返回。边界不可继续时禁用 | 周或辅助字号纵排。不能让翻年浏览立即改变已选日 |
| `component.datePicker` | [MonthlyCard](ios/App/Features/Ledger/Overview/MonthlyCard.swift) `MonthPicker(month:)`、[AnalysisView](ios/App/Features/Ledger/Analysis/AnalysisView.swift) 的 `ReportDatePicker` | 月份网格 4 列、间距 8、最小高 48，material.choice。月弹层 410 或 large，其他日期 500 或 large | 点击月或按目标面板选择，取消保留原值。年份限 1…9999 | 辅助字号仅 large，月份 2 列。使用自然日，避免把月选择改成时间戳偏移 |
| `component.editorActions` | [EditorControls](ios/App/Features/Ledger/Controls/EditorControls.swift) `.editorActions(…)` 编辑器工具栏 | 系统取消与保存，标题原位切 ProgressView | busy 或校验未通过禁存。有改动、未确认或忙时禁交互下拉。`offersSave` 决定该组工具栏是否存在 | 慢保存读“正在保存”。未确认须提示关闭不会撤销操作，不伪造成功 |

<a id="reading"></a>
### 账本与读数

| 组件 Token | 职责、实现和调用示例 | 结构与 Token | 状态与交互 | 无障碍和边界 |
|---|---|---|---|---|
| `component.panel` | [LedgerComponents](ios/App/DesignSystem/LedgerComponents.swift) `.padding(16).ledgerPanel()` | space.panel、radius.panel、material.paper | 静态承载，无固有点击态 | 排版先于装饰。连续流水不要一行一张卡 |
| `component.hero` | [LedgerComponents](ios/App/DesignSystem/LedgerComponents.swift) `.padding(18).ledgerHero(.blue)` | radius.hero、material.paper，默认 raised | 分析蓝、预算桃、资产丁香、转账冰蓝。资产主卡不升起 | 强调一组相关读数，不把封套色用作警报 |
| `component.metric` | [LedgerStyle](ios/App/DesignSystem/LedgerStyle.swift) 的 `LedgerMetric`，如总资产，见[示例](#examples) | type.amount.metric，左对齐、撑满可用宽 | 标题 feedback，数值 change，nil 显示六点并朗读“金额已隐藏” | 提供稳定 id，隐藏时传 nil。加载中不可冒充已结算的零 |
| `component.cover` | [BookCover](ios/App/Features/Ledger/Books/BookCover.swift) `BookCover(symbol: book.icon)` | radius.cover、color.cover、[封面层次](#jacket) | opening 控制翻盖。预览、已选、归档由宿主给出 | 本体隐藏于读屏，按钮读账本名与用途。禁止在转场层缓存金额 |
| `component.shelf` | [BookManager](ios/App/Features/Ledger/Books/BookManager.swift) `shelf`，选择或管理账本 | 双列间距 18、行距 24，格宽上限 200，封面最大宽 174。更多键视觉 34、触区 44 | 少于两本或 xxLarge 起单列，大字取消格宽上限。当前有勾，归档可展开，更多独立编辑 | 名称与管理键按中心对齐。忙或正在打开时锁重复触发 |
| `component.month` | [MonthlyCard](ios/App/Features/Ledger/Overview/MonthlyCard.swift) `MonthlyCard` 的明细与搜索态 | radius.month，横 20，上下 8/10，组距 8。紧凑态上下各 1、间距 0，无色无投影。type.amount.hero | 月份、支出、收入与结余、封面。封面容器 118 × 132，书宽 90、旋转 5°，减动归零。多本时可横滑 | 遮蔽撤结余展开，放大层随状态关闭。空间不足不挤压金额保插画 |
| `component.entry` | [EntryRow](ios/App/Features/Ledger/Entries/EntryRow.swift) `EntryRow` 在首页、报表和待办历史复用 | material.row、space.row、type.amount.row，首页 List inset 上下 6、左右 16，详情内填 12 | 可编辑时主体进编辑，否则开合详情。展开时登记行 ID，列表内容增高后定位一次，收起取消定位。长备注独立开合。首页左端再记、右端删除，按[权限](#permissions)提供，均禁全滑 | 组合朗读，缩进随字号退让。按分类展示份额，展开后明确整笔 |
| `component.search` | [EntrySearch](ios/App/Features/Ledger/Entries/EntrySearch.swift) `EntrySearch(query:focused:composing:)` | subheadline 原生输入、前距 14、清空和取消各 44，搜索纸面圆角 22 | 组词结束才改查询。清空退出全部月份范围，收键盘不等于取消。销毁先断代理和事件 | 已完成查询依 motion.wait 播报账本、月份、方向、笔数。勿播报拼音中间态 |
| `component.filter` | [Book](ios/App/Features/Ledger/Overview/Book.swift) `controls` 的收支方向 Menu | 计数与标题并列，筛选底最小 52 × 36，圆角 18，外高至少 44 | 全部用 secondary，指定方向用 accent。查询或方向变更只改匹配集和日小计 | 保留方向文字。不能重算月卡为筛选后金额 |
| `component.trend` | [AnalysisCharts](ios/App/Features/Ledger/Analysis/AnalysisCharts.swift) `AnalysisTrend` 和 `AnalysisTrendList` | color.highlight，图高 144，辅助字号 188。轴顶 `@ScaledMetric` 基准 9，图下读数间距 8 | 折线、柱、清单三态。点、拖、清除、查看明细，详见[图表参数](#charts) | 标签、数值与列表共用点集。零值可读，无记录不进伪明细 |
| `component.categoryChart` | [AnalysisCharts](ios/App/Features/Ledger/Analysis/AnalysisCharts.swift) `CategoryDistribution` + [CategoryBreakdown](ios/App/Features/Ledger/Analysis/CategoryBreakdown.swift) 分类排行 | 超过一类时环 100 × 100，内径比 0.7，扇区间隔参数 1，横距 20 | 唯一领先才放中心图标，并列显示数量。排行行和展开键分开 | 环不重复播报，旁列文字和完整列表。辅助字号纵排距 10，别合并父子分母 |
| `component.diary` | [LedgerDiaryView](ios/App/Features/Ledger/Analysis/LedgerDiaryView.swift) `LedgerDiaryView` 年度记账日记 | 普通面板内填 16，两半年日历，图例自适应最小列宽按 caption 缩放，基准 68 / 134 | 切笔数或支出，点日格、按前后日。选中描 ink 宽 1 | Canvas 隐藏于读屏，日读数合并朗读，独立步进键各 44。不能把未来日当零支出 |
| `component.budget` | [BudgetView](ios/App/Features/Ledger/Budgets/BudgetView.swift) `BudgetProgress` + `BudgetReserve` | base.reserve、color.budget，横距 10，百分比 subheadline、medium、等宽 | 进度条最大 1，文字真实使用率保留 0–1 位小数，随 ratio 变化。未设总额走引导 | 辅助字号撤装饰圆，百分比提供标签和值。等于限额和超支分开表达 |
| `component.asset` | [AssetView](ios/App/Features/Ledger/Assets/AssetView.swift) `AssetCard` 与 `AssetAmount` | 丁香 hero、type.amount.hero，净值最低 0.45。总资产和总负债并列，标签不降透明度 | 眼睛切换，点净额或展开键看两端，再选一端看账户 | 隐藏立即清展开与选端，独立开关。净值与单账户的负号口径不同 |

<a id="charts"></a>
### 图表参数与读数口径

- **趋势**　[AnalysisPeriod](ios/App/Features/Ledger/Analysis/AnalysisPeriod.swift) 按公历自然日，周一至周日。日按新增先后逐笔，周、月逐天，年逐月共 12 个点，空桶保留零。仅一个有记录的点可自动标注，用户清除后保留整期。日图随流水身份，其他周期按位置。图表日均分母为整期天数，预算日均分母为含今天的剩余天数。
- **坐标与笔触**　Y 轴包含零，最小步进 0.01，期望 4 刻度，网格线宽 0.6、虚线 3/4、ink × 0.12。n 个点时 X 轴两端余量 m=max(0.65,n×系数)，辅助字号系数为 0.15，常规为 0.06。取值域为 −m…max(0,n−1)+m。令 k 为辅助字号 2、常规 5，n≤k+2 时全标，否则取 floor(i(n−1)/k)，i=0…k。折线宽 2.5、圆头圆角，正值符号面积参数 20，单点 90。柱从零到真实值，左右各 0.33 数据单位、圆角 5，填充为 `LedgerStyle.signal.gradient`。游标虚线宽 1、ink × 0.38，线图定位圆直径 10、描边 2.5。清单和读数保留精确金额。
- **比例**　`CategoryTotal.shareText` 在 0 与 0.1% 之间标 `<0.1%`，99.9% 与 100% 之间标 `>99.9%`，其他保留 0–1 位。一级以本期合计为分母，二级以本组为分母。资产构成按 `AssetKind`，图高 168、内径比 0.72，仅一个扇区时间隔 0，其余 1，图例色点 10。
- **日历**　[LedgerDiary](ios/App/Features/Ledger/Analysis/LedgerDiary.swift) 和 `DiaryGrid` 共用日期索引。每半年列数为 ceil((首周空位+天数)/7)，格距 max(0,宽−20)/列数。笔数档下限 1、2、4、7，支出档下限为 1、5000、10000、30000 分。mint 透明度依次 0.28、0.5、0.74、1。空日 well，未来 well × 0.38。日格圆角 2，内缩 1、选中内缩 2。支出模式下仅收入的日期用宽 1.3 的薄荷色空心圆角方框，选中描边另内缩 0.5、圆角 2.5。拆分不增加笔数，日记独立于上方收支方向。

<a id="feedback"></a>
### 反馈、浮层和金额关系

| 组件 Token | 职责、实现和调用示例 | 结构与 Token | 状态与交互 | 无障碍和边界 |
|---|---|---|---|---|
| `component.cluster` | [LiquidAmounts](ios/App/Features/Ledger/Controls/LiquidAmounts.swift) `LiquidCluster(items: items, select: select)` 表达关联项 | base.cluster、base.bridge、material.disc | 收起、展开、拖入目标、选择。motion.liquid 与 selection | 文字列表等价可用，隐藏时由调用层撤下。禁止从面积比较分类 |
| `component.debt` | [LiquidAmounts](ios/App/Features/Ledger/Controls/LiquidAmounts.swift) `DebtLiquidPreview(debt:payment:)` 显示还款预览 | base.debt、图文距 12，金额 footnote medium 等宽 | 未还、部分、还清、形成正余额。实际写入见[第 09 节](#liquid) | 图形不单独播报，文字组合朗读，单项标题与金额横排放不下时纵排。不可传零分母 |
| `component.split` | [SplitEditor](ios/App/Features/Ledger/Entries/SplitEditor.swift) 支出子草稿或预算分配 | 页内填 16，块距 14。池横 16 纵 12、蓝 → 目标薄荷，份额面板内填 14 | 点或投放一项、均分、填余款、移除。校验与保存按来源区分 | 保留键盘和按钮路径。不要用图形 4 项上限限制真实列表 |
| `component.transfer` | [TransferForm](ios/App/Features/Ledger/Assets/TransferForm.swift) 转出 / 对调 / 转入 | 冰蓝 hero 横 10 纵 14，箭头 material.glass 直径 44，端点间距 4 | 选端点、换向、显示预计值。xxLarge 起纵排，账户名允许多行 | 账户缺失给指引。已隐藏时不传余额，不把卡片对调视作已转账 |
| `component.accountPicker` | [TransferPicker](ios/App/Features/Ledger/Assets/TransferPicker.swift) `TransferPicker`，转账局部选层 | material.glass 半径 26，横边距 22，内填 10。超过 5 个账户显示搜索，理想高 (有搜索 122，否则 78)+60×min(数量,6) | 当前项打勾、对端可换向、无匹配可清空。点遮罩或退出关闭，内容可滚 | 打开移焦，提供 escape，关闭回到来源。实际高度受宿主剩余空间约束 |
| `component.todo` | [TodoBoard](ios/App/Features/Todos/TodoBoard.swift) `TodoBoard` + [TodoMotion](ios/App/Features/Todos/TodoMotion.swift) 的 `TodoMeter` | 一组纸面内填 8，行组距 6。22 圆圈，未选虚线宽 1.5、段 3/2。进度高 6，≤8 项分段间距 5，其余连续 | 待处理、实付、已完成、跳过、同步中、回滚，见 motion.todoFlight 和 motion.todoSeal | 文字区分完成与跳过，符号前景用 onAccent。重复菜单标签最小高 44。圆圈自身是装饰 |
| `component.navigation` | [LedgerNavigation](ios/App/Features/Ledger/Overview/LedgerNavigation.swift) `LedgerNavigation` 修饰 Book 内容 | size.bar、material.navigation。记一笔高 50，向上留 68。紧凑高 52、左右各留 62。下排组距 10、内填 4 | 最多四页，与待办、AI 分组。按[权限](#permissions)显隐。底片 lake × 0.10，rim × 0.85 宽 1。展开图标 20 semibold、占高 24，单项最小高 52 | 辅助字号用图标、可读名称与大内容查看器。选中带特征，紧凑当前项只展开。待办和新增在忙时禁用。底部安全区不可用浮层硬盖 |
| `component.assistant` | [LedgerAssistantIcon](ios/App/Features/Ledger/Overview/LedgerAssistantIcon.swift) `LedgerAssistantIcon()` | 见[圆牌配色](#icons)。常规 50、紧凑 44 | 闲时动效见[轨迹](#transitions)。点后为提示，关闭留在原页 | 父按钮读“AI 助手”。预览红点不要播为未读 |
| `component.sheet` | [MonthlyCard](ios/App/Features/Ledger/Overview/MonthlyCard.swift) `.sheet { … .ledgerSheet() }` | material.sheet，行内标题，动作由工具栏承载。金额放大弹层用 medium / large | 短选择可取消，编辑有独立退出保护，保存后按结果返回 | 辅助字号优先大面板。不要为了动画更换导航栈 |
| `component.confirm` | [Book](ios/App/Features/Ledger/Overview/Book.swift) 的流水删除 `confirmationDialog`，[EditorControls](ios/App/Features/Ledger/Controls/EditorControls.swift) 的放弃 `alert` | 系统布局与角色，取消和破坏性操作分离 | 删除先给日期、分类、方向和关联影响。未确认写入提供返回核对 | 尊重遮蔽，明确能否撤销。不要用无上下文的“确定”代替动作 |
| `component.empty` | [LedgerComponents](ios/App/DesignSystem/LedgerComponents.swift) `LedgerEmptyState(symbol:title:message:)` | 图形 24 medium、圆片 56、额外底距 6，组距 8，标题与解释居中 | 纯展示，页面追加首笔、重试或调整筛选动作 | 图形不读，标题为 header，正文纵向不裁。不要把暂未加载画成空账本 |
| `component.loading` | [Book](ios/App/Features/Ledger/Overview/Book.swift) `readState` 与 `ProgressView` | 原生进度，慢读区距 12，保存时保留原文字占位 | waiting → slow 或 ready，已加载刷新保留数据。motion.wait | 慢读按条件提供取消，按钮有“正在保存”名称。不可延时锁定 |
| `component.error` | [LedgerComponents](ios/App/DesignSystem/LedgerComponents.swift) `SyncFailureNotice()`、[FamilyLedger](ios/App/Application/FamilyLedger.swift) 的 `reportErrors` | 已有内容用桃色 radius.notice，横内 14 外 18、底 6。首次失败用 empty | 末次成功时间、明确重试，忙时禁重试。操作异常用系统提示，校验贴近字段 | 允许换行，状态不能只靠颜色或日志。结果未知返回原操作核对 |
| `component.receipt` | [LedgerComponents](ios/App/DesignSystem/LedgerComponents.swift) `LedgerConfirmation(receipt: $receipt, identifier: "book.saved")`、[AssetDetail](ios/App/Features/Ledger/Assets/AssetDetail.swift) 的 `AssetReceipt` | 普通回执 material.key 胶囊内横 18、纵 12，外横 18、底 10 | 按 motion.receipt。普通回执不拦触摸，资产与待办另有可操作回执 | 按消息身份播报。敏感数字在构造文案前过滤，不能只覆盖可见文字 |

**选层布局**　`TransferForm` 先取 A=max(0,宿主高−12)，m=min(260,0.8A)，顶距=min(max(8,卡底+6),A−m)，实际高度=min(A−顶距,理想高)。选项手势和读屏关闭均要验证。底栏的记一笔右端为 32 圆键与 17 bold 圆体加号，signal 弧线从顶部顺时针覆盖 40%、宽 2。待办键 52，符号 22 medium。

<a id="examples"></a>
### SwiftUI 组合示例

以下是**已归纳**的用法。宿主提供已按范围筛过的整分和可见性，负责加载状态与回调。示例类型名不属于现有组件库。

```swift
import SwiftUI

// 调用方已经确认有数据。隐藏时不挂载可查看构成的入口。
struct ReportSummaryExample: View {
    let totalCents: Decimal
    let hidden: Bool
    let inspect: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            LedgerMetric(title: "总支出", amount: hidden ? nil : totalCents,
                         id: "example.total", font: .system(.title, design: .rounded, weight: .bold))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("总支出")
                .accessibilityValue(hidden ? "金额已隐藏" : LedgerMoney.display(totalCents))
            if !hidden {
                Button("查看明细", action: inspect)
                    .frame(minHeight: 44)
                    .ledgerPress()
            }
        }
        .foregroundStyle(LedgerStyle.ink)
        .padding(18)
        .ledgerHero(.blue)
        .transaction(value: hidden) {
            $0.animation = nil
            $0.disablesAnimations = true
        }
    }
}
```

```swift
import SwiftUI

// 表单保留原始字符串，合法整分只是提交条件之一。
struct EntryAmountExample: View {
    @Binding var text: String
    @FocusState private var focus: EditorField?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            EditorAmountField(editor: .entry, text: $text, focus: $focus)
            if let issue = LedgerMoney.inputError(text) {
                Text(issue).font(.caption).foregroundStyle(LedgerStyle.coral)
            }
        }
    }
}
```

正确做法是将 `hidden ? nil : amount` 传给 `ledgerNumber`，并移除相应图形。错误示例是给真实金额仅加 `.opacity(0)`，这会保留潜在的朗读值和旧动画。主按钮已经有按压样式，后接 `.ledgerPress()` 会引入另一种 ButtonStyle，无法保证原主按钮样式。

<a id="pages"></a>
## 11　页面设计模式

[FamilyLedger](ios/App/Application/FamilyLedger.swift) 持有 `Store`，中文区域 `zh_CN`，以 `store.visit.id` 重建已进入空间的界面。[SpaceStore](ios/App/Application/SpaceStore.swift) 处理空间切换，[SpaceHome](ios/App/Application/SpaceHome.swift) 选择可进入的页面。[Book](ios/App/Features/Ledger/Overview/Book.swift) 持有 tab、月份、搜索与主弹层。页面共用读写反馈见下表，局部状态优先于通用空态。除非有单独说明，关闭短任务回到来源页。

```text
NavigationStack
├─ 未进入空间 → Welcome → 本机 / 个人登录 / 创建、加入、恢复家庭
└─ 已进入空间 → SpaceHome
   ├─ 云端待核对 → 进度 / 重新加载 / 打开本机账本
   ├─ 云端无查看账目权限 → FamilyHome → 我的家庭 / 刷新权限 / 已获准的待办
   └─ 本机或云端允许查看账目 → Book
      ├─ 顶部安全区   标题或搜索 → 至多一条关键通知
      ├─ 正文         明细 List / 图表 ScrollView / 预算 ScrollView / 资产 List
      ├─ 底部安全区   记一笔
      │              明细 图表 预算 资产   待办 AI
      └─ 临时任务     账本管理 / 设置 / 编辑器 / 报表明细 / 生活待办
```

| 共享阶段 | 应显示的内容 | 结束或恢复 |
|---|---|---|
| 云端身份尚未核实 | `SpaceHome` 先显示权限进度，核验完成后才创建对应页面。前台每 15 s 在不忙且有版本化权限时复核 | 首次失败时给出重新加载和本机入口。权限变化由 [Store](ios/App/Application/Store.swift) 重建访问，旧页面和旧草稿随身份撤下。本机跳过核验 |
| 账本尚无有效快照 | `Book.readState` 先 waiting，慢操作进入 slow，保留可用的取消入口 | 成功 ready。未加载且已结束或取消进入 retry，提供重新加载，云端会话可打开本机 |
| 已有快照，正在刷新 | 保留当前页与滚动内容，必要时顶部显示进度。回到前台按条件刷新 | 失败在有上次时间时展示 `SyncFailureNotice`。顶部优先级为删除未确认 → 刷新失败 → 账本消息 → 会话提醒 |
| 编辑与写入 | 绑定原身份、记录、修订和草稿。保存条件由业务定义 | 已核实成功再退出。失败原地保留，冲突对比、结果不明走原请求核对。对照 [EntryForm](ios/App/Features/Ledger/Entries/EntryForm.swift)、[BudgetRecovery](ios/App/Features/Ledger/Budgets/BudgetRecovery.swift)、[AssetMovementRecovery](ios/App/Features/Ledger/Assets/AssetMovementRecovery.swift) |
| 无记录、无匹配、已移除 | 分别给第一步、清条件或返回原范围 | 不以空态代替读取错误，不把被删记录当作一笔新草稿 |

<a id="permissions"></a>
### 同一个页面在不同权限下的变化

图中 Book 部分与下文操作说明以具备相应权限为前提。能力取自 [SpaceAuthorization](ios/App/Application/SpaceAuthorization.swift)，依赖关系取自 [SpaceAccess](ios/App/Core/Session/SpaceAccess.swift)。以下为源码静态核对，权限切换的显示效果待实测。界面省略入口不能代替服务端校验。

| 入口 | 显示与动作 | 权限减少时保留什么 |
|---|---|---|
| [底栏](ios/App/Features/Ledger/Overview/LedgerNavigation.swift) | `write` 提供记一笔，`assets` 提供资产页，`todos` 提供待办。底栏高度按 `size.bar` 重新计算 | 有 `read` 仍可看明细、图表、预算。独立待办从 FamilyHome 进入 |
| [账本](ios/App/Features/Ledger/Books/BookManager.swift)与[流水](ios/App/Features/Ledger/Overview/Book.swift) | 新建、管理、再记一笔和空态记账要求 `write`。编辑或删除还须 `canEdit(entry)`，即有写入权限且 `entry.locked != true` | 可切换活跃账本，点只读流水查看详情。资产关联被隐藏时不允许编辑覆盖。报表沿用编辑判断 |
| [资产](ios/App/Features/Ledger/Assets/AssetView.swift)与[预算](ios/App/Features/Ledger/Budgets/BudgetView.swift) | 资产可见后，添加、转账和变动操作还要求 `write`。预算编辑、分配和复制要求 `budget` | 按允许的范围读取汇总与明细。无写入权限时检查空态是否仍引导无法执行的操作 |
| [家庭设置](ios/App/Features/Family/FamilyView.swift) | 分类管理按 `write`，账户类型再看 `assets`。Excel 选择与导出分别看 `import`、`export`。成员移除看 `canRemove` | 核实后按身份展示“我”、创建者和管理员。管理角色与财务权限分开，不能根据称谓推断可操作范围 |

### 页面组合与返回

| 入口与职责 | 阅读顺序、布局与主操作 | 滚动、退出、例外及恢复 |
|---|---|---|
| [Welcome](ios/App/Features/Family/Welcome.swift) 欢迎与登录 | 家庭封面 → 产品名 → 本机记账主按钮与备份说明 → 个人、创建、加入、恢复模式 → 字段 → 提交。space.welcome | ScrollView，聚焦后操作区移入键盘上方安全区。未满足必填条件禁提交，地址、邀请码问题贴近字段。切模式清访问码、密码与授权地址 |
| [SpaceHome](ios/App/Application/SpaceHome.swift) 无账目权限的家庭首页 | `FamilyHome` 先显示 90 方框内的薄荷色家庭圆片、title 粗体家庭名和权限说明。有待办权限才显示主按钮。下方为家庭和刷新入口 | ScrollView 内居中 VStack，间距 22、内边距 24。标题带标题特征，刷新触区最小高 44。进入或未开设置时回前台刷新。设置用 Sheet，按当前授权展示入口 |
| [SpaceSettings](ios/App/Features/Family/SpaceSettings.swift) 个人与家庭 | 已关联家庭显示头像、创建者/管理员/成员角色与标识末 4 位，支持创建、加入、切回个人 | 设置内 Section 和 NavigationLink。没有关联仍可创建或加入。切换空间不移动数据，失败留在可恢复状态 |
| [Book](ios/App/Features/Ledger/Overview/Book.swift) 明细首页 | 账本名与搜索、设置 → component.month → 有计划才出现待办预览，有当月总预算才出现预算入口 → 笔数、筛选 → 日组与流水 | insetGrouped，组距 9，正文边距横 18、顶 4、底 16，可下拉刷新。空账本引导记一笔。长按账本名看完整名称，点按进管理 |
| [BookManager](ios/App/Features/Ledger/Books/BookManager.swift) 书架与编辑 | 当前周期 → 活跃封面 → 新建 → 可展开归档。封面选择和更多管理独立 | 管理 Sheet 内 ScrollView，点选后回首页。归档项只进编辑。主账本不能归档删除，同名、过长或版本变更给具体原因 |
| [EntrySearch](ios/App/Features/Ledger/Entries/EntrySearch.swift) 查询 | 标题栏变为输入框，月卡压缩，收支范围与关键词共同决定列表 | [EntryMatch](ios/App/Features/Ledger/Overview/LedgerSummary.swift) 匹配分类路径、备注、作者、账户或整笔精确金额。本月无匹配且其他月份有才跨月。可返回当月、清空、取消 |
| [EntryEditor](ios/App/Features/Ledger/Entries/EntryEditor.swift) 记一笔与编辑 | 新增自动聚焦。方向固定在滚动区顶部 → 金额 → 分类或拆分 → 账本账户、日期备注。横 18 纵 12，金额 hero 横 16、上 14 下 18，备注 1–5 行 | ScrollView 交互收键盘，冲突提醒置顶。再记一笔重新填金额。编辑可还原。首页新增或跨账本保存转明细并重置筛选，同范围编辑保留查询，取消不切页 |
| [SplitEditor](ios/App/Features/Ledger/Entries/SplitEditor.swift) 拆分与预算分配 | 池 → 横向分类 → 逐项输入。紧贴金额给错误，按路径管理焦点 | 改动后禁下拉，显式取消可放弃子草稿。移除既有预算限额先列出影响。保存失败保留表单 |
| [AnalysisView](ios/App/Features/Ledger/Analysis/AnalysisView.swift) 图表 | component.period → 蓝色汇总与趋势 → 年度日记 → 分类排行 → 共享支出时成员。先读总额和日均，再细查 | 纵滚且横拖选点。首次进入或换账本才按数据选方向。空期可切另一方向、补记或查最近记录。`ReportEntries` 内编辑，移出查询范围时提示并退出 |
| [BudgetView](ios/App/Features/Ledger/Budgets/BudgetView.swift) 预算 | 月/年 → 蜜桃剩余、进度、分配、日均 → 分类限额。优先回答还能花多少 | 下拉刷新。无总额展示已用和设限入口，可用时预览复制上期。核对限额变化，已结束时期不显示虚假日均。[BudgetEditor](ios/App/Features/Ledger/Budgets/BudgetEditor.swift) 返回后恢复总额焦点 |
| [AssetView](ios/App/Features/Ledger/Assets/AssetView.swift) 资产与负债 | 空间净资产、显隐 → 总资产和负债 → 快捷操作 → 类型分组与归档。按整个空间汇总 | 无账户先添加。区分未计入与归档仍计入。至少两个可用账户才能转账。选账户进 [AssetDetail](ios/App/Features/Ledger/Assets/AssetDetail.swift)，记录移除时给返回，不显示旧余额 |
| [AssetEditors](ios/App/Features/Ledger/Assets/AssetEditors.swift) 账户、调账和还款 | 账户表单分名称、期初、类型、计入范围。调账显示当前和目标，转账先核对两端再读金额和预计结果 | 账户列表用局部浮层，取消回端点。余额变化需按最新值重算。超额还款核对正余额。保存后回资产来源页，撤销另确认 |
| [TodoView](ios/App/Features/Todos/TodoView.swift) 生活待办 | 顶部分段待处理、已完成、周期管理。待处理纵滚，今日进度 → 已逾期、今天、接下来。月度入口见 [TodoSummary](ios/App/Features/Todos/TodoSummary.swift) | 空时引导添加。按期次完成、跳过或撤销，排队和失败需可见。关闭保留来源 tab。[TodoDetail](ios/App/Features/Todos/TodoDetail.swift) 核对本次，[TodoEditor](ios/App/Features/Todos/TodoEditor.swift) 管理计划与重复，提醒进入时需重新定位 |
| [LocalSettings](ios/App/Features/Family/LocalSettings.swift) 本机设置 | 本机范围说明 → 切到云端 → 已加载才有分类管理 → 备份恢复 → 设备偏好 | List 组距 16。[LocalBackupView](ios/App/Features/Family/LocalBackupView.swift) 先选文件，确认替换前不改本机库。失败提供重新选择。本机没有云端 Excel 操作 |
| [FamilyView](ios/App/Features/Family/FamilyView.swift) 个人设置与我的家庭 | 成员或个人身份、空间切换、按权限查看邀请和恢复操作、记账设置、设备偏好与危险操作 | List 组距 16，可刷新。成员读取失败可重读，敏感入口需身份已核实。分享与显示分离。忙时禁止交互关闭 |
| [AccountSecurity](ios/App/Features/Family/AccountSecurity.swift) 账号与设备 | List 蓝色设备组 → 当前设备文字标记或其他设备退出动作 → 改密与生成密钥。设备名 headline，时间 footnote，当前设备 teal | 支持下拉刷新。空列表给重读。退出设备先说明影响，成功才移除。已核实的个人空间有权限版本信息时提供入口。`SecretEditor` 用 Form、SecureField 和确认弹窗。重设密码也可从个人登录进入 |
| [FamilyManagement](ios/App/Features/Family/FamilyManagement.swift) 资料与权限 | Form 按角色显示资料、我的权限、邀请与授权、管理权转移。头像用带中文名称的菜单。成员名附标识尾段，`GrantEditor` 以 Toggle 呈现能力及依赖 | 选择能力补齐依赖，关闭时同步撤掉依赖项。更改授权前确认。转移和取消写明目标昵称及 ID 末 6 位，接受前提示失效凭据，保存时隐藏返回。刷新资料成功后退出。入口在核实后有 profile 的家庭页，按 profile 修订号重建 |
| [CatalogManager](ios/App/Features/Ledger/Settings/CatalogManager.swift) 与 [ExcelView](ios/App/Features/Ledger/Settings/ExcelView.swift) | 分类管理用系统分段。账户类型独立。编辑器提供符号和照片。Excel 分导出、选择文件、预览、确认 | 作用于当前空间。内置、有关联或有子项时按业务限制改名删除。图片失败就地反馈，文件面板分开挂载，取消不能等同保存成功 |

<a id="privacy"></a>
## 12　深色模式、无障碍与隐私

**先判断访问权限**　[SpaceAccess](ios/App/Core/Session/SpaceAccess.swift) 定义能力依赖，[SpaceAuthorization](ios/App/Application/SpaceAuthorization.swift) 的 `Store.allows(_:)` 按空间判断。无账目读取权限时不能为展示而构造账本或可恢复的金额副本。独立待办由 [TodoStore](ios/App/Features/Todos/TodoStore.swift) 的 `syncTasks` 读取，不接收含支出配置或关联流水的结果。[TodoEditor](ios/App/Features/Todos/TodoEditor.swift) 仅在 `canPay` 成立时提供“完成时记账”，要求待办、写入、资产权限同时具备。权限变化后需重新核对通知入口、草稿和读屏焦点。上述为源码分支，未验证全部权限组合。

**外观与金额显示**　[DevicePreferences](ios/App/Features/Family/LocalSettings.swift) 的 `ledger.appearance` 默认 light，dark 显式深色，system 传 nil。`LedgerPreferences.amountPrivacyKey` 是设备偏好，常规键为 `ledger.amountsHidden`，跨本机与云端共用。资产使用独立的 `@SceneStorage("asset.amountsHidden")`，随场景恢复。两个隐藏开关默认均为 false。测试 UUID 隔离的偏好键不能作为正式产品键。

| 场景 | 已实现的隐藏行为 | 仍然可见或须注意 |
|---|---|---|
| 首页、账本管理 | `MonthlyCard`、`BookManager`、日小计、预算入口与流水金额换占位。移除结余展开，清当前及待发回执，停用新增记账的飞行动画 | 账本名、方向、笔数、备注和日期仍在。预算剩余或超出状态仍可辨 |
| 搜索、流水、报表明细 | `EntryRow` 保留正负号，遮份额和整笔，撤液态构成。`ReportEntries` 合计传 nil，删除文案不含金额 | 关键词仍可按准确金额检索。备注与用户自行输入的搜索词没有自动脱敏 |
| 记账与拆分 | 主编辑器隐藏已拆份额摘要、分类飞行。`SplitEditor` 隐藏总额、差额数字和圆组，包括预算分配入口 | 输入框、拆分行、[冲突对比](ios/App/Features/Ledger/Entries/EntryForm.swift)可显示实际值。隐藏开关只作用于编辑器的部分读数 |
| 图表与预算 | 分类展开的液态图隐藏。成员展开还隐藏金额和占比。进入报表流水按明细规则 | 总额、趋势、日记、分类排行及子项文字、预算概览保留读数。按组件区分，勿对全页统一套用 |
| 资产、账户和转账 | 资产开关控制净额、余额、变动列、资产分析和构成。隐藏时选择器不给余额，全额填入与债务预览不可用，撤销摘要省金额 | 编辑中的目标值和主动输入仍可见。调账差额和预计余额另有条件。不得从明细偏好推断资产状态 |
| 待办 | [TodoBoard](ios/App/Features/Todos/TodoBoard.swift)、[TodoView](ios/App/Features/Todos/TodoView.swift)、[TodoSummary](ios/App/Features/Todos/TodoSummary.swift) 遮预设、关联、回执与月度金额。已记回执改读“查看账单” | 实付编辑字段、计划编辑可输入真实值。完成、跳过与关联状态保留 |
| 后台、凭据、文件 | [FamilyLedger](ios/App/Application/FamilyLedger.swift) 根视图 privacySensitive，进入 background 叠纸面。[FamilyView](ios/App/Features/Family/FamilyView.swift) 离开 active 即收码并撤已核实状态。`SecretEditor` 仅在 active 显示新生成的个人恢复密钥，离开即清除该显示值 | 不能据此保证所有 Sheet、系统截图或历史帧已遮蔽。[ExcelView](ios/App/Features/Ledger/Settings/ExcelView.swift) 导出文件含真实金额与备注，界面遮蔽不改变文件内容 |

**无障碍设计要求与实际边界**

| 条件 | 要保留的结果 | 当前接入和验收 |
|---|---|---|
| Dynamic Type、窄屏 | 大额可查、主操作可达、标题有完整阅读路径 | [重排规则](#layout)。标题栏使用较小的语义字阶，底栏保留图标与长按放大，放大金额允许横滚。图例、长名称、横屏单查 |
| VoiceOver | 标题、选中、单位、结果、操作名和焦点去向明确 | 页签选中带 trait。搜索完成才播报，普通回执按 UUID 播报。装饰副本不朗读。弹层退出恢复来源焦点。`LedgerMetric`、流水、拆分份额和日小计隐藏时使用“金额已隐藏”，实机核听仍需单独记录 |
| 增强对比、降低透明度 | 边界、选中与文字在两种外观都清楚 | 玻璃回实底，增强对比强化描边。封套停止柔焦，圆组在降低透明度时去除渐变。普通纸面仍有渐变，不能假设所有色层均被清除 |
| 减少动态效果 | 选中、焦点、成功或失败结果一致，输入无需等待 | 共用节奏返回 nil，逐位编辑与自绘飞行降级，底栏不因滚动收起，圆牌静止。系统原生动画遵循平台 |
| 金额从显示切到隐藏 | 同一帧撤副本与真实文本，不残留形状、播报、选中详情 | 优先在条件分支移除子树，`transaction(value: hidden)` 禁插值。用录屏逐帧检查，尤其是快速切页、切账本、弹层退出与回到前台时 |
| 触控与替代路径 | 独立图标至少 size.hit。手势有点按、清单或输入入口 | 拖入可点选，日历有前后日，趋势有清单。检验实际命中框与遮挡，不能仅凭视觉尺寸或 `isHittable` 判通过 |

<a id="ai"></a>
## 13　AI 设计与开发约束

| 级别 | 决策规则 |
|---|---|
| **MUST** | 先找入口、状态所有者、数据作用域、失败恢复和返回目标。阅读[设计系统源码](ios/App/DesignSystem)及最接近的真实调用页。每个颜色和计时都能指出负责的类型或局部例外 |
| **MUST** | 根据[隐私矩阵](#privacy)选择实际开关。先处理读数、符号、单位和操作，再摆装饰。交互有等价点按和可读名称，保留现有测试标识 |
| **MUST** | 区分选中与预览、编辑与回填、预计与已保存、失败与结果不明。读写由现有模型处理，动画只响应业务状态，不持有第二份账本 |
| **SHOULD** | 优先按本页模式组合已有组件。一个局部差异先由调用处参数表达。只有同一设计含义、状态规则、变化原因在多个入口成立时才提取共用组件 |
| **SHOULD** | 缺少 Token 时先查同义值和系统语义。只有新的长期职责无法由已有配方表达，才提出新增，明确名称、类型、深浅、对比、降级、调用点、测试和迁移对象 |
| **MUST NOT** | 不把文档点号名当 Swift 属性，不散落 HEX、字体点数或随意增加品牌色。不从参考应用复制文案、图标或导航功能 |
| **MUST NOT** | 不在每行叠卡片和投影，不让列表全部玻璃化，不给金额底铺装饰渐变，不用封套色决定财务语义，不仅靠颜色表示状态 |
| **MUST NOT** | 不以动效推迟输入、保存或替用户重试。不在动画结束时更新账目。不为填满首屏添加装饰英文、假数据、无意义的进度或新入口 |

### 反向验证 · 年度收支报告

**已归纳的组合演练**，不新增页面或导航。沿用图表页年度能力。以下决策只依赖本文件的表格和引用代码。

| 设计问题 | 推导结果 | 如何检验 |
|---|---|---|
| 看谁、看哪年 | 当前空间内一个账本，`ReportPeriod(.year, containing: date)` 成功后确定边界。支出和收入各用一份 `AnalysisReport`，年结余用收入减支出 | 支出拆成多类仍只计一笔。按日均展示时分母取全年实际天数 |
| 第一眼看什么 | color.canvas，space.page 与 space.group。顶部年份，蓝色 component.hero 仅突出所选方向总额，用图表版 type.amount.metric。次行用等宽数字列另一方向与带符号结余 | 大额先纵排。正负靠符号与文字，封面换色不能改变趋势颜色 |
| 如何看变化 | component.trend 以月为桶，折线为初始样式，提供柱图和清单。清单零值保留。下方接 component.diary、component.categoryChart，符合条件才显示成员 | 拖动游标不带动外层纵滚，选中有记录的月份打开当月对应方向。日记笔数不被方向筛选改变 |
| 如何返回与降级 | 方向用 motion.selection，图形切换用 feedback，金额 change。减动到同一终态。按图表概览的隐私范围显示，进入流水才执行明细隐藏 | 关闭明细仍在原年。切账本清选点，空年度引导选期或补记。刷新失败保留旧报告与时间，不显示伪零 |

用虚构数据复算。全年收入 12,000.00 元、支出 13,000.00 元，收入全部发生在二月，支出全部发生在三月。报告应保留负 1,000.00 元结余，12 根支出柱中只有三月非零。日记仍能指出二月的收入记录，隐藏明细后下钻看不到行金额。此为验收样例，未实现新报告。

<a id="audit"></a>
## 14　设计审计与维护

### 优先级与差异

下表保留原审计证据，P0、P1 的本轮修改见最后一列。P2 仍为候选。

| 优先级 | 原审计证据与偏差 | 当前处理与通过条件 |
|---|---|---|
| P0 · 金额核对 | **已验证**　[ConcurrentEntryTests](ios/UITests/ConcurrentEntryTests.swift) `testSplitExpense` 第 320 行。展开后交通按钮虽可点，maxY 在 iPhone 16 两次约 695，记一笔 minY 为 694。SE 为 653.5 与 543，截图可见底栏遮住拆分构成。[Book](ios/App/Features/Ledger/Overview/Book.swift) 的 `ledger` 已提供 `scrollTo(entry.id, anchor: .top)`。[AnalysisView](ios/App/Features/Ledger/Analysis/AnalysisView.swift) 的 `ReportEntries` 未传 `revealDetail` | [EntryRow](ios/App/Features/Ledger/Entries/EntryRow.swift) 与 EntryListReader 共用一次性定位请求。iOS 18 起监听列表内容高度增长，未触发时在详情布局和动效完成后定位。首页与报表收起回执，待办历史独立滚动。保留原底栏断言，新增报表份额、返回整笔和连续三次开合检查 |
| P1 · 连续编辑 | **已验证现象，原因待确认**　[LedgerFlowTests](ios/UITests/LedgerFlowTests.swift) `testEntryCorrectionsAndHiddenAmounts` 第 782 行，SE 两次在第二次点收入后仍选中支出、找不到奖金。iPhone 16 通过。SE 在隐私断言之前停止 | [EntryEditor](ios/App/Features/Ledger/Entries/EntryEditor.swift) 将方向控件放到顶部安全区。分别检查键盘开启时的按钮位置、选中项、两份分类草稿、金额和保存结果 |
| P1 · 深色选择反馈 | **已验证实色比值**　[TodoMotion](ios/App/Features/Todos/TodoMotion.swift) 使用固定白色勾/跳过符号，分类与账户选择重复使用白勾配 signal。暗色低于必要图形筛查线，详见[对比度](#contrast) | 待办和分类、账户勾选使用 onAccent。见[实色比值](#contrast)与 `MotionTests.testSelectionAndTodoSymbolContrast`。渐变、透明度和实际绘制需另验 |
| P1 · 辅助字号及读屏 | **已实现，影响待确认**　`Book.titleBar`、`LedgerNavigation.bar`、金额放大弹层限制字号。`TodoEditor` 的重复菜单标签仅设 minHeight 38，系统 Form 最终命中区未测。`EntryRow`、`LedgerMetric` 用点串，月卡另有明确读屏名 | 移除三处字号上限，修改分页标签和金额放大方式。重复菜单标签最小高 44，流水方向与隐藏状态显式朗读。真机复核触区、读屏焦点与错误播报。不能据标签高度断定整行不可点 |
| P1 · 权限与无障碍 | **待确认**　[SpaceHome](ios/App/Application/SpaceHome.swift) 中的 `FamilyHome` 采用固定间距的 VStack。新增 [家庭管理](ios/App/Features/Family/FamilyManagement.swift) 采用仅有图标的分段选择头像，管理权确认按钮仅写“确认” | 保留现有滚动容器。补充受限会话大字号重启、刷新和打开设置用例。新增头像名称、移交对象和操作后果测试。业务权限仍由成员能力决定 |
| P2 · 选项状态 | **已归纳**　[CatalogManager](ios/App/Features/Ledger/Settings/CatalogManager.swift) 使用原生 segmented，`LedgerSegments` 辅助字号改菜单，`PeriodControls` 与 `EntryEditor.kindButton` 各自绘制胶囊且字重不同 | 明确系统表单与自绘分段的适用边界，比较长文案和辅助字号。先复用选中和可访问性逻辑，保留业务差异 |
| P2 · 数值与颜色重复 | **已归纳**　Application 与 Features 共 70 个 Swift 文件的源码字面量扫描中，`.frame(minHeight: 44)` 71 处、`.padding(.horizontal, 18)` 15 处、`.padding(16)` 10 处。`spacing: 8 / 6 / 4` 分别 42 / 36 / 33 处。设备说明、账户和分析混用系统 `.secondary` 与 `LedgerStyle.secondary` | 先按语义查触区和页边距。未发现这两个目录重复的六位 HEX 字面量。此前发现的分类、账户重复勾选已共用组件，待办改用自适应符号。AI 仍有局部固定色。基础色中白色兼作 surface、rim 与浅色 onAccent，深色职责不同，保留分离 |
| P2 · 材质与节奏 | **已有设计要求与实现差异**　[视觉规范](.agents/skills/xiaolu-design/references/visual.md) 的月卡建议与 `radius.month` 不同。[交互规范](.agents/skills/xiaolu-design/references/motion.md) 的可逆收回比现有书架合盖更完整。`TodoMeter`、`AmountTextField`、圆牌均有局部计时 | 先同步参考与当前行为的标注，再判断是否需要新能力。保持物理动作的局部节奏，不按毫秒碰巧相同就合并。调整前检查中途取消、减动和已提交次数 |

<a id="evidence"></a>
### 历史验证记录 · 2026-12-31

- **证据时间差**　模拟器与示例使用基线 `195098b` 的 iOS 副本。之后工作区新增了 `SpaceHome` 和权限分流，更新了家庭会话、同步与独立待办，新增账号与家庭管理表单。底栏、报表、账本和资产操作也已按权限区分。本文按 12:28（北京时间）的工作区补充静态说明。下表的运行结果不覆盖这些改动。
- **静态依据**　检查 [工程配置](ios/project.yml)、[应用入口](ios/App/Application)、[公共设计系统](ios/App/DesignSystem)、[业务模块](ios/App/Features)、[资源](ios/App/Assets.xcassets)、[界面测试](ios/UITests)和[单元测试](ios/Tests)。[工作区同步](ios/App/Features/Ledger/Workspace/WorkspaceSync.swift)决定首次与刷新状态。[本机验收](AI-docs/本地记账/实施结果与验收.md)和 [P1 验收](AI-docs/体验改版/P1验收.md)提供历史语义。[旧隐藏态](AI-docs/体验改版/P1截图/首页金额隐藏.png)与[旧走查](AI-docs/体验改版/走查/02-后.jpg)仍为黄卡和旧底栏，不作为当前外观基线。
- **参考观察**　抽帧对照[封面](.agents/skills/xiaolu-design/references/interaction.mp4)约 4 s 打开、19 s 收回，[底栏](.agents/skills/xiaolu-design/references/tabbar.mp4)约 3 s 选中、7 s 翻币、9–12 s 收展，以及[末位输入](.agents/skills/xiaolu-design/references/amount-input.mp4)的新增、退格与纠错。核对[还款](.agents/skills/xiaolu-liquid/references/repayment.mp4)、[分类](.agents/skills/xiaolu-liquid/references/categories.mp4)、[拆分](.agents/skills/xiaolu-liquid/references/split.mp4)、[跨页回执](.agents/skills/xiaolu-liquid/references/ledger-flows.mp4)的起止与中间帧。部分素材中的导航属于早期版本。
- **本次运行**　在临时工程副本用 [test.sh](ios/test.sh) 与本机隔离服务、临时库和虚构数据，Xcode 27.3。按设备和方法去重，16 个 UI 组合中 13 个通过、3 个未通过。iPhone 16 重跑拆分、SE 重跑连续编辑仍失败，重跑不重复计数。失败轮次额外收集模拟器诊断时报告找不到 simctl，仍取得 XCTest 断言、录屏与截图。未采集用户真实账目。
- **源码示例**　两段 SwiftUI 示例在模拟器 SDK 上以 iOS 17.0 为编译目标，导入本次 Debug 模块进行类型检查。通过类型检查不表示示例已接入页面。

| 证据 | 已验证 | 未通过或边界 |
|---|---|---|
| iPhone 16 · iOS 26.5 | [MotionTests](ios/Tests/MotionTests.swift) 5 项、[LiquidPageTests](ios/Tests/LiquidPageTests.swift) 3 项通过。UI 12 个方法中 11 个通过，含输入纠错、书架分页、拖图与重搜、底栏、深色大字、本机设置、预算分配、还款、待办撤销、日记、分类图标及明细隐私 | `testSplitExpense` 两次在位置断言停止。保存前未写、保存后单笔与两份额的断言已过，后续下钻断言未执行 |
| iPhone SE 第三代 · iOS 18.2 | 底栏导航、本机深色辅助字号设置 2 项通过。检查旧版玻璃底栏、空账本、拆分界面及深色设置截图 | 拆分位置失败。连续切换收支失败并单独复现。尺寸和系统版本同时不同，不能归因于某个 OS 版本 |
| 屏幕观察 | iPhone 16 抽查蓝色月卡、单本书架、结余构成、80% 预算、长额图表、隐藏账单、分类子项、日历、还款正余额与待办完成。SE 录屏核对“收入 → 支出”后的停留状态 | 未做真机触感和 VoiceOver 核听，未实际运行 iOS 17、全部字号/横屏组合、增强对比或降低透明度、全程减动与逐帧后台泄露检查。未运行全量回归 |

### 维护约定

1. 先查现有角色与最近调用点。基础值归设计系统，领域枚举与阈值归模型，空间与快照归 Store，草稿归编辑器，临时动画只持几何、进度和身份。
2. 改配置或组件时同步定义行、适用范围、调用示例、索引与回归入口。声明新 API 前先在源码中确认，局部例外注明理由，淘汰旧角色时列出迁移对象。
3. 用虚构数据在隔离副本复验。报告分列源码、测试断言、截图观察和待确认项，写清日期、系统、机型、字号与外观。若设计意图和现状不一致，同时保留差异与验收标准。

<a id="tokens"></a>
### Token 索引

本版共 **157 个文档 Token**，其中基础 40、语义 78、组件 39。结构色对、复合材质、参数组各按一项计。计数只看定义表首列，不含索引、辅助说明或建议。此数量与 Swift 类型数不同。

| 查找 | 定义位置与数量 | Swift 入口 |
|---|---|---|
| 原色与色对 | [基础色 19](#color) · [封套 6](#tones) · [插画局部色 3](#icons) | `LedgerStyle`、`LedgerTone`、`LedgerAssistantIcon` |
| 字体、间距和造型基础 | [字形与字重 2](#type) · [间距样本 1](#layout) · [圆角、倒角、投影 3](#shape) | 系统 Font、`ledgerBevel`、各布局调用 |
| 曲线与图形基础 | [曲线 2](#motion) · [形状参数 4](#liquid) | `LedgerMotion`、`ClusterShape`、`DebtShape`、`BudgetReserve` |
| 颜色、字体语义 | [color 20](#semantics) · [type 16](#type) | `LedgerCategory`、`AssetKind`、`LedgerMetric`、`AnimatedAmountInput.Style` |
| 布局、形状、材质语义 | [space 6、size 3](#layout) · [radius 9](#shape) · [material 9](#materials) | `ledgerRow`、`LedgerPaper`、`LedgerGlass`、`LedgerKey` |
| 动效语义 | [共用节奏 10](#motion) · [局部时间 5](#timing) | `LedgerMotion`、`AmountTextField`、`TodoMotion.swift`、`Store.run` |
| 组件配方 | [操作和编辑 11](#controls) · [账本与读数 14](#reading) · [反馈、浮层和金额关系 14](#feedback) | 每行第二列指向声明或用例 |

<a id="catalog"></a>
### 组件索引

以下列出 `component.` 后的完整短名。私有子视图通过所属页面使用。

| 任务 | 跳到配方 | 组件短名 |
|---|---|---|
| 做按钮与方向选择 | [操作](#controls) | `primary`、`secondary`、`iconButton`、`segments`、`shortcut` |
| 做表单 | [编辑](#controls) | `field`、`amount`、`categoryGrid`、`period`、`datePicker`、`editorActions` |
| 呈现账本 | [纸面与书架](#reading) | `panel`、`hero`、`metric`、`cover`、`shelf`、`month` |
| 查流水 | [列表](#reading) | `entry`、`search`、`filter` |
| 分析与追踪 | [数据展示](#reading) | `trend`、`categoryChart`、`diary`、`budget`、`asset` |
| 表达金额关系 | [构成与账户](#feedback) | `cluster`、`debt`、`split`、`transfer`、`accountPicker` |
| 处理待办和导航 | [入口](#feedback) | `todo`、`navigation`、`assistant` |
| 交接状态 | [反馈](#feedback) | `sheet`、`confirm`、`empty`、`loading`、`error`、`receipt` |

<a id="check"></a>
### 设计验收清单

按本次变更勾选，未涉及项注明原因。每项记录复现路径、期望、设备条件、观测结果及未测范围。勾选框是下一次评审的模板。

- [ ] **归属**　当前空间、能力、账本、月份与账户范围明确。切换、撤权、归档或同步后无上一个对象的金额、焦点和回执。无账目权限时验证独立待办和通知入口。
- [ ] **层级**　首要金额、单位和主要操作一眼可找。遮掉插画仍能完成任务。同一本账在缩略图、月卡、管理页的符号与色相一致。
- [ ] **视觉**　用亮暗两种背景查正文、勾选、边缘和轨道。滚过彩色内容后玻璃回归中性，切回空白后无固定彩虹。图形与前景分别测对比。
- [ ] **版面**　在小屏、横屏、长名称、负数、最大可输入金额、xxLarge 与辅助字号复查。浮层和键盘打开或退出后，最后一行与展开项能完整阅读和操作。
- [ ] **输入与回查**　退空、尾零、分隔符、超精度、中间编辑、撤销和粘贴都保留预期原文。分项和整笔一致，日/月/年口径可复算。
- [ ] **交互**　分别使用点按、拖动与键盘。检查按下、中途、反向、取消、落位和返回。快速切换后选中项、焦点和业务结果只属于最近一次有效动作。
- [ ] **反馈**　检查首次读取、慢读取消、刷新失败、空数据、无匹配、保存失败、结果未确认和冲突。无假成功或重复写入，回执只在核实后出现。
- [ ] **辅助功能**　核听标题、顺序、选中、金额、错误和恢复入口。增强对比、降低透明度、减少动态效果后信息与路径相同，必要图形不靠颜色单独传意。
- [ ] **隐私**　分别切换明细和资产开关，核查可见及应隐藏页面。逐帧看回执、转场、副本、读屏与后台快照。截图只用虚构数据。
- [ ] **交付**　核对三层引用、真实 API、版本条件、链接、示例和索引。同步记录测试失败与未验证内容，不能用旧截图代替本次结果。
