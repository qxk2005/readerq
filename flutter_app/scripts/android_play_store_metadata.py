#!/usr/bin/env python3
"""Sync ReaderQ 2.0 bilingual (zh-CN & en-US) Google Play listings and graphics via API v3.

Reads credentials from flutter_app/.env.play.local and ~/.googleplay/readerq-play-publisher.json.
Never prints secrets or tokens.
"""
from __future__ import annotations

import argparse
import base64
import json
import os
import subprocess
import sys
import tempfile
import time
import urllib.parse
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent.parent
FLUTTER_APP = ROOT / "flutter_app"
ENV_PATH = FLUTTER_APP / ".env.play.local"
ASSETS_DIR = FLUTTER_APP / "assets" / "play_store"
ICON_PATH = FLUTTER_APP / "assets" / "brand" / "play_store_icon_512.png"

LISTINGS = {
    "zh-CN": {
        "title": "ReaderQ",
        "shortDescription": "本地优先的 AI 深度阅读与知识管理助手，支持 Readwise 同步、有声听书与读客日报桌面卡片。",
        "fullDescription": (
            "ReaderQ 2.0 是一款专为重度阅读者、研究者与终身学习者打造的「本地优先」智能阅读与知识管理应用。"
            "它将 Rust 十万级离线存储引擎、AI 深度精读博客、超拟人有声听书、Readwise 官方双向同步与纽约时报风桌面卡片融为一体，"
            "帮助你在碎片化信息浪潮中建立长期复利的私人知识库。\n\n"
            "━━━━━━━━ 核心亮点 ━━━━━━━━\n\n"
            "📰 「读客日报」多规格桌面卡片\n"
            "• 提供 2×2 迷你续读卡、4×2 头条横卡、4×4 全版日报与 4×6 双栏纽约时报风满屏大报四档规格，支持自由缩放自适应。\n"
            "• 深度适配 ColorOS 17 / Android 12+ 系统自适应大圆角与浅深色自动切换，轻触任意头条直达正文继续精读，支持应用内一键加桌。\n\n"
            "✦ AI 深度精读博客 × 视觉图解\n"
            "• 原文精读与 AI 结构化博客一键切换，自动提炼核心论点、背景脉络与关键洞察。\n"
            "• 支持生成概念图解卡片，一键保存至系统相册，让复杂长文一眼读懂。\n\n"
            "🎧 超拟人有声听书 × 原生锁屏播控\n"
            "• 逐句高亮跟随朗读，支持多音色切换与倍速调节。\n"
            "• 集成 Android 原生 MediaSession 前台服务，锁屏卡片、通知栏与蓝牙耳机均可丝滑控制，耳机断开自动暂停。\n\n"
            "🎨 五色荧光划线 × 批注与流式标签\n"
            "• 极速选中多色高亮，支持交互式批注与标签自动补全，所有修改毫秒级写入本地并静默同步至 Readwise 云端，"
            "无缝衔接 Obsidian、Logseq、Notion 等工具。\n\n"
            "⚡ Rust 十万级本地优先引擎\n"
            "• SQLite WAL + Zstd 冷热分离压缩架构，离线状态下依然畅读、划线与全文检索。\n"
            "• 联网后自动双向增量同步 Readwise V3 收件箱、稍后读、精选与归档。\n\n"
            "🖼 世界名画光学毛玻璃 × 四套护眼主题\n"
            "• 内置明亮纯白、经典羊皮纸、深邃暗黑、禅意翡翠四套全场景主题，搭配莫奈、梵高等世界名画毛玻璃背景。\n"
            "• 专为手机、折叠屏与平板打造自适应分栏排版，单手握持与大屏研读都舒展从容。\n\n"
            "立即更新体验 ReaderQ 2.0，重塑你的数字阅读与知识沉淀习惯！"
        ),
    },
    "en-US": {
        "title": "ReaderQ",
        "shortDescription": "Local-first AI deep reader with Readwise sync, neural TTS & editorial widgets.",
        "fullDescription": (
            "ReaderQ 2.0 is a local-first reading and knowledge workspace crafted for lifelong learners, "
            "researchers, and serious readers. Built on a high-speed Rust + SQLite WAL + Zstd engine, "
            "ReaderQ combines Readwise two-way sync, AI deep-read blogs, neural audiobook playback, "
            "and NYT-inspired home screen widgets in one calm, focused app.\n\n"
            "━━━━━━━━ Key Features ━━━━━━━━\n\n"
            "📰 Editorial 'Daily Front Page' Home Screen Widgets\n"
            "• Four independent widget sizes: 2×2 Mini, 4×2 Compact, 4×4 Full, and 4×6 two-column NYT-style Broadsheet—plus live resize adaptation.\n"
            "• Native Android 12+ adaptive rounded corners, automatic light/dark theming, instant deep links into articles, and one-tap Pin to Home Screen.\n\n"
            "✦ AI Deep Blogs & Visual Concept Cards\n"
            "• Switch seamlessly between Original view and structured AI Blog synthesis to grasp complex long-form essays faster.\n"
            "• Generate visual diagrams and save them directly to your photo gallery with a single tap.\n\n"
            "🎧 Neural Audiobook TTS & Lock-Screen Controls\n"
            "• Natural voices with sentence-by-sentence highlight sync and custom playback speed.\n"
            "• Powered by a native Android MediaSession foreground service with lock-screen, notification, and Bluetooth headset controls.\n\n"
            "🎨 Multi-Color Highlights, Notes & Two-Way Readwise Sync\n"
            "• Highlight in five expressive colors, attach notes, and organize with smart tag suggestions.\n"
            "• Changes save instantaneously offline and sync seamlessly with Readwise V3—flowing straight into Obsidian, Logseq, or Notion.\n\n"
            "⚡ Local-First 100K+ Offline Engine\n"
            "• Rust SQLite WAL + Zstd compression keeps massive libraries responsive even on planes or subways.\n\n"
            "🖼 Museum Masterpiece Glass & 4 Crafted Themes\n"
            "• Light Paper, Warm Sepia, OLED Dark, and Zen Emerald themes paired with subtle Monet and Van Gogh glass backgrounds.\n"
            "• Adaptive split-pane layouts tuned for phones, foldables, and tablets.\n\n"
            "Upgrade your daily reading ritual with ReaderQ 2.0."
        ),
    },
}


