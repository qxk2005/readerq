use crate::agent_codex::agent_sandbox_dir;
use crate::agent_store::{
    create_or_touch_agent_session, insert_agent_message, insert_generated_asset,
};
use crate::db::{get_document_full, get_settings, open_db};
use crate::models::{AgentMessage, AgentToolStep, AppSettings, GeneratedAsset};
use crate::oss_vault::{
    build_ai_http_client, build_http_client, export_local_cloud_profile, heal_oss_url_with_settings,
    oss_config_from_settings, oss_put_bytes, sync_profile_with_oss,
};
use crate::sync_ai::stream_openai_completion;
use anyhow::{anyhow, Result};
use base64::Engine;
use chrono::Utc;
use reqwest::Client;
use rusqlite::params;
use serde_json::{json, Value};
use std::path::Path;
use std::sync::atomic::AtomicBool;
use std::sync::Arc;
use std::time::Instant;

/// Ensures a `GeneratedAsset` has a local `.png` file on disk (downloading from `oss_url` if needed)
/// so local viewing, saving to Downloads, or saving to iOS Photos works seamlessly offline and across devices.
pub async fn ensure_visual_asset_png(db_path: &Path, payload: &Value) -> Result<Value> {
    let asset_id = payload
        .get("asset_id")
        .and_then(|v| v.as_str())
        .unwrap_or("asset")
        .trim();
    let local_path_str = payload
        .get("local_path")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .trim();
    let mut oss_url = payload
        .get("oss_url")
        .and_then(|v| v.as_str())
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty());

    let settings_opt = open_db(db_path).ok().and_then(|c| get_settings(&c).ok());
    if let (Some(ref u), Some(ref s)) = (&oss_url, &settings_opt) {
        let healed = heal_oss_url_with_settings(u, s);
        if healed != *u {
            oss_url = Some(healed.clone());
            if let Ok(conn) = open_db(db_path) {
                let _ = conn.execute(
                    "UPDATE generated_assets SET oss_url = ?1 WHERE id = ?2",
                    params![healed, asset_id],
                );
            }
        }
    }

    if !local_path_str.is_empty()
        && !local_path_str.to_lowercase().ends_with(".svg")
        && Path::new(local_path_str).exists()
    {
        return Ok(json!({ "png_path": local_path_str, "oss_url": oss_url }));
    }

    let sandbox_assets = agent_sandbox_dir(db_path)?.join("assets");
    std::fs::create_dir_all(&sandbox_assets)?;
    let target_png = sandbox_assets.join(format!("{asset_id}.png"));
    if target_png.exists() {
        return Ok(json!({
            "png_path": target_png.display().to_string(),
            "oss_url": oss_url,
        }));
    }

    if oss_url.is_none() {
        if let Ok(conn) = open_db(db_path) {
            if let Ok(db_oss) = conn.query_row(
                "SELECT oss_url FROM generated_assets WHERE id = ?1",
                params![asset_id],
                |r| r.get::<_, Option<String>>(0),
            ) {
                oss_url = db_oss
                    .filter(|s| !s.trim().is_empty())
                    .map(|u| match &settings_opt {
                        Some(s) => heal_oss_url_with_settings(&u, s),
                        None => u,
                    });
            }
        }
    }

    if let Some(ref url) = oss_url {
        let client = build_http_client()?;
        let resp = client.get(url).send().await?;
        if resp.status().is_success() {
            let bytes = resp.bytes().await?;
            if bytes.len() > 512 {
                std::fs::write(&target_png, &bytes)?;
                let png_path_str = target_png.display().to_string();
                if let Ok(conn) = open_db(db_path) {
                    let _ = conn.execute(
                        "UPDATE generated_assets SET local_path = ?1 WHERE id = ?2",
                        params![png_path_str, asset_id],
                    );
                }
                return Ok(json!({
                    "png_path": png_path_str,
                    "oss_url": oss_url,
                }));
            }
        }
    }

    Err(anyhow!("本地与云端均未找到可用的 PNG 图像文件"))
}

