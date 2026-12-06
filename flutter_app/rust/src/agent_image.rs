use crate::agent_codex::agent_sandbox_dir;
use crate::agent_store::insert_generated_asset;
use crate::db::{get_settings, open_db};
use crate::models::{AppSettings, GeneratedAsset};
use crate::oss_vault::{build_ai_http_client, build_http_client, oss_config_from_settings, oss_put_bytes};
use crate::sync_ai::stream_openai_completion;
use anyhow::{anyhow, Result};
use base64::Engine;
use chrono::Utc;
use reqwest::Client;
use serde_json::{json, Value};
use std::path::Path;
use std::sync::atomic::AtomicBool;
use std::sync::Arc;

/// Decides whether the requested visual asset is best rendered as a zero-garble crisp CJK Vector SVG
/// (`"svg"`) or an AI diffusion bitmap (`"bitmap"`).
pub fn choose_render_format(settings: &AppSettings, asset_type: &str, prompt: &str) -> String {
    if settings.image_provider == "svg_vector_only" {
        return "svg".to_string();
    }
    if settings.image_provider != "auto" {
        // Explicit bitmap provider selected, except `quote_card` which always benefits from crisp typography unless overridden
        if asset_type == "quote_card" {
            return "svg".to_string();
        }
        return "bitmap".to_string();
    }
    // `auto` mode: dense CJK architecture diagrams & quote cards use crisp vector SVG;
    // covers, quest art/badges, sketchnotes & artistic illustrations use bitmap (with SVG fallback).
    let lower = prompt.to_lowercase();
    if asset_type == "diagram"
        || asset_type == "quote_card"
        || lower.contains("架构图")
        || lower.contains("流程图")
        || lower.contains("对比表")
        || lower.contains("思维导图")
    {
        "svg".to_string()
    } else {
        "bitmap".to_string()
    }
}

pub async fn generate_visual_asset(
    db_path: &Path,
    payload: &Value,
    cancel: Arc<AtomicBool>,
) -> Result<GeneratedAsset> {
    let doc_id = payload
        .get("document_id")
        .and_then(|v| v.as_str())
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty());
    let hl_id = payload
        .get("highlight_id")
        .and_then(|v| v.as_str())
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty());
    let asset_type = payload
        .get("asset_type")
        .and_then(|v| v.as_str())
        .unwrap_or("diagram")
        .to_string();
    let title = payload
        .get("title")
        .and_then(|v| v.as_str())
        .unwrap_or("ReaderQ 智能视觉图解")
        .trim()
        .to_string();
    let context_text = payload
        .get("context_text")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .trim();
    let user_prompt = payload
        .get("user_prompt")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .trim();

    let settings = {
        let conn = open_db(db_path)?;
        get_settings(&conn)?
    };

    let format_choice = choose_render_format(
        &settings,
        &asset_type,
        &format!("{title} {user_prompt}"),
    );
    let sandbox_assets = agent_sandbox_dir(db_path)?.join("assets");
    std::fs::create_dir_all(&sandbox_assets)?;

    let asset_id = format!("asset_{}", Utc::now().timestamp_micros());
    let now = Utc::now().to_rfc3339();

    if format_choice == "bitmap" {
        if let Ok((png_bytes, effective_prompt)) =
            try_generate_bitmap(&db_path, &settings, &asset_type, &title, context_text, user_prompt, cancel.clone()).await
        {
            let local_file = sandbox_assets.join(format!("{asset_id}.png"));
            std::fs::write(&local_file, &png_bytes)?;

            let mut oss_url = None;
            if let Ok(cfg) = oss_config_from_settings(&settings) {
                if let Ok(client) = build_http_client() {
                    let obj_key = format!(
                        "{}/agent_assets/{}/{}.png",
                        cfg.path_prefix.trim_matches('/'),
                        doc_id.as_deref().unwrap_or("global"),
                        asset_id
                    );
                    if let Ok(u) = oss_put_bytes(&client, &cfg, &obj_key, "image/png", png_bytes).await {
                        oss_url = Some(u);
                    }
                }
            }

            let asset = GeneratedAsset {
                id: asset_id,
                document_id: doc_id,
                highlight_id: hl_id,
                asset_type,
                render_format: "bitmap".to_string(),
                title,
                prompt: effective_prompt,
                local_path: Some(local_file.display().to_string()),
                oss_url,
                svg_markup: None,
                created_at: now,
            };
            let conn = open_db(db_path)?;
            insert_generated_asset(&conn, &asset)?;
            return Ok(asset);
        }
    }

    // Crisp Chinese Vector SVG Card / Architecture Diagram Generation (primary for diagrams/quote_cards, resilient fallback for bitmaps)
    let svg_markup = generate_crisp_cjk_svg(
        db_path,
        &settings,
        &asset_type,
        &title,
        context_text,
        user_prompt,
        cancel,
    )
    .await?;
    let local_file = sandbox_assets.join(format!("{asset_id}.svg"));
    std::fs::write(&local_file, svg_markup.as_bytes())?;

    let mut oss_url = None;
    if let Ok(cfg) = oss_config_from_settings(&settings) {
        if let Ok(client) = build_http_client() {
            let obj_key = format!(
                "{}/agent_assets/{}/{}.svg",
                cfg.path_prefix.trim_matches('/'),
                doc_id.as_deref().unwrap_or("global"),
                asset_id
            );
            if let Ok(u) = oss_put_bytes(
                &client,
                &cfg,
                &obj_key,
                "image/svg+xml; charset=utf-8",
                svg_markup.as_bytes().to_vec(),
            )
            .await
            {
                oss_url = Some(u);
            }
        }
    }

    let asset = GeneratedAsset {
        id: asset_id,
        document_id: doc_id,
        highlight_id: hl_id,
        asset_type,
        render_format: "svg".to_string(),
        title: title.clone(),
        prompt: if user_prompt.is_empty() {
            title
        } else {
            user_prompt.to_string()
        },
        local_path: Some(local_file.display().to_string()),
        oss_url,
        svg_markup: Some(svg_markup),
        created_at: now,
    };
    let conn = open_db(db_path)?;
    insert_generated_asset(&conn, &asset)?;
    Ok(asset)
}

