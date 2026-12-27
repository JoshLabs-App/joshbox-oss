#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/JoshBox.app"
OMB_APP_BUNDLE="$BUILD_DIR/apps/JOSH群聊消耗监控.app"
VER="0.3.4"
OMB_VER="1.0.0"
IDENTITY="Developer ID Application: ruiyan zeng (AJ2998VZH6)"

ensure_dir_preserve_symlink() {
  local d="$1"
  if [[ -L "$d" ]]; then
    mkdir -p "${d:P}"
  else
    mkdir -p "$d"
  fi
}

sign_app_bundle() {
  local target_bundle="$1"
  if security find-identity -v -p codesigning | grep -q "$IDENTITY"; then
    codesign --force --deep --options runtime --timestamp "$target_bundle" --sign "$IDENTITY" 2>/dev/null \
      || codesign --force --deep --options runtime --timestamp=none --sign "$IDENTITY" "$target_bundle"
  else
    codesign --force --deep --sign - "$target_bundle"
  fi
  codesign --verify --deep --strict "$target_bundle"
}

cd "$ROOT_DIR"
ensure_dir_preserve_symlink "$ROOT_DIR/.build"
ensure_dir_preserve_symlink "$BUILD_DIR"
ensure_dir_preserve_symlink "$ROOT_DIR/dist"

echo "==> [1/6] 编译并签名原生菜单栏子应用 JOSH群聊消耗监控.app (-Osize + dead_strip)..."
swift build -c release --product OMBUsageMonitor -Xswiftc -Osize -Xlinker -dead_strip

OMB_BIN_PATH="$(swift build -c release --show-bin-path)/OMBUsageMonitor"
if [[ ! -f "$OMB_BIN_PATH" ]]; then
  echo "错误：未找到子应用编译产物 $OMB_BIN_PATH" >&2
  exit 1
fi

rm -rf "$OMB_APP_BUNDLE"
mkdir -p "$OMB_APP_BUNDLE/Contents/MacOS"
cp "$OMB_BIN_PATH" "$OMB_APP_BUNDLE/Contents/MacOS/OMBUsageMonitor"
strip -x "$OMB_APP_BUNDLE/Contents/MacOS/OMBUsageMonitor"
chmod +x "$OMB_APP_BUNDLE/Contents/MacOS/OMBUsageMonitor"

cat > "$OMB_APP_BUNDLE/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>zh_CN</string>
  <key>CFBundleExecutable</key>
  <string>OMBUsageMonitor</string>
  <key>CFBundleIdentifier</key>
  <string>com.joshlabs.omb-usage-monitor</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>OMB 消耗监控</string>
  <key>CFBundleDisplayName</key>
  <string>JOSH群聊消耗监控</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>${OMB_VER}</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>LSUIElement</key>
  <true/>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>JoshBoxSupportsUnregisterLoginItem</key>
  <true/>
</dict>
</plist>
EOF

sign_app_bundle "$OMB_APP_BUNDLE"

echo "==> [2/6] 切包并签名内置离线功能模块清单..."
JOSHBOX_SKIP_HOST_HASH=1 "$ROOT_DIR/Scripts/package_modules.sh" "https://joshlabs.app/joshbox" "$VER"

echo "==> [3/6] 编译纯原生零 WebKit 主壳 (-Osize + dead_strip)..."
swift build -c release --product JoshBox -Xswiftc -Osize -Xlinker -dead_strip

BIN_PATH="$(swift build -c release --show-bin-path)/JoshBox"
if [[ ! -f "$BIN_PATH" ]]; then
  echo "错误：未找到编译产物 $BIN_PATH" >&2
  exit 1
fi

echo "==> [4/6] 组装极轻 JoshBox.app（剥离冗余符号表 + 内置免装原语）..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources/BuiltinModules"
cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/JoshBox"
strip -x "$APP_BUNDLE/Contents/MacOS/JoshBox"
chmod +x "$APP_BUNDLE/Contents/MacOS/JoshBox"

