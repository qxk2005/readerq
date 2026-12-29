#!/usr/bin/env python3
"""Render pixel-exact Google Play Store graphics (zh-CN & en-US) via Chrome Headless.

Outputs under flutter_app/assets/play_store/{zh-CN,en-US}/:
  - feature_graphic.png  (1024x500)
  - phone_1.png          (1080x1920) Home screen newspaper widget (uses real ColorOS screenshot)
  - phone_2.png          (1080x1920) AI Deep Blog & Multi-color Highlights
  - phone_3.png          (1080x1920) Human-like Audiobook TTS & Lock-screen controls
  - phone_4.png          (1080x1920) Local-first Rust SQLite + Zstd & Readwise Sync
"""
from __future__ import annotations

import base64
import os
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent.parent
FLUTTER_APP = ROOT / "flutter_app"
OUT_ROOT = FLUTTER_APP / "assets" / "play_store"
CHROME_BIN = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"

USER_WIDGET_SHOT = Path(
    "/Users/niuzhidao/.gemini/antigravity/brain/a70108c2-637e-4148-a153-82db7c1ec0b2"
    "/.user_uploaded/media_1798476999220_68a01d7b.jpg"
)
ICON_PATH = FLUTTER_APP / "assets" / "brand" / "play_store_icon_512.png"
WATERLILIES_PATH = FLUTTER_APP / "assets" / "masterpieces" / "monet_waterlilies.jpg"
STARRY_PATH = FLUTTER_APP / "assets" / "masterpieces" / "vangogh_starrynight.jpg"
SUNRISE_PATH = FLUTTER_APP / "assets" / "masterpieces" / "monet_sunrise.jpg"


def data_uri(path: Path, mime: str) -> str:
    b64 = base64.b64encode(path.read_bytes()).decode("ascii")
    return f"data:{mime};base64,{b64}"


def render_html(html: str, out_path: Path, width: int, height: int) -> None:
    out_path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile("w", suffix=".html", delete=False, encoding="utf-8") as tf:
        tf.write(html)
        html_path = Path(tf.name)
    try:
        cmd = [
            CHROME_BIN,
            "--headless=new",
            "--disable-gpu",
            "--no-sandbox",
            "--hide-scrollbars",
            "--force-device-scale-factor=1",
            f"--window-size={width},{height}",
            f"--screenshot={out_path}",
            f"file://{html_path}",
        ]
        res = subprocess.run(cmd, capture_output=True, text=True, timeout=60)
        if res.returncode != 0 or not out_path.exists():
            raise RuntimeError(f"Chrome screenshot failed for {out_path}: {res.stderr}")
    finally:
        html_path.unlink(missing_ok=True)


def verify_size(path: Path, expected_w: int, expected_h: int) -> None:
    out = subprocess.check_output(
        ["sips", "-g", "pixelWidth", "-g", "pixelHeight", str(path)], text=True
    )
    w = h = None
    for line in out.splitlines():
        if "pixelWidth:" in line:
            w = int(line.split(":")[1].strip())
        elif "pixelHeight:" in line:
            h = int(line.split(":")[1].strip())
    if (w, h) != (expected_w, expected_h):
        raise RuntimeError(f"Size mismatch for {path}: got {w}x{h}, expected {expected_w}x{expected_h}")


