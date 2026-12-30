#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# ReaderQ iOS TestFlight 一键编译、合规巡检与上传脚本
#
# 特性：
#   - 编译 Rust Core (aarch64-apple-ios) + Flutter Release AOT + Widget 扩展
#   - 默认自动递增 flutter_app/pubspec.yaml 中的 Build 号（绝不触碰 Git Tag）
#   - 自动巡检双 Target 版本一致性、加密豁免、隐私清单、权限文案、arm64 架构与 dSYM
#   - 优先使用 App Store Connect API Key (.p8) 全自动 Cloud Signing 并上传 TestFlight
#   - 未配置 API Key 时自动回退到本机 Xcode 登录账号，或支持打开 Xcode Organizer 上传
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
FLUTTER_APP_DIR="$(cd "$SCRIPT_DIR/.." && pwd -P)"
IOS_DIR="$FLUTTER_APP_DIR/ios"
PUBSPEC_PATH="$FLUTTER_APP_DIR/pubspec.yaml"
EXPORT_PLIST="$IOS_DIR/ExportOptions-TestFlight.plist"
ENV_LOCAL="$FLUTTER_APP_DIR/.env.testflight.local"

MODE="upload"          # upload | archive-only | export-ipa | open-organizer
BUMP_MODE="auto"       # auto | yes | no
CUSTOM_BUILD_NUMBER=""
SKIP_POD_CHECK="false"
ENABLE_CARPLAY="true"

usage() {
  cat <<'EOF'
用法:
  ./flutter_app/scripts/ios_testflight.sh [选项]

选项:
  --archive-only           仅执行 Release 真机归档与合规巡检，不上传（默认不递增 Build 号）
  --export-ipa             仅导出本地已签名 .ipa 文件，不上传到 TestFlight
  --open-organizer         归档完成后打开 Xcode Organizer 手动点击 Distribute 上传
  --bump                   强制递增 pubspec.yaml 中的 Build 号（+1）
  --no-bump                跳过 Build 号自增（适合上传重试）
  --build-number <N>       显式指定本次 Build 号（纯数字，例如 20010）
  --enable-carplay         启用 CarPlay Entitlement 与 Scene Manifest（默认已开启）
  --disable-carplay        临时禁用 CarPlay Entitlement 与 Scene Manifest
  --skip-pod-check         跳过 CocoaPods 目录存在性检查
  -h, --help               显示本帮助信息

示例:
  # 日常更新并一键上传 TestFlight（自动递增 Build 号 + 编译 + 巡检 + 上传）
  ./flutter_app/scripts/ios_testflight.sh

  # 本地验证归档与合规性（不改版本号、不上传）
  ./flutter_app/scripts/ios_testflight.sh --archive-only

  # 上次上传失败，使用同一 Build 号重试
  ./flutter_app/scripts/ios_testflight.sh --no-bump
EOF
}

log_step() {
  printf '\n\033[1;34m==>\033[0m \033[1m%s\033[0m\n' "$1"
}

log_ok() {
  printf '  \033[0;32m✓\033[0m %s\n' "$1"
}

log_warn() {
  printf '  \033[0;33m!\033[0m %s\n' "$1"
}

log_err() {
  printf '  \033[0;31m✗\033[0m %s\n' "$1" >&2
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --archive-only)
      MODE="archive-only"
      shift
      ;;
    --export-ipa)
      MODE="export-ipa"
      shift
      ;;
    --open-organizer)
      MODE="open-organizer"
      shift
      ;;
    --bump)
      BUMP_MODE="yes"
      shift
      ;;
    --no-bump)
      BUMP_MODE="no"
      shift
      ;;
    --build-number)
      if [[ $# -lt 2 ]]; then
        log_err "--build-number 需要提供数字参数"
        exit 1
      fi
      CUSTOM_BUILD_NUMBER="$2"
      shift 2
      ;;
    --skip-pod-check)
      SKIP_POD_CHECK="true"
      shift
      ;;
    --enable-carplay)
      ENABLE_CARPLAY="true"
      shift
      ;;
    --disable-carplay)
      ENABLE_CARPLAY="false"
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      log_err "未知选项: $1"
      usage
      exit 1
      ;;
  esac