/// Sets (or restores) any generated visual asset as the article's cover across all platforms:
/// 1. Heals or uploads local PNG to Aliyun OSS if needed so mobile/desktop/Readwise receive an HTTPS URL.
/// 2. Updates `documents_meta` (`image_url`, `original_image_url`, `custom_cover_locked`) & Readwise V3 outbox.
/// 3. Pushes `CloudSyncProfile` (`custom_covers`) to Aliyun OSS so all 6 ReaderQ platforms sync immediately.
pub async fn set_document_cover_asset(db_path: &Path, payload: &Value) -> Result<Value> {
    let doc_id = payload
        .get("document_id")
        .or_else(|| payload.get("id"))
        .and_then(|v| v.as_str())
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .ok_or_else(|| anyhow!("缺少文章 document_id"))?;
    let asset_id = payload
        .get("asset_id")
        .and_then(|v| v.as_str())
        .unwrap_or("cover")
        .trim();
    let restore_default = payload
        .get("restore_default")
        .and_then(|v| v.as_bool())
        .unwrap_or(false);

    let settings = {
        let conn = open_db(db_path)?;
        get_settings(&conn)?
    };

    if restore_default {
        let (restored_url, locked) = {
            let mut conn = open_db(db_path)?;
            crate::db::apply_document_custom_cover(&mut conn, doc_id, None, true)?
        };
        sync_custom_cover_profile_best_effort(db_path, &settings).await;
        return Ok(json!({
            "ok": true,
            "document_id": doc_id,
            "image_url": restored_url,
            "is_custom_cover": locked,
        }));
    }

    let mut effective_url = payload
        .get("oss_url")
        .or_else(|| payload.get("image_url"))
        .and_then(|v| v.as_str())
        .map(|u| heal_oss_url_with_settings(u, &settings))
        .filter(|u| !u.is_empty() && !u.contains("://null/"));

    let local_path_opt = payload
        .get("local_path")
        .and_then(|v| v.as_str())
        .map(str::trim)
        .filter(|s| !s.is_empty() && Path::new(s).exists())
        .map(|s| s.to_string());

    // If OSS is configured and `effective_url` is still missing, upload `local_path` to OSS now!
    if effective_url.is_none() {
        if let Some(ref lp) = local_path_opt {
            if let (Ok(cfg), Ok(client), Ok(bytes)) = (
                oss_config_from_settings(&settings),
                build_http_client(),
                std::fs::read(lp),
            ) {
                let obj_key = format!(
                    "{}/agent_assets/{}/{}.png",
                    cfg.path_prefix.trim_matches('/'),
                    doc_id,
                    asset_id
                );
                if let Ok(uploaded) = oss_put_bytes(&client, &cfg, &obj_key, "image/png", bytes).await
                {
                    if let Ok(conn) = open_db(db_path) {
                        let _ = conn.execute(
                            "UPDATE generated_assets SET oss_url = ?1 WHERE id = ?2",
                            params![uploaded, asset_id],
                        );
                    }
                    effective_url = Some(uploaded);
                }
            }
        }
    }

    // Fallback to local file path if OSS is not configured so local cover rendering still works offline!
    let chosen_cover = effective_url
        .or(local_path_opt)
        .ok_or_else(|| anyhow!("未找到可设为封面的图像地址或本地文件"))?;

    let (saved_url, locked) = {
        let mut conn = open_db(db_path)?;
        crate::db::apply_document_custom_cover(&mut conn, doc_id, Some(&chosen_cover), false)?
    };

    sync_custom_cover_profile_best_effort(db_path, &settings).await;

    Ok(json!({
        "ok": true,
        "document_id": doc_id,
        "image_url": saved_url,
        "is_custom_cover": locked,
    }))
}

async fn sync_custom_cover_profile_best_effort(db_path: &Path, settings: &AppSettings) {
    let Ok(cfg) = oss_config_from_settings(settings) else {
        return;
    };
    let Ok(client) = build_http_client() else {
        return;
    };
    let local_prof = {
        let Ok(conn) = open_db(db_path) else {
            return;
        };
        let Ok(p) = export_local_cloud_profile(&conn) else {
            return;
        };
        p
    };
    if let Ok(merged) = sync_profile_with_oss(&client, &cfg, &local_prof).await {
        if let Ok(mut conn) = open_db(db_path) {
            let _ = crate::oss_vault::apply_merged_profile_to_db(&mut conn, &merged);
        }
    }
}

/// Copies any PNG files produced during a live Codex chat turn (`$CODEX_HOME/generated_images/<thread_id>/*.png`)
/// into `readerq_agent_sandbox/assets/`, uploads them to Aliyun OSS if configured, records them in `generated_assets`,
/// and returns `Vec<GeneratedAsset>` ready to embed directly in `AgentMessage.generated_assets`.
pub async fn materialize_exec_images_to_assets<F>(
    db_path: &Path,
    settings: &AppSettings,
    doc_id: Option<&str>,
    title_hint: &str,
    prompt_hint: &str,
    image_paths: &[std::path::PathBuf],
    on_event: &mut F,
) -> Vec<GeneratedAsset>
where
    F: FnMut(Value),
{
    let mut out = Vec::new();
    if image_paths.is_empty() {
        return out;
    }
    let Ok(sandbox_dir) = agent_sandbox_dir(db_path) else {
        return out;
    };
    let assets_dir = sandbox_dir.join("assets");
    let _ = std::fs::create_dir_all(&assets_dir);

    let oss_ready = oss_config_from_settings(settings)
        .ok()
        .and_then(|cfg| build_http_client().ok().map(|c| (cfg, c)));

    let clean_title = if title_hint.trim().is_empty() {
        "Codex 智能体对话图解"
    } else {
        title_hint.trim()
    };

    for (idx, src_path) in image_paths.iter().enumerate() {
        let Ok(bytes) = std::fs::read(src_path) else {
            continue;
        };
        if bytes.len() < 4096 {
            continue;
        }
        let asset_id = format!("asset_{}_{}", Utc::now().timestamp_micros(), idx);
        let target_png = assets_dir.join(format!("{asset_id}.png"));
        if std::fs::write(&target_png, &bytes).is_err() {
            continue;
        }

        let mut oss_url: Option<String> = None;
        if let Some((ref cfg, ref client)) = oss_ready {
            let step_id = format!("chat_oss_sync_{idx}");
            let running_step = AgentToolStep {
                step_id: step_id.clone(),
                tool_name: "oss_upload".to_string(),
                label: "☁️ 正在同步对话高清图解至阿里云 OSS 图床…".to_string(),
                status: "running".to_string(),
                detail: String::new(),
                duration_ms: None,
            };
            on_event(json!({ "event": "tool_step", "step": running_step }));
            let t0 = Instant::now();
            let obj_key = format!(
                "{}/agent_assets/{}/{}.png",
                cfg.path_prefix.trim_matches('/'),
                doc_id.unwrap_or("global"),
                asset_id
            );
            if let Ok(uploaded) = oss_put_bytes(client, cfg, &obj_key, "image/png", bytes).await {
                oss_url = Some(uploaded.clone());
                let done_step = AgentToolStep {
                    step_id,
                    tool_name: "oss_upload".to_string(),
                    label: "☁️ 已同步高清图解至阿里云 OSS 图床".to_string(),
                    status: "done".to_string(),
                    detail: uploaded,
                    duration_ms: Some(t0.elapsed().as_millis() as i64),
                };
                on_event(json!({ "event": "tool_step", "step": done_step }));
            }
        }

        let item_title = if image_paths.len() > 1 {
            format!("{clean_title} ({})", idx + 1)
        } else {
            clean_title.to_string()
        };

        let asset = GeneratedAsset {
            id: asset_id,
            document_id: doc_id.map(|s| s.to_string()),
            highlight_id: None,
            asset_type: "diagram".to_string(),
            render_format: "bitmap".to_string(),
            title: item_title,
            prompt: prompt_hint.chars().take(600).collect(),
            local_path: Some(target_png.display().to_string()),
            oss_url,
            svg_markup: None,
            created_at: Utc::now().to_rfc3339(),
        };
        if let Ok(conn) = open_db(db_path) {
            let _ = insert_generated_asset(&conn, &asset);
        }
        out.push(asset);
    }
    out
}