def build_feature_graphic(lang: str, icon_uri: str, bg_uri: str) -> str:
    if lang == "zh-CN":
        eyebrow = "READERQ 2.0 · 本地优先深度阅读引擎"
        title = "读客日报 · 深度精读"
        subtitle = "AI 深度博客 · 超拟人听书 · Readwise 双向同步 · 四规格桌面卡片"
        chips = ["本地优先", "AI 博客", "有声听书", "2×2 ~ 4×6 卡片"]
        font_stack = '"PingFang SC", "Hiragino Sans GB", "Songti SC", sans-serif'
        serif_stack = '"Songti SC", "STSong", Georgia, serif'
    else:
        eyebrow = "READERQ 2.0 · LOCAL-FIRST DEEP READING"
        title = "ReaderQ"
        subtitle = "AI Deep Blogs · Neural Audiobook · Readwise Sync · Editorial Widgets"
        chips = ["Local-First", "AI Blog", "Neural TTS", "4 Widget Sizes"]
        font_stack = '-apple-system, BlinkMacSystemFont, "Helvetica Neue", sans-serif'
        serif_stack = 'Georgia, "Times New Roman", serif'

    chip_html = "".join(f'<span class="chip">{c}</span>' for c in chips)
    return f"""<!DOCTYPE html>
<html><head><meta charset="utf-8"><style>
* {{ box-sizing: border-box; margin: 0; padding: 0; }}
html, body {{ width: 1024px; height: 500px; overflow: hidden; font-family: {font_stack}; }}
.stage {{
  position: relative; width: 1024px; height: 500px;
  background: linear-gradient(125deg, #FBF8F1 0%, #F4ECE0 52%, #EFE2C8 100%);
  display: flex; align-items: center; padding: 0 64px; gap: 44px;
}}
.bg-art {{
  position: absolute; right: -40px; top: -30px; width: 520px; height: 560px;
  background-image: url('{bg_uri}'); background-size: cover; background-position: center;
  opacity: 0.16; filter: blur(18px); border-radius: 50%;
}}
.accent-bar {{
  position: absolute; left: 0; top: 0; bottom: 0; width: 10px;
  background: linear-gradient(180deg, #F4B428 0%, #C2572C 100%);
}}
.icon-wrap {{
  position: relative; z-index: 2; flex-shrink: 0;
  width: 196px; height: 196px; border-radius: 44px;
  box-shadow: 0 28px 56px rgba(26,25,23,0.18), 0 4px 12px rgba(244,180,40,0.28);
  overflow: hidden; background: #F4B428;
}}
.icon-wrap img {{ width: 100%; height: 100%; display: block; }}
.copy {{ position: relative; z-index: 2; flex: 1; }}
.eyebrow {{
  font-size: 14px; font-weight: 700; letter-spacing: 0.12em;
  color: #C2572C; margin-bottom: 14px;
}}
h1 {{
  font-family: {serif_stack}; font-size: 62px; font-weight: 700;
  color: #1A1917; line-height: 1.08; letter-spacing: -0.01em; margin-bottom: 16px;
}}
.sub {{
  font-size: 20px; color: #544E45; line-height: 1.45; margin-bottom: 24px;
  font-weight: 500;
}}
.chips {{ display: flex; flex-wrap: wrap; gap: 10px; }}
.chip {{
  background: rgba(26,25,23,0.07); border: 1px solid rgba(26,25,23,0.10);
  color: #2B2721; padding: 7px 14px; border-radius: 999px;
  font-size: 13.5px; font-weight: 600;
}}
</style></head><body>
<div class="stage">
  <div class="accent-bar"></div>
  <div class="bg-art"></div>
  <div class="icon-wrap"><img src="{icon_uri}" alt="ReaderQ" /></div>
  <div class="copy">
    <div class="eyebrow">{eyebrow}</div>
    <h1>{title}</h1>
    <div class="sub">{subtitle}</div>
    <div class="chips">{chip_html}</div>
  </div>
</div>
</body></html>"""


def phone_shell_css(font_stack: str, serif_stack: str, bg_css: str) -> str:
    return f"""
* {{ box-sizing: border-box; margin: 0; padding: 0; }}
html, body {{ width: 1080px; height: 1920px; overflow: hidden; font-family: {font_stack}; }}
.canvas {{
  position: relative; width: 1080px; height: 1920px;
  background: {bg_css};
  display: flex; flex-direction: column; align-items: center;
  padding: 92px 68px 0;
}}
.kicker {{
  font-size: 24px; font-weight: 700; letter-spacing: 0.14em;
  text-transform: uppercase; margin-bottom: 20px; z-index: 2;
}}
h1 {{
  font-family: {serif_stack}; font-size: 74px; font-weight: 700;
  line-height: 1.14; text-align: center; margin-bottom: 22px; z-index: 2;
}}
.subtitle {{
  font-size: 31px; line-height: 1.48; text-align: center;
  max-width: 880px; margin-bottom: 34px; z-index: 2;
}}
.badges {{
  display: flex; gap: 14px; flex-wrap: wrap; justify-content: center;
  margin-bottom: 52px; z-index: 2;
}}
.badge {{
  padding: 12px 24px; border-radius: 999px; font-size: 23px; font-weight: 600;
}}
.phone {{
  position: relative; z-index: 2;
  width: 790px; flex: 1; min-height: 0;
  background: #121211;
  border-radius: 76px 76px 0 0;
  padding: 20px 20px 0;
  box-shadow: 0 30px 90px rgba(0,0,0,0.34), 0 0 0 3px rgba(255,255,255,0.16);
}}
.screen {{
  width: 100%; height: 100%;
  border-radius: 58px 58px 0 0;
  overflow: hidden;
  background: #FAF8F3;
  position: relative;
}}
.notch {{
  position: absolute; top: 18px; left: 50%; transform: translateX(-50%);
  width: 130px; height: 28px; border-radius: 999px; background: #121211; z-index: 10;
}}
"""