done

if [[ -n "$CUSTOM_BUILD_NUMBER" ]] && ! [[ "$CUSTOM_BUILD_NUMBER" =~ ^[0-9]+$ ]]; then
  log_err "--build-number 必须是纯数字，当前传入: $CUSTOM_BUILD_NUMBER"
  exit 1
fi

# 1. 环境预检
log_step "1/6 检查本机编译环境 (Flutter / Rust / Xcode)"

export PATH="$HOME/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"

FLUTTER_BIN="${FLUTTER_BIN:-}"
if [[ -z "$FLUTTER_BIN" ]]; then
  if [[ -x "/Users/niuzhidao/development/flutter_3.27.4/bin/flutter" ]]; then
    FLUTTER_BIN="/Users/niuzhidao/development/flutter_3.27.4/bin/flutter"
  elif command -v flutter >/dev/null 2>&1; then
    FLUTTER_BIN="$(command -v flutter)"
  else
    log_err "未找到 flutter 命令，请设置 FLUTTER_BIN 环境变量或将 Flutter 加入 PATH。"
    exit 1
  fi
fi
log_ok "Flutter: $FLUTTER_BIN"

for tool in xcodebuild plutil lipo cargo rustup; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    log_err "缺少必需工具: $tool"
    exit 1
  fi
done
log_ok "Xcode: $(xcodebuild -version | tr '\n' ' ')"
log_ok "Cargo: $(cargo --version)"

if [[ "$(rustup target list --installed | grep -cx "aarch64-apple-ios" || true)" -eq 0 ]]; then
  log_err "Rust 尚未安装 iOS 真机目标 aarch64-apple-ios，请先执行: rustup target add aarch64-apple-ios"
  exit 1
fi
log_ok "Rust target aarch64-apple-ios 已就绪"

# 加载本机 App Store Connect API Key 配置（若存在）
USE_ASC_API_KEY="false"
ASC_KEY_ID="${ASC_KEY_ID:-}"
ASC_ISSUER_ID="${ASC_ISSUER_ID:-}"
ASC_KEY_PATH="${ASC_KEY_PATH:-}"

if [[ -f "$ENV_LOCAL" ]]; then
  # shellcheck disable=SC1090
  source "$ENV_LOCAL"
fi

if [[ "${ENABLE_CARPLAY_ENTITLEMENT:-}" == "false" || "${ENABLE_CARPLAY_ENTITLEMENT:-}" == "0" ]]; then
  ENABLE_CARPLAY="false"
elif [[ "${ENABLE_CARPLAY_ENTITLEMENT:-}" == "true" || "${ENABLE_CARPLAY_ENTITLEMENT:-}" == "1" ]]; then
  ENABLE_CARPLAY="true"
fi
if [[ "$ENABLE_CARPLAY" == "true" ]]; then
  log_ok "已启用 CarPlay Audio Entitlement 与 Scene Manifest（默认开启）"
else
  log_ok "已按参数临时关闭 CarPlay Entitlement 与 Scene Manifest"
fi

if [[ -n "$ASC_KEY_PATH" ]]; then
  ASC_KEY_PATH="${ASC_KEY_PATH/#\~/$HOME}"
fi

if [[ -n "$ASC_KEY_ID" || -n "$ASC_ISSUER_ID" || -n "$ASC_KEY_PATH" ]]; then
  if [[ -z "$ASC_KEY_ID" || -z "$ASC_ISSUER_ID" || -z "$ASC_KEY_PATH" ]]; then
    log_err "检测到不完整的 API Key 配置：请确保 ASC_KEY_ID、ASC_ISSUER_ID、ASC_KEY_PATH 均已填写（参考 flutter_app/.env.testflight.example）"
    exit 1
  fi
  if [[ ! -f "$ASC_KEY_PATH" ]]; then
    log_err "找不到 .p8 私钥文件: $ASC_KEY_PATH"
    exit 1
  fi
  USE_ASC_API_KEY="true"
  log_ok "已启用 App Store Connect API Key 自动签名与上传 (Key ID: $ASC_KEY_ID)"
