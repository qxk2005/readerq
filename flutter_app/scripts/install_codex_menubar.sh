#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FLUTTER_APP_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
RUST_DIR="${FLUTTER_APP_DIR}/rust"
MENUBAR_DIR="${FLUTTER_APP_DIR}/macos_codex_menubar"
ICONSET_SRC="${FLUTTER_APP_DIR}/macos/Runner/Assets.xcassets/AppIcon.appiconset"
BUILD_ROOT="${FLUTTER_APP_DIR}/build/macos_codex_menubar"
APP_NAME="ReaderQ Codex.app"
APP_BUNDLE="${BUILD_ROOT}/${APP_NAME}"
INSTALL_TARGET="/Applications/${APP_NAME}"
LAUNCH_AGENT_LABEL="ai.qiuyang.readerq.codex"
LAUNCH_AGENT_PLIST="${HOME}/Library/LaunchAgents/${LAUNCH_AGENT_LABEL}.plist"
BUILD_ONLY=false

for arg in "$@"; do
  case "$arg" in
    --build-only)
      BUILD_ONLY=true
      ;;
    --help|-h)
      echo "用法: $0 [--build-only]"
      exit 0
      ;;
    *)
      echo "未知参数: $arg" >&2
      exit 1
      ;;
  esac
done

export PATH="/Users/niuzhidao/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:${PATH}"

VERSION="$(sed -n 's/^version:[[:space:]]*\([0-9.]*\)+.*/\1/p' "${FLUTTER_APP_DIR}/pubspec.yaml" | head -n 1)"
BUILD_NUM="$(sed -n 's/^version:[[:space:]]*[0-9.]*+\([0-9]*\).*/\1/p' "${FLUTTER_APP_DIR}/pubspec.yaml" | head -n 1)"
VERSION="${VERSION:-2.0.6}"
BUILD_NUM="${BUILD_NUM:-1}"

echo "==> [1/4] 编译 Rust 无界面守护二进制 readerq_codex_daemon..."
(
  cd "${RUST_DIR}"
  cargo build --release --bin readerq_codex_daemon
)
DAEMON_BIN="${RUST_DIR}/target/release/readerq_codex_daemon"
if [[ ! -x "${DAEMON_BIN}" ]]; then
  echo "错误: 未找到编译产物 ${DAEMON_BIN}" >&2
  exit 1
fi

echo "==> [2/4] 编译原生 Swift 菜单栏宿主 ReaderQCodex..."
rm -rf "${APP_BUNDLE}"
mkdir -p "${APP_BUNDLE}/Contents/MacOS" "${APP_BUNDLE}/Contents/Resources"

swiftc -O \
  -target arm64-apple-macos14.0 \
  -framework AppKit \
  -framework Foundation \
  -framework Network \
  -o "${APP_BUNDLE}/Contents/MacOS/ReaderQCodex" \
  "${MENUBAR_DIR}/Sources/main.swift"

cp "${DAEMON_BIN}" "${APP_BUNDLE}/Contents/MacOS/readerq-codex-daemon"
chmod +x "${APP_BUNDLE}/Contents/MacOS/ReaderQCodex" "${APP_BUNDLE}/Contents/MacOS/readerq-codex-daemon"

echo "==> [3/4] 组装 Info.plist、图标并执行本地 ad-hoc 签名..."
sed -e "s/__VERSION__/${VERSION}/g" -e "s/__BUILD__/${BUILD_NUM}/g" \
  "${MENUBAR_DIR}/Info.plist.template" > "${APP_BUNDLE}/Contents/Info.plist"