def build_phone_1(lang: str, widget_shot_uri: str) -> str:
    if lang == "zh-CN":
        kicker = "READERQ 2.0 · 桌面小组件"
        title = "读客日报<br/>常驻手机桌面"
        sub = "纽约时报风编辑排版 · 浅深色自适应<br/>轻轻一点直达正文继续精读"
        badges = ["2×2 迷你卡", "4×2 头条横卡", "4×4 全版", "4×6 双栏大报"]
        font_stack = '"PingFang SC", "Hiragino Sans GB", sans-serif'
        serif_stack = '"Songti SC", "STSong", Georgia, serif'
    else:
        kicker = "READERQ 2.0 · EDITORIAL WIDGETS"
        title = "Your Daily Front Page<br/>Right on Home Screen"
        sub = "NYT-inspired typography · Auto light & dark<br/>Tap any headline to resume deep reading"
        badges = ["2×2 Mini", "4×2 Compact", "4×4 Full", "4×6 Broadsheet"]
        font_stack = '-apple-system, BlinkMacSystemFont, "Helvetica Neue", sans-serif'
        serif_stack = 'Georgia, "Times New Roman", serif'

    css = phone_shell_css(
        font_stack, serif_stack,
        "linear-gradient(165deg, #FBF7EE 0%, #EFE6D5 58%, #E4D4B9 100%)"
    )
    b_html = "".join(
        f'<span class="badge" style="background:rgba(26,25,23,0.08);color:#2B251D;border:1px solid rgba(26,25,23,0.12);">{b}</span>'
        for b in badges
    )
    return f"""<!DOCTYPE html>
<html><head><meta charset="utf-8"><style>{css}
.kicker {{ color: #C2572C; }}
h1 {{ color: #1A1917; }}
.subtitle {{ color: #564E43; }}
.shot {{ width: 100%; height: 100%; object-fit: cover; object-position: center top; display: block; }}
</style></head><body>
<div class="canvas">
  <div class="kicker">{kicker}</div>
  <h1>{title}</h1>
  <div class="subtitle">{sub}</div>
  <div class="badges">{b_html}</div>
  <div class="phone">
    <div class="screen">
      <img class="shot" src="{widget_shot_uri}" alt="Widget" />
    </div>
  </div>
</div>
</body></html>"""


