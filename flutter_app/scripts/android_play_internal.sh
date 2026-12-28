#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# ReaderQ Android Google Play 内部测试一键编译、合规巡检与上传脚本
#
# 特性：
#   - 强制启用 16 KB 内存页对齐编译 Rust Core + Flutter Release AAB（prod 风味）
#   - 默认自动递增 flutter_app/pubspec.yaml 中的 Build 号（绝不触碰 Git Tag）
#   - 自动执行 7 项本地合规巡检（版本号、AAB 体积、正式签名、16KB 对齐、Manifest、R8/符号表、512 商店图标）
#   - 零第三方依赖：使用系统自带 python3 + openssl + curl 调用 Google Play Android Publisher API v3
#   - 支持 --update-store-icon 在同一次发布事务中把 Play 商店图标更新为最新 512×512 黄底黑字 Q
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
FLUTTER_APP_DIR="$(cd "$SCRIPT_DIR/.." && pwd -P)"
PUBSPEC_PATH="$FLUTTER_APP_DIR/pubspec.yaml"
ANDROID_MANIFEST="$FLUTTER_APP_DIR/android/app/src/main/AndroidManifest.xml"
AAB_PATH="$FLUTTER_APP_DIR/build/app/outputs/bundle/prodRelease/app-prod-release.aab"
STORE_ICON_PATH="$FLUTTER_APP_DIR/assets/brand/play_store_icon_512.png"
ENV_LOCAL="$FLUTTER_APP_DIR/.env.play.local"

MODE="upload"          # upload | build-only
BUMP_MODE="auto"       # auto | yes | no
CUSTOM_BUILD_NUMBER=""
TRACK_OVERRIDE=""
RELEASE_STATUS="completed"   # completed | draft
UPDATE_STORE_ICON="false"
CUSTOM_NOTES=""
NOTES_FILE=""

DEFAULT_NOTES="ReaderQ 2.0 Flutter + Rust 原生引擎重大升级：
- 全新 120Hz 原生阅读画布、双栏零抖动列表、Codex 正文净化与课题共鸣雷达
- 新增多端 Bark 推送通知与 readerq:// 深链直达文章/AI 博客
- 新增听书（TTS）Android 通知栏与锁屏媒体控制及后台保活
- 新增 AI 图解一键直存系统相册与品牌启动页
- 新增纽约时报风「读客日报 · ReaderQ」响应式桌面小组件"