if [[ -d "${ICONSET_SRC}" ]]; then
  ICONSET_TMP="${BUILD_ROOT}/AppIcon.iconset"
  rm -rf "${ICONSET_TMP}"
  mkdir -p "${ICONSET_TMP}"
  cp "${ICONSET_SRC}/app_icon_16.png" "${ICONSET_TMP}/icon_16x16.png"
  cp "${ICONSET_SRC}/app_icon_32.png" "${ICONSET_TMP}/icon_16x16@2x.png"
  cp "${ICONSET_SRC}/app_icon_32.png" "${ICONSET_TMP}/icon_32x32.png"
  cp "${ICONSET_SRC}/app_icon_64.png" "${ICONSET_TMP}/icon_32x32@2x.png"
  cp "${ICONSET_SRC}/app_icon_128.png" "${ICONSET_TMP}/icon_128x128.png"
  cp "${ICONSET_SRC}/app_icon_256.png" "${ICONSET_TMP}/icon_128x128@2x.png"
  cp "${ICONSET_SRC}/app_icon_256.png" "${ICONSET_TMP}/icon_256x256.png"
  cp "${ICONSET_SRC}/app_icon_512.png" "${ICONSET_TMP}/icon_256x256@2x.png"
  cp "${ICONSET_SRC}/app_icon_512.png" "${ICONSET_TMP}/icon_512x512.png"
  cp "${ICONSET_SRC}/app_icon_1024.png" "${ICONSET_TMP}/icon_512x512@2x.png"
  iconutil -c icns "${ICONSET_TMP}" -o "${APP_BUNDLE}/Contents/Resources/AppIcon.icns"
  rm -rf "${ICONSET_TMP}"
fi

codesign --force --deep --sign - "${APP_BUNDLE}"
echo "打包完成: ${APP_BUNDLE}"

if [[ "${BUILD_ONLY}" == "true" ]]; then
  exit 0
fi

echo "==> [4/4] 安装到 ${INSTALL_TARGET} 并注册 LaunchAgent 开机自启..."
USER_UID="$(id -u)"
launchctl bootout "gui/${USER_UID}/${LAUNCH_AGENT_LABEL}" >/dev/null 2>&1 || true
pkill -f "ReaderQ Codex.app/Contents/MacOS/ReaderQCodex" >/dev/null 2>&1 || true
pkill -f "ReaderQ Codex.app/Contents/MacOS/readerq-codex-daemon" >/dev/null 2>&1 || true
sleep 0.6

rm -rf "${INSTALL_TARGET}"
cp -R "${APP_BUNDLE}" "${INSTALL_TARGET}"

mkdir -p "${HOME}/Library/LaunchAgents"
cat > "${LAUNCH_AGENT_PLIST}" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>KeepAlive</key>
	<false/>
	<key>Label</key>
	<string>${LAUNCH_AGENT_LABEL}</string>
	<key>ProcessType</key>
	<string>Interactive</string>
	<key>ProgramArguments</key>
	<array>
		<string>${INSTALL_TARGET}/Contents/MacOS/ReaderQCodex</string>
	</array>
	<key>RunAtLoad</key>
	<true/>
</dict>
</plist>
PLIST

launchctl bootstrap "gui/${USER_UID}" "${LAUNCH_AGENT_PLIST}"
echo "LaunchAgent 已注册并拉起: ${LAUNCH_AGENT_PLIST}"

echo "==> 等待本地网关就绪并验证状态..."
READY=false
for i in $(seq 1 20); do
  if curl --noproxy '*' -sf "http://127.0.0.1:17890/v1/daemon/status" >/tmp/readerq_daemon_status.json 2>/dev/null; then
    READY=true
    break
  fi
  sleep 0.5
done

if [[ "${READY}" == "true" ]]; then
  echo "✅ ReaderQ Codex 菜单栏伴侣已启动并上线:"
  cat /tmp/readerq_daemon_status.json
  echo ""
  rm -f /tmp/readerq_daemon_status.json
else
  echo "⚠️ 暂未从 127.0.0.1:17890 读取到状态（请检查 ~/Library/Logs/ReaderQCodex/daemon.log 或自定义端口）。" >&2
  exit 1
fi
