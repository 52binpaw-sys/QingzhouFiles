#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
if [[ "$(uname -s)" != Darwin ]]; then echo '仅适用于 macOS 13 或以上版本'; exit 1; fi
if ! /usr/bin/xcrun --find swiftc >/dev/null 2>&1; then
  echo '需要 Apple Command Line Tools。本脚本不会自动安装。'
  echo '可在终端运行 xcode-select --install，自行确认安装 Apple 开发工具后再试。'
  read -r -p '按回车关闭…' _
  exit 1
fi
major="$(sw_vers -productVersion | cut -d. -f1)"
if [[ "$major" -lt 13 ]]; then echo '需要 macOS 13 或更高版本'; exit 1; fi
APP="$PWD/轻舟文件.app"
mkdir -p "$APP/Contents/MacOS"
cp Info.plist "$APP/Contents/Info.plist"
mkdir -p "$APP/Contents/Resources"
if [[ -f Assets/AppIcon.icns ]]; then cp Assets/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"; fi
if [[ -f Assets/StoreQRCode.png ]]; then cp Assets/StoreQRCode.png "$APP/Contents/Resources/StoreQRCode.png"; fi
if [[ -f Assets/OwnerSettings.plist ]]; then cp Assets/OwnerSettings.plist "$APP/Contents/Resources/OwnerSettings.plist"; fi
if [[ -f Assets/PDDStoreQRCode.png ]]; then cp Assets/PDDStoreQRCode.png "$APP/Contents/Resources/PDDStoreQRCode.png"; fi
cp Assets/PromotionDefault.json "$APP/Contents/Resources/PromotionDefault.json"
if [[ -f Assets/AlipayPayment.jpg ]]; then cp Assets/AlipayPayment.jpg "$APP/Contents/Resources/AlipayPayment.jpg"; fi
cp Assets/LicensePublicKey.txt "$APP/Contents/Resources/LicensePublicKey.txt"
if [[ -f Assets/Blank.xlsx ]]; then cp Assets/Blank.xlsx "$APP/Contents/Resources/Blank.xlsx"; fi
if [[ -f Assets/Blank.docx ]]; then cp Assets/Blank.docx "$APP/Contents/Resources/Blank.docx"; fi
for locale in Localizations/*.lproj; do /usr/bin/ditto "$locale" "$APP/Contents/Resources/$(basename "$locale")"; done
echo '正在本机编译轻舟文件。首次编译可能需要几分钟…'
/usr/bin/xcrun swiftc -swift-version 5 -parse-as-library -O -framework SwiftUI -framework AppKit -framework QuickLookThumbnailing -framework QuickLookUI -framework AVFoundation -target "$(uname -m)-apple-macos13.0" FolderDesk.swift ScreenRecorder.swift PictureEditor.swift Shortcuts.swift DeskWindows.swift -framework Carbon -o "$APP/Contents/MacOS/FolderDesk.new" 2>构建日志.txt || {
  echo '编译失败，请把构建日志.txt 发给我检查。'; read -r -p '按回车关闭…' _; exit 1;
}
mv "$APP/Contents/MacOS/FolderDesk.new" "$APP/Contents/MacOS/FolderDesk"
/usr/bin/codesign --force --sign - "$APP"
echo '构建完成。应用保存在当前文件夹，可拖到“应用程序”。'
if [[ "${1:-}" == "--build-only" ]]; then
  echo '仅构建完成，未启动 App。'
else
  /usr/bin/open "$APP"
fi
