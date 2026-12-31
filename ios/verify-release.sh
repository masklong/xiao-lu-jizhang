#!/bin/bash
# 验证正式构建产物，不签名、不上传，也不请求线上服务。
set -euo pipefail
cd "$(dirname "$0")"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
export PATH="$DEVELOPER_DIR/usr/bin:$PATH"

xcodegen generate
output=DerivedData/ArchitectureRelease
xcodebuild -scheme FamilyLedger -configuration Release -destination 'generic/platform=iOS' \
    -derivedDataPath "$output" CODE_SIGNING_ALLOWED=NO build

app="$output/Build/Products/Release-iphoneos/FamilyLedger.app"
# 按产物的最低系统版本独立编译 Core，避免会话和网络反向依赖记账或待办。
minimum=$(plutil -extract MinimumOSVersion raw "$app/Info.plist")
find App/Core -name '*.swift' -print0 | xargs -0 xcrun --sdk iphoneos swiftc -typecheck -target "arm64-apple-ios$minimum"

python3 - "$app" <<'PY'
import plistlib
import sys
from pathlib import Path
from urllib.parse import urlsplit

app = Path(sys.argv[1])
info = plistlib.loads((app / "Info.plist").read_bytes())
server = urlsplit(info["LedgerServer"])
if server.scheme != "https" or not server.hostname or server.username is not None or server.query or server.fragment:
    sys.exit("发行版默认地址必须是无凭据、无查询参数和片段的 HTTPS 地址")
if info.get("LedgerTesting") not in (None, "", "NO"):
    sys.exit("发行版不允许启用测试模式")

if not (app / "GRDB-LICENSE.txt").is_file():
    sys.exit("应用包缺少 GRDB 许可")
if not any(item.get("UTTypeIdentifier") == "com.masklong.xiaolu.backup"
           and "xiaolu" in item.get("UTTypeTagSpecification", {}).get("public.filename-extension", [])
           for item in info.get("UTExportedTypeDeclarations", [])):
    sys.exit("应用包缺少 .xiaolu 备份文件类型")

# 只核对项目已使用的偏好存储声明，其他隐私项仍需按每次发版的数据流复核。
privacy = plistlib.loads((app / "PrivacyInfo.xcprivacy").read_bytes())
if not any(item["NSPrivacyAccessedAPIType"] == "NSPrivacyAccessedAPICategoryUserDefaults"
           and "CA92.1" in item["NSPrivacyAccessedAPITypeReasons"]
           for item in privacy["NSPrivacyAccessedAPITypes"]):
    sys.exit("应用包缺少本机偏好存储的用途声明")
print("通过 Core 独立编译、发行地址、测试开关、GRDB 许可、备份文件类型和偏好存储声明检查")
PY