/// Fast synchronous startup healer (<5ms): matches any historical assistant chat message where Codex
/// invoked `imagegen` (`imagegen/SKILL.md` / `image_gen`) before same-turn asset mounting existed,
/// copies the matching `$CODEX_HOME/generated_images/*/*.png` into ReaderQ's asset sandbox, and attaches it!
pub fn heal_orphan_codex_chat_images_sync(db_path: &Path) {
    #[cfg(not(any(target_os = "ios", target_os = "android")))]
    {
        let Ok(conn) = open_db(db_path) else {
            return;
        };
        let mut orphan_rows: Vec<(
            String,
            String,
            Option<String>,
            Option<String>,
            Option<String>,
        )> = Vec::new();
        if let Ok(mut stmt) = conn.prepare(
            "SELECT m.id, m.created_at, s.bound_doc_id, s.bound_doc_title, s.title
             FROM agent_messages m
             LEFT JOIN agent_sessions s ON s.id = m.session_id
             WHERE m.role = 'assistant'
               AND (m.generated_assets_json IS NULL OR m.generated_assets_json = '[]')
               AND (m.tool_steps_json LIKE '%imagegen/SKILL.md%' OR m.tool_steps_json LIKE '%image_gen%')
             ORDER BY m.created_at ASC",
        ) {
            if let Ok(rows) = stmt.query_map([], |r| {
                Ok((
                    r.get::<_, String>(0)?,
                    r.get::<_, String>(1)?,
                    r.get::<_, Option<String>>(2)?,
                    r.get::<_, Option<String>>(3)?,
                    r.get::<_, Option<String>>(4)?,
                ))
            }) {
                for r in rows.flatten() {
                    orphan_rows.push(r);
                }
            }
        }
        if orphan_rows.is_empty() {
            return;
        }

        let codex_home = std::env::var("CODEX_HOME")
            .ok()
            .map(|s| std::path::PathBuf::from(s.trim()))
            .filter(|p| p.exists())
            .or_else(|| {
                std::env::var("HOME")
                    .or_else(|_| std::env::var("USERPROFILE"))
                    .ok()
                    .map(|h| std::path::PathBuf::from(h).join(".codex"))
                    .filter(|p| p.exists())
            });
        let Some(ch) = codex_home else {
            return;
        };
        let gen_root = ch.join("generated_images");
        let Ok(subdirs) = std::fs::read_dir(&gen_root) else {
            return;
        };

        let mut candidate_pngs: Vec<(i64, std::path::PathBuf)> = Vec::new();
        for d in subdirs.flatten() {
            let dp = d.path();
            if !dp.is_dir() {
                continue;
            }
            if let Ok(files) = std::fs::read_dir(&dp) {
                for f in files.flatten() {
                    let fp = f.path();
                    if fp
                        .extension()
                        .and_then(|e| e.to_str())
                        .map(|e| e.eq_ignore_ascii_case("png"))
                        != Some(true)
                    {
                        continue;
                    }
                    let Ok(meta) = std::fs::metadata(&fp) else {
                        continue;
                    };
                    if meta.len() < 4096 {
                        continue;
                    }
                    if let Ok(mt) = meta.modified() {
                        if let Ok(dur) = mt.duration_since(std::time::UNIX_EPOCH) {
                            candidate_pngs.push((dur.as_secs() as i64, fp));
                        }
                    }
                }
            }
        }
        if candidate_pngs.is_empty() {
            return;
        }

        let Ok(sandbox_dir) = agent_sandbox_dir(db_path) else {
            return;
        };
        let assets_dir = sandbox_dir.join("assets");
        let _ = std::fs::create_dir_all(&assets_dir);

        let mut used_paths = std::collections::HashSet::new();
        for (idx, (msg_id, created_at, bound_doc_id, bound_doc_title, sess_title)) in
            orphan_rows.into_iter().enumerate()
        {
            let Ok(dt) = chrono::DateTime::parse_from_rfc3339(&created_at) else {
                continue;
            };
            let msg_sec = dt.timestamp();
            let mut best: Option<(i64, std::path::PathBuf)> = None;
            for (png_sec, p) in &candidate_pngs {
                if used_paths.contains(p) {
                    continue;
                }
                if *png_sec >= msg_sec - 180 && *png_sec <= msg_sec + 12 {
                    let dist = (msg_sec - *png_sec).abs();
                    if best.as_ref().map(|(d, _)| dist < *d).unwrap_or(true) {
                        best = Some((dist, p.clone()));
                    }
                }
            }
            let Some((_, matched_png)) = best else {
                continue;
            };
            let asset_id = format!("asset_rescued_{}_{}", msg_sec, idx);
            let dst = assets_dir.join(format!("{asset_id}.png"));
            if std::fs::copy(&matched_png, &dst).is_err() {
                continue;
            }
            used_paths.insert(matched_png);

            let title = bound_doc_title
                .filter(|s| !s.trim().is_empty())
                .or_else(|| sess_title.filter(|s| !s.trim().is_empty()))
                .unwrap_or_else(|| "Codex 洞察示意图".to_string());

            let asset = GeneratedAsset {
                id: asset_id,
                document_id: bound_doc_id,
                highlight_id: None,
                asset_type: "diagram".to_string(),
                render_format: "bitmap".to_string(),
                title,
                prompt: "Codex 智能体对话配图".to_string(),
                local_path: Some(dst.display().to_string()),
                oss_url: None,
                svg_markup: None,
                created_at: created_at.clone(),
            };
            let _ = insert_generated_asset(&conn, &asset);
            if let Ok(assets_json) = serde_json::to_string(&vec![asset]) {
                let _ = conn.execute(
                    "UPDATE agent_messages SET generated_assets_json = ?1 WHERE id = ?2",
                    params![assets_json, msg_id],
                );
            }
        }
    }
    #[cfg(any(target_os = "ios", target_os = "android"))]
    {
        let _ = db_path;
    }
}