def build_phone_2(lang: str, art_uri: str) -> str:
    if lang == "zh-CN":
        kicker = "AI 深度精读 × 多色高亮"
        title = "长文秒变<br/>结构化深度博客"
        sub = "原文 / AI 博客一键切换 · 荧光划线批注<br/>自动提炼核心论点与视觉图解"
        badges = ["原文 / AI 博客", "五色高亮", "视觉图解"]
        tab_orig, tab_blog = "原文精读", "AI 博客"
        doc_tag = "精选长文 · 12 分钟"
        doc_title = "为什么深度阅读正在成为 AI 时代最稀缺的认知杠杆"
        doc_meta = "Paul Graham · 5 条划线 · 已读 68%"
        p1 = "当内容生成成本趋近于零，人类阅读的价值反而迎来重估。"
        hl1 = "真正拉开差距的，不是读了多少字，而是能否把外部信号转化为长期记忆与独立判断。"
        ai_hdr = "AI 精读洞察"
        ai_p1 = "1. 信息过载时代，主动策展比被动刷流更关键；"
        ai_p2 = "2. 将高价值段落转化为批注与双链，形成复利；"
        ai_p3 = "3. 本地优先引擎保障十万级资料毫秒级检索。"
        note = "批注：这段完美解释了我坚持用 Readwise 汇总划线的底层逻辑。"
        font_stack = '"PingFang SC", "Hiragino Sans GB", sans-serif'
        serif_stack = '"Songti SC", "STSong", Georgia, serif'
    else:
        kicker = "AI DEEP BLOG × HIGHLIGHTS"
        title = "Turn Long Reads Into<br/>Structured Insights"
        sub = "Switch between Original & AI Blog in one tap<br/>Multi-color highlights & interactive notes"
        badges = ["Original / AI Blog", "5-Color Ink", "Visual Cards"]
        tab_orig, tab_blog = "Original", "AI Blog"
        doc_tag = "FEATURED ESSAY · 12 MIN"
        doc_title = "Why Deep Reading Is the Ultimate Leverage in the AI Era"
        doc_meta = "Paul Graham · 5 highlights · 68% read"
        p1 = "As content generation costs drop toward zero, careful reading becomes more valuable than ever."
        hl1 = "The real edge isn't how many words you scan, but turning external signal into lasting judgment."
        ai_hdr = "AI Structural Synthesis"
        ai_p1 = "1. Active curation beats endless algorithmic feeds."
        ai_p2 = "2. Highlights + personal notes compound into insight."
        ai_p3 = "3. Local-first search keeps 100k+ docs instant."
        note = "Note: Exactly why I sync every highlight to my permanent library."
        font_stack = '-apple-system, BlinkMacSystemFont, "Helvetica Neue", sans-serif'
        serif_stack = 'Georgia, "Times New Roman", serif'

    css = phone_shell_css(
        font_stack, serif_stack,
        "linear-gradient(165deg, #F3F6F1 0%, #DFEAE2 55%, #C9DCD0 100%)"
    )
    b_html = "".join(
        f'<span class="badge" style="background:rgba(16,66,48,0.09);color:#114232;border:1px solid rgba(16,66,48,0.14);">{b}</span>'
        for b in badges
    )
    return f"""<!DOCTYPE html>
<html><head><meta charset="utf-8"><style>{css}
.bg-art {{
  position: absolute; inset: 0; background-image: url('{art_uri}');
  background-size: cover; background-position: center; opacity: 0.14; filter: blur(22px);
}}
.kicker {{ color: #1F6F54; }}
h1 {{ color: #13251E; }}
.subtitle {{ color: #3A5449; }}
.ui {{ padding: 66px 42px 40px; height: 100%; background: #FCFAF4; display: flex; flex-direction: column; }}
.topbar {{ display: flex; justify-content: center; margin-bottom: 34px; }}
.seg {{
  display: inline-flex; background: #EFEAE0; padding: 6px; border-radius: 999px; gap: 6px;
}}
.seg span {{ padding: 11px 28px; border-radius: 999px; font-size: 22px; font-weight: 600; color: #6E665B; }}
.seg .act {{ background: #FFFFFF; color: #1A1917; box-shadow: 0 3px 10px rgba(0,0,0,0.08); }}
.doc-tag {{ font-size: 20px; font-weight: 700; color: #C2572C; letter-spacing: 0.08em; margin-bottom: 14px; }}
.doc-title {{ font-family: {serif_stack}; font-size: 40px; font-weight: 700; color: #1A1917; line-height: 1.28; margin-bottom: 14px; }}
.doc-meta {{ font-size: 21px; color: #8A8275; margin-bottom: 26px; padding-bottom: 22px; border-bottom: 2px solid #E5DFD3; }}
.body-p {{ font-size: 25px; line-height: 1.66; color: #2B2721; margin-bottom: 22px; }}
.hl {{ background: rgba(244, 180, 40, 0.34); padding: 2px 6px; border-radius: 6px; }}
.note-box {{
  background: #F4EFE4; border-left: 6px solid #F4B428; padding: 16px 20px;
  border-radius: 0 14px 14px 0; font-size: 22px; color: #544D42; line-height: 1.5; margin-bottom: 28px;
}}
.ai-card {{
  background: linear-gradient(145deg, #EFF7F2 0%, #E4F2EA 100%);
  border: 2px solid rgba(31,111,84,0.18); border-radius: 24px; padding: 26px 28px; margin-bottom: 22px;
}}
.ai-hdr {{ font-size: 22px; font-weight: 800; color: #1F6F54; margin-bottom: 14px; }}
.ai-line {{ font-size: 23px; line-height: 1.62; color: #1E352C; margin-bottom: 8px; }}
.vis-card {{
  background: #FFFFFF; border: 2px solid #E8E1D3; border-radius: 22px; padding: 18px 22px;
  display: flex; align-items: center; gap: 20px; margin-bottom: 22px;
}}
.vis-card img {{ width: 132px; height: 92px; border-radius: 14px; object-fit: cover; flex-shrink: 0; }}
.vis-t {{ font-size: 22px; font-weight: 700; color: #1A1917; margin-bottom: 6px; }}
.vis-s {{ font-size: 19px; color: #6E665B; line-height: 1.42; }}
.toolbar {{
  margin-top: auto; background: #FFFFFF; border: 2px solid #EAE4D8; border-radius: 999px;
  padding: 18px 34px; display: flex; justify-content: space-around; align-items: center;
  box-shadow: 0 12px 30px rgba(0,0,0,0.06);
}}
.dot {{ width: 32px; height: 32px; border-radius: 50%; }}
</style></head><body>
<div class="canvas">
  <div class="bg-art"></div>
  <div class="kicker">{kicker}</div>
  <h1>{title}</h1>
  <div class="subtitle">{sub}</div>
  <div class="badges">{b_html}</div>
  <div class="phone">
    <div class="screen">
      <div class="notch"></div>
      <div class="ui">
        <div class="topbar">
          <div class="seg"><span>{tab_orig}</span><span class="act">{tab_blog}</span></div>
        </div>
        <div class="doc-tag">{doc_tag}</div>
        <div class="doc-title">{doc_title}</div>
        <div class="doc-meta">{doc_meta}</div>
        <div class="body-p">{p1} <span class="hl">{hl1}</span></div>
        <div class="note-box">{note}</div>
        <div class="ai-card">
          <div class="ai-hdr">✦ {ai_hdr}</div>
          <div class="ai-line">{ai_p1}</div>
          <div class="ai-line">{ai_p2}</div>
          <div class="ai-line">{ai_p3}</div>
        </div>
        <div class="vis-card">
          <img src="{art_uri}" alt="Visual" />
          <div>
            <div class="vis-t">{"AI 概念图解 · 一键生成" if lang == "zh-CN" else "AI Visual Concept Card"}</div>
            <div class="vis-s">{"长按保存到系统相册，或附入知识卡片永久回顾。" if lang == "zh-CN" else "Save crisp diagrams to Photos or attach to your notes."}</div>
          </div>
        </div>
        <div class="toolbar">
          <div class="dot" style="background:#F4B428;"></div>
          <div class="dot" style="background:#34D399;"></div>
          <div class="dot" style="background:#60A5FA;"></div>
          <div class="dot" style="background:#A78BFA;"></div>
          <span style="font-size:24px;font-weight:700;color:#1A1917;">Aa</span>
          <svg width="30" height="30" viewBox="0 0 24 24" fill="none" stroke="#C2572C" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round"><path d="M3 18v-6a9 9 0 0 1 18 0v6"/><path d="M21 19a2 2 0 0 1-2 2h-1a2 2 0 0 1-2-2v-3a2 2 0 0 1 2-2h3zM3 19a2 2 0 0 0 2 2h1a2 2 0 0 0 2-2v-3a2 2 0 0 0-2-2H3z"/></svg>
        </div>
      </div>
    </div>
  </div>
</div>
</body></html>"""