# 生成轻量压缩图标（仅保留现代 Retina 关键槽位，较原 1.3MB 缩减 80%+）
TMP_ICON_DIR="$(mktemp -d "${TMPDIR:-/tmp}/joshbox-icon.XXXXXX")"
trap 'rm -rf "$TMP_ICON_DIR"' EXIT
BASE_PNG="$TMP_ICON_DIR/icon_1024.png"
ICONSET="$TMP_ICON_DIR/AppIcon.iconset"
mkdir -p "$ICONSET"
swift "$ROOT_DIR/Scripts/generate_icon.swift" "$BASE_PNG"
for sz in 16 32 128 256; do
  sips -z $sz $sz "$BASE_PNG" --out "$ICONSET/icon_${sz}x_${sz}.png" >/dev/null 2>&1 || true
  sips -z $sz $sz "$BASE_PNG" --out "$ICONSET/icon_${sz}x${sz}.png" >/dev/null
  sz2=$((sz * 2))
  sips -z $sz2 $sz2 "$BASE_PNG" --out "$ICONSET/icon_${sz}x${sz}@2x.png" >/dev/null
done
rm -f "$ICONSET"/icon_*x_*.png
iconutil -c icns "$ICONSET" -o "$APP_BUNDLE/Contents/Resources/AppIcon.icns"

# 嵌入离线秒开目录快照、软件清单与 3 个免安装内置指令模块
cp -f "$ROOT_DIR/dist/catalog.json" "$APP_BUNDLE/Contents/Resources/bundled_catalog.json"
# 推荐应用清单正本在 Sources/JoshBox/apps-mac.json（2026-12-11 JOSHUA 定），dist 只放副本
mkdir -p "$ROOT_DIR/dist"
cp -f "$ROOT_DIR/Sources/JoshBox/apps-mac.json" "$ROOT_DIR/dist/apps-mac.json"
cp -f "$ROOT_DIR/Sources/JoshBox/apps-mac.json" "$APP_BUNDLE/Contents/Resources/apps-mac.json"
for mod in keep-awake build-cleaner disk-cleaner; do
  cp -R "$ROOT_DIR/Modules/$mod" "$APP_BUNDLE/Contents/Resources/BuiltinModules/$mod"
  chmod +x "$APP_BUNDLE/Contents/Resources/BuiltinModules/$mod"/*.sh 2>/dev/null || true
done

cat > "$APP_BUNDLE/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>zh_CN</string>
  <key>CFBundleExecutable</key>
  <string>JoshBox</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleIdentifier</key>
  <string>com.joshlabs.joshbox</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>JoshBox</string>
  <key>CFBundleDisplayName</key>
  <string>JoshBox</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>${VER}</string>
  <key>CFBundleVersion</key>
  <string>3</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
</dict>
</plist>
EOF

sign_app_bundle "$APP_BUNDLE"

echo "==> [5/6] 打包静默自更新归档并重签在线目录哈希..."
rm -f "$BUILD_DIR/JoshBox-macOS.app.zip"
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$BUILD_DIR/JoshBox-macOS.app.zip"
"$ROOT_DIR/Scripts/package_modules.sh" "https://joshlabs.app/joshbox" "$VER"

echo "==> [6/6] 校验产物体积并执行临时文件收尾清理..."
BIN_SIZE="$(ls -lh "$APP_BUNDLE/Contents/MacOS/JoshBox" | awk '{print $5}')"
ICON_SIZE="$(ls -lh "$APP_BUNDLE/Contents/Resources/AppIcon.icns" | awk '{print $5}')"
APP_SIZE="$(du -sh "$APP_BUNDLE" | cut -f1)"
ZIP_SIZE="$(du -sh "$BUILD_DIR/JoshBox-macOS.app.zip" | cut -f1)"
OMB_APP_SIZE="$(du -sh "$OMB_APP_BUNDLE" | cut -f1)"
if command -v node >/dev/null 2>&1 && [[ -f "$ROOT_DIR/Scripts/clean-temp.mjs" ]]; then
  node "$ROOT_DIR/Scripts/clean-temp.mjs"
fi
echo "==> 构建完成：$APP_BUNDLE（总包体：${APP_SIZE} | 自更新包：${ZIP_SIZE} | 二进制：${BIN_SIZE} | 图标：${ICON_SIZE}）"
echo "==> 子应用完成：$OMB_APP_BUNDLE（总包体：${OMB_APP_SIZE}）"