/// Async background pass that uploads any local-only `generated_assets` (`oss_url IS NULL`) to Aliyun OSS
/// and backfills `oss_url` into both `generated_assets` and `agent_messages.generated_assets_json`.
pub async fn heal_orphan_codex_chat_images_oss(db_path: &Path) {
    heal_orphan_codex_chat_images_sync(db_path);
    let (settings, pending_assets) = {
        let Ok(conn) = open_db(db_path) else {
            return;
        };
        let Ok(s) = get_settings(&conn) else {
            return;
        };
        let mut rows_out: Vec<(String, Option<String>, String)> = Vec::new();
        if let Ok(mut stmt) = conn.prepare(
            "SELECT id, document_id, local_path
             FROM generated_assets
             WHERE (oss_url IS NULL OR oss_url = '')
               AND local_path IS NOT NULL AND local_path != ''
             ORDER BY created_at DESC
             LIMIT 12",
        ) {
            if let Ok(rows) = stmt.query_map([], |r| {
                Ok((
                    r.get::<_, String>(0)?,
                    r.get::<_, Option<String>>(1)?,
                    r.get::<_, String>(2)?,
                ))
            }) {
                for r in rows.flatten() {
                    rows_out.push(r);
                }
            }
        }
        (s, rows_out)
    };
    if pending_assets.is_empty() {
        return;
    }
    let (Ok(cfg), Ok(client)) = (oss_config_from_settings(&settings), build_http_client()) else {
        return;
    };

    let mut any_uploaded = false;
    for (asset_id, doc_id, local_path) in pending_assets {
        let Ok(bytes) = std::fs::read(&local_path) else {
            continue;
        };
        if bytes.len() < 4096 {
            continue;
        }
        let obj_key = format!(
            "{}/agent_assets/{}/{}.png",
            cfg.path_prefix.trim_matches('/'),
            doc_id.as_deref().unwrap_or("global"),
            asset_id
        );
        let Ok(uploaded_url) = oss_put_bytes(&client, &cfg, &obj_key, "image/png", bytes).await
        else {
            continue;
        };
        any_uploaded = true;

        if let Ok(conn) = open_db(db_path) {
            let _ = conn.execute(
                "UPDATE generated_assets SET oss_url = ?1 WHERE id = ?2",
                params![uploaded_url, asset_id],
            );
            let like_pat = format!("%\"{asset_id}\"%");
            let mut msg_updates: Vec<(String, String)> = Vec::new();
            if let Ok(mut stmt) = conn.prepare(
                "SELECT id, generated_assets_json FROM agent_messages WHERE generated_assets_json LIKE ?1",
            ) {
                if let Ok(rows) = stmt.query_map(params![like_pat], |r| {
                    Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?))
                }) {
                    for (mid, raw_json) in rows.flatten() {
                        if let Ok(mut arr) =
                            serde_json::from_str::<Vec<GeneratedAsset>>(&raw_json)
                        {
                            for a in &mut arr {
                                if a.id == asset_id {
                                    a.oss_url = Some(uploaded_url.clone());
                                }
                            }
                            if let Ok(updated_str) = serde_json::to_string(&arr) {
                                msg_updates.push((mid, updated_str));
                            }
                        }
                    }
                }
            }
            for (mid, updated_str) in msg_updates {
                let _ = conn.execute(
                    "UPDATE agent_messages SET generated_assets_json = ?1 WHERE id = ?2",
                    params![updated_str, mid],
                );
            }
        }
    }

    if any_uploaded {
        sync_custom_cover_profile_best_effort(db_path, &settings).await;
    }
}

pub fn choose_render_format(_settings: &AppSettings, _asset_type: &str, _prompt: &str) -> String {
    "bitmap".to_string()
}