async fn try_generate_bitmap(
    db_path: &Path,
    settings: &AppSettings,
    asset_type: &str,
    title: &str,
    context_text: &str,
    user_prompt: &str,
    cancel: Arc<AtomicBool>,
) -> Result<(Vec<u8>, String)> {
    let style_guide = match asset_type {
        "cover" => "Editorial magazine cover illustration, refined minimalist aesthetic, warm gallery lighting, no garbled text",
        "quest_art" => "Atmospheric fantasy-tech knowledge dungeon scene illustration, luminous emerald and gold accents, crisp digital painting",
        "quest_badge" => "Collectible 3D enamel achievement emblem, radiant gold and emerald filigree on dark velvet background, centered icon",
        "sketchnote" => "Clean visual sketchnote illustration, warm parchment background, structured visual metaphors and icons, minimalist ink and watercolor",
        _ => "Modern editorial concept illustration, clean composition, high aesthetic quality",
    };

    let snippet: String = context_text.chars().take(360).collect();
    let visual_prompt = if !user_prompt.is_empty() {
        format!("{style_guide}. Subject: {user_prompt}. Context: {title}. {snippet}")
    } else {
        format!("{style_guide}. Theme inspired by: {title}. {snippet}")
    };

    // 1. Desktop Codex MCP route if explicitly chosen
    #[cfg(not(any(target_os = "ios", target_os = "android")))]
    if settings.image_provider == "codex_mcp" {
        let out_path = agent_sandbox_dir(db_path)?.join(format!(
            "codex_img_{}.png",
            Utc::now().timestamp_millis()
        ));
        let codex_p = format!(
            "请调用你已挂载的图像生成 MCP 或绘图工具生成一张 PNG 图片，保存到精确路径 `{}`。\n画面描述：{}",
            out_path.display(),
            visual_prompt
        );
        let _ = crate::agent_codex::run_codex_exec_stream(
            db_path,
            settings,
            &codex_p,
            true,
            None,
            cancel,
            |_| {},
        )
        .await?;
        if out_path.exists() {
            let bytes = std::fs::read(&out_path)?;
            let _ = std::fs::remove_file(&out_path);
            if !bytes.is_empty() {
                return Ok((bytes, visual_prompt));
            }
        }
        return Err(anyhow!("Codex 生图工具未产出目标 PNG 文件"));
    }
    let _ = (db_path, cancel);

    let api_key = if settings.image_reuse_ai_config {
        settings.openai_api_key.as_deref()
    } else {
        settings
            .image_api_key
            .as_deref()
            .or(settings.openai_api_key.as_deref())
    }
    .filter(|k| !k.trim().is_empty())
    .ok_or_else(|| anyhow!("未配置图像生成 API Key"))?;

    let base_url = if settings.image_reuse_ai_config {
        settings
            .openai_base_url
            .as_deref()
            .unwrap_or("https://api.openai.com/v1")
    } else {
        settings
            .image_base_url
            .as_deref()
            .filter(|u| !u.trim().is_empty())
            .or(settings.openai_base_url.as_deref())
            .unwrap_or("https://api.openai.com/v1")
    };

    let model = if settings.image_model.trim().is_empty() {
        "gpt-image-1"
    } else {
        settings.image_model.trim()
    };

    let client = build_ai_http_client()?;

    if settings.image_provider == "gemini_imagen" {
        let endpoint = format!(
            "{}/models/{}:predict?key={}",
            base_url.trim_end_matches('/'),
            model,
            api_key.trim()
        );
        let resp = client
            .post(&endpoint)
            .json(&json!({
                "instances": [{ "prompt": visual_prompt }],
                "parameters": { "sampleCount": 1 }
            }))
            .send()
            .await?;
        if !resp.status().is_success() {
            return Err(anyhow!("Gemini Imagen HTTP {}", resp.status()));
        }
        let val: Value = resp.json().await?;
        if let Some(b64) = val
            .get("predictions")
            .and_then(|p| p.get(0))
            .and_then(|p| p.get("bytesBase64Encoded"))
            .and_then(|v| v.as_str())
        {
            let bytes = base64::engine::general_purpose::STANDARD.decode(b64.trim())?;
            return Ok((bytes, visual_prompt));
        }
        return Err(anyhow!("Gemini Imagen 未返回图像数据"));
    }

    // Standard OpenAI-compatible `/images/generations` (works for OpenAI `gpt-image-1`, SiliconFlow `Flux/Kolors`, Volcengine Ark `doubao-seedream`!)
    let trimmed_base = base_url.trim_end_matches('/');
    let endpoint = if trimmed_base.ends_with("/images/generations") {
        trimmed_base.to_string()
    } else {
        format!("{trimmed_base}/images/generations")
    };

    let resp = client
        .post(&endpoint)
        .bearer_auth(api_key.trim())
        .json(&json!({
            "model": model,
            "prompt": visual_prompt,
            "n": 1,
            "size": "1024x1024",
        }))
        .send()
        .await?;

    if !resp.status().is_success() {
        return Err(anyhow!("图像接口返回 HTTP {}", resp.status()));
    }

    let val: Value = resp.json().await?;
    let first = val
        .get("data")
        .and_then(|d| d.get(0))
        .ok_or_else(|| anyhow!("图像接口返回空的 data 列表"))?;

    if let Some(b64) = first.get("b64_json").and_then(|v| v.as_str()) {
        let bytes = base64::engine::general_purpose::STANDARD.decode(b64.trim())?;
        return Ok((bytes, visual_prompt));
    }
    if let Some(img_url) = first.get("url").and_then(|v| v.as_str()) {
        let dl_client: Client = build_http_client()?;
        let bytes = dl_client.get(img_url).send().await?.bytes().await?.to_vec();
        return Ok((bytes, visual_prompt));
    }

    Err(anyhow!("未能解析生图响应中的 b64_json 或 url"))
}