def load_env(path: Path) -> dict[str, str]:
    cfg: dict[str, str] = {}
    if not path.exists():
        raise SystemExit(f"Missing config file: {path}")
    for raw in path.read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        k, v = line.split("=", 1)
        cfg[k.strip()] = v.strip().strip('"').strip("'")
    return cfg


def b64url(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode("ascii")


def img_size(path: Path) -> tuple[int, int]:
    out = subprocess.check_output(
        ["sips", "-g", "pixelWidth", "-g", "pixelHeight", str(path)], text=True
    )
    w = h = 0
    for line in out.splitlines():
        if "pixelWidth:" in line:
            w = int(line.split(":")[1].strip())
        elif "pixelHeight:" in line:
            h = int(line.split(":")[1].strip())
    return w, h


def validate_assets() -> None:
    if not ICON_PATH.exists() or img_size(ICON_PATH) != (512, 512):
        raise SystemExit(f"Invalid 512x512 icon: {ICON_PATH}")
    for lang, data in LISTINGS.items():
        if len(data["title"]) > 30:
            raise SystemExit(f"[{lang}] title too long: {len(data['title'])} > 30")
        if len(data["shortDescription"]) > 80:
            raise SystemExit(f"[{lang}] shortDescription too long: {len(data['shortDescription'])} > 80")
        if len(data["fullDescription"]) > 4000:
            raise SystemExit(f"[{lang}] fullDescription too long: {len(data['fullDescription'])} > 4000")
        fg = ASSETS_DIR / lang / "feature_graphic.png"
        if not fg.exists() or img_size(fg) != (1024, 500):
            raise SystemExit(f"[{lang}] invalid featureGraphic (expect 1024x500): {fg}")
        for idx in range(1, 5):
            ps = ASSETS_DIR / lang / f"phone_{idx}.png"
            if not ps.exists() or img_size(ps) != (1080, 1920):
                raise SystemExit(f"[{lang}] invalid phone screenshot (expect 1080x1920): {ps}")
        print(
            f"✓ [{lang}] validated: title={len(data['title'])}/30, "
            f"short={len(data['shortDescription'])}/80, "
            f"full={len(data['fullDescription'])}/4000, fg=1024x500, phones=4x(1080x1920)"
        )


def curl_base(proxy: str) -> list[str]:
    args = ["curl", "-sS", "--fail-with-body", "--max-time", "180"]
    if proxy:
        args += ["--proxy", proxy]
    return args


def curl_json(method: str, url: str, token: str, proxy: str, body: dict | None = None, allow_404: bool = False) -> dict:
    args = curl_base(proxy) + ["-X", method, url, "-H", f"Authorization: Bearer {token}"]
    if body is not None:
        args += ["-H", "Content-Type: application/json", "--data-binary", json.dumps(body, ensure_ascii=False)]
    elif method in ("POST", "PUT"):
        args += ["-H", "Content-Length: 0"]
    proc = subprocess.run(args, capture_output=True, text=True)
    if proc.returncode != 0:
        detail = (proc.stdout or proc.stderr or "").strip()
        if allow_404 and ("404" in detail or "NOT_FOUND" in detail):
            return {}
        raise RuntimeError(f"{method} {url} failed: {detail}")
    return json.loads(proc.stdout) if proc.stdout.strip() else {}


def curl_upload(url: str, token: str, proxy: str, file_path: Path, content_type: str) -> dict:
    args = curl_base(proxy) + [
        "-X", "POST", url,
        "-H", f"Authorization: Bearer {token}",
        "-H", f"Content-Type: {content_type}",
        "--data-binary", f"@{file_path}",
    ]
    proc = subprocess.run(args, capture_output=True, text=True)
    if proc.returncode != 0:
        detail = (proc.stdout or proc.stderr or "").strip()
        raise RuntimeError(f"Upload failed ({file_path.name}): {detail}")
    return json.loads(proc.stdout) if proc.stdout.strip() else {}


def mint_access_token(sa: dict, proxy: str) -> str:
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
        sig = subprocess.check_output(["openssl", "dgst", "-sha256", "-sign", key_file], input=signing_input)
    finally:
        if os.path.exists(key_file):
            os.unlink(key_file)

    assertion = f"{header}.{claims}.{b64url(sig)}"
    form = urllib.parse.urlencode({
        "grant_type": "urn:ietf:params:oauth:grant-type:jwt-bearer",
        "assertion": assertion,
    })
    args = curl_base(proxy) + [
        "-X", "POST", sa.get("token_uri", "https://oauth2.googleapis.com/token"),
        "-H", "Content-Type: application/x-www-form-urlencoded",
        "--data-binary", form,
    ]
    proc = subprocess.run(args, capture_output=True, text=True)
    if proc.returncode != 0:
        raise RuntimeError(f"OAuth2 token exchange failed: {(proc.stdout or proc.stderr).strip()}")
    return json.loads(proc.stdout)["access_token"]


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--dry-run", action="store_true", help="Validate listings and image sizes only")
    args = parser.parse_args()

    validate_assets()
    if args.dry_run:
        print("Dry-run passed.")
        return

    cfg = load_env(ENV_PATH)
    sa_path = Path(os.path.expanduser(os.path.expandvars(cfg["PLAY_SERVICE_ACCOUNT_JSON"])))
    package_name = cfg.get("PLAY_PACKAGE_NAME", "readerq.qiuyang.ai")
    proxy = cfg.get("PLAY_HTTP_PROXY", "")

    sa = json.loads(sa_path.read_text(encoding="utf-8"))
    print("→ 正在签发 Google OAuth2 令牌...")
    token = mint_access_token(sa, proxy)

    api_base = f"https://androidpublisher.googleapis.com/androidpublisher/v3/applications/{package_name}"
    upload_base = f"https://androidpublisher.googleapis.com/upload/androidpublisher/v3/applications/{package_name}"

    print("→ 正在创建 Play 商品详情编辑事务...")
    edit = curl_json("POST", f"{api_base}/edits", token, proxy, body={})
    edit_id = edit["id"]

    try:
        for lang, listing in LISTINGS.items():
            print(f"→ 正在更新 [{lang}] 文案与图片素材...")
            curl_json("PUT", f"{api_base}/edits/{edit_id}/listings/{lang}", token, proxy, body=listing)

            # Icon (512x512)
            curl_upload(
                f"{upload_base}/edits/{edit_id}/listings/{lang}/icon?uploadType=media",
                token, proxy, ICON_PATH, "image/png",
            )

            # Feature Graphic (1024x500) - clear existing first
            curl_json(
                "DELETE", f"{api_base}/edits/{edit_id}/listings/{lang}/featureGraphic",
                token, proxy, allow_404=True,
            )
            curl_upload(
                f"{upload_base}/edits/{edit_id}/listings/{lang}/featureGraphic?uploadType=media",
                token, proxy, ASSETS_DIR / lang / "feature_graphic.png", "image/png",
            )

            # Phone Screenshots (4 x 1080x1920) - clear existing first
            curl_json(
                "DELETE", f"{api_base}/edits/{edit_id}/listings/{lang}/phoneScreenshots",
                token, proxy, allow_404=True,
            )
            for idx in range(1, 5):
                shot = ASSETS_DIR / lang / f"phone_{idx}.png"
                curl_upload(
                    f"{upload_base}/edits/{edit_id}/listings/{lang}/phoneScreenshots?uploadType=media",
                    token, proxy, shot, "image/png",
                )
            print(f"✓ [{lang}] 文案、图标、置顶宣传图与 4 张手机截图已上传")

        print("→ 正在提交商品详情更改 (:commit)...")
        curl_json("POST", f"{api_base}/edits/{edit_id}:commit", token, proxy)
        print("🎉 Google Play 中/英双语商店详情与高清宣传套图已提交生效！")
    except Exception:
        curl_json("DELETE", f"{api_base}/edits/{edit_id}", token, proxy, allow_404=True)
        raise


if __name__ == "__main__":
    main()
