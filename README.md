# 小鹿记账

为一家人共用一本人民币账本设计。iPhone 端使用 SwiftUI，服务端使用 Python 和 SQLite。首版按记账日归属月份，金额按分保存。普通成员可以查看和修改全家的收支，创建者另外管理邀请和成员。

## 在 Mac 上运行

准备 Xcode、iOS 17 或更高版本的 iPhone 模拟器、XcodeGen 和带有 scrypt 的 Python 3.12。缺少命令行依赖时可运行 `brew install xcodegen python@3.12`。

1. 在仓库根目录启动本机服务，保留此终端窗口。停止时按 Ctrl+C。

   ```sh
   python3.12 run-local.py
   ```

   默认只监听 `127.0.0.1:17823`，数据写入仓库内已忽略的 `local.sqlite3`。健康检查为 `curl -fsS http://127.0.0.1:17823/api/health`。端口占用时使用 `--port` 指定其他端口，并在 App 中同步更改地址。

2. 另开一个终端，从仓库根目录生成并打开工程。

   ```sh
   cd ios
   xcodegen generate
   open FamilyLedger.xcodeproj
   ```

3. 在 Xcode 选择 FamilyLedger、iPhone 模拟器，按 ⌘R。Debug 模拟器自动填入本机地址。输入昵称，建家密钥留空，点「开启家庭账本」。点右上角家庭按钮，单独保存管理恢复码。请使用虚构测试数据。
4. 在另一部模拟器运行同一 App，选择「加入家庭」，填写昵称和创建者提供的 20 位邀请码。返回前台或下拉刷新可同步账目。模拟器重启后仍需保持本机服务运行。

## 记账与家庭管理

- 点「记一笔」，输入金额后可选分类、日期和备注。默认记餐饮支出。点流水编辑，左滑可删除。月底切换月份可查看历史记录。
- 明细支持按分类、记账人和备注搜索。统计按收入、支出分别汇总分类，月度结余等于收入减支出。搜索不会改变月度总额。
- 需要连接服务才能读写。同一笔流水发生并发修改时，旧版本不能覆盖新版本。关闭编辑页、刷新后重新核对。写入超时请先查账，避免重复记录。
- 邀请码允许重复加入，更新后原码失效。移除成员会同时更新邀请码。普通成员重新加入会创建新的成员身份，同名成员可通过尾号区分。
- 创建者使用 32 位管理恢复码换机，原设备登录和原邀请码随即失效。恢复码保持有效，丢失旧设备后请立即更新。恢复码相当于管理权限，不能发给家人。
- 退出仅清除本机登录。普通成员注销后历史流水保留并隐藏昵称，备注保持原样。创建者须先移除其他成员才可注销，注销会删除整个家庭账本。

不接银行卡、不做理财、广告或社交。以单个家庭的小规模账本为目标，客户端每次拉取整本流水，暂不提供离线写入和实时推送。

## 自动验收

在根目录执行，运行到 read 时粘贴上一步列出的 iPhone 模拟器 UDID 并回车。测试服务分配空闲端口并使用临时数据库，界面测试使用独立的钥匙串项目。常规手动运行的本地账本不会被测试清空。

```sh
python3.12 -m unittest discover -s backend -v
python3.12 acceptance.py
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
xcrun simctl list devices available
read -r simulator
./ios/test.sh "$simulator"
```

| 行为 | 实现位置 | 验证 |
| --- | --- | --- |
| 共享、隔离、修改冲突、撤销、旧库迁移与重启 | `backend/ledger.py`、`backend/server.py` | 后端单测和 `acceptance.py` |
| 金额、跨月、分类汇总 | `ios/App/LedgerSummary.swift` | `OverviewTests` |
| 会话校验、凭据更新失败与重试 | `ios/App/Store.swift` | `StoreTests` |
| 记账、搜索、统计、编辑删除、家庭管理与换机 | `ios/App` | `LedgerFlowTests` 连接本机 HTTP 服务 |

安装 Docker Compose 后可运行 `./verify-deployment.sh` 验证容器内 HTTPS、在线备份和恢复，脚本不发布端口。接口和旧库升级说明见 [API 文档](backend/API.md)。

## 后续分发

- 模拟器 Debug 仅对本机回环地址开放 HTTP，真机和 Release 均要求 HTTPS。家庭服务准备好后，可用 `LEDGER_SERVER` 构建设置预填 HTTPS 地址，或在 App 内手动填写。密钥不应写进构建配置或应用包。
- 现有安装升级应保留原签名、Bundle ID 和钥匙串访问权限。旧版创建者需先用原身份生成并保存恢复码。新工程默认标识为 `com.masklong.XiaoLuLedger`。
- [部署说明](DEPLOY.md) 仅供后续配置。分发前仍需可访问的 HTTPS 服务、Apple 开发团队签名、真机验证和 TestFlight 上传验证。本地未签名归档仅验证 Release 构建。