else
  log_warn "未检测到 ${ENV_LOCAL}，将使用本机 Xcode 登录账号会话（或可按文档配置 .p8 免弹窗上传）"
fi

# 2. 解析与更新版本号 / Build 号
log_step "2/6 解析版本号与 Build 号"

CURRENT_VERSION_LINE="$(grep -E '^version:[[:space:]]+' "$PUBSPEC_PATH" | head -n 1 || true)"
if [[ -z "$CURRENT_VERSION_LINE" ]]; then
  log_err "无法从 $PUBSPEC_PATH 读取 version 字段"
  exit 1
fi

RAW_VERSION="$(echo "$CURRENT_VERSION_LINE" | awk '{print $2}')"
BUILD_NAME="${RAW_VERSION%%+*}"
CURRENT_BUILD_NUMBER="${RAW_VERSION#*+}"
if [[ "$CURRENT_BUILD_NUMBER" == "$RAW_VERSION" ]] || ! [[ "$CURRENT_BUILD_NUMBER" =~ ^[0-9]+$ ]]; then
  log_err "pubspec.yaml 中的 version 格式不符合 x.y.z+N: $RAW_VERSION"
  exit 1
fi

SHOULD_BUMP="false"
if [[ "$BUMP_MODE" == "yes" ]]; then
  SHOULD_BUMP="true"
elif [[ "$BUMP_MODE" == "auto" && "$MODE" != "archive-only" ]]; then
  SHOULD_BUMP="true"
fi

TARGET_BUILD_NUMBER="$CURRENT_BUILD_NUMBER"
UPDATED_PUBSPEC="false"

if [[ -n "$CUSTOM_BUILD_NUMBER" ]]; then
  TARGET_BUILD_NUMBER="$CUSTOM_BUILD_NUMBER"
  if [[ "$BUMP_MODE" != "no" && "$TARGET_BUILD_NUMBER" != "$CURRENT_BUILD_NUMBER" ]]; then
    perl -0pi -e "s/^version:\s+\Q${RAW_VERSION}\E/version: ${BUILD_NAME}+${TARGET_BUILD_NUMBER}/m" "$PUBSPEC_PATH"
    UPDATED_PUBSPEC="true"
  fi
elif [[ "$SHOULD_BUMP" == "true" ]]; then
  TARGET_BUILD_NUMBER="$((CURRENT_BUILD_NUMBER + 1))"
  perl -0pi -e "s/^version:\s+\Q${RAW_VERSION}\E/version: ${BUILD_NAME}+${TARGET_BUILD_NUMBER}/m" "$PUBSPEC_PATH"
  UPDATED_PUBSPEC="true"
fi

if [[ "$UPDATED_PUBSPEC" == "true" ]]; then
  log_ok "已递增 pubspec.yaml Build 号: ${BUILD_NAME}+${CURRENT_BUILD_NUMBER} -> ${BUILD_NAME}+${TARGET_BUILD_NUMBER}"
else
  log_ok "使用当前版本: ${BUILD_NAME}+${TARGET_BUILD_NUMBER}（未修改 pubspec.yaml）"
fi

# 3. 同步 Flutter 依赖、Release xcconfig 与 CocoaPods
log_step "3/6 同步 Flutter Release 配置与 CocoaPods"

cd "$FLUTTER_APP_DIR"
"$FLUTTER_BIN" pub get
"$FLUTTER_BIN" build ios --release --config-only \
  --build-name="$BUILD_NAME" \
  --build-number="$TARGET_BUILD_NUMBER"