/// Generates a crisp, zero-garble 1200x760 Chinese SVG Concept Diagram or 1080x1320 Quote Share Poster!
async fn generate_crisp_cjk_svg(
    db_path: &Path,
    settings: &AppSettings,
    asset_type: &str,
    title: &str,
    context_text: &str,
    user_prompt: &str,
    cancel: Arc<AtomicBool>,
) -> Result<String> {
    if asset_type == "quote_card" {
        return Ok(build_editorial_quote_card_svg(title, context_text, user_prompt));
    }

    let svg_prompt = format!(
        "请将以下文章核心概念与逻辑结构设计为一张高审美、现代杂志级排版的【独立 SVG 视觉架构图解】。\n\
         严格规范：\n\
         1. 只输出完整的 `<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 1200 760\" width=\"1200\" height=\"760\">...</svg>` 代码，不要包裹任何解释文字或 Markdown 代码块围栏；\n\
         2. 使用温暖羊皮纸渐变背景（如 #FAF7F0 -> #F2ECE1）、圆角信息模块卡片、清晰的因果/层级连接箭头与层次分明的简体中文标题与关键要点（font-family=\"'PingFang SC','Microsoft YaHei',sans-serif\"）；\n\
         3. 严禁文字重叠越界，每个卡片内单行文字控制在 18 字以内，XML 特殊字符（`&`, `<`, `>`）必须正确转义。\n\n\
         主题：{title}\n补充要求：{user_prompt}\n核心内容：\n{}",
        context_text.chars().take(3200).collect::<String>()
    );

    // 1. Try Smart Agent (Desktop Codex CLI or Remote Gateway) when enabled so users logged into Codex get bespoke SVG diagrams zero-config!
    if settings.agent_mode != "builtin_only" {
        if let Ok(agent_out) = crate::agent_codex::run_smart_agent(
            db_path,
            settings,
            "你是资深信息可视化与知识图解架构师，只输出合法纯净的独立 SVG 源码。",
            &svg_prompt,
            &svg_prompt,
            Vec::new(),
            false,
            None,
            cancel.clone(),
            |_| {},
        )
        .await
        {
            if let (Some(s), Some(e)) = (agent_out.text.find("<svg"), agent_out.text.rfind("</svg>")) {
                if e > s {
                    return Ok(agent_out.text[s..e + 6].to_string());
                }
            }
        }
    }

    // 2. Fallback to direct OpenAI-compatible completion if configured
    if let Some(api_key) = settings.openai_api_key.as_deref().filter(|k| !k.trim().is_empty()) {
        let base_url = settings
            .openai_base_url
            .as_deref()
            .unwrap_or("https://api.openai.com/v1");
        let model = settings.openai_model.as_deref().unwrap_or("gpt-4o-mini");
        if let Ok(ai_client) = build_ai_http_client() {
            if let Ok(out) = stream_openai_completion(
                &ai_client,
                base_url,
                api_key,
                model,
                vec![json!({ "role": "user", "content": svg_prompt })],
                4096,
                cancel,
                |_| {},
            )
            .await
            {
                if let (Some(s), Some(e)) = (out.find("<svg"), out.rfind("</svg>")) {
                    if e > s {
                        return Ok(out[s..e + 6].to_string());
                    }
                }
            }
        }
    }

    // 3. Deterministic clean SVG card fallback (guarantees 100% availability even offline!)
    Ok(build_editorial_quote_card_svg(title, context_text, user_prompt))
}