fn build_codex_image_2_prompt(
    asset_type: &str,
    title: &str,
    context_text: &str,
    user_prompt: &str,
) -> String {
    let style_guide = match asset_type {
        "cover" => {
            "Use case infographic-diagram. Design a polished widescreen 16:9 editorial cover illustration with a bold, high-legibility Simplified Chinese headline and 3 concise key-point pills."
        }
        "sketchnote" => {
            "Use case infographic-diagram. Design a warm hand-drawn sketchnote visual summary (16:9) on cream paper (#FAF7F0), featuring clear Simplified Chinese section titles, illustrated icons, visual metaphors, and directional arrows."
        }
        "quest_badge" | "quest_art" => {
            "Use case stylized-concept. Design an exquisite collectible achievement emblem / editorial illustration with crisp Simplified Chinese title badge."
        }
        _ => {
            "Use case infographic-diagram. Design a publication-grade widescreen 16:9 Simplified Chinese concept architecture & explainer infographic on a warm cream gallery background (#FAF7F0). First distill the source material below into 1 crisp Chinese headline, 1 short subtitle, and 3 to 4 structured visual modules/stages with clean illustrated icons, cards, and causal arrows. Keep every Chinese label short (4-12 characters), 100% accurate, high-contrast, and ultra-legible; NEVER dump raw English paragraphs or crowded walls of text."
        }
    };

    let mut trimmed_ctx: String = context_text.chars().take(2800).collect();
    if trimmed_ctx.trim().is_empty() {
        trimmed_ctx = title.to_string();
    }

    format!(
        "{style_guide}\n\
         Article / Topic Title: 《{title}》\n\
         Additional User Focus: {}\n\
         Source Context to Distill into Visual Infographic (if English, translate distilled concepts into natural, idiomatic Simplified Chinese labels):\n\
         {trimmed_ctx}",
        if user_prompt.trim().is_empty() {
            "提炼核心概念架构、关键机制与结论"
        } else {
            user_prompt.trim()
        }
    )
}