if [[ "$SKIP_POD_CHECK" != "true" ]]; then
  if [[ ! -d "$IOS_DIR/Pods" || ! -f "$IOS_DIR/Pods/Manifest.lock" ]] || ! cmp -s "$IOS_DIR/Podfile.lock" "$IOS_DIR/Pods/Manifest.lock" || [[ "$FLUTTER_APP_DIR/packages/readerq_ffi/ios/readerq_ffi.podspec" -nt "$IOS_DIR/Pods/Manifest.lock" ]]; then
    log_warn "检测到 CocoaPods 需要同步，正在运行 pod install..."
    (cd "$IOS_DIR" && pod install)
  else
    log_ok "CocoaPods 沙盒与 Podfile.lock 已同步"
  fi
fi

# 4. 执行真机 Release Archive（自动触发 Rust aarch64-apple-ios + Flutter AOT + Widget 扩展编译）
log_step "4/6 执行 Xcode 真机 Release Archive (Runner + ReaderQNewspaperWidget)"

OUTPUT_ROOT="$FLUTTER_APP_DIR/build/ios/testflight"
TIMESTAMP="$(date +%Y%m%d_%H%M%S)"
ARCHIVE_PATH="$OUTPUT_ROOT/ReaderQ-${BUILD_NAME}-${TARGET_BUILD_NUMBER}-${TIMESTAMP}.xcarchive"
mkdir -p "$OUTPUT_ROOT"

XCODE_AUTH_ARGS=()
if [[ "$USE_ASC_API_KEY" == "true" ]]; then
  XCODE_AUTH_ARGS+=(
    -allowProvisioningUpdates
    -authenticationKeyPath "$ASC_KEY_PATH"
    -authenticationKeyID "$ASC_KEY_ID"
    -authenticationKeyIssuerID "$ASC_ISSUER_ID"
  )
else
  XCODE_AUTH_ARGS+=(-allowProvisioningUpdates)
fi

ARCHIVE_LOG="$OUTPUT_ROOT/archive-${TIMESTAMP}.log"
log_ok "归档输出路径: $ARCHIVE_PATH"
log_ok "构建日志路径: $ARCHIVE_LOG"

CARPLAY_BUILD_ARGS=()
if [[ "$ENABLE_CARPLAY" == "true" ]]; then
  # Runner/Runner.entitlements 已默认包含 com.apple.developer.carplay-audio；
  # 不要在此覆写全局 CODE_SIGN_ENTITLEMENTS，以免误覆盖 ReaderQNewspaperWidget 扩展的 entitlements。
  CARPLAY_BUILD_ARGS+=(
    READERQ_ENABLE_CARPLAY=1
  )
else
  CARPLAY_BUILD_ARGS+=(
    READERQ_ENABLE_CARPLAY=0
  )
fi

set +e
xcodebuild \
  -workspace "$IOS_DIR/Runner.xcworkspace" \
  -scheme Runner \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -archivePath "$ARCHIVE_PATH" \
  "${XCODE_AUTH_ARGS[@]}" \
  "${CARPLAY_BUILD_ARGS[@]}" \
  archive 2>&1 | tee "$ARCHIVE_LOG" | grep -E "Archive Succeeded|error:|warning:.*Provisioning|Building|Signing|Compiling|Linking|Build ReaderQ Rust Core|CarPlay|\*\* ARCHIVE" || true
ARCHIVE_EXIT="${PIPESTATUS[0]}"
set -e

if [[ "$ARCHIVE_EXIT" -ne 0 ]] || [[ ! -d "$ARCHIVE_PATH" ]]; then
  log_err "Xcode Archive 失败 (exit=${ARCHIVE_EXIT})，请查看完整日志: ${ARCHIVE_LOG}"
  if [[ "$UPDATED_PUBSPEC" == "true" ]]; then
    log_warn "提示：本次已将 Build 号更新为 ${TARGET_BUILD_NUMBER}，修复后重试请加 --no-bump 避免跳号。"
  fi
  exit "$ARCHIVE_EXIT"
fi
log_ok "Xcode Archive 成功生成！"

# 5. 内置归档合规自动巡检
log_step "5/6 执行 TestFlight 归档合规自动巡检"

