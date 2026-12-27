#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"

# 发版第一步：全部测试 + 一致性检查（Scripts/verify.mjs）。任何一项失败就中止，什么都不构建、不上传。
echo "==> [verify] 全部测试与一致性检查..."
node "$ROOT_DIR/Scripts/verify.mjs" || { echo "错误：verify 未通过，发版已中止（未构建、未改任何产物）。" >&2; exit 1; }
PORTAL_DIR="/Users/you/Desktop/APP/商用软件/00JoshLabs"
BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/JoshBox.app"
VER="0.3.4"
DMG_NAME="JoshBox-${VER}.dmg"
DMG_PATH="$BUILD_DIR/$DMG_NAME"

IDENTITY="Developer ID Application: ruiyan zeng (AJ2998VZH6)"
NOTARY_KEY="$HOME/.appstoreconnect/private_keys/AuthKey_YOUR_KEY_ID.p8"
NOTARY_KID="9HDA27WY8C"
NOTARY_ISS="a56f0624-e4a4-438d-be5d-92403dd9969b"

SUB_APPS=(
  "$BUILD_DIR/apps/PhotoPorterMac.app"
  "$BUILD_DIR/apps/JOSH群聊消耗监控.app"
)

TMP_WORK="$(mktemp -d "${TMPDIR:-/tmp}/joshbox-release.XXXXXX")"
trap 'rm -rf "$TMP_WORK"' EXIT

echo "==> [0/6] 边界门禁..."
node "$ROOT_DIR/Scripts/check-boundaries.mjs"

echo "==> [1/6] 交叉编译原生 Windows 可执行文件..."
"$ROOT_DIR/Scripts/build_windows.sh"

echo "==> [2/6] 构建极轻 JoshBox.app 与 Ed25519 签名目录..."
"$ROOT_DIR/Scripts/build_app.sh"

if [[ -d "$PORTAL_DIR" ]]; then
  mkdir -p "$PORTAL_DIR/assets/icons"
  BASE_PNG="$TMP_WORK/icon_1024.png"
  swift "$ROOT_DIR/Scripts/generate_icon.swift" "$BASE_PNG"
  sips -z 512 512 "$BASE_PNG" --out "$PORTAL_DIR/assets/icons/joshbox.png" >/dev/null
fi

echo "==> [3/6] Developer ID 签名 JoshBox.app 与子应用模块..."
if [[ "${JOSHBOX_OFFLINE_STAGE:-0}" == "1" ]]; then
  codesign --force --deep --options runtime --timestamp=none --sign "$IDENTITY" "$APP_BUNDLE"
else
  codesign --force --deep --options runtime --timestamp --sign "$IDENTITY" "$APP_BUNDLE"
fi
codesign --verify --deep --strict "$APP_BUNDLE"

for sub_app in "${SUB_APPS[@]}"; do
  if [[ -d "$sub_app" ]]; then
    if [[ "${JOSHBOX_OFFLINE_STAGE:-0}" == "1" ]]; then
      codesign --force --deep --options runtime --timestamp=none --sign "$IDENTITY" "$sub_app"
    else
      codesign --force --deep --options runtime --timestamp --sign "$IDENTITY" "$sub_app"
    fi
    codesign --verify --deep --strict "$sub_app"
  fi
done

echo "==> [4/6] 打包 DMG、子应用独立公证与静默自更新归档..."
DMG_STAGE="$TMP_WORK/dmg_stage"
mkdir -p "$DMG_STAGE"
cp -R "$APP_BUNDLE" "$DMG_STAGE/JoshBox.app"
ln -s /Applications "$DMG_STAGE/Applications"

rm -f "$DMG_PATH"
hdiutil create -volname "JoshBox" -srcfolder "$DMG_STAGE" -ov -format UDZO "$DMG_PATH" >/dev/null
if [[ "${JOSHBOX_OFFLINE_STAGE:-0}" == "1" ]]; then
  codesign --force --timestamp=none --sign "$IDENTITY" "$DMG_PATH"
  echo "  [离线预发模式] 跳过 Apple 在线公证服务器提交（需外网时运行不带 JOSHBOX_OFFLINE_STAGE 的本脚本即可一键公证）"
else
  codesign --force --timestamp --sign "$IDENTITY" "$DMG_PATH"
  xcrun notarytool submit "$DMG_PATH" \
    --key "$NOTARY_KEY" \
    --key-id "$NOTARY_KID" \
    --issuer "$NOTARY_ISS" \
    --wait
  xcrun stapler staple "$DMG_PATH"
  xcrun stapler validate "$DMG_PATH"

  for sub_app in "${SUB_APPS[@]}"; do
    if [[ -d "$sub_app" ]]; then
      sub_name="$(basename "$sub_app" .app)"
      sub_zip="$TMP_WORK/${sub_name}-notary.zip"
      rm -f "$sub_zip"
      /usr/bin/ditto -c -k --sequesterRsrc --keepParent "$sub_app" "$sub_zip"
      xcrun notarytool submit "$sub_zip" \
        --key "$NOTARY_KEY" \
        --key-id "$NOTARY_KID" \
        --issuer "$NOTARY_ISS" \
        --wait
      xcrun stapler staple "$sub_app"
      xcrun stapler validate "$sub_app"
    fi
  done
fi

echo "==> [5/6] 生成最终静默更新包并重签在线目录（锁定 macSha256 & winSha256）..."
rm -f "$BUILD_DIR/JoshBox-macOS.app.zip"
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$BUILD_DIR/JoshBox-macOS.app.zip"
cp -f "$ROOT_DIR/Windows/src/apps-win.json" "$ROOT_DIR/dist/apps-win.json"
cp -f "$ROOT_DIR/Sources/JoshBox/apps-mac.json" "$ROOT_DIR/dist/apps-mac.json"
"$ROOT_DIR/Scripts/package_modules.sh" "https://joshlabs.app/joshbox" "$VER"

echo "==> [6/6] 同步 DMG、静默更新包、Windows EXE 与在线软件源到 00JoshLabs/joshbox/..."
rm -rf "$PORTAL_DIR/joshbox/packages"
mkdir -p "$PORTAL_DIR/joshbox/download" "$PORTAL_DIR/joshbox/packages"
cp -f "$DMG_PATH" "$PORTAL_DIR/joshbox/download/$DMG_NAME"
cp -f "$BUILD_DIR/JoshBox-macOS.app.zip" "$PORTAL_DIR/joshbox/download/JoshBox-macOS.app.zip"
if [[ -f "$BUILD_DIR/JoshBox-Windows.exe" ]]; then
  cp -f "$BUILD_DIR/JoshBox-Windows.exe" "$PORTAL_DIR/joshbox/download/JoshBox-Windows.exe"
fi
cp -f "$ROOT_DIR/dist/catalog.json" "$PORTAL_DIR/joshbox/catalog.json"
cp -f "$ROOT_DIR/dist/apps-mac.json" "$PORTAL_DIR/joshbox/apps-mac.json"
cp -f "$ROOT_DIR/dist/apps-win.json" "$PORTAL_DIR/joshbox/apps-win.json"
cp -f "$ROOT_DIR/dist/packages"/*.zip "$PORTAL_DIR/joshbox/packages/"

DMG_SIZE="$(du -sh "$DMG_PATH" | cut -f1)"
echo "==> 全部就绪！公证 DMG：$DMG_PATH (${DMG_SIZE})"