fn xml_escape(s: &str) -> String {
    s.replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
        .replace('"', "&quot;")
        .replace('\'', "&apos;")
}

pub fn build_editorial_quote_card_svg(title: &str, quote: &str, note: &str) -> String {
    let clean_quote = quote.trim();
    let mut wrapped_lines: Vec<String> = Vec::new();
    let mut cur = String::new();
    for ch in clean_quote.chars().take(240) {
        if ch == '\n' {
            if !cur.trim().is_empty() {
                wrapped_lines.push(cur.trim().to_string());
            }
            cur.clear();
            continue;
        }
        cur.push(ch);
        if cur.chars().count() >= 24 {
            wrapped_lines.push(cur.clone());
            cur.clear();
        }
    }
    if !cur.trim().is_empty() {
        wrapped_lines.push(cur.trim().to_string());
    }
    if wrapped_lines.is_empty() {
        wrapped_lines.push(title.chars().take(24).collect());
    }

    let mut text_nodes = String::new();
    for (idx, line) in wrapped_lines.iter().take(9).enumerate() {
        let y = 270 + idx * 54;
        text_nodes.push_str(&format!(
            r##"<text x="96" y="{y}" fill="#1E293B" font-size="32" font-weight="600" font-family="'PingFang SC','Songti SC','Microsoft YaHei',serif">{}</text>"##,
            xml_escape(line)
        ));
    }

    let safe_title = xml_escape(&title.chars().take(34).collect::<String>());
    let safe_note = xml_escape(&note.chars().take(46).collect::<String>());

    format!(
        r##"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1080 1200" width="1080" height="1200">
  <defs>
    <linearGradient id="bg" x1="0%" y1="0%" x2="100%" y2="100%">
      <stop offset="0%" stop-color="#FAF7F0"/>
      <stop offset="50%" stop-color="#F3EFE4"/>
      <stop offset="100%" stop-color="#E7F3EE"/>
    </linearGradient>
    <linearGradient id="accent" x1="0%" y1="0%" x2="100%" y2="0%">
      <stop offset="0%" stop-color="#059669"/>
      <stop offset="100%" stop-color="#0D9488"/>
    </linearGradient>
  </defs>
  <rect width="1080" height="1200" rx="42" fill="url(#bg)"/>
  <rect x="48" y="48" width="984" height="1104" rx="30" fill="#FFFFFF" fill-opacity="0.76" stroke="#D6D3C9" stroke-width="2"/>
  <rect x="96" y="112" width="76" height="8" rx="4" fill="url(#accent)"/>
  <text x="96" y="176" fill="#059669" font-size="24" font-weight="700" font-family="'PingFang SC','Microsoft YaHei',sans-serif">READERQ · 灵犀摘录与图解</text>
  {text_nodes}
  <line x1="96" y1="880" x2="984" y2="880" stroke="#E2E8F0" stroke-width="2"/>
  <text x="96" y="948" fill="#334155" font-size="26" font-weight="700" font-family="'PingFang SC','Microsoft YaHei',sans-serif">《{safe_title}》</text>
  <text x="96" y="1004" fill="#64748B" font-size="22" font-family="'PingFang SC','Microsoft YaHei',sans-serif">{safe_note}</text>
  <text x="96" y="1088" fill="#94A3B8" font-size="20" font-family="'PingFang SC','Microsoft YaHei',sans-serif">ReaderQ 2.0 · Codex Agentic Knowledge Sanctuary</text>
</svg>"##
    )
}
