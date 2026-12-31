# 金额输入的逐位动效

让用户看清刚按下的键落在哪一位。对照[小鹿模拟器录屏](amount-input.mp4)，关注首次输入、连续两个 0、退格和小数点。录屏使用虚构账目，按键间隔由测试驱动。

参考 [wallet-topup-animation 的字符更新](https://github.com/rit3zh/wallet-topup-animation/blob/2ce830e6e9c7278543456ff0ed2e21cbe66b4be4/src/components/amount/utils/line.util.ts) 和[逐字动画](https://github.com/rit3zh/wallet-topup-animation/blob/2ce830e6e9c7278543456ff0ed2e21cbe66b4be4/src/components/amount/digit.tsx)。小鹿采用系统键盘，保留表单对齐和原有保存路径。演示里的镜头缩放、灰色触点、充值光浪与等待时长留在参考视频里。

## 按动作设计

| 变化 | 视觉与交互 |
| --- | --- |
| 空串 → 首位 | 货币符号固定。浅灰占位向上淡出，首位从下方浮入。删空回到占位，草稿仍为空 |
| 6 → 60 → 600 | 保留前缀，只让新增位从约 72% 放大落位。主金额靠左，拆分行靠右，旧数字水平让位 |
| 600 → 60 | 末位向下缩小淡出，其他数字保持基线。连续输入或反向操作立即跟随最新按键 |
| 60 → 60. → 60.5 → 60.50 | 小数分隔符缩短行程。保留尾零和原分隔符，展示原文与提交用的整分分别处理 |
| 回填、均分、粘贴、选区替换、移到中间编辑 | 直接显示原生编辑结果。保留光标、撤销、选区和系统滚动 |
| 可以保存 | 沿用表单的完整保存条件，局部使用 `LedgerMotion.feedback`。输入或保存无需等待动效，成功反馈以写入确认为准 |

主金额浮入距离约为字号的 35%，上限 12 pt，分隔符约为该行程的三分之一。可从淡入 110 ms、淡出 130 ms、落位 220 ms 开始调试。缩字、横向滚动、辅助字号或「减少动态效果」下直接交给系统。

## 接入位置

- 从仓库根目录的 `ios/App/Features/Ledger/Controls/AnimatedAmountInput.swift` 复用 `AnimatedAmountInput(text:style:)`。页面持有原始字符串和 `.focused` 绑定，保留原有的语义标签、测试标识和收键盘入口。不要给整张表单或光标套逐键动画。
- `EditorControls.swift` 中记一笔和预算共用主金额样式。`AssetEditors.swift` 的转账、还款沿用 `transferInput`，期初与调账沿用独立正负选择。`SplitEditor.swift` 的支出拆分和预算分配以完整分类路径绑定每行。
- 金额合法性、分隔符和精度交给 `LedgerMoney`。逐位动效只消费编辑事件，完成时只释放装饰。手动改动与自动填入的来源不能混淆，尤其要保留全部还款的撤销和欠款变化核对。
- 已计算的余额、剩余待分配额等跟随现有模型，数值展示用 `ledgerNumber`。隐藏时撤掉相关预览；动画副本不响应输入、不单独朗读，失焦、撤下或重置草稿时立即清除。

## 验收

在隔离服务上运行 `ios/test.sh`。用 `MotionTests` 检查末尾编辑和原生回退，`LedgerFlowTests/testAmountTypingAndCorrection` 检查自动聚焦、退空、尾零、超精度纠错和记账后预算。涉及资产及拆分时，检查 `testAccountTransferAdjustmentAndLinkedSpending`、`testTransferPickerAndDebtPreview`、`testSplitExpense` 和 `testBudgetAllocationAndComposition`。

录屏查看首帧、途中和落位，检查相邻字符是否重影、光标是否偏移、快速删除时有无旧值复现。另核对长金额、深色大字号、减少动态效果、粘贴与中间修改。区分程序断言、模拟器观察和真机辅助功能核听。