/// Generates a visual asset (`diagram`, `sketchnote`, `cover`, `quote_card`, `quest_art`, `quest_badge`, `chat_image`),
/// prioritizing **Codex CLI built-in `image-2` (`image_gen`)** on Desktop & via Mac Bridge on Mobile,
/// uploading the resulting PNG to Aliyun OSS, and persisting into `generated_assets` (+ optional `agent_messages`).
pub async fn generate_visual_asset<F>(
    db_path: &Path,
    payload: &Value,
    cancel: Arc<AtomicBool>,
    mut on_event: F,
) -> Result<GeneratedAsset>
where
    F: FnMut(Value),
{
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
    let session_id = payload
        .get("session_id")
        .and_then(|v| v.as_str())
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty());
    let doc_title_opt = payload
        .get("document_title")
        .and_then(|v| v.as_str())
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty());
    let user_bubble_text = payload
        .get("user_bubble_text")
        .and_then(|v| v.as_str())
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty());
    let asset_type = payload
        .get("asset_type")
        .and_then(|v| v.as_str())
        .unwrap_or("diagram")
        .to_string();
    let mut title = payload
        .get("title")
        .and_then(|v| v.as_str())
        .unwrap_or("ReaderQ 视觉图解")
        .trim()
        .to_string();
    let mut context_text = payload
        .get("context_text")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .trim()
        .to_string();
    let user_prompt = payload
        .get("user_prompt")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .trim();

    // If `context_text` wasn't supplied by caller (e.g. remote bridge), load from SQLite `document_id`
    if context_text.is_empty() {
        if let Some(ref did) = doc_id {
            if let Ok(conn) = open_db(db_path) {
                if let Ok(Some(full)) = get_document_full(&conn, did) {
                    if title.is_empty() || title == "ReaderQ 视觉图解" {
                        title = full.meta.title.clone();
                    }
                    context_text = full.plain_text.chars().take(3600).collect();
                }
            }
        }
    }

    let started = Instant::now();
    let mut collected_steps: Vec<AgentToolStep> = Vec::new();
    fn emit_step<F: FnMut(Value)>(
        steps: &mut Vec<AgentToolStep>,
        step: AgentToolStep,
        on_evt: &mut F,
    ) {
        if let Some(existing) = steps.iter_mut().find(|s| s.step_id == step.step_id) {
            *existing = step.clone();
        } else {
            steps.push(step.clone());
        }
        on_evt(json!({ "event": "tool_step", "step": step }));
    }

    emit_step(
        &mut collected_steps,
        AgentToolStep {
            step_id: "vis_analyze".to_string(),
            tool_name: "analyze".to_string(),
            label: format!(
                "📖 正在精读上下文，提炼《{}》视觉构图规格…",
                title.chars().take(24).collect::<String>()
            ),
            status: "running".to_string(),
            detail: "".to_string(),
            duration_ms: None,
        },
        &mut on_event,
    );

    let settings = {
        let conn = open_db(db_path)?;
        get_settings(&conn)?
    };

    let sandbox_assets = agent_sandbox_dir(db_path)?.join("assets");
    std::fs::create_dir_all(&sandbox_assets)?;
    let asset_id = format!("asset_{}", Utc::now().timestamp_micros());
    let local_png_file = sandbox_assets.join(format!("{asset_id}.png"));
    let now = Utc::now().to_rfc3339();

    let structured_img2_prompt =
        build_codex_image_2_prompt(&asset_type, &title, &context_text, user_prompt);

    emit_step(
        &mut collected_steps,
        AgentToolStep {
            step_id: "vis_analyze".to_string(),
            tool_name: "analyze".to_string(),
            label: "📖 已完成文章核心要点与信息图构图提炼".to_string(),
            status: "done".to_string(),
            detail: "".to_string(),
            duration_ms: Some(started.elapsed().as_millis() as i64),
        },
        &mut on_event,
    );

    let prefer_codex_image2 = settings.image_provider == "auto"
        || settings.image_provider == "codex_mcp"
        || settings.image_provider == "svg_vector_only";

    let mut final_png_bytes: Option<Vec<u8>> = None;
    #[allow(unused_mut)]
    let mut pre_uploaded_oss_url: Option<String> = None;
    let mut effective_prompt_used = structured_img2_prompt.clone();
    let mut primary_codex_err: Option<String> = None;

    // 1A. Desktop: Invoke local Codex CLI built-in `image_gen` (`image-2`) directly!
    #[cfg(not(any(target_os = "ios", target_os = "android")))]
    if prefer_codex_image2 && crate::agent_codex::resolve_codex_binary(&settings).is_some() {
        match crate::agent_codex::run_codex_native_image_gen(
            db_path,
            &settings,
            &local_png_file,
            &structured_img2_prompt,
            cancel.clone(),
            |sub_evt| {
                if let Some(step_val) = sub_evt.get("step") {
                    if let Ok(st) = serde_json::from_value::<AgentToolStep>(step_val.clone()) {
                        if let Some(existing) =
                            collected_steps.iter_mut().find(|s| s.step_id == st.step_id)
                        {
                            *existing = st;
                        } else {
                            collected_steps.push(st);
                        }
                    }
                }
                on_event(sub_evt);
            },
        )
        .await
        {
            Ok((saved_path, rev_prompt)) => {
                if let Ok(bytes) = std::fs::read(&saved_path) {
                    final_png_bytes = Some(bytes);
                    effective_prompt_used = rev_prompt;
                }
            }
            Err(e) => {
                primary_codex_err = Some(e.to_string());
            }
        }
    }

    // 1B. Mobile (`iPhone duo` / `iPad` / `Android`): Invoke remote Mac's Codex `image-2` via LAN / Tailscale / OSS 5G Relay!
    #[cfg(any(target_os = "ios", target_os = "android"))]
    if prefer_codex_image2 {
        match crate::agent_codex::try_remote_mac_codex_image_gen(
            &settings,
            payload,
            cancel.clone(),
            &mut |sub_evt| {
                if let Some(step_val) = sub_evt.get("step") {
                    if let Ok(st) = serde_json::from_value::<AgentToolStep>(step_val.clone()) {
                        if let Some(existing) =
                            collected_steps.iter_mut().find(|s| s.step_id == st.step_id)
                        {
                            *existing = st;
                        } else {
                            collected_steps.push(st);
                        }
                    }
                }
                on_event(sub_evt);
            },
        )
        .await
        {
            Ok((opt_bytes, opt_oss, used_prompt)) => {
                if !used_prompt.is_empty() {
                    effective_prompt_used = used_prompt;
                }
                pre_uploaded_oss_url = opt_oss;
                if let Some(bytes) = opt_bytes {
                    std::fs::write(&local_png_file, &bytes)?;
                    final_png_bytes = Some(bytes);
                } else if let Some(ref u) = pre_uploaded_oss_url {
                    if let Ok(client) = build_http_client() {
                        if let Ok(resp) = client.get(u).send().await {
                            if let Ok(b) = resp.bytes().await {
                                let vec_b = b.to_vec();
                                std::fs::write(&local_png_file, &vec_b)?;
                                final_png_bytes = Some(vec_b);
                            }
                        }
                    }
                }
            }
            Err(e) => {
                primary_codex_err = Some(e.to_string());
            }
        }
    }

    // 2. Fallback / Explicit Image Model API (`OpenAI / Flux`, `Gemini Imagen`, `Doubao Seedream`)
    if final_png_bytes.is_none() && pre_uploaded_oss_url.is_none() {
        if settings.image_provider == "codex_mcp" {
            return Err(anyhow!(
                "Codex 原生 image-2 生图未成功：{}",
                primary_codex_err.unwrap_or_else(|| "请检查本机 Codex 登录状态或远程网关连接".to_string())
            ));
        }

        let bmp_started = Instant::now();
        emit_step(
            &mut collected_steps,
            AgentToolStep {
                step_id: "vis_bitmap".to_string(),
                tool_name: "image_model".to_string(),
                label: format!("🎨 正在调用生图模型 ({}) 绘制全彩图像…", settings.image_model),
                status: "running".to_string(),
                detail: settings.image_model.clone(),
                duration_ms: None,
            },
            &mut on_event,
        );

        match try_generate_bitmap(
            db_path,
            &settings,
            &asset_type,
            &title,
            &context_text,
            user_prompt,
            cancel.clone(),
        )
        .await
        {
            Ok((bytes, eff_p)) => {
                std::fs::write(&local_png_file, &bytes)?;
                emit_step(
                    &mut collected_steps,
                    AgentToolStep {
                        step_id: "vis_bitmap".to_string(),
                        tool_name: "image_model".to_string(),
                        label: "🎨 已通过生图 API 完成高清图像渲染".to_string(),
                        status: "done".to_string(),
                        detail: format!("{:.1} KB", bytes.len() as f64 / 1024.0),
                        duration_ms: Some(bmp_started.elapsed().as_millis() as i64),
                    },
                    &mut on_event,
                );
                final_png_bytes = Some(bytes);
                effective_prompt_used = eff_p;
            }
            Err(api_err) => {
                let reason = if let Some(c_err) = primary_codex_err {
                    format!(
                        "Codex image-2 执行失败（{c_err}），且备用生图接口 ({}) 未连通（{api_err}）。请在「设置 → AI 与模型引擎」检查 Codex 状态或配置支持图像的生图模型。",
                        settings.image_model
                    )
                } else {
                    format!(
                        "生图模型 ({}) 调用失败：{api_err}。请在「设置 → AI 与模型引擎」切换为智能自适应（Codex image-2）或检查生图接口配置。",
                        settings.image_model
                    )
                };
                return Err(anyhow!(reason));
            }
        }
    }

    // 3. Upload PNG to Aliyun OSS if not already uploaded by Mac Gateway
    let mut oss_url = pre_uploaded_oss_url;
    if oss_url.is_none() {
        if let Some(ref png_bytes) = final_png_bytes {
            if let Ok(cfg) = oss_config_from_settings(&settings) {
                if let Ok(client) = build_http_client() {
                    emit_step(
                        &mut collected_steps,
                        AgentToolStep {
                            step_id: "vis_oss".to_string(),
                            tool_name: "aliyun_oss".to_string(),
                            label: "☁️ 正在同步高清 PNG 图像至阿里云 OSS 图床…".to_string(),
                            status: "running".to_string(),
                            detail: "".to_string(),
                            duration_ms: None,
                        },
                        &mut on_event,
                    );
                    let obj_key = format!(
                        "{}/agent_assets/{}/{}.png",
                        cfg.path_prefix.trim_matches('/'),
                        doc_id.as_deref().unwrap_or("global"),
                        asset_id
                    );
                    if let Ok(u) =
                        oss_put_bytes(&client, &cfg, &obj_key, "image/png", png_bytes.clone()).await
                    {
                        oss_url = Some(u);
                    }
                    emit_step(
                        &mut collected_steps,
                        AgentToolStep {
                            step_id: "vis_oss".to_string(),
                            tool_name: "aliyun_oss".to_string(),
                            label: "☁️ 已同步至阿里云 OSS 图床".to_string(),
                            status: "done".to_string(),
                            detail: "".to_string(),
                            duration_ms: None,
                        },
                        &mut on_event,
                    );
                }
            }
        }
    }

    let asset = GeneratedAsset {
        id: asset_id,
        document_id: doc_id.clone(),
        highlight_id: hl_id,
        asset_type,
        render_format: "bitmap".to_string(),
        title: title.clone(),
        prompt: effective_prompt_used,
        local_path: if local_png_file.exists() {
            Some(local_png_file.display().to_string())
        } else {
            None
        },
        oss_url,
        svg_markup: None,
        created_at: now,
    };

    persist_asset_and_optional_chat_turn(
        db_path,
        &asset,
        session_id.as_deref(),
        doc_id.as_deref(),
        doc_title_opt.as_deref(),
        user_bubble_text.as_deref(),
        &collected_steps,
    )?;

    Ok(asset)
}