APP_DIR="$ARCHIVE_PATH/Products/Applications/Runner.app"
APP_PLIST="$APP_DIR/Info.plist"
WIDGET_DIR="$APP_DIR/PlugIns/ReaderQNewspaperWidgetExtension.appex"
WIDGET_PLIST="$WIDGET_DIR/Info.plist"
DSYM_DIR="$ARCHIVE_PATH/dSYMs/Runner.app.dSYM"

plist_read() {
  /usr/libexec/PlistBuddy -c "Print :$2" "$1" 2>/dev/null || echo ""
}

if [[ ! -f "$APP_PLIST" ]]; then
  log_err "归档中缺少主应用 Info.plist: $APP_PLIST"
  exit 1
fi

APP_BUNDLE_ID="$(plist_read "$APP_PLIST" "CFBundleIdentifier")"
APP_SHORT_VER="$(plist_read "$APP_PLIST" "CFBundleShortVersionString")"
APP_BUILD_VER="$(plist_read "$APP_PLIST" "CFBundleVersion")"
EXEMPT_ENC="$(plist_read "$APP_PLIST" "ITSAppUsesNonExemptEncryption")"

if [[ "$APP_BUNDLE_ID" != "ai.qiuyang.readerq" ]]; then
  log_err "主应用 Bundle ID 异常: ${APP_BUNDLE_ID}（预期 ai.qiuyang.readerq）"
  exit 1
fi
if [[ "$APP_SHORT_VER" != "$BUILD_NAME" || "$APP_BUILD_VER" != "$TARGET_BUILD_NUMBER" ]]; then
  log_err "主应用版本号不匹配: ${APP_SHORT_VER}+${APP_BUILD_VER}（预期 ${BUILD_NAME}+${TARGET_BUILD_NUMBER}）"
  exit 1
fi
log_ok "主应用标识与版本正确: $APP_BUNDLE_ID (${APP_SHORT_VER} build ${APP_BUILD_VER})"

if [[ ! -f "$WIDGET_PLIST" ]]; then
  log_err "归档中缺少小组件扩展: $WIDGET_PLIST"
  exit 1
fi

WIDGET_BUNDLE_ID="$(plist_read "$WIDGET_PLIST" "CFBundleIdentifier")"
WIDGET_SHORT_VER="$(plist_read "$WIDGET_PLIST" "CFBundleShortVersionString")"
WIDGET_BUILD_VER="$(plist_read "$WIDGET_PLIST" "CFBundleVersion")"

if [[ "$WIDGET_BUNDLE_ID" != "ai.qiuyang.readerq.NewspaperWidget" ]]; then
  log_err "小组件 Bundle ID 异常: $WIDGET_BUNDLE_ID"
  exit 1
fi
if [[ "$WIDGET_SHORT_VER" != "$APP_SHORT_VER" || "$WIDGET_BUILD_VER" != "$APP_BUILD_VER" ]]; then
  log_err "小组件版本号与主应用不一致: ${WIDGET_SHORT_VER}+${WIDGET_BUILD_VER} != ${APP_SHORT_VER}+${APP_BUILD_VER}"
  exit 1
fi
log_ok "小组件扩展与主应用版本严格一致: $WIDGET_BUNDLE_ID (${WIDGET_SHORT_VER} build ${WIDGET_BUILD_VER})"

if [[ "$EXEMPT_ENC" != "false" ]]; then
  log_err "ITSAppUsesNonExemptEncryption 未设为 false（当前: '$EXEMPT_ENC'）"
  exit 1
fi
log_ok "出口合规豁免已声明 (ITSAppUsesNonExemptEncryption = false)"

for key in NSLocalNetworkUsageDescription NSPhotoLibraryAddUsageDescription NSPhotoLibraryUsageDescription NSCameraUsageDescription NSAppleMusicUsageDescription NSMicrophoneUsageDescription; do
  val="$(plist_read "$APP_PLIST" "$key")"
  if [[ -z "$val" ]]; then
    log_err "Info.plist 缺少必需权限描述: $key"
    exit 1
  fi
done
log_ok "隐私权限用途描述完整（避免 ITMS-90683 拒收）"

