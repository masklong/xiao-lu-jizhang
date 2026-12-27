# 家庭小账

面向一个家庭共同使用的人民币账本。每位成员都能查看和修改家庭流水。用记账日期归属月份，金额以分保存。首版需要联网，不接入银行卡，不包含投资、广告或社交功能。

## 安装与使用

1. 按 [阿里云部署说明](DEPLOY.md) 启动服务，确认 HTTPS 健康检查通过。
2. 在 Mac 上安装 Xcode 16 或更新版本，在项目目录执行以下命令。

```sh
brew install xcodegen
cd ios
xcodegen generate
open FamilyLedger.xcodeproj
```

3. 选择 FamilyLedger 和 iOS 17 或更高版本的 iPhone 模拟器运行。真机安装前在 Signing & Capabilities 选择自己的 Team，并把 project.yml 中的 com.example.FamilyLedger 改为唯一标识后重新生成工程。
4. 第一部手机输入服务器 HTTPS 地址和昵称，创建家庭。单独保存邀请码，私下交给其他成员。其他手机填写相同地址并用邀请码加入。请先用虚构数据完成下方验收。
5. 邀请码可重复使用，持有者可以加入并修改账本。退出只移除本机凭据，当前没有远程撤销设备或找回邀请码的功能。请限制服务器访问范围，定期备份。多人同时修改同一笔时，最后保存的内容生效。

## 验收

在项目根目录使用 Python 3.12。测试自动分配本机空闲端口，只使用临时数据库。

```sh
python3 -m unittest discover -s backend -v
python3 acceptance.py
DOMAIN=ledger.example.com docker compose config --quiet
```

双机检查时，甲记一笔 12.30 元餐饮支出，乙刷新后应看到甲的昵称和金额。乙再记 100 元收入，甲刷新后当月净收入应增加 87.70 元。将餐饮移至上月，检查两个月的汇总，再删除测试流水。重启应用后检查登录状态和数据。另建家庭应看到空账本。

GitHub Actions 配置位于 .github/workflows/check.yml，包含 Linux API 测试和 macOS 模拟器编译。发布前还需配置正式应用图标及 Apple 签名。