usage() {
  cat <<'EOF'
用法:
  ./flutter_app/scripts/android_play_internal.sh [选项]

选项:
  --build-only             仅执行 16KB 对齐 prod AAB 编译与 7 项本地合规巡检，不上传（默认不递增 Build 号）
  --bump                   强制递增 pubspec.yaml 中的 Build 号（+1）
  --no-bump                跳过 Build 号自增（适合复用当前 Build 号上传或重试）
  --build-number <N>       显式指定本次 Build 号（纯数字，例如 20010）
  --track <name>           指定发布轨道：internal | alpha | beta（默认读取 .env.play.local 或 internal）
  --draft                  上传为草稿状态（不直接发布生效）
  --update-store-icon      在同一次 Play API 提交中同步更新商店 512×512 图标（黄底黑字 Q）
  --notes "<文本>"         指定本次发布的简体中文更新说明
  --notes-file <路径>      从 UTF-8 文本文件读取更新说明
  -h, --help               显示本帮助信息

示例:
  # 本地编译并运行全部合规巡检（不改版本号、不上传）
  ./flutter_app/scripts/android_play_internal.sh --build-only --no-bump

  # 日常一键发布到 Google Play 内部测试（自动 Build 号 +1）
  ./flutter_app/scripts/android_play_internal.sh

  # 复用当前 Build 号上传，并同步把商店图标换成最新黄底黑字 Q
  ./flutter_app/scripts/android_play_internal.sh --no-bump --update-store-icon

  # 仅上传为草稿
  ./flutter_app/scripts/android_play_internal.sh --no-bump --draft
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
    --build-only)
      MODE="build-only"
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
      [[ $# -ge 2 ]] || { log_err "--build-number 需要提供数字参数"; exit 1; }
      CUSTOM_BUILD_NUMBER="$2"
      shift 2
      ;;
    --track)
      [[ $# -ge 2 ]] || { log_err "--track 需要提供轨道名 (internal|alpha|beta)"; exit 1; }
      TRACK_OVERRIDE="$2"
      shift 2
      ;;
    --draft)
      RELEASE_STATUS="draft"
      shift
      ;;
    --update-store-icon)
      UPDATE_STORE_ICON="true"
      shift
      ;;
    --notes)
      [[ $# -ge 2 ]] || { log_err "--notes 需要提供更新说明文本"; exit 1; }
      CUSTOM_NOTES="$2"
      shift 2
      ;;
    --notes-file)
      [[ $# -ge 2 ]] || { log_err "--notes-file 需要提供文件路径"; exit 1; }
      NOTES_FILE="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      log_err "未知参数: $1"
      usage
      exit 1
      ;;
  esac
done

# 加载本机配置（不打印任何敏感路径/密钥内容）
PLAY_PACKAGE_NAME="readerq.qiuyang.ai"
PLAY_SERVICE_ACCOUNT_JSON="$HOME/.googleplay/readerq-play-publisher.json"
PLAY_DEFAULT_TRACK="internal"
PLAY_DEFAULT_LANGUAGE="zh-CN"
PLAY_HTTP_PROXY=""

if [[ -f "$ENV_LOCAL" ]]; then
  # shellcheck disable=SC1090
  source "$ENV_LOCAL"
fi

TRACK="${TRACK_OVERRIDE:-$PLAY_DEFAULT_TRACK}"
case "$TRACK" in
  internal|alpha|beta) ;;
  *)
    log_err "无效轨道: ${TRACK}（仅支持 internal、alpha、beta；禁止脚本直推 production）"
    exit 1
    ;;
esac

# 展开可能包含 ~ 或 $HOME 的路径
PLAY_SERVICE_ACCOUNT_JSON="${PLAY_SERVICE_ACCOUNT_JSON/#\~/$HOME}"

if [[ -n "$NOTES_FILE" ]]; then
  [[ -f "$NOTES_FILE" ]] || { log_err "找不到更新说明文件: $NOTES_FILE"; exit 1; }
  RELEASE_NOTES="$(cat "$NOTES_FILE")"
elif [[ -n "$CUSTOM_NOTES" ]]; then
  RELEASE_NOTES="$CUSTOM_NOTES"
else
  RELEASE_NOTES="$DEFAULT_NOTES"
fi

# 前置依赖检查
for tool in flutter keytool python3; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    log_err "缺少必需工具: $tool"
    exit 1
  fi
done
if [[ "$MODE" == "upload" ]]; then
  for tool in openssl curl; do
    if ! command -v "$tool" >/dev/null 2>&1; then
      log_err "上传模式缺少必需工具: $tool"
      exit 1
    fi
  done
  if [[ ! -f "$PLAY_SERVICE_ACCOUNT_JSON" ]]; then
    log_err "未找到 Google Play Service Account JSON 密钥文件: $PLAY_SERVICE_ACCOUNT_JSON"
    log_err "请先参考 flutter_app/docs/ANDROID_PLAY_INTERNAL_GUIDE.md 完成 3 分钟一次性配置："
    log_err "  1) 在 Google Cloud 启用 Google Play Android Developer API 并创建服务账号 JSON"
    log_err "  2) 放入 ~/.googleplay/readerq-play-publisher.json (chmod 600)"
    log_err "  3) 在 Play Console「用户和权限」邀请该邮箱并授予「发布到测试轨道」权限"
    log_err "  4) cp flutter_app/.env.play.example flutter_app/.env.play.local"
    exit 1
  fi
fi

# 版本与 Build 号处理
log_step "1/4 检查与更新 flutter_app/pubspec.yaml 版本号"
read_version_line() {
  python3 - "$PUBSPEC_PATH" <<'PY'
import re, sys
with open(sys.argv[1], 'r', encoding='utf-8') as f:
    text = f.read()
m = re.search(r'^version:\s*([0-9]+\.[0-9]+\.[0-9]+)\+([0-9]+)\s*$', text, re.M)
if not m:
    sys.exit("无法在 pubspec.yaml 中解析 version: X.Y.Z+BUILD")
print(f"{m.group(1)} {m.group(2)}")
PY
}

read -r VERSION_NAME CURRENT_BUILD <<< "$(read_version_line)"

SHOULD_BUMP="false"
if [[ -n "$CUSTOM_BUILD_NUMBER" ]]; then
  if ! [[ "$CUSTOM_BUILD_NUMBER" =~ ^[0-9]+$ ]]; then
    log_err "--build-number 必须为纯数字，当前: $CUSTOM_BUILD_NUMBER"
    exit 1
  fi
  TARGET_BUILD="$CUSTOM_BUILD_NUMBER"
  SHOULD_BUMP="custom"
elif [[ "$BUMP_MODE" == "yes" ]]; then
  TARGET_BUILD="$((CURRENT_BUILD + 1))"
  SHOULD_BUMP="true"
elif [[ "$BUMP_MODE" == "no" ]]; then
  TARGET_BUILD="$CURRENT_BUILD"
else
  if [[ "$MODE" == "upload" ]]; then
    TARGET_BUILD="$((CURRENT_BUILD + 1))"
    SHOULD_BUMP="true"
  else
    TARGET_BUILD="$CURRENT_BUILD"
  fi
fi

if [[ "$SHOULD_BUMP" == "true" || "$SHOULD_BUMP" == "custom" ]]; then
  python3 - "$PUBSPEC_PATH" "$VERSION_NAME" "$TARGET_BUILD" <<'PY'
import re, sys
path, ver, build = sys.argv[1], sys.argv[2], sys.argv[3]
with open(path, 'r', encoding='utf-8') as f:
    text = f.read()
new_text, count = re.subn(
    r'^version:\s*[0-9]+\.[0-9]+\.[0-9]+\+[0-9]+\s*$',
    f'version: {ver}+{build}',
    text,
    count=1,
    flags=re.M,
)
if count != 1:
    sys.exit("更新 pubspec.yaml version 行失败")
with open(path, 'w', encoding='utf-8') as f:
    f.write(new_text)
PY
  log_ok "已更新版本号：${VERSION_NAME}+${CURRENT_BUILD} -> ${VERSION_NAME}+${TARGET_BUILD}"
else
  log_ok "保持当前版本号：$VERSION_NAME+$TARGET_BUILD"
fi

# 构建 prod Release AAB
log_step "2/4 编译 Android prod Release AAB（含 16 KB 页对齐 Rust 核心）"
(
  cd "$FLUTTER_APP_DIR"
  flutter build appbundle --flavor prod --release
)
log_ok "AAB 编译完成：$AAB_PATH"

# 7 项本地合规巡检
log_step "3/4 执行 7 项发布前合规巡检"

# 巡检 1：版本号与 versionCode 格式
if [[ "$VERSION_NAME" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$TARGET_BUILD" =~ ^[0-9]+$ ]]; then
  log_ok "[1/7] 版本号合法：versionName=${VERSION_NAME}, versionCode=${TARGET_BUILD}"
else
  log_err "[1/7] 版本号格式异常：$VERSION_NAME+$TARGET_BUILD"
  exit 1
fi

# 巡检 2：AAB 文件存在与体积
if [[ ! -f "$AAB_PATH" ]]; then
  log_err "[2/7] 未找到 AAB 产物：$AAB_PATH"
  exit 1
fi
AAB_SIZE_BYTES="$(wc -c < "$AAB_PATH" | tr -d ' ')"
AAB_SIZE_MB="$(python3 -c "print(f'{$AAB_SIZE_BYTES / (1024*1024):.1f}')")"
if (( AAB_SIZE_BYTES < 1048576 )); then
  log_err "[2/7] AAB 体积异常偏小：${AAB_SIZE_MB} MB"
  exit 1
fi
log_ok "[2/7] AAB 产物有效：${AAB_SIZE_MB} MB"

# 巡检 3：签名证书检查（禁止上传 Debug 签名）
CERT_INFO="$(keytool -printcert -jarfile "$AAB_PATH" 2>&1 || true)"
if echo "$CERT_INFO" | grep -qiE "CN=Android Debug|不是已签名的 jar|Not a signed jar"; then
  log_err "[3/7] 签名检查失败：当前 AAB 使用了 Debug 证书或未签名！"
  log_err "请检查 android/keystore.properties 与正式 keystore 路径后重试。"
  exit 1
fi
CERT_OWNER="$(echo "$CERT_INFO" | grep -E "所有者:|Owner:" | head -n 1 | xargs || true)"
log_ok "[3/7] 正式发布签名校验通过（${CERT_OWNER:-已签名}）"

# 巡检 4：16 KB ELF 内存页对齐检查
ANDROID_SDK_DIR="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Library/Android/sdk}}"
READELF_BIN="$(ls "$ANDROID_SDK_DIR"/ndk/*/toolchains/llvm/prebuilt/*/bin/llvm-readelf 2>/dev/null | sort -V | tail -n 1 || true)"
if [[ -z "$READELF_BIN" ]]; then
  log_err "[4/7] 未找到 NDK llvm-readelf，无法核验 16 KB ELF 对齐（ANDROID_SDK_DIR=${ANDROID_SDK_DIR}）"
  exit 1
fi
python3 - "$AAB_PATH" "$READELF_BIN" <<'PY'
import os, subprocess, sys, tempfile, zipfile

aab, readelf = sys.argv[1], sys.argv[2]
checked = 0
failures = []
with zipfile.ZipFile(aab) as z:
    for name in sorted(z.namelist()):
        if not (name.endswith('.so') and 'arm64-v8a/' in name):
            continue
        with tempfile.NamedTemporaryFile(suffix='.so', delete=False) as tf:
            tf.write(z.read(name))
            tmp_path = tf.name
        try:
            out = subprocess.check_output([readelf, '-l', tmp_path], text=True)
        finally:
            os.unlink(tmp_path)
        aligns = []
        for line in out.splitlines():
            s = line.strip()
            if s.startswith('LOAD'):
                aligns.append(s.split()[-1])
        if not aligns:
            failures.append(f"{name}: 未解析到 LOAD 段")
            continue
        bad = [a for a in aligns if int(a, 16) < 0x4000]
        if bad:
            failures.append(f"{name}: 存在小于 16KB 对齐的段 {bad}")
        checked += 1

if checked == 0:
    sys.exit("未在 AAB 中找到任何 arm64-v8a .so 文件")
if failures:
    sys.exit("\n".join(failures))
print(f"OK:{checked}")
PY
log_ok "[4/7] 16 KB ELF 内存页对齐巡检全部通过（arm64-v8a 所有 .so 均 >= 0x4000）"

# 巡检 5：AndroidManifest 深链与前台服务声明
if ! grep -q 'android:scheme="readerq"' "$ANDROID_MANIFEST"; then
  log_err "[5/7] AndroidManifest.xml 缺少 readerq:// 深链 intent-filter"
  exit 1
fi
if ! grep -q 'FOREGROUND_SERVICE_MEDIA_PLAYBACK' "$ANDROID_MANIFEST"; then
  log_err "[5/7] AndroidManifest.xml 缺少 FOREGROUND_SERVICE_MEDIA_PLAYBACK 权限声明"
  exit 1
fi
log_ok "[5/7] AndroidManifest.xml 深链与前台媒体服务声明完整"

# 巡检 6：R8 去混淆映射文件与原生调试符号表检查
python3 - "$AAB_PATH" <<'PY'
import sys, zipfile

aab = sys.argv[1]
map_entry = "BUNDLE-METADATA/com.android.tools.build.obfuscation/proguard.map"
sym_prefix = "BUNDLE-METADATA/com.android.tools.build.debugsymbols/arm64-v8a/"
with zipfile.ZipFile(aab) as z:
    names = z.namelist()
    if map_entry not in names or z.getinfo(map_entry).file_size <= 0:
        sys.exit(f"缺少或为空的 R8 去混淆映射文件: {map_entry}")
    syms = [n for n in names if n.startswith(sym_prefix) and n.endswith(".so.sym") and z.getinfo(n).file_size > 0]
    if not syms:
        sys.exit(f"缺少 arm64-v8a 原生调试符号表 (.so.sym): {sym_prefix}")
    print(f"OK:map={z.getinfo(map_entry).file_size}B,syms={len(syms)}")
PY
log_ok "[6/7] R8 去混淆映射 (proguard.map) 与原生调试符号表 (.so.sym) 已内嵌"

# 巡检 7：512×512 Play 商店图标检查
if [[ "$UPDATE_STORE_ICON" == "true" ]]; then
  if [[ ! -f "$STORE_ICON_PATH" ]]; then
    log_err "[7/7] 未找到商店图标文件：$STORE_ICON_PATH"
    exit 1
  fi
  python3 - "$STORE_ICON_PATH" <<'PY'
import struct, sys
with open(sys.argv[1], 'rb') as f:
    sig = f.read(8)
    if sig != b'\x89PNG\r\n\x1a\n':
        sys.exit("商店图标不是合法 PNG 文件")
    f.read(4)  # IHDR len
    chunk_type = f.read(4)
    if chunk_type != b'IHDR':
        sys.exit("PNG 缺少 IHDR 头")
    w, h = struct.unpack('>II', f.read(8))
    if w != 512 or h != 512:
        sys.exit(f"商店图标尺寸必须为 512x512，当前为 {w}x{h}")
PY
  log_ok "[7/7] Play 商店图标校验通过：512×512 PNG（${STORE_ICON_PATH}）"
else
  log_ok "[7/7] 跳过商店图标检查（未传 --update-store-icon）"
fi

if [[ "$MODE" == "build-only" ]]; then
  printf '\n\033[0;32m🎉 本地构建与 7 项合规巡检全部通过！\033[0m\n'
  printf '  AAB 路径：%s\n' "$AAB_PATH"
  printf '  版本信息：%s (%s)\n\n' "$VERSION_NAME" "$TARGET_BUILD"
  exit 0
fi

# 上传至 Google Play Android Publisher API v3
log_step "4/4 通过 Google Play Android Publisher API v3 上传并提交到「${TRACK}」轨道（status=${RELEASE_STATUS}）"

python3 - \
  "$PLAY_SERVICE_ACCOUNT_JSON" \
  "$PLAY_PACKAGE_NAME" \
  "$AAB_PATH" \
  "$TRACK" \
  "$RELEASE_STATUS" \
  "$VERSION_NAME" \
  "$TARGET_BUILD" \
  "$PLAY_DEFAULT_LANGUAGE" \
  "$RELEASE_NOTES" \
  "$UPDATE_STORE_ICON" \
  "$STORE_ICON_PATH" \
  "$PLAY_HTTP_PROXY" <<'PY'
import base64
import json
import os
import subprocess
import sys
import tempfile
import time
import urllib.parse

(
    sa_path,
    package_name,
    aab_path,
    track,
    release_status,
    version_name,
    build_number,
    default_lang,
    release_notes,
    update_icon_flag,
    icon_path,
    http_proxy,
) = sys.argv[1:13]


def b64url(raw: bytes) -> str:
    return base64.urlsafe_b64encode(raw).rstrip(b"=").decode("ascii")


def curl_base_args() -> list[str]:
    args = ["curl", "-sS", "--fail-with-body", "--http1.1"]
    if http_proxy.strip():
        args += ["--proxy", http_proxy.strip()]
    return args


def curl_json(method: str, url: str, token: str | None = None, body_obj=None) -> dict:
    args = curl_base_args() + ["-X", method, url]
    if token:
        args += ["-H", f"Authorization: Bearer {token}"]
    if body_obj is not None:
        args += ["-H", "Content-Type: application/json", "--data-binary", json.dumps(body_obj)]
    elif method == "POST":
        args += ["-H", "Content-Length: 0"]
    proc = subprocess.run(args, capture_output=True, text=True)
    if proc.returncode != 0:
        detail = (proc.stdout or proc.stderr or "").strip()
        raise RuntimeError(f"HTTP {method} 失败 ({url}): {detail}")
    return json.loads(proc.stdout) if proc.stdout.strip() else {}


def curl_upload(url: str, token: str, file_path: str, content_type: str) -> dict:
    args = curl_base_args() + [
        "-X", "POST", url,
        "-H", f"Authorization: Bearer {token}",
        "-H", f"Content-Type: {content_type}",
        "--data-binary", f"@{file_path}",
    ]
    proc = subprocess.run(args, capture_output=True, text=True)
    if proc.returncode != 0:
        detail = (proc.stdout or proc.stderr or "").strip()
        raise RuntimeError(f"上传失败 ({url}): {detail}")
    return json.loads(proc.stdout) if proc.stdout.strip() else {}


def mint_access_token(sa: dict) -> str:
    now = int(time.time())
    header = b64url(json.dumps({"alg": "RS256", "typ": "JWT"}).encode("utf-8"))
    claims = b64url(json.dumps({
        "iss": sa["client_email"],
        "scope": "https://www.googleapis.com/auth/androidpublisher",
        "aud": sa.get("token_uri", "https://oauth2.googleapis.com/token"),
        "iat": now,
        "exp": now + 3600,
    }).encode("utf-8"))
    signing_input = f"{header}.{claims}".encode("ascii")

    fd, key_file = tempfile.mkstemp(prefix="rq_sa_", suffix=".pem")
    try:
        os.chmod(key_file, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write(sa["private_key"])
        proc = subprocess.run(
            ["openssl", "dgst", "-sha256", "-sign", key_file],
            input=signing_input,
            capture_output=True,
        )
        if proc.returncode != 0:
            raise RuntimeError("openssl JWT 签名失败，请检查服务账号 JSON 中的 private_key")
        sig = b64url(proc.stdout)
    finally:
        if os.path.exists(key_file):
            os.unlink(key_file)

    assertion = f"{header}.{claims}.{sig}"
    form = urllib.parse.urlencode({
        "grant_type": "urn:ietf:params:oauth:grant-type:jwt-bearer",
        "assertion": assertion,
    })
    token_url = sa.get("token_uri", "https://oauth2.googleapis.com/token")
    args = curl_base_args() + [
        "-X", "POST", token_url,
        "-H", "Content-Type: application/x-www-form-urlencoded",
        "--data-binary", form,
    ]
    proc = subprocess.run(args, capture_output=True, text=True)
    if proc.returncode != 0:
        detail = (proc.stdout or proc.stderr or "").strip()
        raise RuntimeError(f"换取 Google OAuth2 Token 失败：{detail}")
    data = json.loads(proc.stdout)
    if "access_token" not in data:
        raise RuntimeError("Google OAuth2 响应未包含 access_token")
    return data["access_token"]


with open(sa_path, "r", encoding="utf-8") as f:
    sa_data = json.load(f)

for required in ("client_email", "private_key"):
    if required not in sa_data or not sa_data[required]:
        raise SystemExit(f"服务账号 JSON 缺少必需字段: {required}")

print("  → 正在签发 Google OAuth2 令牌...")
token = mint_access_token(sa_data)

api_base = f"https://androidpublisher.googleapis.com/androidpublisher/v3/applications/{package_name}"
upload_base = f"https://androidpublisher.googleapis.com/upload/androidpublisher/v3/applications/{package_name}"

print("  → 正在创建 Play 发布事务 (edit)...")
edit = curl_json("POST", f"{api_base}/edits", token=token, body_obj={})
edit_id = edit["id"]

print(f"  → 正在上传 AAB 包 ({os.path.basename(aab_path)})...")
bundle_res = curl_upload(
    f"{upload_base}/edits/{edit_id}/bundles?uploadType=media",
    token=token,
    file_path=aab_path,
    content_type="application/octet-stream",
)
uploaded_code = str(bundle_res.get("versionCode", build_number))
print(f"  ✓ AAB 上传成功，Play 解析 versionCode = {uploaded_code}")

if update_icon_flag == "true":
    print("  → 正在读取商店现有语言列表并同步 512×512 黄底黑字 Q 图标...")
    listings_res = curl_json("GET", f"{api_base}/edits/{edit_id}/listings", token=token)
    languages = [item["language"] for item in listings_res.get("listings", []) if item.get("language")]
    if not languages:
        languages = [default_lang]
    for lang in languages:
        curl_upload(
            f"{upload_base}/edits/{edit_id}/listings/{lang}/icon?uploadType=media",
            token=token,
            file_path=icon_path,
            content_type="image/png",
        )
        print(f"  ✓ 已更新语言 [{lang}] 商店图标")

print(f"  → 正在配置轨道 [{track}] 版本 {version_name} ({uploaded_code})...")
track_body = {
    "track": track,
    "releases": [{
        "name": f"{version_name} ({uploaded_code})",
        "versionCodes": [uploaded_code],
        "status": release_status,
        "releaseNotes": [{
            "language": default_lang,
            "text": release_notes,
        }],
    }],
}
curl_json("PUT", f"{api_base}/edits/{edit_id}/tracks/{track}", token=token, body_obj=track_body)

print("  → 正在提交发布事务 (:commit)...")
try:
    curl_json("POST", f"{api_base}/edits/{edit_id}:commit", token=token)
except RuntimeError as exc:
    msg = str(exc)
    if "Only releases with status draft may be created on draft app" in msg:
        print("\n  ! 提示：Google Play 检测到当前应用仍处于未首次审核的草稿状态，只允许通过 API 提交 draft 版本。")
        print("  ! 请改用：./flutter_app/scripts/android_play_internal.sh --no-bump --draft")
    raise

print(f"\n🎉 已成功提交到 Google Play [{track}] 轨道！版本：{version_name} ({uploaded_code})，状态：{release_status}")
PY