if [[ ! -f "$APP_DIR/PrivacyInfo.xcprivacy" ]]; then
  log_err "Runner.app 缺少 PrivacyInfo.xcprivacy 隐私清单"
  exit 1
fi
plutil -lint "$APP_DIR/PrivacyInfo.xcprivacy" >/dev/null
log_ok "PrivacyInfo.xcprivacy 已打入主应用并校验合法"

RUNNER_ARCHS="$(lipo -archs "$APP_DIR/Runner")"
if [[ "$RUNNER_ARCHS" != "arm64" ]]; then
  log_err "Runner 二进制架构异常: '$RUNNER_ARCHS'（真机上传必须为纯 arm64）"
  exit 1
fi
log_ok "Runner 二进制架构纯净: $RUNNER_ARCHS"

FFI_BIN="$APP_DIR/Frameworks/readerq_ffi.framework/readerq_ffi"
if [[ -f "$FFI_BIN" ]]; then
  FFI_ARCHS="$(lipo -archs "$FFI_BIN")"
  if [[ "$FFI_ARCHS" != "arm64" ]]; then
    log_err "readerq_ffi.framework 架构异常: '$FFI_ARCHS'（真机上传必须为纯 arm64）"
    exit 1
  fi
  FFI_SYM_COUNT="$((nm -gU "$FFI_BIN" 2>/dev/null || true) | grep -c "readerq_" || true)"
  if [[ "${FFI_SYM_COUNT:-0}" -le 0 ]]; then
    log_err "readerq_ffi.framework 中未检测到 Rust Core (readerq_*) 导出符号！"
    exit 1
  fi
  log_ok "Rust Core FFI 动态库就绪且架构纯净: readerq_ffi.framework (${FFI_ARCHS}, ${FFI_SYM_COUNT} 个符号)"
else
  RUNNER_SYM_COUNT="$((nm -gU "$APP_DIR/Runner" 2>/dev/null || true) | grep -c "readerq_" || true)"
  if [[ "${RUNNER_SYM_COUNT:-0}" -le 0 ]]; then
    log_err "未在 Runner 或 readerq_ffi.framework 中检测到 Rust Core (readerq_*) 导出符号！"
    exit 1
  fi
  log_ok "Rust Core FFI 符号已静态链接进 Runner (${RUNNER_SYM_COUNT} 个符号)"
fi

if [[ ! -d "$DSYM_DIR" ]]; then
  log_err "缺少主应用 dSYM 符号表目录: $DSYM_DIR"
  exit 1
fi
log_ok "dSYM 符号表已就绪"

CARPLAY_SCENE_CHECK="$(plist_read "$APP_PLIST" "UIApplicationSceneManifest:UISceneConfigurations:CPTemplateApplicationSceneSessionRoleApplication:0:UISceneDelegateClassName")"
if [[ "$ENABLE_CARPLAY" == "true" ]]; then
  if [[ "$CARPLAY_SCENE_CHECK" != "CarPlaySceneDelegate" ]]; then
    log_err "已启用 CarPlay，但 Info.plist 缺少 CarPlaySceneDelegate 配置（当前: '$CARPLAY_SCENE_CHECK'）"
    exit 1
  fi
  if ! codesign -d --entitlements :- "$APP_DIR" 2>/dev/null | grep -q "com.apple.developer.carplay-audio"; then
    log_err "已启用 CarPlay，但签名 entitlements 中未检测到 com.apple.developer.carplay-audio"
    exit 1
  fi
  log_ok "CarPlay Scene Manifest 与 com.apple.developer.carplay-audio Entitlement 巡检通过"
else
  if [[ -n "$CARPLAY_SCENE_CHECK" ]]; then
    log_err "未启用 CarPlay，但 Info.plist 仍包含 CPTemplateApplicationSceneSessionRoleApplication（可能导致 ITMS 拒收）"
    exit 1
  fi
  log_ok "Info.plist 未注入 CarPlay Scene Manifest（符合未获批前 TestFlight 安全策略）"
fi