fn persist_asset_and_optional_chat_turn(
    db_path: &Path,
    asset: &GeneratedAsset,
    session_id: Option<&str>,
    doc_id: Option<&str>,
    doc_title: Option<&str>,
    user_bubble_text: Option<&str>,
    steps: &[AgentToolStep],
) -> Result<()> {
    let conn = open_db(db_path)?;
    insert_generated_asset(&conn, asset)?;
    if let Some(sid) = session_id.filter(|s| !s.is_empty()) {
        let sess_title = doc_title
            .map(|t| format!("图解 · {}", t.chars().take(18).collect::<String>()))
            .unwrap_or_else(|| "智能体视觉图解".to_string());
        let _ = create_or_touch_agent_session(&conn, sid, doc_id, doc_title, &sess_title);
        let now = Utc::now().to_rfc3339();
        if let Some(utxt) = user_bubble_text.filter(|s| !s.is_empty()) {
            let u_msg = AgentMessage {
                id: format!("u_{}", asset.id),
                session_id: sid.to_string(),
                role: "user".to_string(),
                content: utxt.to_string(),
                citations: Vec::new(),
                tool_steps: Vec::new(),
                generated_assets: Vec::new(),
                engine_used: "".to_string(),
                created_at: now.clone(),
            };
            let _ = insert_agent_message(&conn, &u_msg);
        }
        let a_msg = AgentMessage {
            id: format!("vis_{}", asset.id),
            session_id: sid.to_string(),
            role: "assistant".to_string(),
            content: format!(
                "已通过 Codex image-2 为你生成《{}》的全彩高清图解（支持放大预览、下载保存到本机/相册、存入划线笔记或复制 OSS 链接）：",
                doc_title.unwrap_or(&asset.title)
            ),
            citations: Vec::new(),
            tool_steps: steps.to_vec(),
            generated_assets: vec![asset.clone()],
            engine_used: "codex_image_2".to_string(),
            created_at: now,
        };
        let _ = insert_agent_message(&conn, &a_msg);
    }
    Ok(())
}