def build_phone_3(lang: str, art_uri: str) -> str:
    if lang == "zh-CN":
        kicker = "超拟人语音 × 原生锁屏播控"
        title = "通勤也能<br/>沉浸听完长文章"
        sub = "逐句高亮跟随 · 多音色与倍速切换<br/>Android 原生前台服务与通知栏播控"
        badges = ["超拟人 TTS", "1.25× 倍速", "锁屏媒体控制"]
        now_lbl = "正在朗读 · 晓晓自然音色"
        doc_t = "什么是循环工程？深入理解新一代 Agent 系统"
        doc_s = "orkes.io · 预计剩余 06:42"
        hl_line = "“优秀的阅读工具应该顺应你的生活节奏，而不是把你锁在屏幕前。”"
        next_line = "下一段：如何利用后台媒体会话与音频焦点管理，在耳机断开时自动暂停……"
        ctrl_title = "ReaderQ 有声精读"
        ctrl_sub = "晓晓 · 1.25× · 锁屏与蓝牙耳机同步控制"
        font_stack = '"PingFang SC", "Hiragino Sans GB", sans-serif'
        serif_stack = '"Songti SC", "STSong", Georgia, serif'
    else:
        kicker = "NEURAL AUDIOBOOK × MEDIA SESSION"
        title = "Listen to Any Article<br/>Hands-Free Anywhere"
        sub = "Sentence-by-sentence highlight sync · Custom speed<br/>Native Android lock-screen & Bluetooth controls"
        badges = ["Neural TTS", "1.25× Speed", "Lock-Screen Controls"]
        now_lbl = "NOW PLAYING · NEURAL VOICE"
        doc_t = "What Is Loop Engineering? Inside Modern Agent Systems"
        doc_s = "orkes.io · 06:42 remaining"
        hl_line = "“A great reading companion adapts to your day instead of locking you to a screen.”"
        next_line = "Up next: Native MediaSession audio focus pauses cleanly when headphones disconnect..."
        ctrl_title = "ReaderQ Audiobook"
        ctrl_sub = "Neural Voice · 1.25× · Lock-screen synced"
        font_stack = '-apple-system, BlinkMacSystemFont, "Helvetica Neue", sans-serif'
        serif_stack = 'Georgia, "Times New Roman", serif'

    css = phone_shell_css(
        font_stack, serif_stack,
        "linear-gradient(165deg, #101524 0%, #17213B 55%, #1E2D52 100%)"
    )
    b_html = "".join(
        f'<span class="badge" style="background:rgba(244,180,40,0.16);color:#F7CF6E;border:1px solid rgba(244,180,40,0.34);">{b}</span>'
        for b in badges
    )
    return f"""<!DOCTYPE html>
<html><head><meta charset="utf-8"><style>{css}
.bg-art {{
  position: absolute; inset: 0; background-image: url('{art_uri}');
  background-size: cover; background-position: center; opacity: 0.22; filter: blur(26px);
}}
.kicker {{ color: #F4B428; }}
h1 {{ color: #F8F5EE; }}
.subtitle {{ color: #C6D0E4; }}
.ui {{ padding: 68px 42px 44px; height: 100%; background: linear-gradient(180deg, #13161E 0%, #0E1015 100%); display: flex; flex-direction: column; color: #F4EFE6; }}
.cover-card {{
  width: 100%; height: 360px; border-radius: 28px; overflow: hidden;
  position: relative; margin-bottom: 30px;
  box-shadow: 0 20px 44px rgba(0,0,0,0.45);
}}
.cover-card img {{ width: 100%; height: 100%; object-fit: cover; }}
.cover-scrim {{
  position: absolute; inset: 0;
  background: linear-gradient(180deg, rgba(0,0,0,0.1) 0%, rgba(12,14,20,0.82) 100%);
  display: flex; flex-direction: column; justify-content: flex-end; padding: 26px;
}}
.now-lbl {{ font-size: 19px; font-weight: 700; color: #F4B428; letter-spacing: 0.08em; margin-bottom: 8px; }}
.doc-t {{ font-family: {serif_stack}; font-size: 30px; font-weight: 700; line-height: 1.28; color: #FFFFFF; }}
.doc-s {{ font-size: 20px; color: rgba(255,255,255,0.72); margin-top: 8px; }}
.hl-card {{
  background: rgba(244,180,40,0.14); border: 2px solid rgba(244,180,40,0.42);
  border-radius: 22px; padding: 24px 26px; margin-bottom: 20px;
  font-family: {serif_stack}; font-size: 27px; line-height: 1.56; color: #FDF6E3;
}}
.next-p {{ font-size: 22px; line-height: 1.55; color: #8A93A5; padding: 0 8px; margin-bottom: 28px; }}
.wave-row {{ display: flex; align-items: center; gap: 12px; justify-content: center; margin: 22px 0 36px; }}
.bar {{ width: 9px; border-radius: 99px; background: #F4B428; }}
.media-card {{
  background: rgba(255,255,255,0.08);
  border: 1.5px solid rgba(255,255,255,0.14); border-radius: 28px; padding: 30px;
}}
.mc-title {{ font-size: 25px; font-weight: 700; color: #FFFFFF; margin-bottom: 6px; }}
.mc-sub {{ font-size: 20px; color: #B7C0D1; margin-bottom: 20px; }}
.prog-bg {{ width: 100%; height: 8px; border-radius: 99px; background: rgba(255,255,255,0.16); margin-bottom: 10px; overflow: hidden; }}
.prog-fg {{ width: 58%; height: 100%; background: linear-gradient(90deg, #F4B428, #E07B4E); border-radius: 99px; }}
.times {{ display: flex; justify-content: space-between; font-size: 18px; color: #9DA7B8; margin-bottom: 20px; }}
.ctrls {{ display: flex; justify-content: center; align-items: center; gap: 40px; }}
.play {{
  width: 78px; height: 78px; border-radius: 50%; background: #F4B428; color: #1A1917;
  display: flex; align-items: center; justify-content: center; font-size: 32px; font-weight: 800;
}}
.skip {{ font-size: 30px; color: #E8EBF2; }}
.spd {{
  position: absolute; right: 26px; bottom: 48px; padding: 6px 14px;
  border-radius: 999px; background: rgba(244,180,40,0.2); color: #F4B428; font-size: 20px; font-weight: 700;
}}
</style></head><body>
<div class="canvas">
  <div class="bg-art"></div>
  <div class="kicker">{kicker}</div>
  <h1>{title}</h1>
  <div class="subtitle">{sub}</div>
  <div class="badges">{b_html}</div>
  <div class="phone">
    <div class="screen">
      <div class="notch"></div>
      <div class="ui">
        <div class="cover-card">
          <img src="{art_uri}" alt="Cover" />
          <div class="cover-scrim">
            <div class="now-lbl">{now_lbl}</div>
            <div class="doc-t">{doc_t}</div>
            <div class="doc-s">{doc_s}</div>
          </div>
        </div>
        <div class="hl-card">{hl_line}</div>
        <div class="next-p">{next_line}</div>
        <div class="wave-row">
          <div class="bar" style="height:22px;opacity:.5;"></div>
          <div class="bar" style="height:44px;opacity:.85;"></div>
          <div class="bar" style="height:64px;"></div>
          <div class="bar" style="height:36px;opacity:.75;"></div>
          <div class="bar" style="height:56px;"></div>
          <div class="bar" style="height:72px;"></div>
          <div class="bar" style="height:42px;opacity:.8;"></div>
          <div class="bar" style="height:26px;opacity:.55;"></div>
          <div class="bar" style="height:50px;opacity:.9;"></div>
          <div class="bar" style="height:30px;opacity:.65;"></div>
        </div>
        <div class="media-card" style="position:relative;">
          <div class="mc-title">{ctrl_title}</div>
          <div class="mc-sub">{ctrl_sub}</div>
          <div class="prog-bg"><div class="prog-fg"></div></div>
          <div class="times"><span>09:18</span><span>16:00</span></div>
          <div class="ctrls">
            <span class="skip">⏮</span>
            <div class="play">❚❚</div>
            <span class="skip">⏭</span>
          </div>
          <div class="spd">1.25×</div>
        </div>
      </div>
    </div>
  </div>
</div>
</body></html>"""