# 6. 后续分发动作
case "$MODE" in
  archive-only)
    log_step "6/6 本地归档验收完成（未上传）"
    log_ok "Archive 产物: $ARCHIVE_PATH"
    log_ok "如需通过 Xcode Organizer 手动上传，可运行: open \"$ARCHIVE_PATH\""
    log_ok "如需一键命令行上传，请直接运行: ./flutter_app/scripts/ios_testflight.sh"
    ;;

  open-organizer)
    log_step "6/6 打开 Xcode Organizer 进行分发上传"
    open "$ARCHIVE_PATH"
    log_ok "已在 Xcode Organizer 打开归档，点击 Distribute App -> TestFlight & App Store 即可上传。"
    ;;

  export-ipa)
    log_step "6/6 导出本地已签名 IPA（不上传）"
    IPA_EXPORT_DIR="$OUTPUT_ROOT/ipa-${BUILD_NAME}-${TARGET_BUILD_NUMBER}-${TIMESTAMP}"
    TMP_EXPORT_PLIST="$OUTPUT_ROOT/ExportOptions-ExportOnly-${TIMESTAMP}.plist"
    cp "$EXPORT_PLIST" "$TMP_EXPORT_PLIST"
    /usr/libexec/PlistBuddy -c "Set :destination export" "$TMP_EXPORT_PLIST"
    mkdir -p "$IPA_EXPORT_DIR"

    EXPORT_LOG="$OUTPUT_ROOT/export-ipa-${TIMESTAMP}.log"
    xcodebuild -exportArchive \
      -archivePath "$ARCHIVE_PATH" \
      -exportOptionsPlist "$TMP_EXPORT_PLIST" \
      -exportPath "$IPA_EXPORT_DIR" \
      "${XCODE_AUTH_ARGS[@]}" 2>&1 | tee "$EXPORT_LOG"

    log_ok "IPA 导出完成: $IPA_EXPORT_DIR"
    ;;

  upload)
    log_step "6/6 自动签名并上传至 App Store Connect / TestFlight"
    UPLOAD_EXPORT_DIR="$OUTPUT_ROOT/upload-${BUILD_NAME}-${TARGET_BUILD_NUMBER}-${TIMESTAMP}"
    UPLOAD_LOG="$OUTPUT_ROOT/upload-${TIMESTAMP}.log"
    mkdir -p "$UPLOAD_EXPORT_DIR"

    set +e
    xcodebuild -exportArchive \
      -archivePath "$ARCHIVE_PATH" \
      -exportOptionsPlist "$EXPORT_PLIST" \
      -exportPath "$UPLOAD_EXPORT_DIR" \
      "${XCODE_AUTH_ARGS[@]}" 2>&1 | tee "$UPLOAD_LOG"
    UPLOAD_EXIT="${PIPESTATUS[0]}"
    set -e

    if [[ "$UPLOAD_EXIT" -ne 0 ]]; then
      log_err "上传失败 (exit=${UPLOAD_EXIT})，详细日志见: ${UPLOAD_LOG}"
      echo ""
      echo "常见排查建议："
      echo "  1. 确认已在 App Store Connect 创建了 Bundle ID 为 ai.qiuyang.readerq 的 App 记录；"
      echo "  2. 推荐配置 flutter_app/.env.testflight.local（ASC API Key .p8）免弹窗完成 Cloud Signing；"
      echo "  3. 或立即运行 open \"$ARCHIVE_PATH\" 使用 Xcode Organizer 完成本次分发；"
      echo "  4. 修复后重新上传可加 --no-bump 复用当前 Build 号 (${TARGET_BUILD_NUMBER})。"
      exit "$UPLOAD_EXIT"
    fi

    echo ""
    log_ok "🎉 ReaderQ ${BUILD_NAME} (Build ${TARGET_BUILD_NUMBER}) 已成功上传至 TestFlight！"
    log_ok "App Store Connect 通常需要 3~10 分钟处理构建；处理完成后，iPhone / iPad 上的 TestFlight App 会自动收到内部测试更新提醒。"
    ;;
esac