async fn try_generate_bitmap(
    _db_path: &Path,
    settings: &AppSettings,
    asset_type: &str,
    title: &str,
    context_text: &str,
    user_prompt: &str,
    cancel: Arc<AtomicBool>,
) -> Result<(Vec<u8>, String)> {
    let api_key = if settings.image_reuse_ai_config {
        settings.openai_api_key.as_deref().unwrap_or("").trim()
    } else {
        settings.image_api_key.as_deref().unwrap_or("").trim()
    };
    if api_key.is_empty() {
        return Err(anyhow!("未配置生图 API Key"));
    }

    let base_url = if settings.image_reuse_ai_config {
        settings
            .openai_base_url
            .as_deref()
            .unwrap_or("https://api.openai.com/v1")
            .trim()
    } else {
        settings
            .image_base_url
            .as_deref()
            .filter(|s| !s.trim().is_empty())
            .or(settings.openai_base_url.as_deref())
            .unwrap_or("https://api.openai.com/v1")
            .trim()
    };

    let ai_client = build_ai_http_client()?;

    let style_hint = match asset_type {
        "sketchnote" => "Clean editorial sketchnote visual infographic, cream paper background, structured icons, clear Chinese labels.",
        "cover" => "Minimalist museum-grade book/article cover illustration, warm lighting, editorial composition, high aesthetic taste.",
        "quest_badge" => "Collectible RPG achievement emblem medallion, warm gold and emerald enamel, clean vector-like illustration.",
        _ => "Publication-grade widescreen 16:9 Chinese concept explainer infographic, warm cream background, structured modules and icons.",
    };

    let mut effective_prompt = if !user_prompt.is_empty() {
        format!("{style_hint} Topic: {title}. User request: {user_prompt}")
    } else {
        format!(
            "{style_hint} Title: {title}. Context: {}",
            context_text.chars().take(600).collect::<String>()
        )
    };

    if let Some(ref chat_key) = settings.openai_api_key.as_ref().filter(|k| !k.trim().is_empty()) {
        let chat_base = settings
            .openai_base_url
            .as_deref()
            .unwrap_or("https://api.openai.com/v1");
        let chat_model = settings.openai_model.as_deref().unwrap_or("gpt-4o-mini");
        if let Ok(refined) = stream_openai_completion(
            &ai_client,
            chat_base,
            chat_key,
            chat_model,
            vec![
                json!({
                    "role": "system",
                    "content": "Write a concise image generation prompt (under 140 words) for a clean visual explainer infographic or editorial illustration based on the user's article. Output ONLY the prompt."
                }),
                json!({
                    "role": "user",
                    "content": format!("Asset type: {asset_type}\nTitle: {title}\nUser hint: {user_prompt}\nContext: {}", context_text.chars().take(1200).collect::<String>())
                }),
            ],
            600,
            cancel,
            |_| {},
        )
        .await
        {
            if !refined.trim().is_empty() {
                effective_prompt = refined.trim().to_string();
            }
        }
    }

    if settings.image_provider == "gemini_imagen" || base_url.contains("generativelanguage.googleapis.com") {
        let png = call_gemini_imagen_api(&ai_client, base_url, api_key, &settings.image_model, &effective_prompt).await?;
        return Ok((png, effective_prompt));
    }

    let endpoint = format!("{}/images/generations", base_url.trim_end_matches('/'));
    let model_name = if settings.image_model.trim().is_empty() {
        if settings.image_provider == "doubao_seedream" {
            "doubao-seedream-3-0-t2i-250415"
        } else {
            "gpt-image-1"
        }
    } else {
        settings.image_model.trim()
    };

    let resp = ai_client
        .post(&endpoint)
        .bearer_auth(api_key)
        .json(&json!({
            "model": model_name,
            "prompt": effective_prompt,
            "n": 1,
            "size": "1024x1024",
        }))
        .send()
        .await?;

    if !resp.status().is_success() {
        let status = resp.status();
        let txt = resp.text().await.unwrap_or_default();
        return Err(anyhow!("Image API HTTP {status}: {txt}"));
    }

    let body: Value = resp.json().await?;
    let first = body
        .get("data")
        .and_then(|d| d.as_array())
        .and_then(|a| a.first())
        .ok_or_else(|| anyhow!("Empty image data array"))?;

    if let Some(b64) = first.get("b64_json").and_then(|v| v.as_str()) {
        let bytes = base64::engine::general_purpose::STANDARD.decode(b64.trim())?;
        return Ok((bytes, effective_prompt));
    }

    if let Some(img_url) = first.get("url").and_then(|v| v.as_str()) {
        let img_bytes = ai_client.get(img_url).send().await?.bytes().await?.to_vec();
        return Ok((img_bytes, effective_prompt));
    }

    Err(anyhow!("No b64_json or url in image response"))
}

async fn call_gemini_imagen_api(
    client: &Client,
    base_url: &str,
    api_key: &str,
    model: &str,
    prompt: &str,
) -> Result<Vec<u8>> {
    let eff_model = if model.trim().is_empty() || model == "gpt-image-1" {
        "imagen-3.0-generate-002"
    } else {
        model.trim()
    };
    let root = if base_url.contains("generativelanguage.googleapis.com") {
        base_url.trim_end_matches('/')
    } else {
        "https://generativelanguage.googleapis.com/v1beta"
    };
    let url = format!("{root}/models/{eff_model}:predict?key={api_key}");
    let resp = client
        .post(&url)
        .json(&json!({
            "instances": [{ "prompt": prompt }],
            "parameters": { "sampleCount": 1 }
        }))
        .send()
        .await?;
    if !resp.status().is_success() {
        return Err(anyhow!("Gemini Imagen HTTP {}", resp.status()));
    }
    let val: Value = resp.json().await?;
    let b64 = val
        .get("predictions")
        .and_then(|p| p.as_array())
        .and_then(|a| a.first())
        .and_then(|x| x.get("bytesBase64Encoded"))
        .and_then(|v| v.as_str())
        .ok_or_else(|| anyhow!("Missing bytesBase64Encoded"))?;
    Ok(base64::engine::general_purpose::STANDARD.decode(b64.trim())?)
}

fn xml_escape(s: &str) -> String {
    s.replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
        .replace('"', "&quot;")
        .replace('\'', "&apos;")
}

pub fn build_editorial_quote_card_svg(title: &str, quote_or_ctx: &str, note: &str) -> String {
    let safe_quote = xml_escape(&quote_or_ctx.chars().take(180).collect::<String>());
    let safe_title = xml_escape(&title.chars().take(34).collect::<String>());
    let safe_note = xml_escape(&note.chars().take(46).collect::<String>());
    format!(
        r##"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1080 720" width="1080" height="720">
  <rect width="1080" height="720" rx="32" fill="#FAF7F0"/>
  <text x="80" y="220" fill="#1E293B" font-size="30">{safe_quote}</text>
  <text x="80" y="560" fill="#334155" font-size="24">《{safe_title}》 · {safe_note}</text>
</svg>"##
    )
}