def build_phone_4(lang: str, art_uri: str, icon_uri: str, water_uri: str, starry_uri: str) -> str:
    if lang == "zh-CN":
        kicker = "本地优先 × READWISE 双向同步"
        title = "十万级离线引擎<br/>四套护眼阅读主题"
        sub = "Rust SQLite + Zstd 极速冷热存储<br/>离线畅读批注，联网自动双向同步"
        badges = ["Rust 核心", "Zstd 压缩", "折叠屏优化"]
        stat_l = [("100K+", "离线索引"), ("< 15ms", "检索延迟"), ("双向同步", "Readwise V3")]
        theme_hdr = "四套全场景护眼主题"
        themes = [
            ("明亮纯白", "#FCFCFA", "#18181B", "#2563EB"),
            ("经典羊皮纸", "#F6F1E7", "#2B231B", "#9A5B25"),
            ("深邃暗黑", "#0E0F13", "#F4F4F6", "#6366F1"),
            ("禅意翡翠", "#071310", "#ECFDF5", "#10B981"),
        ]
        sync_hdr = "多端无缝协同"
        sync_p = "所有划线、笔记、标签与 AI 博客实时写入本地沙盒，并通过官方 Readwise API 自动同步至 Obsidian、Logseq 与 Notion。"
        font_stack = '"PingFang SC", "Hiragino Sans GB", sans-serif'
        serif_stack = '"Songti SC", "STSong", Georgia, serif'
    else:
        kicker = "LOCAL-FIRST × READWISE SYNC"
        title = "100K+ Offline Library<br/>4 Signature Themes"
        sub = "Rust SQLite + Zstd compression engine<br/>Read offline, sync cleanly across devices"
        badges = ["Rust Core", "Zstd Storage", "Foldable Ready"]
        stat_l = [("100K+", "Indexed Docs"), ("< 15ms", "Local Search"), ("2-Way Sync", "Readwise V3")]
        theme_hdr = "Four Crafted Reading Themes"
        themes = [
            ("Light Paper", "#FCFCFA", "#18181B", "#2563EB"),
            ("Warm Sepia", "#F6F1E7", "#2B231B", "#9A5B25"),
            ("OLED Dark", "#0E0F13", "#F4F4F6", "#6366F1"),
            ("Zen Emerald", "#071310", "#ECFDF5", "#10B981"),
        ]
        sync_hdr = "Seamless Ecosystem Sync"
        sync_p = "Every highlight, note, tag, and AI essay stays safely in your local vault and syncs cleanly to Obsidian, Logseq, and Notion via Readwise."
        font_stack = '-apple-system, BlinkMacSystemFont, "Helvetica Neue", sans-serif'
        serif_stack = 'Georgia, "Times New Roman", serif'

    css = phone_shell_css(
        font_stack, serif_stack,
        "linear-gradient(165deg, #FBF4E9 0%, #F1DFC6 58%, #E6C7A3 100%)"
    )
    b_html = "".join(
        f'<span class="badge" style="background:rgba(120,62,24,0.10);color:#6B3414;border:1px solid rgba(120,62,24,0.18);">{b}</span>'
        for b in badges
    )
    stat_html = "".join(
        f'<div class="stat"><div class="sv">{v}</div><div class="sl">{l}</div></div>'
        for v, l in stat_l
    )
    theme_html = "".join(
        f'<div class="th" style="background:{bg};color:{fg};">'
        f'<div class="th-dot" style="background:{acc};"></div>'
        f'<div class="th-name">{name}</div>'
        f'<div class="th-line" style="background:{fg};opacity:.25;"></div>'
        f'<div class="th-line" style="width:68%;background:{fg};opacity:.18;"></div>'
        f'</div>'
        for name, bg, fg, acc in themes
    )
    return f"""<!DOCTYPE html>
<html><head><meta charset="utf-8"><style>{css}
.bg-art {{
  position: absolute; inset: 0; background-image: url('{art_uri}');
  background-size: cover; background-position: center; opacity: 0.16; filter: blur(22px);
}}
.kicker {{ color: #B44C1E; }}
h1 {{ color: #241910; }}
.subtitle {{ color: #5D4332; }}
.ui {{ padding: 66px 40px 42px; height: 100%; background: #FAF8F3; display: flex; flex-direction: column; gap: 24px; }}
.hdr {{ display: flex; align-items: center; gap: 20px; }}
.hdr img {{ width: 76px; height: 76px; border-radius: 18px; box-shadow: 0 8px 20px rgba(0,0,0,0.12); }}
.hdr-t {{ font-family: {serif_stack}; font-size: 34px; font-weight: 700; color: #1A1917; }}
.hdr-s {{ font-size: 20px; color: #8A8275; margin-top: 2px; }}
.stats {{ display: grid; grid-template-columns: repeat(3, 1fr); gap: 14px; }}
.stat {{ background: #FFFFFF; border: 2px solid #E8E1D3; border-radius: 20px; padding: 20px 14px; text-align: center; }}
.sv {{ font-size: 30px; font-weight: 800; color: #C2572C; margin-bottom: 4px; }}
.sl {{ font-size: 18px; color: #6E665B; font-weight: 600; }}
.sec-h {{ font-size: 22px; font-weight: 700; color: #1A1917; margin-top: 6px; }}
.themes {{ display: grid; grid-template-columns: 1fr 1fr; gap: 16px; }}
.th {{ border-radius: 22px; padding: 22px; border: 2px solid rgba(0,0,0,0.08); }}
.th-dot {{ width: 22px; height: 22px; border-radius: 50%; margin-bottom: 12px; }}
.th-name {{ font-size: 22px; font-weight: 700; margin-bottom: 12px; }}
.th-line {{ height: 8px; border-radius: 99px; margin-bottom: 8px; }}
.sync-card {{
  background: #1A1917; color: #F5EFE4; border-radius: 26px; padding: 28px; margin-top: 4px;
}}
.gallery-row {{ display: grid; grid-template-columns: repeat(3, 1fr); gap: 12px; }}
.gal-item {{ height: 156px; border-radius: 18px; overflow: hidden; border: 2px solid rgba(0,0,0,0.08); position: relative; }}
.gal-item img {{ width: 100%; height: 100%; object-fit: cover; display: block; }}
.gal-cap {{
  position: absolute; left: 0; right: 0; bottom: 0; padding: 14px 10px 8px;
  background: linear-gradient(180deg, rgba(0,0,0,0) 0%, rgba(0,0,0,0.68) 100%);
  color: #FFF; font-size: 16px; font-weight: 600; text-align: center;
}}
.sync-h {{ font-size: 24px; font-weight: 700; color: #F4B428; margin-bottom: 10px; }}
.sync-p {{ font-size: 22px; line-height: 1.56; color: #DED6C9; }}
</style></head><body>
<div class="canvas">
  <div class="bg-art"></div>
  <div class="kicker">{kicker}</div>
  <h1>{title}</h1>
  <div class="subtitle">{sub}</div>
  <div class="badges">{b_html}</div>
  <div class="phone">
    <div class="screen">
      <div class="notch"></div>
      <div class="ui">
        <div class="hdr">
          <img src="{icon_uri}" alt="ReaderQ" />
          <div>
            <div class="hdr-t">ReaderQ 2.0</div>
            <div class="hdr-s">Rust Core · SQLite WAL · Zstd</div>
          </div>
        </div>
        <div class="stats">{stat_html}</div>
        <div class="sec-h">{theme_hdr}</div>
        <div class="themes">{theme_html}</div>
        <div class="sec-h">{"世界名画光学毛玻璃" if lang == "zh-CN" else "Museum Masterpiece Glass"}</div>
        <div class="gallery-row">
          <div class="gal-item"><img src="{art_uri}" alt="Monet"/><div class="gal-cap">{"日出·印象" if lang == "zh-CN" else "Sunrise"}</div></div>
          <div class="gal-item"><img src="{water_uri}" alt="Water Lilies"/><div class="gal-cap">{"睡莲" if lang == "zh-CN" else "Water Lilies"}</div></div>
          <div class="gal-item"><img src="{starry_uri}" alt="Starry Night"/><div class="gal-cap">{"星月夜" if lang == "zh-CN" else "Starry Night"}</div></div>
        </div>
        <div class="sync-card">
          <div class="sync-h">↻ {sync_hdr}</div>
          <div class="sync-p">{sync_p}</div>
        </div>
      </div>
    </div>
  </div>
</div>
</body></html>"""


def main() -> None:
    if not Path(CHROME_BIN).exists():
        raise SystemExit(f"Chrome not found at {CHROME_BIN}")

    icon_uri = data_uri(ICON_PATH, "image/png")
    widget_uri = data_uri(USER_WIDGET_SHOT, "image/jpeg")
    water_uri = data_uri(WATERLILIES_PATH, "image/jpeg")
    starry_uri = data_uri(STARRY_PATH, "image/jpeg")
    sunrise_uri = data_uri(SUNRISE_PATH, "image/jpeg")

    for lang in ("zh-CN", "en-US"):
        out_dir = OUT_ROOT / lang
        jobs = [
            ("feature_graphic.png", build_feature_graphic(lang, icon_uri, sunrise_uri), 1024, 500),
            ("phone_1.png", build_phone_1(lang, widget_uri), 1080, 1920),
            ("phone_2.png", build_phone_2(lang, water_uri), 1080, 1920),
            ("phone_3.png", build_phone_3(lang, starry_uri), 1080, 1920),
            ("phone_4.png", build_phone_4(lang, sunrise_uri, icon_uri, water_uri, starry_uri), 1080, 1920),
        ]
        for filename, html, w, h in jobs:
            dest = out_dir / filename
            render_html(html, dest, w, h)
            verify_size(dest, w, h)
            print(f"✓ {dest.relative_to(ROOT)} ({w}x{h})")


if __name__ == "__main__":
    main()
