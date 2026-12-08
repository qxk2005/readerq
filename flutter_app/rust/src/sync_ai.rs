use crate::db::{
    get_settings, open_db, parse_tags_flexible, save_cold_asset, upsert_documents_batch,
    upsert_highlights_batch, DocumentInput, HighlightInput,
};
use crate::html_ast::strip_llm_think_blocks;
use crate::models::{Highlight, SubtitleSegment};
use crate::oss_vault::build_http_client;
use anyhow::{anyhow, Result};
use chrono::Utc;
use once_cell::sync::Lazy;
use regex::Regex;
use reqwest::Client;
use rusqlite::{params, Connection};
use serde_json::{json, Value};
use std::collections::{HashMap, HashSet};
use std::path::Path;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use tokio::time::{sleep, Duration};

static SRT_TIME_RE: Lazy<Regex> = Lazy::new(|| {
    Regex::new(
        r"(?P<sh>\d{1,2}):(?P<sm>\d{2}):(?P<ss>\d{2})[,.](?P<sms>\d{1,3})\s*-->\s*(?P<eh>\d{1,2}):(?P<em>\d{2}):(?P<es>\d{2})[,.](?P<ems>\d{1,3})",
    )
    .unwrap()
});
static BRACKET_TIME_RE: Lazy<Regex> =
    Lazy::new(|| Regex::new(r"^\[(?P<m>\d{1,3}):(?P<s>\d{2})\]\s*(?P<txt>.+)$").unwrap());
static CJK_RE: Lazy<Regex> = Lazy::new(|| Regex::new(r"[\u4e00-\u9fff]").unwrap());

/// Resilient Readwise HTTP request with infinite 429 Retry-After patience (never aborts a 100k sync on 429!).
async fn readwise_get_json(
    client: &Client,
    token: &str,
    url: &str,
    cancel: &AtomicBool,
) -> Result<Value> {
    let mut transient_errors = 0u8;
    loop {
        if cancel.load(Ordering::Relaxed) {
            return Err(anyhow!("同步已由用户取消"));
        }
        let resp = client
            .get(url)
            .header("Authorization", format!("Token {token}"))
            .send()
            .await;

        match resp {
            Ok(r) if r.status().as_u16() == 429 => {
                let wait_secs = r
                    .headers()
                    .get("Retry-After")
                    .and_then(|v| v.to_str().ok())
                    .and_then(|s| s.parse::<u64>().ok())
                    .unwrap_or(5)
                    .clamp(1, 60);
                for _ in 0..wait_secs {
                    if cancel.load(Ordering::Relaxed) {
                        return Err(anyhow!("同步已由用户取消"));
                    }
                    sleep(Duration::from_secs(1)).await;
                }
                continue;
            }
            Ok(r) if r.status().is_success() => {
                return Ok(r.json::<Value>().await?);
            }
            Ok(r) => {
                let code = r.status();
                let txt = r.text().await.unwrap_or_default();
                if code.is_server_error() && transient_errors < 4 {
                    transient_errors += 1;
                    sleep(Duration::from_secs(2 * transient_errors as u64)).await;
                    continue;
                }
                return Err(anyhow!("Readwise API 错误 ({code}): {txt}"));
            }
            Err(e) => {
                if transient_errors < 4 {
                    transient_errors += 1;
                    sleep(Duration::from_secs(2 * transient_errors as u64)).await;
                    continue;
                }
                return Err(anyhow!("Readwise 网络连接失败: {e}"));
            }
        }
    }
}

/// Replay offline Outbox mutations before pulling from Readwise so local edits are never overwritten!
/// Coalesces sequential `document` (`move` / `update` / `progress`) mutations per `entity_id` into a single
/// atomic `PATCH /api/v3/update/<id>/` call for sub-second real-time sync without rate-limit pressure.
pub async fn flush_outbox_mutations(db_path: &Path, client: &Client, token: &str) -> Result<usize> {
    let rows: Vec<(i64, String, String, String, String)> = {
        let conn = open_db(db_path)?;
        let mut s = conn.prepare(
            "SELECT id, entity_type, entity_id, action, payload_json
             FROM outbox_mutations WHERE retry_count < 5 ORDER BY id ASC LIMIT 200",
        )?;
        let mapped = s.query_map([], |r| {
            Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?, r.get(4)?))
        })?;
        mapped.collect::<rusqlite::Result<Vec<_>>>()?
    };

    if rows.is_empty() {
        return Ok(0);
    }

    // Coalesce `("document", "move" | "update" | "progress")` per `entity_id` while preserving delete/highlight order
    enum OutboxBatchOp {
        DocPatch {
            row_ids: Vec<i64>,
            entity_id: String,
            merged: serde_json::Map<String, Value>,
        },
        Single {
            row_id: i64,
            entity_type: String,
            entity_id: String,
            action: String,
            payload: Value,
        },
    }

    let mut ops: Vec<OutboxBatchOp> = Vec::new();
    let mut doc_patch_idx: HashMap<String, usize> = HashMap::new();

    for (row_id, entity_type, entity_id, action, payload_str) in rows {
        let payload: Value = serde_json::from_str(&payload_str).unwrap_or_else(|_| json!({}));
        if entity_type == "document"
            && matches!(action.as_str(), "move" | "update" | "progress")
        {
            if let Some(&idx) = doc_patch_idx.get(&entity_id) {
                if let OutboxBatchOp::DocPatch {
                    ref mut row_ids,
                    ref mut merged,
                    ..
                } = ops[idx]
                {
                    row_ids.push(row_id);
                    if let Some(obj) = payload.as_object() {
                        for (k, v) in obj {
                            merged.insert(k.clone(), v.clone());
                        }
                    }
                    continue;
                }
            }
            let mut merged = serde_json::Map::new();
            if let Some(obj) = payload.as_object() {
                for (k, v) in obj {
                    merged.insert(k.clone(), v.clone());
                }
            }
            doc_patch_idx.insert(entity_id.clone(), ops.len());
            ops.push(OutboxBatchOp::DocPatch {
                row_ids: vec![row_id],
                entity_id,
                merged,
            });
        } else {
            if entity_type == "document" && action == "delete" {
                doc_patch_idx.remove(&entity_id);
            }
            ops.push(OutboxBatchOp::Single {
                row_id,
                entity_type,
                entity_id,
                action,
                payload,
            });
        }
    }

    let mut flushed = 0usize;
    for op in ops {
        match op {
            OutboxBatchOp::DocPatch {
                row_ids,
                entity_id,
                mut merged,
            } => {
                let mut rate_limited = false;
                let res: Result<()> = async {
                    if !entity_id.starts_with("rw_book_") && !merged.is_empty() {
                        let url = format!("https://readwise.io/api/v3/update/{entity_id}/");
                        let resp = client
                            .patch(&url)
                            .header("Authorization", format!("Token {token}"))
                            .json(&merged)
                            .send()
                            .await?;
                        let code = resp.status().as_u16();
                        if code == 429 {
                            rate_limited = true;
                            return Err(anyhow!("HTTP 429"));
                        }
                        // Readwise V3 returns 400 when `reading_progress` is sent for PDFs;
                        // if other fields (e.g. `location: "archive"`) are present, retry without `reading_progress`!
                        if code == 400 && merged.remove("reading_progress").is_some() {
                            if !merged.is_empty() {
                                let retry_resp = client
                                    .patch(&url)
                                    .header("Authorization", format!("Token {token}"))
                                    .json(&merged)
                                    .send()
                                    .await?;
                                if !retry_resp.status().is_success()
                                    && retry_resp.status().as_u16() != 404
                                {
                                    return Err(anyhow!("HTTP {}", retry_resp.status()));
                                }
                            }
                        } else if !resp.status().is_success() && code != 404 {
                            return Err(anyhow!("HTTP {}", resp.status()));
                        }
                    }
                    Ok(())
                }
                .await;

                if rate_limited {
                    break;
                }
                let conn = open_db(db_path)?;
                match res {
                    Ok(()) => {
                        for rid in &row_ids {
                            conn.execute("DELETE FROM outbox_mutations WHERE id = ?1", params![rid])?;
                        }
                        flushed += row_ids.len();
                    }
                    Err(e) => {
                        let msg = e.to_string();
                        for rid in &row_ids {
                            conn.execute(
                                "UPDATE outbox_mutations SET retry_count = retry_count + 1, last_error = ?2 WHERE id = ?1",
                                params![rid, msg],
                            )?;
                        }
                    }
                }
            }
            OutboxBatchOp::Single {
                row_id,
                entity_type,
                entity_id,
                action,
                payload,
            } => {
                let mut rate_limited = false;
                let res: Result<()> = async {
                    match (entity_type.as_str(), action.as_str()) {
                        ("document", "delete") => {
                            if !entity_id.starts_with("rw_book_") {
                                let resp = client
                                    .delete(format!("https://readwise.io/api/v3/delete/{entity_id}/"))
                                    .header("Authorization", format!("Token {token}"))
                                    .send()
                                    .await?;
                                if resp.status().as_u16() == 429 {
                                    rate_limited = true;
                                    return Err(anyhow!("HTTP 429"));
                                }
                                if !resp.status().is_success() && resp.status().as_u16() != 404 {
                                    return Err(anyhow!("HTTP {}", resp.status()));
                                }
                            }
                        }
                        ("highlight", "create") => {
                            let text_str = payload.get("text").and_then(|v| v.as_str()).unwrap_or("").trim();
                            if !text_str.is_empty() {
                                let raw_note = payload.get("note").and_then(|v| v.as_str()).unwrap_or("").trim();
                                let tags_arr: Vec<String> = payload
                                    .get("tags")
                                    .and_then(|v| serde_json::from_value(v.clone()).ok())
                                    .unwrap_or_default();
                                let inline_tags: String = tags_arr
                                    .iter()
                                    .map(|t| format!(".{}", t.trim().trim_start_matches('#').replace(' ', "_")))
                                    .filter(|t| t.len() > 1)
                                    .collect::<Vec<_>>()
                                    .join(" ");
                                let combined_note = match (inline_tags.is_empty(), raw_note.is_empty()) {
                                    (true, true) => None,
                                    (false, true) => Some(inline_tags),
                                    (true, false) => Some(raw_note.to_string()),
                                    (false, false) => Some(format!("{inline_tags}\n{raw_note}")),
                                };
                                let mut hl_obj = serde_json::Map::new();
                                hl_obj.insert("text".to_string(), json!(text_str));
                                if let Some(n) = combined_note {
                                    hl_obj.insert("note".to_string(), json!(n));
                                }
                                if let Some(t) = payload.get("title").and_then(|v| v.as_str()).filter(|s| !s.is_empty()) {
                                    hl_obj.insert("title".to_string(), json!(t));
                                }
                                if let Some(a) = payload.get("author").and_then(|v| v.as_str()).filter(|s| !s.is_empty()) {
                                    hl_obj.insert("author".to_string(), json!(a));
                                }
                                if let Some(su) = payload.get("source_url").and_then(|v| v.as_str()).filter(|s| s.starts_with("http")) {
                                    hl_obj.insert("source_url".to_string(), json!(su));
                                }
                                if let Some(loc) = payload.get("location_start").and_then(|v| v.as_i64()).filter(|&n| n >= 0) {
                                    hl_obj.insert("location".to_string(), json!(loc));
                                    hl_obj.insert("location_type".to_string(), json!("offset"));
                                }
                                if let Some(ha) = payload.get("highlighted_at").and_then(|v| v.as_str()).filter(|s| !s.is_empty()) {
                                    hl_obj.insert("highlighted_at".to_string(), json!(ha));
                                }

                                let resp = client
                                    .post("https://readwise.io/api/v2/highlights/")
                                    .header("Authorization", format!("Token {token}"))
                                    .json(&json!({ "highlights": [hl_obj] }))
                                    .send()
                                    .await?;
                                if resp.status().as_u16() == 429 {
                                    rate_limited = true;
                                    return Err(anyhow!("HTTP 429"));
                                }
                                if !resp.status().is_success() {
                                    return Err(anyhow!("HTTP {}", resp.status()));
                                }
                                if let Ok(created_json) = resp.json::<Value>().await {
                                    let rw_id_opt = created_json
                                        .as_array()
                                        .and_then(|arr| arr.first())
                                        .and_then(|b| b.get("modified_highlights"))
                                        .and_then(|m| m.as_array())
                                        .and_then(|m| m.first())
                                        .and_then(|idv| idv.as_i64().map(|n| n.to_string()));
                                    if let Some(rw_id) = rw_id_opt {
                                        if let Ok(conn) = open_db(db_path) {
                                            let _ = conn.execute(
                                                "UPDATE highlights SET readwise_highlight_id = ?2 WHERE id = ?1",
                                                params![entity_id, rw_id],
                                            );
                                        }
                                    }
                                }
                            }
                        }
                        ("highlight", "update_note") => {
                            if let Some(rw_id) = payload.get("readwise_id").and_then(|v| v.as_str()) {
                                let mut body = serde_json::Map::new();
                                if let Some(n) = payload.get("note").and_then(|v| v.as_str()) {
                                    body.insert("note".to_string(), Value::String(n.to_string()));
                                }
                                if let Some(t) = payload.get("text").and_then(|v| v.as_str()) {
                                    if !t.is_empty() {
                                        body.insert("text".to_string(), Value::String(t.to_string()));
                                    }
                                }
                                let resp = client
                                    .patch(format!("https://readwise.io/api/v2/highlights/{rw_id}/"))
                                    .header("Authorization", format!("Token {token}"))
                                    .json(&body)
                                    .send()
                                    .await?;
                                if resp.status().as_u16() == 429 {
                                    rate_limited = true;
                                    return Err(anyhow!("HTTP 429"));
                                }
                                if !resp.status().is_success() && resp.status().as_u16() != 404 {
                                    return Err(anyhow!("HTTP {}", resp.status()));
                                }
                            }
                        }
                        ("highlight", "delete") => {
                            if let Some(rw_id) = payload.get("readwise_id").and_then(|v| v.as_str()) {
                                let resp = client
                                    .delete(format!("https://readwise.io/api/v2/highlights/{rw_id}/"))
                                    .header("Authorization", format!("Token {token}"))
                                    .send()
                                    .await?;
                                if resp.status().as_u16() == 429 {
                                    rate_limited = true;
                                    return Err(anyhow!("HTTP 429"));
                                }
                                if !resp.status().is_success() && resp.status().as_u16() != 404 {
                                    return Err(anyhow!("HTTP {}", resp.status()));
                                }
                            }
                        }
                        _ => {}
                    }
                    Ok(())
                }
                .await;

                if rate_limited {
                    break;
                }
                let conn = open_db(db_path)?;
                match res {
                    Ok(()) => {
                        conn.execute("DELETE FROM outbox_mutations WHERE id = ?1", params![row_id])?;
                        flushed += 1;
                    }
                    Err(e) => {
                        conn.execute(
                            "UPDATE outbox_mutations SET retry_count = retry_count + 1, last_error = ?2 WHERE id = ?1",
                            params![row_id, e.to_string()],
                        )?;
                    }
                }
            }
        }
    }
    Ok(flushed)
}

/// Fast, non-intrusive background state sync (`< 400ms`):
/// 1. Flushes all pending local outbox mutations (`archive/later/new`, `reading_progress`, `tags/metadata`, `highlights`)
/// 2. Pulls recent V3 document state updates (`updatedAfter`) without touching any interrupted 100k full-sync cursor!
pub async fn sync_realtime_readwise_delta(
    db_path: &Path,
    client: &Client,
    token: &str,
) -> Result<Value> {
    let flushed = flush_outbox_mutations(db_path, client, token).await.unwrap_or(0);

    // Lightweight OSS profile (`custom_covers` + `generated_assets` + `work_topics`) background sync (at most once per 45s)
    {
        let should_sync_oss = open_db(db_path)
            .ok()
            .map(|c| {
                let last_ep: i64 = c
                    .query_row(
                        "SELECT value FROM sync_state WHERE key = 'last_oss_profile_sync_epoch'",
                        [],
                        |r| r.get::<_, String>(0),
                    )
                    .ok()
                    .and_then(|s| s.parse::<i64>().ok())
                    .unwrap_or(0);
                (Utc::now().timestamp() - last_ep) > 45
            })
            .unwrap_or(false);
        if should_sync_oss {
            let opt_pair = open_db(db_path).ok().and_then(|c| {
                let s = get_settings(&c).ok()?;
                let cfg = crate::oss_vault::oss_config_from_settings(&s).ok()?;
                let prof = crate::oss_vault::export_local_cloud_profile(&c).ok()?;
                Some((cfg, prof))
            });
            if let Some((cfg, local_prof)) = opt_pair {
                if let Ok(merged) =
                    crate::oss_vault::sync_profile_with_oss(client, &cfg, &local_prof).await
                {
                    if let Ok(mut conn) = open_db(db_path) {
                        let _ = crate::oss_vault::apply_merged_profile_to_db(&mut conn, &merged);
                        let ep = Utc::now().timestamp().to_string();
                        let _ = conn.execute(
                            "INSERT OR REPLACE INTO sync_state (key, value) VALUES ('last_oss_profile_sync_epoch', ?1)",
                            params![ep],
                        );
                    }
                }
            }
        }
    }

    let (has_active_cursor, last_v3_sync) = {
        let conn = open_db(db_path)?;
        let cur: Option<String> = conn
            .query_row("SELECT value FROM sync_state WHERE key = 'v3_cursor'", [], |r| r.get(0))
            .ok()
            .filter(|s: &String| !s.is_empty());
        let after: Option<String> = conn
            .query_row("SELECT value FROM sync_state WHERE key = 'last_v3_sync'", [], |r| r.get(0))
            .ok()
            .filter(|s: &String| !s.is_empty());
        (cur.is_some(), after)
    };

    let sync_started_at = Utc::now().to_rfc3339();
    let updated_after = last_v3_sync
        .clone()
        .unwrap_or_else(|| (Utc::now() - chrono::Duration::hours(24)).to_rfc3339());

    let cancel = Arc::new(AtomicBool::new(false));
    let mut page_cursor: Option<String> = None;
    let mut updated_docs = 0usize;

    for _page in 0..3 {
        let mut url = url::Url::parse("https://readwise.io/api/v3/list/")?;
        {
            let mut qp = url.query_pairs_mut();
            if let Some(ref cur) = page_cursor {
                qp.append_pair("pageCursor", cur);
            } else {
                qp.append_pair("updatedAfter", &updated_after);
            }
        }
        let Ok(data) = readwise_get_json(client, token, url.as_str(), &cancel).await else {
            break;
        };
        let results = data
            .get("results")
            .and_then(|v| v.as_array())
            .cloned()
            .unwrap_or_default();
        if results.is_empty() {
            break;
        }

        let mut doc_batch = Vec::new();
        let mut hl_batch = Vec::new();
        let mut note_attachments: Vec<(String, String)> = Vec::new();
        for item in &results {
            let id = item.get("id").and_then(|v| v.as_str()).unwrap_or("");
            if id.is_empty() {
                continue;
            }
            let cat = item.get("category").and_then(|v| v.as_str()).unwrap_or("article");
            let parent_id = item.get("parent_id").and_then(|v| v.as_str()).map(|s| s.to_string());
            if cat == "note" {
                if let Some(pid) = parent_id {
                    let note_txt = item
                        .get("notes")
                        .or_else(|| item.get("content"))
                        .or_else(|| item.get("summary"))
                        .and_then(|v| v.as_str())
                        .unwrap_or("")
                        .trim()
                        .to_string();
                    if !note_txt.is_empty() {
                        note_attachments.push((pid, note_txt));
                    }
                }
                continue;
            }
            if cat == "highlight" {
                if let Some(pid) = parent_id {
                    let txt = item
                        .get("content")
                        .or_else(|| item.get("summary"))
                        .or_else(|| item.get("title"))
                        .and_then(|v| v.as_str())
                        .unwrap_or("")
                        .to_string();
                    let tags = item
                        .get("tags")
                        .map(crate::db::extract_tags_from_value)
                        .unwrap_or_default();
                    hl_batch.push(HighlightInput {
                        id: id.to_string(),
                        document_id: pid,
                        text: txt,
                        note: item
                            .get("notes")
                            .and_then(|v| v.as_str())
                            .unwrap_or("")
                            .to_string(),
                        color: "yellow".to_string(),
                        location_start: None,
                        location_end: None,
                        created_at: item
                            .get("created_at")
                            .and_then(|v| v.as_str())
                            .unwrap_or(&sync_started_at)
                            .to_string(),
                        readwise_highlight_id: None,
                        tags,
                    });
                }
                continue;
            }
            let tags = item
                .get("tags")
                .map(crate::db::extract_tags_from_value)
                .unwrap_or_default();
            doc_batch.push(DocumentInput {
                id: id.to_string(),
                url: item.get("url").and_then(|v| v.as_str()).map(|s| s.to_string()),
                source_url: item.get("source_url").and_then(|v| v.as_str()).map(|s| s.to_string()),
                title: item.get("title").and_then(|v| v.as_str()).map(|s| s.to_string()),
                author: item.get("author").and_then(|v| v.as_str()).map(|s| s.to_string()),
                source: item.get("source").and_then(|v| v.as_str()).map(|s| s.to_string()),
                category: Some(cat.to_string()),
                location: item.get("location").and_then(|v| v.as_str()).map(|s| s.to_string()),
                site_name: item.get("site_name").and_then(|v| v.as_str()).map(|s| s.to_string()),
                word_count: item.get("word_count").and_then(|v| v.as_i64()),
                reading_time: item.get("reading_time").and_then(|v| v.as_str()).map(|s| s.to_string()),
                created_at: item.get("created_at").and_then(|v| v.as_str()).map(|s| s.to_string()),
                updated_at: item.get("updated_at").and_then(|v| v.as_str()).map(|s| s.to_string()),
                published_date: item
                    .get("published_date")
                    .and_then(|v| {
                        v.as_str()
                            .map(|s| s.to_string())
                            .or_else(|| v.as_i64().map(|n| n.to_string()))
                    }),
                saved_at: item.get("saved_at").and_then(|v| v.as_str()).map(|s| s.to_string()),
                summary: item.get("summary").and_then(|v| v.as_str()).map(|s| s.to_string()),
                notes: item.get("notes").and_then(|v| v.as_str()).map(|s| s.to_string()),
                image_url: item.get("image_url").and_then(|v| v.as_str()).map(|s| s.to_string()),
                parent_id,
                reading_progress: item.get("reading_progress").and_then(|v| v.as_f64()),
                html_content: None,
                blog_markdown: None,
                tags,
            });
        }

        if !doc_batch.is_empty() || !hl_batch.is_empty() || !note_attachments.is_empty() {
            let mut conn = open_db(db_path)?;
            if !doc_batch.is_empty() {
                updated_docs += upsert_documents_batch(&mut conn, &doc_batch)?;
            }
            if !hl_batch.is_empty() {
                let valid_hl: Vec<HighlightInput> = hl_batch
                    .into_iter()
                    .filter(|h| {
                        conn.query_row(
                            "SELECT 1 FROM documents_meta WHERE id = ?1",
                            params![h.document_id],
                            |_| Ok(true),
                        )
                        .unwrap_or(false)
                    })
                    .collect();
                if !valid_hl.is_empty() {
                    let (ins, _) = upsert_highlights_batch(&mut conn, &valid_hl)?;
                    updated_docs += ins;
                }
            }
            for (hl_id, note_txt) in note_attachments {
                let _ = conn.execute(
                    "UPDATE highlights SET note = ?2 WHERE id = ?1 AND (note IS NULL OR note = '')",
                    params![hl_id, note_txt],
                );
            }
        }

        page_cursor = data
            .get("nextPageCursor")
            .and_then(|v| v.as_str())
            .filter(|s| !s.is_empty())
            .map(|s| s.to_string());
        if page_cursor.is_none() {
            if !has_active_cursor && last_v3_sync.is_some() {
                if let Ok(conn) = open_db(db_path) {
                    let _ = conn.execute(
                        "INSERT OR REPLACE INTO sync_state (key, value) VALUES ('last_v3_sync', ?1)",
                        params![sync_started_at],
                    );
                }
            }
            break;
        }
    }

    Ok(json!({
        "flushed": flushed,
        "updated_docs": updated_docs
    }))
}

/// Parallel lightweight Readwise V3 + V2 cloud count probe (~350ms total via 5 `page_size=1` queries)
/// so Settings can display exact Local vs Cloud counts & delta (`Δ`) without crawling 27,000+ items!
pub async fn probe_cloud_sync_diff(db_path: &Path) -> Result<Value> {
    let settings = {
        let conn = open_db(db_path)?;
        get_settings(&conn)?
    };
    let Some(ref token) = settings.readwise_token.filter(|s| !s.trim().is_empty()) else {
        let conn = open_db(db_path)?;
        let mut local = crate::db::get_offline_and_sync_status(&conn)?;
        if let Some(obj) = local.as_object_mut() {
            obj.insert("cloud_error".to_string(), json!("尚未配置 Readwise Token"));
        }
        return Ok(local);
    };

    let client = build_http_client()?;
    let cancel = AtomicBool::new(false);

    async fn probe_v3_loc(client: &Client, token: &str, loc: &str, cancel: &AtomicBool) -> Result<(i64, bool)> {
        let url = format!("https://readwise.io/api/v3/list/?location={loc}&page_size=1");
        let data = readwise_get_json(client, token, &url, cancel).await?;
        let cnt = data.get("count").and_then(|v| v.as_i64()).unwrap_or(0);
        let has_more = data
            .get("nextPageCursor")
            .and_then(|v| v.as_str())
            .map(|s| !s.is_empty())
            .unwrap_or(false);
        Ok((cnt, cnt >= 10000 && has_more))
    }

    async fn probe_v2_hls(client: &Client, token: &str, cancel: &AtomicBool) -> Result<i64> {
        let url = "https://readwise.io/api/v2/highlights/?page_size=1";
        let data = readwise_get_json(client, token, url, cancel).await?;
        Ok(data.get("count").and_then(|v| v.as_i64()).unwrap_or(0))
    }

    let (r_inbox, r_later, r_archive, r_feed, r_hls) = tokio::join!(
        probe_v3_loc(&client, token, "new", &cancel),
        probe_v3_loc(&client, token, "later", &cancel),
        probe_v3_loc(&client, token, "archive", &cancel),
        probe_v3_loc(&client, token, "feed", &cancel),
        probe_v2_hls(&client, token, &cancel),
    );

    let (c_inbox, cap_inbox) = r_inbox?;
    let (c_later, cap_later) = r_later?;
    let (c_archive, cap_archive) = r_archive?;
    let (c_feed, cap_feed) = r_feed?;
    let c_highlights = r_hls.unwrap_or(0);

    let c_total_docs = c_inbox + c_later + c_archive + c_feed;
    let any_capped = cap_inbox || cap_later || cap_archive || cap_feed;
    let probed_at = Utc::now().to_rfc3339();

    let cloud_json = json!({
        "probed_at": probed_at,
        "total_docs": c_total_docs,
        "total_docs_capped": any_capped,
        "highlights": c_highlights,
        "buckets": {
            "inbox": { "count": c_inbox, "capped": cap_inbox },
            "later": { "count": c_later, "capped": cap_later },
            "archive": { "count": c_archive, "capped": cap_archive },
            "feed": { "count": c_feed, "capped": cap_feed },
        }
    });

    let conn = open_db(db_path)?;
    conn.execute(
        "INSERT OR REPLACE INTO sync_state (key, value) VALUES ('cached_cloud_counts', ?1)",
        params![cloud_json.to_string()],
    )?;
    conn.execute(
        "INSERT OR REPLACE INTO sync_state (key, value) VALUES ('last_cloud_probe_at', ?1)",
        params![probed_at],
    )?;

    crate::db::get_offline_and_sync_status(&conn)
}

pub fn build_v3_list_url(
    location_filter: Option<&str>,
    updated_after: Option<&str>,
    with_html: bool,
    cursor: Option<&str>,
) -> Result<String> {
    let mut url = url::Url::parse("https://readwise.io/api/v3/list/")?;
    {
        let mut qp = url.query_pairs_mut();
        if let Some(loc) = location_filter.map(str::trim).filter(|s| !s.is_empty()) {
            qp.append_pair("location", loc);
        }
        if let Some(after) = updated_after.map(str::trim).filter(|s| !s.is_empty()) {
            qp.append_pair("updatedAfter", after);
        }
        if with_html {
            qp.append_pair("withHtmlContent", "true");
        }
        if let Some(cur) = cursor.map(str::trim).filter(|s| !s.is_empty()) {
            qp.append_pair("pageCursor", cur);
        }
    }
    Ok(url.into())
}

pub fn build_v2_export_url(updated_after: Option<&str>, cursor: Option<&str>) -> Result<String> {
    let mut url = url::Url::parse("https://readwise.io/api/v2/export/")?;
    {
        let mut qp = url.query_pairs_mut();
        if let Some(after) = updated_after.map(str::trim).filter(|s| !s.is_empty()) {
            qp.append_pair("updatedAfter", after);
        }
        if let Some(cur) = cursor.map(str::trim).filter(|s| !s.is_empty()) {
            qp.append_pair("pageCursor", cur);
        }
    }
    Ok(url.into())
}

#[allow(clippy::too_many_arguments)]
async fn pull_v3_pages<F>(
    db_path: &Path,
    client: &Client,
    token: &str,
    location_filter: Option<&str>,
    updated_after: Option<&str>,
    with_html: bool,
    max_pages: Option<usize>,
    cursor_key: Option<&str>,
    offline_flags: (bool, bool, bool, bool), // (inbox, later, archive, feed)
    sync_started_at: &str,
    phase_name: &str,
    bucket_label: Option<&str>,
    cancel: &Arc<AtomicBool>,
    on_progress: &mut F,
) -> Result<(usize, usize)>
where
    F: FnMut(Value),
{
    let mut cursor: Option<String> = if let Some(ck) = cursor_key {
        let conn = open_db(db_path)?;
        conn.query_row("SELECT value FROM sync_state WHERE key = ?1", params![ck], |r| {
            r.get::<_, String>(0)
        })
        .ok()
        .filter(|s| !s.is_empty())
    } else {
        None
    };

    let mut docs_synced = 0usize;
    let mut hl_synced = 0usize;
    let mut reported_total = 0usize;
    let mut pages_fetched = 0usize;

    loop {
        if cancel.load(Ordering::Relaxed) {
            return Err(anyhow!("同步已由用户取消"));
        }
        if let Some(limit_p) = max_pages {
            if pages_fetched >= limit_p {
                break;
            }
        }

        let req_url = build_v3_list_url(
            location_filter,
            updated_after,
            with_html,
            cursor.as_deref(),
        )?;

        let data = readwise_get_json(client, token, &req_url, cancel).await?;
        pages_fetched += 1;
        if reported_total == 0 {
            reported_total = data.get("count").and_then(|v| v.as_u64()).unwrap_or(0) as usize;
        }
        let results = data
            .get("results")
            .and_then(|v| v.as_array())
            .cloned()
            .unwrap_or_default();

        let mut doc_batch = Vec::new();
        let mut hl_batch = Vec::new();
        let mut note_attachments: Vec<(String, String)> = Vec::new();

        for item in &results {
            let id = item.get("id").and_then(|v| v.as_str()).unwrap_or("");
            if id.is_empty() {
                continue;
            }
            let cat = item.get("category").and_then(|v| v.as_str()).unwrap_or("article");
            let parent_id = item.get("parent_id").and_then(|v| v.as_str()).map(|s| s.to_string());

            if cat == "note" {
                if let Some(pid) = parent_id {
                    let note_txt = item
                        .get("notes")
                        .or_else(|| item.get("content"))
                        .or_else(|| item.get("summary"))
                        .and_then(|v| v.as_str())
                        .unwrap_or("")
                        .trim()
                        .to_string();
                    if !note_txt.is_empty() {
                        note_attachments.push((pid, note_txt));
                    }
                }
                continue;
            }

            if cat == "highlight" {
                if let Some(pid) = parent_id {
                    let txt = item
                        .get("content")
                        .or_else(|| item.get("summary"))
                        .or_else(|| item.get("title"))
                        .and_then(|v| v.as_str())
                        .unwrap_or("")
                        .to_string();
                    let tags = item
                        .get("tags")
                        .map(crate::db::extract_tags_from_value)
                        .unwrap_or_default();
                    hl_batch.push(HighlightInput {
                        id: id.to_string(),
                        document_id: pid,
                        text: txt,
                        note: item
                            .get("notes")
                            .and_then(|v| v.as_str())
                            .unwrap_or("")
                            .to_string(),
                        color: "yellow".to_string(),
                        location_start: None,
                        location_end: None,
                        created_at: item
                            .get("created_at")
                            .and_then(|v| v.as_str())
                            .unwrap_or(sync_started_at)
                            .to_string(),
                        readwise_highlight_id: None,
                        tags,
                    });
                }
                continue;
            }

            let tags = item
                .get("tags")
                .map(crate::db::extract_tags_from_value)
                .unwrap_or_default();
            let item_loc = item
                .get("location")
                .and_then(|v| v.as_str())
                .unwrap_or("new");
            let should_store_body = with_html
                && match item_loc {
                    "new" | "shortlist" => offline_flags.0,
                    "later" => offline_flags.1,
                    "archive" => offline_flags.2,
                    "feed" => offline_flags.3,
                    _ => offline_flags.0,
                };
            let html_body = if should_store_body {
                item.get("html_content")
                    .or_else(|| item.get("content"))
                    .and_then(|v| v.as_str())
                    .filter(|s| !s.trim().is_empty())
                    .map(|s| s.to_string())
            } else {
                None
            };

            doc_batch.push(DocumentInput {
                id: id.to_string(),
                url: item.get("url").and_then(|v| v.as_str()).map(|s| s.to_string()),
                source_url: item
                    .get("source_url")
                    .and_then(|v| v.as_str())
                    .map(|s| s.to_string()),
                title: item.get("title").and_then(|v| v.as_str()).map(|s| s.to_string()),
                author: item.get("author").and_then(|v| v.as_str()).map(|s| s.to_string()),
                source: item.get("source").and_then(|v| v.as_str()).map(|s| s.to_string()),
                category: Some(cat.to_string()),
                location: Some(item_loc.to_string()),
                site_name: item
                    .get("site_name")
                    .and_then(|v| v.as_str())
                    .map(|s| s.to_string()),
                word_count: item.get("word_count").and_then(|v| v.as_i64()),
                reading_time: item
                    .get("reading_time")
                    .and_then(|v| v.as_str())
                    .map(|s| s.to_string()),
                created_at: item
                    .get("created_at")
                    .and_then(|v| v.as_str())
                    .map(|s| s.to_string()),
                updated_at: item
                    .get("updated_at")
                    .and_then(|v| v.as_str())
                    .map(|s| s.to_string()),
                published_date: item
                    .get("published_date")
                    .and_then(|v| {
                        v.as_str()
                            .map(|s| s.to_string())
                            .or_else(|| v.as_i64().map(|n| n.to_string()))
                    }),
                saved_at: item
                    .get("saved_at")
                    .and_then(|v| v.as_str())
                    .map(|s| s.to_string()),
                summary: item
                    .get("summary")
                    .and_then(|v| v.as_str())
                    .map(|s| s.to_string()),
                notes: item
                    .get("notes")
                    .and_then(|v| v.as_str())
                    .map(|s| s.to_string()),
                image_url: item
                    .get("image_url")
                    .and_then(|v| v.as_str())
                    .map(|s| s.to_string()),
                parent_id,
                reading_progress: item.get("reading_progress").and_then(|v| v.as_f64()),
                html_content: html_body,
                blog_markdown: None,
                tags,
            });
        }

        // Readwise `/api/v2/export/` returns `nextPageCursor` as a JSON INTEGER (`user_book_id`),
        // NOT a string! Support string, signed int, and unsigned int so pagination never stops on Page 1!
        let next_cursor = data
            .get("nextPageCursor")
            .and_then(|v| {
                v.as_str()
                    .map(|s| s.trim().to_string())
                    .or_else(|| v.as_i64().map(|n| n.to_string()))
                    .or_else(|| v.as_u64().map(|n| n.to_string()))
            })
            .filter(|s| !s.is_empty());

        {
            let mut conn = open_db(db_path)?;
            if !doc_batch.is_empty() {
                docs_synced += upsert_documents_batch(&mut conn, &doc_batch)?;
            }
            if !hl_batch.is_empty() {
                let valid_hl: Vec<HighlightInput> = hl_batch
                    .into_iter()
                    .filter(|h| {
                        conn.query_row(
                            "SELECT 1 FROM documents_meta WHERE id = ?1",
                            params![h.document_id],
                            |_| Ok(true),
                        )
                        .unwrap_or(false)
                    })
                    .collect();
                let (ins, _) = upsert_highlights_batch(&mut conn, &valid_hl)?;
                hl_synced += ins;
            }
            for (hl_id, note_txt) in note_attachments {
                let _ = conn.execute(
                    "UPDATE highlights SET note = ?2 WHERE id = ?1 AND (note IS NULL OR note = '')",
                    params![hl_id, note_txt],
                );
            }
            if let Some(ck) = cursor_key {
                conn.execute(
                    "INSERT OR REPLACE INTO sync_state (key, value) VALUES (?1, ?2)",
                    params![ck, next_cursor.as_deref().unwrap_or("")],
                )?;
            }
        }

        let (prog_fetched, prog_total) = if with_html && phase_name == "offline_bucket" {
            let loc_sql = match bucket_label {
                Some("inbox") => Some("location IN ('new', 'shortlist')"),
                Some("later") => Some("location = 'later'"),
                Some("archive") => Some("location = 'archive'"),
                Some("feed") => Some("location = 'feed'"),
                _ => None,
            };
            if let Some(ls) = loc_sql {
                let conn = open_db(db_path)?;
                let (tot_now, dl_now) = query_bucket_body_counts(&conn, ls);
                (dl_now, tot_now.max(reported_total).max(dl_now))
            } else {
                (docs_synced, reported_total.max(docs_synced))
            }
        } else {
            (docs_synced, reported_total.max(docs_synced))
        };

        on_progress(json!({
            "phase": phase_name,
            "bucket": bucket_label,
            "fetched": prog_fetched,
            "total": prog_total
        }));

        if next_cursor.is_none() {
            if let Some(ck) = cursor_key {
                let conn = open_db(db_path)?;
                let _ = conn.execute("DELETE FROM sync_state WHERE key = ?1", params![ck]);
            }
            break;
        }
        cursor = next_cursor;
    }

    Ok((docs_synced, hl_synced))
}

/// Lightweight on-demand single-page RSS Feed stream puller (100 items per page, `withHtmlContent=false` by default).
/// Enables instant browsing & infinite pagination of 20,000+ cloud RSS articles even when full offline download is OFF!
pub async fn fetch_feed_stream_page(
    db_path: &Path,
    page_cursor: Option<&str>,
    cancel: Arc<AtomicBool>,
) -> Result<Value> {
    let settings = {
        let conn = open_db(db_path)?;
        get_settings(&conn)?
    };
    let Some(token) = settings
        .readwise_token
        .as_deref()
        .map(str::trim)
        .filter(|t| !t.is_empty())
    else {
        return Ok(json!({
            "synced": 0,
            "next_cursor": Value::Null,
            "total": 0
        }));
    };

    let client = build_http_client()?;
    let with_html = settings.offline_feed;
    let mut url = url::Url::parse("https://readwise.io/api/v3/list/")?;
    {
        let mut qp = url.query_pairs_mut();
        qp.append_pair("location", "feed");
        qp.append_pair("withHtmlContent", if with_html { "true" } else { "false" });
        if let Some(cur) = page_cursor.map(str::trim).filter(|c| !c.is_empty()) {
            qp.append_pair("pageCursor", cur);
        }
    }

    let data = readwise_get_json(&client, token, url.as_str(), &cancel).await?;
    let reported_total = data.get("count").and_then(|v| v.as_i64()).unwrap_or(0);
    let next_cursor = data
        .get("nextPageCursor")
        .and_then(|v| v.as_str())
        .filter(|s| !s.is_empty())
        .map(|s| s.to_string());

    let results = data
        .get("results")
        .and_then(|v| v.as_array())
        .cloned()
        .unwrap_or_default();

    let now_str = crate::db::now_iso_utc();
    let mut doc_batch: Vec<DocumentInput> = Vec::with_capacity(results.len());
    let mut hl_batch: Vec<HighlightInput> = Vec::new();

    for item in &results {
        let Some(id) = item.get("id").and_then(|v| v.as_str()) else {
            continue;
        };
        let cat = item
            .get("category")
            .and_then(|v| v.as_str())
            .unwrap_or("article");
        let parent_id = item
            .get("parent_id")
            .and_then(|v| v.as_str())
            .filter(|s| !s.is_empty())
            .map(|s| s.to_string());

        if cat == "note" {
            continue;
        }
        if cat == "highlight" {
            if let Some(pid) = parent_id {
                let txt = item
                    .get("content")
                    .or_else(|| item.get("summary"))
                    .or_else(|| item.get("title"))
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .to_string();
                let tags = item
                    .get("tags")
                    .map(crate::db::extract_tags_from_value)
                    .unwrap_or_default();
                hl_batch.push(HighlightInput {
                    id: id.to_string(),
                    document_id: pid,
                    text: txt,
                    note: item
                        .get("notes")
                        .and_then(|v| v.as_str())
                        .unwrap_or("")
                        .to_string(),
                    color: "yellow".to_string(),
                    location_start: None,
                    location_end: None,
                    created_at: item
                        .get("created_at")
                        .and_then(|v| v.as_str())
                        .unwrap_or(&now_str)
                        .to_string(),
                    readwise_highlight_id: None,
                    tags,
                });
            }
            continue;
        }

        let tags = item
            .get("tags")
            .map(crate::db::extract_tags_from_value)
            .unwrap_or_default();
        let html_body = if with_html {
            item.get("html_content")
                .or_else(|| item.get("content"))
                .and_then(|v| v.as_str())
                .filter(|s| !s.trim().is_empty())
                .map(|s| s.to_string())
        } else {
            None
        };

        doc_batch.push(DocumentInput {
            id: id.to_string(),
            url: item.get("url").and_then(|v| v.as_str()).map(|s| s.to_string()),
            source_url: item
                .get("source_url")
                .and_then(|v| v.as_str())
                .map(|s| s.to_string()),
            title: item
                .get("title")
                .and_then(|v| v.as_str())
                .map(|s| s.to_string()),
            author: item
                .get("author")
                .and_then(|v| v.as_str())
                .map(|s| s.to_string()),
            source: item
                .get("source")
                .and_then(|v| v.as_str())
                .map(|s| s.to_string()),
            category: Some(cat.to_string()),
            location: Some("feed".to_string()),
            site_name: item
                .get("site_name")
                .and_then(|v| v.as_str())
                .map(|s| s.to_string()),
            word_count: item.get("word_count").and_then(|v| v.as_i64()),
            reading_time: item
                .get("reading_time")
                .and_then(|v| v.as_str())
                .map(|s| s.to_string()),
            created_at: item
                .get("created_at")
                .and_then(|v| v.as_str())
                .map(|s| s.to_string()),
            updated_at: item
                .get("updated_at")
                .and_then(|v| v.as_str())
                .map(|s| s.to_string()),
            published_date: item.get("published_date").and_then(|v| {
                v.as_str()
                    .map(|s| s.to_string())
                    .or_else(|| v.as_i64().map(|n| n.to_string()))
            }),
            saved_at: item
                .get("saved_at")
                .and_then(|v| v.as_str())
                .map(|s| s.to_string()),
            summary: item
                .get("summary")
                .and_then(|v| v.as_str())
                .map(|s| s.to_string()),
            notes: item
                .get("notes")
                .and_then(|v| v.as_str())
                .map(|s| s.to_string()),
            image_url: item
                .get("image_url")
                .and_then(|v| v.as_str())
                .map(|s| s.to_string()),
            parent_id,
            reading_progress: item.get("reading_progress").and_then(|v| v.as_f64()),
            html_content: html_body,
            blog_markdown: None,
            tags,
        });
    }

    let mut synced = 0usize;
    {
        let mut conn = open_db(db_path)?;
        if !doc_batch.is_empty() {
            synced += upsert_documents_batch(&mut conn, &doc_batch)?;
        }
        if !hl_batch.is_empty() {
            let valid_hl: Vec<HighlightInput> = hl_batch
                .into_iter()
                .filter(|h| {
                    conn.query_row(
                        "SELECT 1 FROM documents_meta WHERE id = ?1",
                        params![h.document_id],
                        |_| Ok(true),
                    )
                    .unwrap_or(false)
                })
                .collect();
            let _ = upsert_highlights_batch(&mut conn, &valid_hl)?;
        }
    }

    Ok(json!({
        "synced": synced,
        "next_cursor": next_cursor,
        "total": reported_total
    }))
}

/// Lightweight cloud RSS subscription directory scanner (`withHtmlContent=false` by default — zero cold body bloat!).
/// - `refresh_head == true`: pulls page 1 (newest RSS items) first so new subscriptions & posts appear immediately.
/// - `max_pages`: scans additional historical `location=feed` pages using checkpointed `rss_tree_scan_cursor`
///   so quieter RSS blogs/channels also appear in the complete RSS Directory Tree!
pub async fn scan_rss_feed_directory<F>(
    db_path: &Path,
    max_pages: usize,
    refresh_head: bool,
    cancel: Arc<AtomicBool>,
    mut on_progress: F,
) -> Result<Value>
where
    F: FnMut(Value),
{
    let has_token = {
        let conn = open_db(db_path)?;
        get_settings(&conn)?
            .readwise_token
            .map(|t| !t.trim().is_empty())
            .unwrap_or(false)
    };
    if !has_token {
        let conn = open_db(db_path)?;
        let tree = crate::db::get_rss_directory_tree(&conn)?;
        return Ok(json!({
            "synced": 0,
            "tree": tree,
        }));
    }

    let mut total_synced = 0usize;
    let mut pages_done = 0usize;
    let target_pages = max_pages.clamp(1, 30);

    if refresh_head && !cancel.load(Ordering::Relaxed) {
        let head = fetch_feed_stream_page(db_path, None, cancel.clone()).await?;
        let s = head.get("synced").and_then(|v| v.as_u64()).unwrap_or(0) as usize;
        let rep_total = head.get("total").and_then(|v| v.as_i64()).unwrap_or(0);
        total_synced += s;
        pages_done += 1;

        let saved_scan_cursor: Option<String> = {
            let conn = open_db(db_path)?;
            conn.query_row(
                "SELECT value FROM sync_state WHERE key = 'rss_tree_scan_cursor'",
                [],
                |r| r.get(0),
            )
            .ok()
            .filter(|v: &String| !v.is_empty())
        };

        if saved_scan_cursor.is_none() {
            let conn = open_db(db_path)?;
            if let Some(nc) = head
                .get("next_cursor")
                .and_then(|v| v.as_str())
                .filter(|c| !c.is_empty())
            {
                let _ = conn.execute(
                    "INSERT OR REPLACE INTO sync_state (key, value) VALUES ('rss_tree_scan_cursor', ?1)",
                    params![nc],
                );
                let _ = conn.execute(
                    "DELETE FROM sync_state WHERE key = 'rss_tree_exhausted'",
                    [],
                );
            } else {
                let _ = conn.execute(
                    "INSERT OR REPLACE INTO sync_state (key, value) VALUES ('rss_tree_exhausted', '1')",
                    [],
                );
            }
        }

        on_progress(json!({
            "phase": "rss_tree",
            "page": pages_done,
            "max_pages": target_pages,
            "fetched": total_synced,
            "total": rep_total,
        }));
    }

    while pages_done < target_pages && !cancel.load(Ordering::Relaxed) {
        let (scan_cursor, exhausted) = {
            let conn = open_db(db_path)?;
            let cur: Option<String> = conn
                .query_row(
                    "SELECT value FROM sync_state WHERE key = 'rss_tree_scan_cursor'",
                    [],
                    |r| r.get(0),
                )
                .ok()
                .filter(|v: &String| !v.is_empty());
            let ex: bool = conn
                .query_row(
                    "SELECT value FROM sync_state WHERE key = 'rss_tree_exhausted'",
                    [],
                    |r| r.get::<_, String>(0),
                )
                .ok()
                .map(|v| v == "1")
                .unwrap_or(false);
            (cur, ex)
        };

        if exhausted && scan_cursor.is_none() {
            break;
        }

        let res = fetch_feed_stream_page(db_path, scan_cursor.as_deref(), cancel.clone()).await?;
        let s = res.get("synced").and_then(|v| v.as_u64()).unwrap_or(0) as usize;
        let rep_total = res.get("total").and_then(|v| v.as_i64()).unwrap_or(0);
        total_synced += s;
        pages_done += 1;

        {
            let conn = open_db(db_path)?;
            if let Some(nc) = res
                .get("next_cursor")
                .and_then(|v| v.as_str())
                .filter(|c| !c.is_empty())
            {
                let _ = conn.execute(
                    "INSERT OR REPLACE INTO sync_state (key, value) VALUES ('rss_tree_scan_cursor', ?1)",
                    params![nc],
                );
                let _ = conn.execute(
                    "DELETE FROM sync_state WHERE key = 'rss_tree_exhausted'",
                    [],
                );
            } else {
                let _ = conn.execute(
                    "DELETE FROM sync_state WHERE key = 'rss_tree_scan_cursor'",
                    [],
                );
                let _ = conn.execute(
                    "INSERT OR REPLACE INTO sync_state (key, value) VALUES ('rss_tree_exhausted', '1')",
                    [],
                );
            }
        }

        on_progress(json!({
            "phase": "rss_tree",
            "page": pages_done,
            "max_pages": target_pages,
            "fetched": total_synced,
            "total": rep_total,
        }));
    }

    let conn = open_db(db_path)?;
    let tree = crate::db::get_rss_directory_tree(&conn)?;
    Ok(json!({
        "synced": total_synced,
        "tree": tree,
    }))
}

fn query_bucket_body_counts(conn: &rusqlite::Connection, loc_sql: &str) -> (usize, usize) {
    conn.query_row(
        &format!(
            "SELECT COUNT(*), COALESCE(SUM(CASE WHEN has_body = 1 THEN 1 ELSE 0 END), 0)
             FROM documents_meta
             WHERE parent_id IS NULL AND location != 'trash' AND id NOT LIKE 'rw_book_%' AND {loc_sql}"
        ),
        [],
        |r| Ok((r.get::<_, i64>(0).unwrap_or(0) as usize, r.get::<_, i64>(1).unwrap_or(0) as usize)),
    )
    .unwrap_or((0, 0))
}

async fn fetch_and_cache_single_doc_body_ensured(
    db_path: &Path,
    client: &Client,
    token: &str,
    doc_id: &str,
) -> Result<bool> {
    let fetched = fetch_and_cache_single_doc_body(db_path, client, token, doc_id).await?;
    if fetched.as_ref().map(|s| !s.trim().is_empty()).unwrap_or(false) {
        return Ok(true);
    }

    // If BOTH Readwise HTML and direct web scrape returned no HTML (e.g. a pure video/tweet/PDF stub),
    // persist a clean offline summary/link HTML card so offline reading works 100% and the bucket reaches N/N!
    let conn = open_db(db_path)?;
    let has_body_now: bool = conn
        .query_row(
            "SELECT has_body != 0 FROM documents_meta WHERE id = ?1",
            params![doc_id],
            |r| r.get(0),
        )
        .unwrap_or(false);
    if has_body_now {
        return Ok(true);
    }

    let meta_row: Option<(String, Option<String>, Option<String>, Option<String>)> = conn
        .query_row(
            "SELECT title, summary, notes, COALESCE(source_url, url) FROM documents_meta WHERE id = ?1",
            params![doc_id],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)),
        )
        .ok();
    if let Some((title, summary, notes, link)) = meta_row {
        let esc = |s: &str| {
            s.replace('&', "&amp;")
                .replace('<', "&lt;")
                .replace('>', "&gt;")
        };
        let mut fallback_html = String::from("<article>");
        if let Some(sum) = summary.as_deref().map(str::trim).filter(|s| !s.is_empty()) {
            fallback_html.push_str(&format!("<p>{}</p>", esc(sum)));
        }
        if let Some(nt) = notes.as_deref().map(str::trim).filter(|s| !s.is_empty()) {
            fallback_html.push_str(&format!("<blockquote>{}</blockquote>", esc(nt)));
        }
        if let Some(u) = link.as_deref().map(str::trim).filter(|s| !s.is_empty()) {
            let label = if title.trim().is_empty() { u } else { title.trim() };
            fallback_html.push_str(&format!(
                "<p><a href=\"{}\">{}</a></p>",
                u.replace('"', "&quot;"),
                esc(label)
            ));
        } else {
            fallback_html.push_str(&format!("<p>{}</p>", esc(&title)));
        }
        fallback_html.push_str("</article>");
        save_cold_asset(&conn, doc_id, Some(&fallback_html), None, None)?;
        return Ok(true);
    }
    Ok(false)
}

/// Dedicated single-bucket metadata backfill + bulk `withHtmlContent=true` 100% offline downloader!
/// Used when toggling ON an Offline Documents switch (`inbox | later | archive | feed`), tapping「补齐」, or auto-completing enabled buckets.
pub async fn sync_bucket_offline<F>(
    db_path: &Path,
    bucket: &str,
    download_bodies: bool,
    cancel: Arc<AtomicBool>,
    mut on_progress: F,
) -> Result<Value>
where
    F: FnMut(Value),
{
    let settings = {
        let conn = open_db(db_path)?;
        get_settings(&conn)?
    };
    let token = settings
        .readwise_token
        .as_deref()
        .ok_or_else(|| anyhow!("请先在设置中配置 Readwise API Token"))?;
    let client = build_http_client()?;
    let now_str = Utc::now().to_rfc3339();

    let (v3_loc, loc_sql, norm_bucket) = match bucket {
        "inbox" | "new" => ("new", "location IN ('new', 'shortlist')", "inbox"),
        "later" => ("later", "location = 'later'", "later"),
        "archive" => ("archive", "location = 'archive'", "archive"),
        "feed" => ("feed", "location = 'feed'", "feed"),
        _ => return Err(anyhow!("未知分组: {bucket}")),
    };
    let cursor_key = format!(
        "v3_bucket_{}_{}",
        v3_loc,
        if download_bodies { "html" } else { "meta" }
    );
    let flags = (true, true, true, true);

    let (total_before, dl_before) = {
        let conn = open_db(db_path)?;
        query_bucket_body_counts(&conn, loc_sql)
    };
    let need_bulk_pull = !download_bodies
        || total_before == 0
        || total_before.saturating_sub(dl_before) > 6;

    if need_bulk_pull {
        let _ = pull_v3_pages(
            db_path,
            &client,
            token,
            Some(v3_loc),
            None,
            download_bodies,
            if download_bodies && v3_loc == "feed" {
                Some(25)
            } else {
                None
            },
            Some(&cursor_key),
            flags,
            &now_str,
            "offline_bucket",
            Some(norm_bucket),
            &cancel,
            &mut on_progress,
        )
        .await?;
    }

    // Complete 100% of remaining missing bodies in this enabled bucket (NO 30/60 cap for inbox/later/archive!)
    if download_bodies && !cancel.load(Ordering::Relaxed) {
        let missing_ids: Vec<String> = {
            let conn = open_db(db_path)?;
            let sql = if v3_loc == "feed" {
                format!(
                    "SELECT id FROM documents_meta
                     WHERE has_body = 0 AND parent_id IS NULL AND id NOT LIKE 'rw_book_%' AND {loc_sql}
                     ORDER BY last_activity_at DESC LIMIT 120"
                )
            } else {
                format!(
                    "SELECT id FROM documents_meta
                     WHERE has_body = 0 AND parent_id IS NULL AND id NOT LIKE 'rw_book_%' AND {loc_sql}
                     ORDER BY last_activity_at DESC"
                )
            };
            let mut s = conn.prepare(&sql)?;
            let rows = s.query_map([], |r| r.get(0))?;
            rows.filter_map(|r| r.ok()).collect()
        };

        for doc_id in &missing_ids {
            if cancel.load(Ordering::Relaxed) {
                break;
            }
            let _ = fetch_and_cache_single_doc_body_ensured(db_path, &client, token, doc_id).await;
            let (tot_now, dl_now) = {
                let conn = open_db(db_path)?;
                query_bucket_body_counts(&conn, loc_sql)
            };
            on_progress(json!({
                "phase": "offline_bucket",
                "bucket": norm_bucket,
                "fetched": dl_now,
                "total": tot_now.max(dl_now)
            }));
        }
    }

    let conn = open_db(db_path)?;
    crate::db::get_offline_and_sync_status(&conn)
}

/// Bidirectional active-bucket reconciliation (`new` / `shortlist` / `later`) against Readwise Cloud V3:
/// 1. Flushes pending local `outbox_mutations` first so local user actions are NEVER overwritten.
/// 2. Pulls 100% of active `new`, `shortlist`, and `later` metadata (`withHtmlContent=false`), ensuring mobile & desktop have identical active lists.
/// 3. Moves any stale local `new`/`later`/`shortlist` V3 document that was deleted/archived on Readwise Cloud (and has no pending outbox mutation) out of active curated buckets (`trash`), eliminating ghost discrepancies like `This Thing is DIFFERENT.`.
pub async fn reconcile_curated_buckets_with_cloud<F>(
    db_path: &Path,
    client: &Client,
    token: &str,
    cancel: &Arc<AtomicBool>,
    on_progress: &mut F,
) -> Result<(usize, usize)>
where
    F: FnMut(Value),
{
    let _ = flush_outbox_mutations(db_path, client, token).await;

    let mut cloud_active_ids: HashSet<String> = HashSet::new();
    let mut upserted_total = 0usize;

    for loc in ["new", "shortlist", "later"] {
        let mut cursor: Option<String> = None;
        loop {
            if cancel.load(Ordering::Relaxed) {
                return Err(anyhow!("同步已由用户取消"));
            }
            let req_url = build_v3_list_url(Some(loc), None, false, cursor.as_deref())?;
            let data = readwise_get_json(client, token, &req_url, cancel).await?;
            let results = data
                .get("results")
                .and_then(|v| v.as_array())
                .cloned()
                .unwrap_or_default();

            let mut doc_batch = Vec::with_capacity(results.len());
            for item in &results {
                let id = item.get("id").and_then(|v| v.as_str()).unwrap_or("").trim();
                if id.is_empty() {
                    continue;
                }
                let cat = item
                    .get("category")
                    .and_then(|v| v.as_str())
                    .unwrap_or("article");
                if cat == "note" || cat == "highlight" {
                    continue;
                }
                cloud_active_ids.insert(id.to_string());
                let tags = item
                    .get("tags")
                    .map(crate::db::extract_tags_from_value)
                    .unwrap_or_default();
                let item_loc = item
                    .get("location")
                    .and_then(|v| v.as_str())
                    .unwrap_or(loc);
                doc_batch.push(DocumentInput {
                    id: id.to_string(),
                    url: item.get("url").and_then(|v| v.as_str()).map(|s| s.to_string()),
                    source_url: item
                        .get("source_url")
                        .and_then(|v| v.as_str())
                        .map(|s| s.to_string()),
                    title: item
                        .get("title")
                        .and_then(|v| v.as_str())
                        .map(|s| s.to_string()),
                    author: item
                        .get("author")
                        .and_then(|v| v.as_str())
                        .map(|s| s.to_string()),
                    source: item
                        .get("source")
                        .and_then(|v| v.as_str())
                        .map(|s| s.to_string()),
                    category: Some(cat.to_string()),
                    location: Some(item_loc.to_string()),
                    site_name: item
                        .get("site_name")
                        .and_then(|v| v.as_str())
                        .map(|s| s.to_string()),
                    word_count: item.get("word_count").and_then(|v| v.as_i64()),
                    reading_time: item
                        .get("reading_time")
                        .and_then(|v| v.as_str())
                        .map(|s| s.to_string()),
                    created_at: item
                        .get("created_at")
                        .and_then(|v| v.as_str())
                        .map(|s| s.to_string()),
                    updated_at: item
                        .get("updated_at")
                        .and_then(|v| v.as_str())
                        .map(|s| s.to_string()),
                    published_date: item.get("published_date").and_then(|v| {
                        v.as_str()
                            .map(|s| s.to_string())
                            .or_else(|| v.as_i64().map(|n| n.to_string()))
                    }),
                    saved_at: item
                        .get("saved_at")
                        .and_then(|v| v.as_str())
                        .map(|s| s.to_string()),
                    summary: item
                        .get("summary")
                        .and_then(|v| v.as_str())
                        .map(|s| s.to_string()),
                    notes: item
                        .get("notes")
                        .and_then(|v| v.as_str())
                        .map(|s| s.to_string()),
                    image_url: item
                        .get("image_url")
                        .and_then(|v| v.as_str())
                        .map(|s| s.to_string()),
                    parent_id: item
                        .get("parent_id")
                        .and_then(|v| v.as_str())
                        .map(|s| s.to_string()),
                    reading_progress: item.get("reading_progress").and_then(|v| v.as_f64()),
                    html_content: None,
                    blog_markdown: None,
                    tags,
                });
            }

            if !doc_batch.is_empty() {
                let mut conn = open_db(db_path)?;
                upserted_total += upsert_documents_batch(&mut conn, &doc_batch)?;
            }

            on_progress(json!({
                "phase": "reconcile",
                "bucket": loc,
                "fetched": cloud_active_ids.len(),
                "total": cloud_active_ids.len(),
            }));

            cursor = data
                .get("nextPageCursor")
                .and_then(|v| v.as_str())
                .filter(|s| !s.is_empty())
                .map(|s| s.to_string());
            if cursor.is_none() {
                break;
            }
        }
    }

    let mut pruned_ghosts = 0usize;
    if !cancel.load(Ordering::Relaxed) {
        let conn = open_db(db_path)?;
        let local_curated: Vec<String> = {
            let mut stmt = conn.prepare(
                "SELECT id FROM documents_meta
                 WHERE parent_id IS NULL
                   AND location IN ('new', 'later', 'shortlist')
                   AND id NOT LIKE 'rw_book_%'
                   AND id NOT LIKE 'local_%'
                   AND id NOT LIKE 'v2_%'
                   AND id NOT LIKE 'readwise-v2-%'",
            )?;
            let rows = stmt.query_map([], |r| r.get::<_, String>(0))?;
            rows.filter_map(|r| r.ok()).collect()
        };

        for lid in local_curated {
            if cloud_active_ids.contains(&lid) || lid.chars().all(|c| c.is_ascii_digit()) {
                continue;
            }
            let has_pending_outbox: bool = conn
                .query_row(
                    "SELECT 1 FROM outbox_mutations WHERE entity_id = ?1 LIMIT 1",
                    params![lid],
                    |_| Ok(true),
                )
                .unwrap_or(false);
            if has_pending_outbox {
                continue;
            }
            pruned_ghosts += conn.execute(
                "UPDATE documents_meta SET location = 'trash' WHERE id = ?1",
                params![lid],
            )?;
        }

        let epoch_now = Utc::now().timestamp().to_string();
        conn.execute(
            "INSERT OR REPLACE INTO sync_state (key, value) VALUES ('last_curated_reconcile_epoch', ?1)",
            params![epoch_now],
        )?;
        conn.execute(
            "INSERT OR REPLACE INTO sync_state (key, value) VALUES ('curated_reconcile_ver', '2')",
            [],
        )?;
    }

    Ok((upserted_total, pruned_ghosts))
}

/// Automatically checks all enabled Offline Document switches (`Inbox` ON by default),
/// reconciles active curated buckets (`new`/`later`), downloads missing bodies, and backfills any unaligned V2 highlights!
pub async fn ensure_enabled_offline_buckets<F>(
    db_path: &Path,
    is_desktop: bool,
    cancel: Arc<AtomicBool>,
    mut on_progress: F,
) -> Result<Value>
where
    F: FnMut(Value),
{
    let settings = {
        let conn = open_db(db_path)?;
        get_settings(&conn)?
    };
    let Some(token) = settings
        .readwise_token
        .as_deref()
        .map(str::trim)
        .filter(|t| !t.is_empty())
    else {
        let conn = open_db(db_path)?;
        return crate::db::get_offline_and_sync_status(&conn);
    };

    let client = build_http_client()?;

    // 1. Reconcile active curated buckets (`new` / `shortlist` / `later`) so `saved_at` & active IDs match 100%!
    let need_reconcile = {
        let conn = open_db(db_path)?;
        let ver_ok = conn
            .query_row(
                "SELECT value FROM sync_state WHERE key = 'curated_reconcile_ver'",
                [],
                |r| r.get::<_, String>(0),
            )
            .ok()
            .as_deref()
            == Some("2");
        let last_epoch: i64 = conn
            .query_row(
                "SELECT value FROM sync_state WHERE key = 'last_curated_reconcile_epoch'",
                [],
                |r| r.get::<_, String>(0),
            )
            .ok()
            .and_then(|s| s.parse::<i64>().ok())
            .unwrap_or(0);
        !ver_ok || (Utc::now().timestamp() - last_epoch) > 86400
    };
    if need_reconcile && !cancel.load(Ordering::Relaxed) {
        let _ = reconcile_curated_buckets_with_cloud(
            db_path,
            &client,
            token,
            &cancel,
            &mut on_progress,
        )
        .await;
    }

    // 2. Immediately align V2 highlights (`v2_cursor` present OR `v2_full_aligned != '3'`) BEFORE downloading cold HTML bodies
    // so `今日精选` & `探索馆藏` converge across macOS & iOS within seconds!
    if !cancel.load(Ordering::Relaxed) {
        let (has_v2_cursor, v2_aligned) = {
            let conn = open_db(db_path)?;
            let cur = conn
                .query_row("SELECT value FROM sync_state WHERE key = 'v2_cursor'", [], |r| {
                    r.get::<_, String>(0)
                })
                .ok()
                .filter(|s| !s.trim().is_empty())
                .is_some();
            let aligned = conn
                .query_row(
                    "SELECT value FROM sync_state WHERE key = 'v2_full_aligned'",
                    [],
                    |r| r.get::<_, String>(0),
                )
                .ok()
                .as_deref()
                == Some("3");
            (cur, aligned)
        };

        if has_v2_cursor || !v2_aligned {
            let _ = sync_highlights_backfill(db_path, cancel.clone(), &mut on_progress).await?;
        }
    }

    // 3. Complete 100% of offline full-text bodies for enabled buckets
    let flags = if is_desktop && settings.desktop_mirror_all_bodies {
        (true, true, true, false)
    } else {
        (
            settings.offline_inbox,
            settings.offline_later,
            settings.offline_archive,
            settings.offline_feed,
        )
    };

    for (enabled, b_name, loc_sql) in [
        (flags.0, "inbox", "location IN ('new', 'shortlist')"),
        (flags.1, "later", "location = 'later'"),
        (flags.2, "archive", "location = 'archive'"),
        (flags.3, "feed", "location = 'feed'"),
    ] {
        if !enabled || cancel.load(Ordering::Relaxed) {
            continue;
        }
        let (tot, dl) = {
            let conn = open_db(db_path)?;
            query_bucket_body_counts(&conn, loc_sql)
        };
        if tot == 0 || dl < tot {
            let _ = sync_bucket_offline(
                db_path,
                b_name,
                true,
                cancel.clone(),
                &mut on_progress,
            )
            .await?;
        }
    }

    let conn = open_db(db_path)?;
    crate::db::get_offline_and_sync_status(&conn)
}

/// Fast Incremental-First Readwise V3 + V2 Streaming Sync Engine.
/// - Daily Sync (`full_sync == false`): NEVER crawls 20,000+ historical RSS/Archive items!
///   * If `last_v3_sync` exists -> 1~2s `updatedAfter` incremental delta sync!
///   * If `last_v3_sync` is missing -> pulls enabled offline buckets (Inbox by default) + recent active lists,
///     immediately persists `last_v3_sync`, and downloads offline HTML bodies strictly per Offline Switches!
/// - Explicit Full Sync (`full_sync == true`): Checkpointed full backfill across all buckets.
pub async fn run_readwise_sync<F>(
    db_path: &Path,
    full_sync: bool,
    is_desktop: bool,
    cancel: Arc<AtomicBool>,
    mut on_progress: F,
) -> Result<Value>
where
    F: FnMut(Value),
{
    let settings = {
        let conn = open_db(db_path)?;
        get_settings(&conn)?
    };
    let token = settings
        .readwise_token
        .as_deref()
        .ok_or_else(|| anyhow!("请先在设置中配置 Readwise API Token"))?;
    let client = build_http_client()?;

    on_progress(json!({ "phase": "outbox", "fetched": 0, "total": 0 }));
    let _ = flush_outbox_mutations(db_path, &client, token).await;

    let sync_started_at = Utc::now().to_rfc3339();
    let (mut v3_cursor, last_v3_sync, v2_cursor, last_v2_sync) = {
        let conn = open_db(db_path)?;
        let get_state = |k: &str| -> Option<String> {
            conn.query_row("SELECT value FROM sync_state WHERE key = ?1", params![k], |r| {
                r.get(0)
            })
            .ok()
            .filter(|s: &String| !s.is_empty())
        };
        if full_sync {
            let _ = conn.execute("DELETE FROM sync_state WHERE key IN ('v3_cursor', 'v2_cursor')", []);
            (None, None, None, None)
        } else {
            (
                get_state("v3_cursor"),
                get_state("last_v3_sync"),
                get_state("v2_cursor"),
                get_state("last_v2_sync"),
            )
        }
    };

    let offline_flags = if is_desktop && settings.desktop_mirror_all_bodies {
        (true, true, true, false)
    } else {
        (
            settings.offline_inbox,
            settings.offline_later,
            settings.offline_archive,
            settings.offline_feed,
        )
    };
    let any_offline_enabled =
        offline_flags.0 || offline_flags.1 || offline_flags.2 || offline_flags.3;

    // Phase 1: Readwise Reader V3 Documents
    let mut v3_docs_synced = 0usize;
    let mut v3_hl_synced = 0usize;

    if full_sync {
        // Explicit full backfill requested by user in Settings
        let _ = v3_cursor.take();
        let (d, h) = pull_v3_pages(
            db_path,
            &client,
            token,
            None,
            None,
            any_offline_enabled,
            None,
            Some("v3_cursor"),
            offline_flags,
            &sync_started_at,
            "documents",
            None,
            &cancel,
            &mut on_progress,
        )
        .await?;
        v3_docs_synced += d;
        v3_hl_synced += h;
    } else if let Some(ref after) = last_v3_sync {
        // Fast 1~2s Incremental Metadata Delta Sync (`updatedAfter`, `with_html = false` so 100 items/page!)
        let conn = open_db(db_path)?;
        let _ = conn.execute("DELETE FROM sync_state WHERE key = 'v3_cursor'", []);
        drop(conn);

        let (d, h) = pull_v3_pages(
            db_path,
            &client,
            token,
            None,
            Some(after),
            false,
            None,
            None,
            offline_flags,
            &sync_started_at,
            "documents",
            None,
            &cancel,
            &mut on_progress,
        )
        .await?;
        v3_docs_synced += d;
        v3_hl_synced += h;
    } else {
        // First-time / Uninitialized Sync (`last_v3_sync` is None):
        // Clear any leftover `v3_cursor` from an interrupted 10,000-doc crawl and sync ONLY active buckets
        // so it completes in seconds and immediately writes `last_v3_sync`!
        {
            let conn = open_db(db_path)?;
            let _ = conn.execute("DELETE FROM sync_state WHERE key = 'v3_cursor'", []);
        }
        // 1) All Inbox (`new`) items (+ full offline HTML if `offline_inbox` is ON, default true!)
        let (d_in, h_in) = pull_v3_pages(
            db_path,
            &client,
            token,
            Some("new"),
            None,
            offline_flags.0,
            None,
            Some("v3_init_new"),
            offline_flags,
            &sync_started_at,
            "documents",
            Some("inbox"),
            &cancel,
            &mut on_progress,
        )
        .await?;
        v3_docs_synced += d_in;
        v3_hl_synced += h_in;

        // 2) Later (`later`): always pull 100% of `later` metadata (`with_html = offline_flags.1`) so V2 book/article highlights match accurately across devices!
        let (d_lat, h_lat) = pull_v3_pages(
            db_path,
            &client,
            token,
            Some("later"),
            None,
            offline_flags.1,
            None,
            Some("v3_init_later"),
            offline_flags,
            &sync_started_at,
            "documents",
            Some("later"),
            &cancel,
            &mut on_progress,
        )
        .await?;
        v3_docs_synced += d_lat;
        v3_hl_synced += h_lat;

        // 3) Archive (`archive`): full if `offline_archive` ON, else 1 recent page (100 items)
        let (d_arc, h_arc) = pull_v3_pages(
            db_path,
            &client,
            token,
            Some("archive"),
            None,
            offline_flags.2,
            if offline_flags.2 { None } else { Some(1) },
            if offline_flags.2 { Some("v3_init_archive") } else { None },
            offline_flags,
            &sync_started_at,
            "documents",
            Some("archive"),
            &cancel,
            &mut on_progress,
        )
        .await?;
        v3_docs_synced += d_arc;
        v3_hl_synced += h_arc;

        // 4) RSS Feed (`feed`): full if `offline_feed` ON, else 1 recent page (100 items)
        if offline_flags.3 {
            let (d_fd, h_fd) = pull_v3_pages(
                db_path,
                &client,
                token,
                Some("feed"),
                None,
                true,
                None,
                Some("v3_init_feed"),
                offline_flags,
                &sync_started_at,
                "documents",
                Some("feed"),
                &cancel,
                &mut on_progress,
            )
            .await?;
            v3_docs_synced += d_fd;
            v3_hl_synced += h_fd;
        }
    }

    if !cancel.load(Ordering::Relaxed) {
        let should_reconcile = if full_sync {
            true
        } else {
            let conn = open_db(db_path)?;
            let ver_ok = conn
                .query_row(
                    "SELECT value FROM sync_state WHERE key = 'curated_reconcile_ver'",
                    [],
                    |r| r.get::<_, String>(0),
                )
                .ok()
                .as_deref()
                == Some("2");
            let last_epoch: i64 = conn
                .query_row(
                    "SELECT value FROM sync_state WHERE key = 'last_curated_reconcile_epoch'",
                    [],
                    |r| r.get::<_, String>(0),
                )
                .ok()
                .and_then(|s| s.parse::<i64>().ok())
                .unwrap_or(0);
            !ver_ok || (Utc::now().timestamp() - last_epoch) > 86400
        };
        if should_reconcile {
            let _ = reconcile_curated_buckets_with_cloud(
                db_path,
                &client,
                token,
                &cancel,
                &mut on_progress,
            )
            .await;
        }
    }

    {
        let conn = open_db(db_path)?;
        conn.execute(
            "INSERT OR REPLACE INTO sync_state (key, value) VALUES ('last_v3_sync', ?1)",
            params![sync_started_at],
        )?;
        conn.execute("DELETE FROM sync_state WHERE key = 'v3_cursor'", [])?;
    }

    // Phase 2: Immediate 100% Offline Body Completion for Enabled Offline Buckets (Inbox by default!)
    // Runs BEFORE V2 highlight crawl so enabled offline buckets (e.g. 122 Inbox articles) finish in ~3s!
    if any_offline_enabled && !cancel.load(Ordering::Relaxed) {
        let _ = ensure_enabled_offline_buckets(
            db_path,
            is_desktop,
            cancel.clone(),
            &mut on_progress,
        )
        .await?;
    }

    // Phase 3: Readwise V2 Export (Books, Kindle, Podcasts, Tweets & Highlights)
    // Auto-detects if historical V2 highlights still have an unaligned cloud gap (`差 +N`)!
    let effective_v2_after: Option<String> = if full_sync {
        None
    } else {
        let conn = open_db(db_path)?;
        let v2_aligned = conn
            .query_row(
                "SELECT value FROM sync_state WHERE key = 'v2_full_aligned'",
                [],
                |r| r.get::<_, String>(0),
            )
            .ok()
            .as_deref()
            == Some("3");
        if v2_cursor.is_some() || !v2_aligned {
            None
        } else {
            last_v2_sync.clone()
        }
    };

    let v2_hl_synced = run_v2_export_loop(
        db_path,
        &client,
        token,
        effective_v2_after.as_deref(),
        v2_cursor,
        &sync_started_at,
        v3_hl_synced,
        &cancel,
        &mut on_progress,
    )
    .await?;

    {
        let mut conn = open_db(db_path)?;
        conn.execute(
            "INSERT OR REPLACE INTO sync_state (key, value) VALUES ('last_v2_sync', ?1)",
            params![sync_started_at],
        )?;
        conn.execute("DELETE FROM sync_state WHERE key = 'v2_cursor'", [])?;
        if effective_v2_after.is_none() {
            conn.execute(
                "INSERT OR REPLACE INTO sync_state (key, value) VALUES ('v2_full_aligned', '3')",
                [],
            )?;
        }
        if !is_desktop {
            let max_bytes = settings.cold_cache_quota_mb.max(256) * 1024 * 1024;
            let _ = crate::db::evict_cold_bodies_to_quota(&mut conn, max_bytes);
        }
    }

    Ok(json!({
        "documents_synced": v3_docs_synced,
        "highlights_synced": v3_hl_synced + v2_hl_synced,
        "synced_at": sync_started_at
    }))
}

/// Dedicated 1-tap full Readwise V2 Highlights backfill (`补齐划线`) for Settings!
pub async fn sync_highlights_backfill<F>(
    db_path: &Path,
    cancel: Arc<AtomicBool>,
    mut on_progress: F,
) -> Result<Value>
where
    F: FnMut(Value),
{
    let settings = {
        let conn = open_db(db_path)?;
        get_settings(&conn)?
    };
    let token = settings
        .readwise_token
        .as_deref()
        .ok_or_else(|| anyhow!("请先在设置中配置 Readwise API Token"))?;
    let client = build_http_client()?;
    let sync_started_at = Utc::now().to_rfc3339();
    let resume_cursor: Option<String> = {
        let conn = open_db(db_path)?;
        conn.query_row(
            "SELECT value FROM sync_state WHERE key = 'v2_cursor'",
            [],
            |r| r.get::<_, String>(0),
        )
        .ok()
        .filter(|s| !s.is_empty())
    };

    let synced = run_v2_export_loop(
        db_path,
        &client,
        token,
        None,
        resume_cursor,
        &sync_started_at,
        0,
        &cancel,
        &mut on_progress,
    )
    .await?;

    {
        let conn = open_db(db_path)?;
        conn.execute(
            "INSERT OR REPLACE INTO sync_state (key, value) VALUES ('last_v2_sync', ?1)",
            params![sync_started_at],
        )?;
        conn.execute("DELETE FROM sync_state WHERE key = 'v2_cursor'", [])?;
        conn.execute(
            "INSERT OR REPLACE INTO sync_state (key, value) VALUES ('v2_full_aligned', '3')",
            [],
        )?;
    }

    Ok(json!({
        "highlights_synced": synced,
        "synced_at": sync_started_at,
    }))
}

#[allow(clippy::too_many_arguments)]
async fn run_v2_export_loop<F>(
    db_path: &Path,
    client: &Client,
    token: &str,
    updated_after: Option<&str>,
    mut v2_cursor: Option<String>,
    sync_started_at: &str,
    base_hl_count: usize,
    cancel: &Arc<AtomicBool>,
    on_progress: &mut F,
) -> Result<usize>
where
    F: FnMut(Value),
{
    // Preload O(1) lookup maps in ONE single 25ms SQL pass!
    fn norm_url_key(u: &str) -> String {
        u.trim().trim_end_matches('/').to_string()
    }
    fn extract_v3_ulid_from_url(u: &str) -> Option<String> {
        for marker in ["/read/", "/document/"] {
            if let Some(pos) = u.find(marker) {
                let rest = &u[pos + marker.len()..];
                let seg = rest
                    .split(&['/', '?', '#'][..])
                    .next()
                    .unwrap_or("")
                    .trim();
                if seg.len() >= 20 && seg.chars().all(|c| c.is_ascii_alphanumeric()) {
                    return Some(seg.to_string());
                }
            }
        }
        None
    }

    let (existing_doc_ids, url_to_doc_id, mut title_to_doc_id) = {
        let conn = open_db(db_path)?;
        let mut id_set = HashSet::new();
        let mut u_map = HashMap::new();
        let mut t_map = HashMap::new();
        let mut stmt = conn.prepare(
            "SELECT id, url, source_url, title FROM documents_meta
             WHERE parent_id IS NULL AND location != 'trash'
             ORDER BY last_activity_at ASC",
        )?;
        let rows = stmt.query_map([], |r| {
            Ok((
                r.get::<_, String>(0)?,
                r.get::<_, Option<String>>(1)?,
                r.get::<_, Option<String>>(2)?,
                r.get::<_, String>(3)?,
            ))
        })?;
        for r in rows {
            let (id, url, src, title) = r?;
            id_set.insert(id.clone());
            if let Some(u) = url.filter(|s| !s.is_empty()) {
                u_map.insert(norm_url_key(&u), id.clone());
                u_map.insert(u, id.clone());
            }
            if let Some(su) = src.filter(|s| !s.is_empty()) {
                u_map.insert(norm_url_key(&su), id.clone());
                u_map.insert(su, id.clone());
            }
            if !title.is_empty() {
                t_map.insert(title, id);
            }
        }
        (id_set, u_map, t_map)
    };

    let mut v2_hl_synced = 0usize;
    let mut v2_books_fetched = 0usize;
    let mut v2_books_total = 0usize;

    loop {
        if cancel.load(Ordering::Relaxed) {
            return Err(anyhow!("同步已由用户取消"));
        }
        let req_url = build_v2_export_url(updated_after, v2_cursor.as_deref())?;

        let data = readwise_get_json(client, token, &req_url, cancel).await?;
        if v2_books_total == 0 {
            v2_books_total = data.get("count").and_then(|v| v.as_u64()).unwrap_or(0) as usize;
        }
        let books = data
            .get("results")
            .and_then(|v| v.as_array())
            .cloned()
            .unwrap_or_default();
        v2_books_fetched += books.len();

        let mut virtual_books = Vec::new();
        let mut hl_batch = Vec::new();

        for book in &books {
            let Some(hls) = book.get("highlights").and_then(|v| v.as_array()) else {
                continue;
            };
            if hls.is_empty() {
                continue;
            }
            let src_url = book
                .get("source_url")
                .and_then(|v| v.as_str())
                .filter(|s| !s.trim().is_empty());
            let title = book
                .get("title")
                .and_then(|v| v.as_str())
                .unwrap_or("Readwise 书籍摘录");
            let user_book_id = book
                .get("user_book_id")
                .and_then(|v| v.as_i64())
                .unwrap_or(0);

            let rw_url = book
                .get("readwise_url")
                .or_else(|| book.get("unique_url"))
                .and_then(|v| v.as_str())
                .filter(|s| !s.trim().is_empty());

            let doc_id = rw_url
                .and_then(extract_v3_ulid_from_url)
                .filter(|uid| existing_doc_ids.contains(uid))
                .or_else(|| {
                    src_url.and_then(|su| {
                        url_to_doc_id
                            .get(su)
                            .or_else(|| url_to_doc_id.get(&norm_url_key(su)))
                            .cloned()
                    })
                })
                .or_else(|| {
                    rw_url.and_then(|ru| {
                        url_to_doc_id
                            .get(ru)
                            .or_else(|| url_to_doc_id.get(&norm_url_key(ru)))
                            .cloned()
                    })
                })
                .or_else(|| {
                    if !title.trim().is_empty() {
                        title_to_doc_id.get(title).cloned()
                    } else {
                        None
                    }
                })
            .unwrap_or_else(|| {
                let vid = format!("rw_book_{user_book_id}");
                let book_tags = book
                    .get("book_tags")
                    .map(crate::db::extract_tags_from_value)
                    .unwrap_or_default();
                virtual_books.push(DocumentInput {
                    id: vid.clone(),
                    url: src_url.map(|s| s.to_string()),
                    source_url: src_url.map(|s| s.to_string()),
                    title: Some(title.to_string()),
                    author: book
                        .get("author")
                        .and_then(|v| v.as_str())
                        .map(|s| s.to_string()),
                    source: book
                        .get("source")
                        .and_then(|v| v.as_str())
                        .map(|s| s.to_string()),
                    category: Some("book".to_string()),
                    location: Some("archive".to_string()),
                    image_url: book
                        .get("cover_image_url")
                        .and_then(|v| v.as_str())
                        .map(|s| s.to_string()),
                    summary: book
                        .get("summary")
                        .and_then(|v| v.as_str())
                        .map(|s| s.to_string()),
                    tags: book_tags,
                    created_at: Some(sync_started_at.to_string()),
                    updated_at: Some(sync_started_at.to_string()),
                    ..Default::default()
                });
                title_to_doc_id.insert(title.to_string(), vid.clone());
                vid
            });

            for h in hls {
                let rw_int_id = h.get("id").and_then(|v| v.as_i64()).unwrap_or(0);
                let ext_id = h
                    .get("external_id")
                    .and_then(|v| v.as_str())
                    .filter(|s| !s.is_empty());
                let hl_id = ext_id
                    .map(|s| s.to_string())
                    .unwrap_or_else(|| format!("readwise-v2-{rw_int_id}"));
                let tags = h
                    .get("tags")
                    .map(crate::db::extract_tags_from_value)
                    .unwrap_or_default();
                hl_batch.push(HighlightInput {
                    id: hl_id,
                    document_id: doc_id.clone(),
                    text: h
                        .get("text")
                        .and_then(|v| v.as_str())
                        .unwrap_or("")
                        .to_string(),
                    note: h
                        .get("note")
                        .and_then(|v| v.as_str())
                        .unwrap_or("")
                        .to_string(),
                    color: h
                        .get("color")
                        .and_then(|v| v.as_str())
                        .unwrap_or("yellow")
                        .to_string(),
                    location_start: h.get("location").and_then(|v| v.as_i64()),
                    location_end: None,
                    created_at: h
                        .get("highlighted_at")
                        .or_else(|| h.get("created_at"))
                        .and_then(|v| v.as_str())
                        .unwrap_or(sync_started_at)
                        .to_string(),
                    readwise_highlight_id: if rw_int_id > 0 {
                        Some(rw_int_id.to_string())
                    } else {
                        None
                    },
                    tags,
                });
            }
        }

        // Readwise `/api/v2/export/` returns `nextPageCursor` as a JSON INTEGER (`user_book_id`),
        // NOT a string! Support string, signed int, and unsigned int so pagination never stops on Page 1!
        let next_cursor = data
            .get("nextPageCursor")
            .and_then(|v| {
                v.as_str()
                    .map(|s| s.trim().to_string())
                    .or_else(|| v.as_i64().map(|n| n.to_string()))
                    .or_else(|| v.as_u64().map(|n| n.to_string()))
            })
            .filter(|s| !s.is_empty());

        {
            let mut conn = open_db(db_path)?;
            if !virtual_books.is_empty() {
                upsert_documents_batch(&mut conn, &virtual_books)?;
            }
            if !hl_batch.is_empty() {
                let (ins, _) = upsert_highlights_batch(&mut conn, &hl_batch)?;
                v2_hl_synced += ins;
            }
            conn.execute(
                "INSERT OR REPLACE INTO sync_state (key, value) VALUES ('v2_cursor', ?1)",
                params![next_cursor.as_deref().unwrap_or("")],
            )?;
        }

        on_progress(json!({
            "phase": "highlights",
            "fetched": v2_books_fetched,
            "total": v2_books_total.max(v2_books_fetched),
            "highlights": base_hl_count + v2_hl_synced
        }));

        if next_cursor.is_none() {
            break;
        }
        v2_cursor = next_cursor;
    }

    Ok(v2_hl_synced)
}

pub async fn fetch_and_cache_single_doc_body(
    db_path: &Path,
    client: &Client,
    token: &str,
    doc_id: &str,
) -> Result<Option<String>> {
    if doc_id.starts_with("rw_book_") {
        return Ok(None);
    }
    let url = format!("https://readwise.io/api/v3/list/?id={doc_id}&withHtmlContent=true");
    let cancel = AtomicBool::new(false);
    let data = readwise_get_json(client, token, &url, &cancel).await?;
    let item = data
        .get("results")
        .and_then(|v| v.as_array())
        .and_then(|arr| arr.first());

    // Ensure `documents_meta` exists even if opened via iOS Widget deep-link before full sync!
    if let Some(it) = item {
        let mut conn = open_db(db_path)?;
        let exists: bool = conn
            .query_row(
                "SELECT 1 FROM documents_meta WHERE id = ?1",
                params![doc_id],
                |_| Ok(true),
            )
            .unwrap_or(false);
        if !exists {
            let tags = it
                .get("tags")
                .map(crate::db::extract_tags_from_value)
                .unwrap_or_default();
            let _ = upsert_documents_batch(
                &mut conn,
                &[DocumentInput {
                    id: doc_id.to_string(),
                    url: it.get("url").and_then(|v| v.as_str()).map(|s| s.to_string()),
                    source_url: it
                        .get("source_url")
                        .and_then(|v| v.as_str())
                        .map(|s| s.to_string()),
                    title: it.get("title").and_then(|v| v.as_str()).map(|s| s.to_string()),
                    author: it.get("author").and_then(|v| v.as_str()).map(|s| s.to_string()),
                    source: it.get("source").and_then(|v| v.as_str()).map(|s| s.to_string()),
                    category: it.get("category").and_then(|v| v.as_str()).map(|s| s.to_string()),
                    location: it.get("location").and_then(|v| v.as_str()).map(|s| s.to_string()),
                    site_name: it.get("site_name").and_then(|v| v.as_str()).map(|s| s.to_string()),
                    word_count: it.get("word_count").and_then(|v| v.as_i64()),
                    reading_time: it
                        .get("reading_time")
                        .and_then(|v| v.as_str())
                        .map(|s| s.to_string()),
                    created_at: it.get("created_at").and_then(|v| v.as_str()).map(|s| s.to_string()),
                    updated_at: it.get("updated_at").and_then(|v| v.as_str()).map(|s| s.to_string()),
                    published_date: it
                        .get("published_date")
                        .and_then(|v| {
                            v.as_str()
                                .map(|s| s.to_string())
                                .or_else(|| v.as_i64().map(|n| n.to_string()))
                        }),
                    saved_at: it.get("saved_at").and_then(|v| v.as_str()).map(|s| s.to_string()),
                    summary: it.get("summary").and_then(|v| v.as_str()).map(|s| s.to_string()),
                    notes: it.get("notes").and_then(|v| v.as_str()).map(|s| s.to_string()),
                    image_url: it.get("image_url").and_then(|v| v.as_str()).map(|s| s.to_string()),
                    parent_id: it.get("parent_id").and_then(|v| v.as_str()).map(|s| s.to_string()),
                    reading_progress: it.get("reading_progress").and_then(|v| v.as_f64()),
                    html_content: None,
                    blog_markdown: None,
                    tags,
                }],
            );
        }
    }

    let mut html = item
        .and_then(|i| i.get("html_content").or_else(|| i.get("content")))
        .and_then(|v| v.as_str())
        .map(|s| s.to_string());

    // Fallback: direct web scrape if Readwise hasn't parsed HTML yet
    if html.as_deref().map(|s| s.trim().len() < 40).unwrap_or(true) {
        let src_url = {
            let conn = open_db(db_path)?;
            conn.query_row(
                "SELECT COALESCE(source_url, url) FROM documents_meta WHERE id = ?1",
                params![doc_id],
                |r| r.get::<_, Option<String>>(0),
            )
            .ok()
            .flatten()
        };
        if let Some(u) = src_url.filter(|u| u.starts_with("http")) {
            if let Ok(resp) = client.get(&u).send().await {
                if resp.status().is_success() {
                    if let Ok(raw_page) = resp.text().await {
                        let sanitized = crate::html_ast::sanitize_article_html(&raw_page);
                        if sanitized.len() >= 40 {
                            html = Some(sanitized);
                        }
                    }
                }
            }
        }
    }

    if let Some(ref h) = html.as_ref().filter(|s| !s.trim().is_empty()) {
        let conn = open_db(db_path)?;
        save_cold_asset(&conn, doc_id, Some(h), None, None)?;
    }
    Ok(html)
}

/// Fetch Readwise Official Daily Review (`GET /api/v2/review/`) — correctly parses `highlights` array!
pub async fn fetch_official_daily_review(client: &Client, token: &str) -> Result<Vec<Highlight>> {
    let cancel = AtomicBool::new(false);
    let data = readwise_get_json(
        client,
        token,
        "https://readwise.io/api/v2/review/",
        &cancel,
    )
    .await?;

    let arr = data
        .get("highlights")
        .or_else(|| data.get("review_items"))
        .or_else(|| data.get("results"))
        .and_then(|v| v.as_array())
        .cloned()
        .unwrap_or_default();

    let now = Utc::now().to_rfc3339();
    let mut out = Vec::with_capacity(arr.len());
    for item in arr {
        let id = item
            .get("id")
            .map(|v| {
                v.as_i64()
                    .map(|n| n.to_string())
                    .or_else(|| v.as_str().map(|s| s.to_string()))
                    .unwrap_or_default()
            })
            .unwrap_or_default();
        let text = item
            .get("text")
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .to_string();
        if text.trim().is_empty() {
            continue;
        }
        out.push(Highlight {
            id: id.clone(),
            document_id: String::new(),
            text,
            note: item
                .get("note")
                .and_then(|v| v.as_str())
                .unwrap_or("")
                .to_string(),
            color: item
                .get("color")
                .and_then(|v| v.as_str())
                .unwrap_or("yellow")
                .to_string(),
            location_start: item.get("location").and_then(|v| v.as_i64()),
            location_end: None,
            created_at: item
                .get("highlighted_at")
                .and_then(|v| v.as_str())
                .unwrap_or(&now)
                .to_string(),
            updated_at: now.clone(),
            readwise_highlight_id: Some(id),
            tags: item
                .get("tags")
                .map(crate::db::extract_tags_from_value)
                .unwrap_or_default(),
            document_title: item
                .get("title")
                .or_else(|| item.get("book_title"))
                .and_then(|v| v.as_str())
                .map(|s| s.to_string()),
            document_author: item
                .get("author")
                .or_else(|| item.get("book_author"))
                .and_then(|v| v.as_str())
                .map(|s| s.to_string()),
            source_url: item
                .get("source_url")
                .or_else(|| item.get("url"))
                .and_then(|v| v.as_str())
                .map(|s| s.to_string()),
            category: Some("article".to_string()),
            fsrs_stability: 0.0,
            fsrs_difficulty: 5.0,
            fsrs_due_at: None,
            fsrs_reps: 0,
            fsrs_lapses: 0,
            fsrs_state: 0,
        });
    }
    Ok(out)
}

// ============================================================================
// Streaming OpenAI / DeepSeek / Compatible LLM Client
// - Byte-safe UTF-8 SSE line buffering (zero split multi-byte CJK corruption)
// - `Accept: text/event-stream` + `Accept-Encoding: identity` (prevents proxy gzip/chunked decode failures)
// - Live `<think>` / `reasoning_content` handling for DeepSeek-R1 & reasoning models
// - Automatic fallback to `"stream": false` if an upstream gateway/proxy mangles SSE chunks
// ============================================================================

pub fn resolve_chat_completions_endpoint(base_url: &str) -> String {
    let trimmed = base_url.trim().trim_end_matches('/');
    if trimmed.is_empty() {
        return "https://api.openai.com/v1/chat/completions".to_string();
    }
    if trimmed.ends_with("/chat/completions") {
        return trimmed.to_string();
    }
    if let Ok(parsed) = url::Url::parse(trimmed) {
        let path = parsed.path().trim_matches('/');
        if path.is_empty() {
            return format!("{trimmed}/v1/chat/completions");
        }
    }
    format!("{trimmed}/chat/completions")
}

pub fn resolve_models_endpoint(base_url: &str) -> String {
    let trimmed = base_url.trim().trim_end_matches('/');
    if trimmed.is_empty() {
        return "https://api.openai.com/v1/models".to_string();
    }
    for suffix in ["/chat/completions", "/completions", "/responses"] {
        if let Some(prefix) = trimmed.strip_suffix(suffix) {
            return format!("{}/models", prefix.trim_end_matches('/'));
        }
    }
    if trimmed.ends_with("/models") {
        return trimmed.to_string();
    }
    if let Ok(parsed) = url::Url::parse(trimmed) {
        let path = parsed.path().trim_matches('/');
        if path.is_empty() {
            return format!("{trimmed}/v1/models");
        }
    }
    format!("{trimmed}/models")
}

pub fn model_cache_key(base_url: &str) -> String {
    format!(
        "ai_models_cache::{}",
        resolve_models_endpoint(base_url).to_lowercase()
    )
}

pub fn read_cached_ai_models(conn: &Connection, base_url: &str) -> Result<Value> {
    let key = model_cache_key(base_url);
    let endpoint = resolve_models_endpoint(base_url);
    let raw: Option<String> = conn
        .query_row(
            "SELECT value FROM sync_state WHERE key = ?1",
            params![key],
            |r| r.get(0),
        )
        .ok();
    if let Some(s) = raw {
        if let Ok(mut val) = serde_json::from_str::<Value>(&s) {
            if let Some(obj) = val.as_object_mut() {
                obj.insert("cached".to_string(), Value::Bool(true));
            }
            return Ok(val);
        }
    }
    Ok(json!({
        "ok": true,
        "cached": true,
        "endpoint": endpoint,
        "models": [],
    }))
}

pub fn parse_models_response_json(val: &Value) -> Vec<Value> {
    let items_opt = val
        .get("data")
        .and_then(|v| v.as_array())
        .or_else(|| val.get("models").and_then(|v| v.as_array()))
        .or_else(|| val.as_array());

    let Some(items) = items_opt else {
        return Vec::new();
    };

    let mut seen = HashSet::new();
    let mut out = Vec::with_capacity(items.len());

    for item in items {
        if let Some(s) = item.as_str() {
            let id = s.trim();
            if !id.is_empty() && seen.insert(id.to_string()) {
                out.push(json!({
                    "id": id,
                }));
            }
            continue;
        }
        let Some(obj) = item.as_object() else {
            continue;
        };
        let raw_id = obj
            .get("id")
            .and_then(|v| v.as_str())
            .or_else(|| obj.get("model").and_then(|v| v.as_str()))
            .or_else(|| {
                obj.get("name")
                    .and_then(|v| v.as_str())
                    .map(|n| n.strip_prefix("models/").unwrap_or(n))
            })
            .unwrap_or("")
            .trim();
        if raw_id.is_empty() || !seen.insert(raw_id.to_string()) {
            continue;
        }
        let owned_by = obj
            .get("owned_by")
            .and_then(|v| v.as_str())
            .map(|s| s.trim())
            .filter(|s| !s.is_empty());
        let display_name = obj
            .get("display_name")
            .or_else(|| obj.get("displayName"))
            .or_else(|| {
                obj.get("name")
                    .filter(|v| !v.as_str().unwrap_or("").starts_with("models/"))
            })
            .and_then(|v| v.as_str())
            .map(|s| s.trim())
            .filter(|s| !s.is_empty() && *s != raw_id);

        let mut entry = serde_json::Map::new();
        entry.insert("id".to_string(), Value::String(raw_id.to_string()));
        if let Some(owner) = owned_by {
            entry.insert("owned_by".to_string(), Value::String(owner.to_string()));
        }
        if let Some(disp) = display_name {
            entry.insert("display_name".to_string(), Value::String(disp.to_string()));
        }
        out.push(Value::Object(entry));
    }

    out
}

/// Enumerate available models from any OpenAI-compatible `GET /models` endpoint and persist cache locally.
pub async fn list_ai_models(
    client: &Client,
    db_path: &Path,
    base_url: &str,
    api_key: &str,
) -> Result<Value> {
    let clean_key = api_key.trim();
    let primary_endpoint = resolve_models_endpoint(base_url);
    let started = std::time::Instant::now();

    let send_get = |url: String| {
        let mut req = client
            .get(&url)
            .header("Accept", "application/json")
            .header("Accept-Encoding", "identity");
        if !clean_key.is_empty() && !clean_key.contains('•') {
            req = req.header("Authorization", format!("Bearer {clean_key}"));
        }
        req
    };

    let mut used_endpoint = primary_endpoint.clone();
    let mut resp = send_get(primary_endpoint.clone())
        .send()
        .await
        .map_err(|e| anyhow!("请求模型列表失败 ({primary_endpoint})：{e:#}"))?;

    // Fallback for custom gateway subpaths where `/subpath/models` 404s -> try `/subpath/v1/models`
    if resp.status().as_u16() == 404 && !primary_endpoint.ends_with("/v1/models") {
        if let Some(prefix) = primary_endpoint.strip_suffix("/models") {
            let alt = format!("{}/v1/models", prefix.trim_end_matches('/'));
            if let Ok(alt_resp) = send_get(alt.clone()).send().await {
                if alt_resp.status().is_success() {
                    used_endpoint = alt;
                    resp = alt_resp;
                }
            }
        }
    }

    let status = resp.status();
    if !status.is_success() {
        let body_txt = resp.text().await.unwrap_or_default();
        if (status.as_u16() == 401 || status.as_u16() == 403)
            && (clean_key.is_empty() || clean_key.contains('•'))
        {
            return Err(anyhow!("请先填写有效的 AI API Key 后自动拉取模型列表"));
        }
        let snippet: String = body_txt.chars().take(160).collect();
        return Err(anyhow!(
            "端点未返回模型列表 (HTTP {status} · {used_endpoint}){}",
            if snippet.trim().is_empty() {
                String::new()
            } else {
                format!("：{snippet}")
            }
        ));
    }

    let raw_bytes = resp
        .bytes()
        .await
        .map_err(|e| anyhow!("读取模型列表响应失败：{e:#}"))?;
    let parsed: Value = serde_json::from_slice(&raw_bytes)
        .map_err(|e| anyhow!("解析模型列表 JSON 失败 ({used_endpoint})：{e}"))?;
    let models = parse_models_response_json(&parsed);
    let latency_ms = started.elapsed().as_millis() as u64;
    let fetched_at = Utc::now().to_rfc3339();

    let payload = json!({
        "ok": true,
        "cached": false,
        "endpoint": used_endpoint,
        "latency_ms": latency_ms,
        "fetched_at": fetched_at,
        "models": models,
    });

    // Best-effort local SQLite cache (`sync_state`) so reopening Settings is instant
    if !models.is_empty() {
        if let Ok(conn) = open_db(db_path) {
            let _ = conn.execute_batch("PRAGMA busy_timeout = 180;");
            let cache_key = model_cache_key(base_url);
            if let Ok(serialized) = serde_json::to_string(&payload) {
                let _ = conn.execute(
                    "INSERT OR REPLACE INTO sync_state (key, value) VALUES (?1, ?2)",
                    params![cache_key, serialized],
                );
            }
        }
    }

    Ok(payload)
}

fn build_chat_request_body(
    model: &str,
    messages: &[Value],
    max_tokens: u32,
    stream: bool,
) -> Value {
    let m_low = model.trim().to_lowercase();
    let uses_completion_tokens = m_low.starts_with("o1")
        || m_low.starts_with("o3")
        || m_low.starts_with("o4")
        || m_low.starts_with("gpt-5");
    if uses_completion_tokens {
        json!({
            "model": model.trim(),
            "messages": messages,
            "stream": stream,
            "max_completion_tokens": max_tokens,
        })
    } else {
        json!({
            "model": model.trim(),
            "messages": messages,
            "stream": stream,
            "max_tokens": max_tokens,
            "temperature": 0.4,
        })
    }
}

fn handle_sse_line<F>(
    line: &str,
    raw_acc: &mut String,
    saw_finish_reason: &mut bool,
    emitted_thinking_placeholder: &mut bool,
    on_chunk: &mut F,
) -> Result<bool>
where
    F: FnMut(&str),
{
    let trimmed = line.trim();
    if trimmed.is_empty() || trimmed.starts_with(':') {
        return Ok(false);
    }
    if !trimmed.starts_with("data:") {
        return Ok(false);
    }
    let data_part = trimmed.trim_start_matches("data:").trim();
    if data_part == "[DONE]" {
        return Ok(true);
    }
    if let Ok(v) = serde_json::from_str::<Value>(data_part) {
        if let Some(err_obj) = v.get("error") {
            let msg = err_obj
                .get("message")
                .and_then(|m| m.as_str())
                .unwrap_or("流式响应返回异常");
            return Err(anyhow!("AI 流式响应中断：{msg}"));
        }
        if let Some(choice0) = v
            .get("choices")
            .and_then(|c| c.as_array())
            .and_then(|a| a.first())
        {
            if choice0
                .get("finish_reason")
                .and_then(|f| f.as_str())
                .is_some()
            {
                *saw_finish_reason = true;
            }
            if let Some(delta_obj) = choice0.get("delta") {
                if let Some(delta_txt) =
                    delta_obj.get("content").and_then(extract_content_text)
                {
                    if !delta_txt.is_empty() {
                        raw_acc.push_str(&delta_txt);
                        let visible = strip_llm_think_blocks(raw_acc);
                        if !visible.is_empty() {
                            on_chunk(&visible);
                        }
                    }
                } else if raw_acc.is_empty()
                    && !*emitted_thinking_placeholder
                    && delta_obj
                        .get("reasoning_content")
                        .and_then(|r| r.as_str())
                        .map(|s| !s.is_empty())
                        .unwrap_or(false)
                {
                    *emitted_thinking_placeholder = true;
                    on_chunk("💭 正在深度思考与推演中...");
                }
            } else if let Some(msg_txt) = choice0
                .get("message")
                .and_then(|m| m.get("content"))
                .and_then(extract_content_text)
            {
                raw_acc.push_str(&msg_txt);
                let visible = strip_llm_think_blocks(raw_acc);
                if !visible.is_empty() {
                    on_chunk(&visible);
                }
            }
        }
    }
    Ok(false)
}

fn extract_content_text(val: &Value) -> Option<String> {
    if let Some(s) = val.as_str() {
        return Some(s.to_string());
    }
    if let Some(arr) = val.as_array() {
        let mut buf = String::new();
        for item in arr {
            if let Some(t) = item.get("text").and_then(|v| v.as_str()) {
                buf.push_str(t);
            }
        }
        if !buf.is_empty() {
            return Some(buf);
        }
    }
    None
}

async fn non_stream_openai_completion(
    client: &Client,
    endpoint: &str,
    api_key: &str,
    model: &str,
    messages: &[Value],
    max_tokens: u32,
) -> Result<String> {
    let body = build_chat_request_body(model, messages, max_tokens, false);
    let resp = client
        .post(endpoint)
        .header("Authorization", format!("Bearer {}", api_key.trim()))
        .header("Content-Type", "application/json")
        .json(&body)
        .send()
        .await
        .map_err(|e| anyhow!("连接 AI 服务失败 ({endpoint})：{e:#}"))?;

    if !resp.status().is_success() {
        let code = resp.status();
        let err_body = resp.text().await.unwrap_or_default();
        return Err(anyhow!("AI 接口返回错误 ({code})：{err_body}"));
    }

    let raw_bytes = resp
        .bytes()
        .await
        .map_err(|e| anyhow!("读取 AI 响应内容失败：{e:#}"))?;
    let v: Value = serde_json::from_slice(&raw_bytes).map_err(|e| {
        let preview = String::from_utf8_lossy(&raw_bytes)
            .chars()
            .take(240)
            .collect::<String>();
        anyhow!("解析 AI JSON 响应失败 ({e})，返回片段：{preview}")
    })?;

    if let Some(err_msg) = v
        .get("error")
        .and_then(|e| e.get("message").or(Some(e)))
        .map(|m| m.to_string())
    {
        return Err(anyhow!("AI 服务端报错：{err_msg}"));
    }

    let content = v
        .get("choices")
        .and_then(|c| c.as_array())
        .and_then(|a| a.first())
        .and_then(|c0| c0.get("message").or_else(|| c0.get("delta")))
        .and_then(|m| m.get("content"))
        .and_then(extract_content_text)
        .unwrap_or_default();

    let clean = strip_llm_think_blocks(&content);
    if clean.is_empty() {
        return Err(anyhow!("AI 未返回有效文本内容"));
    }
    Ok(clean)
}

pub async fn stream_openai_completion<F>(
    client: &Client,
    base_url: &str,
    api_key: &str,
    model: &str,
    messages: Vec<Value>,
    max_tokens: u32,
    cancel: Arc<AtomicBool>,
    mut on_chunk: F,
) -> Result<String>
where
    F: FnMut(&str),
{
    let clean_key = api_key.trim();
    if clean_key.is_empty() || clean_key.contains('•') {
        return Err(anyhow!("请先在系统设置中填写有效的 AI API Key"));
    }
    let endpoint = resolve_chat_completions_endpoint(base_url);
    let req_body = build_chat_request_body(model, &messages, max_tokens, true);

    let resp = match client
        .post(&endpoint)
        .header("Authorization", format!("Bearer {clean_key}"))
        .header("Content-Type", "application/json")
        .header("Accept", "text/event-stream")
        .header("Accept-Encoding", "identity")
        .json(&req_body)
        .send()
        .await
    {
        Ok(r) => r,
        Err(e) => {
            return Err(anyhow!("连接 AI 服务失败 ({endpoint})：{e:#}"));
        }
    };

    if !resp.status().is_success() {
        let code = resp.status();
        let err_body = resp.text().await.unwrap_or_default();
        // If model rejected `stream: true` specifically, try non-streaming fallback automatically
        if code.as_u16() == 400 && err_body.to_lowercase().contains("stream") {
            let fallback = non_stream_openai_completion(
                client,
                &endpoint,
                clean_key,
                model,
                &messages,
                max_tokens,
            )
            .await?;
            on_chunk(&fallback);
            return Ok(fallback);
        }
        return Err(anyhow!("AI 接口返回错误 ({code})：{err_body}"));
    }

    let mut raw_acc = String::new();
    let mut byte_buf: Vec<u8> = Vec::with_capacity(4096);
    let mut full_raw_bytes: Vec<u8> = Vec::with_capacity(4096);
    let mut saw_finish_reason = false;
    let mut emitted_thinking_placeholder = false;
    let mut resp = resp;

    loop {
        match resp.chunk().await {
            Ok(Some(chunk)) => {
                if cancel.load(Ordering::Relaxed) {
                    return Err(anyhow!("AI 生成已取消"));
                }
                byte_buf.extend_from_slice(&chunk);
                if full_raw_bytes.len() < 262_144 {
                    full_raw_bytes.extend_from_slice(&chunk);
                }
                while let Some(nl_pos) = byte_buf.iter().position(|&b| b == b'\n') {
                    let line_bytes: Vec<u8> = byte_buf.drain(..=nl_pos).collect();
                    let line_str = String::from_utf8_lossy(&line_bytes);
                    if handle_sse_line(
                        &line_str,
                        &mut raw_acc,
                        &mut saw_finish_reason,
                        &mut emitted_thinking_placeholder,
                        &mut on_chunk,
                    )? {
                        let final_clean = strip_llm_think_blocks(&raw_acc);
                        if !final_clean.is_empty() {
                            return Ok(final_clean);
                        }
                    }
                }
            }
            Ok(None) => {
                // Flush any trailing line without newline
                if !byte_buf.is_empty() {
                    let tail = String::from_utf8_lossy(&byte_buf).to_string();
                    byte_buf.clear();
                    let _ = handle_sse_line(
                        &tail,
                        &mut raw_acc,
                        &mut saw_finish_reason,
                        &mut emitted_thinking_placeholder,
                        &mut on_chunk,
                    )?;
                }
                break;
            }
            Err(stream_err) => {
                if cancel.load(Ordering::Relaxed) {
                    return Err(anyhow!("AI 生成已取消"));
                }
                // Case A: Proxy closed TCP stream abruptly right after finishing content!
                let partial_clean = strip_llm_think_blocks(&raw_acc);
                if !partial_clean.is_empty()
                    && (saw_finish_reason || partial_clean.chars().count() >= 32)
                {
                    return Ok(partial_clean);
                }
                // Case B: Upstream gateway/proxy broke SSE chunked transfer before delivering content -> seamlessly fallback to non-streaming!
                if partial_clean.is_empty() {
                    if let Ok(fallback) = non_stream_openai_completion(
                        client,
                        &endpoint,
                        clean_key,
                        model,
                        &messages,
                        max_tokens,
                    )
                    .await
                    {
                        on_chunk(&fallback);
                        return Ok(fallback);
                    }
                }
                return Err(anyhow!(
                    "流式读取中断 ({endpoint})：{stream_err:#}"
                ));
            }
        }
    }

    // Also handle gateways that ignored `stream: true` and returned a single plain JSON object
    if raw_acc.trim().is_empty() && !full_raw_bytes.is_empty() {
        if let Ok(v) = serde_json::from_slice::<Value>(&full_raw_bytes) {
            if let Some(txt) = v
                .get("choices")
                .and_then(|c| c.as_array())
                .and_then(|a| a.first())
                .and_then(|c0| c0.get("message"))
                .and_then(|m| m.get("content"))
                .and_then(extract_content_text)
            {
                let clean = strip_llm_think_blocks(&txt);
                if !clean.is_empty() {
                    on_chunk(&clean);
                    return Ok(clean);
                }
            }
        }
    }

    let final_clean = strip_llm_think_blocks(&raw_acc);
    if final_clean.is_empty() {
        let fallback = non_stream_openai_completion(
            client,
            &endpoint,
            clean_key,
            model,
            &messages,
            max_tokens,
        )
        .await?;
        on_chunk(&fallback);
        return Ok(fallback);
    }
    Ok(final_clean)
}

/// Diagnostic probe for Settings "测试 AI 模型连接" button.
pub async fn test_ai_connection(
    client: &Client,
    base_url: &str,
    api_key: &str,
    model: &str,
) -> Result<Value> {
    let started = std::time::Instant::now();
    let endpoint = resolve_chat_completions_endpoint(base_url);
    let cancel = Arc::new(AtomicBool::new(false));
    let mut first_token_ms: Option<u64> = None;

    let reply = stream_openai_completion(
        client,
        base_url,
        api_key,
        model,
        vec![json!({
            "role": "user",
            "content": "这是一次连通性自检，请仅用一句话简短回复：连接正常。"
        })],
        64,
        cancel,
        |_| {
            if first_token_ms.is_none() {
                first_token_ms = Some(started.elapsed().as_millis() as u64);
            }
        },
    )
    .await?;

    let total_ms = started.elapsed().as_millis() as u64;
    Ok(json!({
        "ok": true,
        "endpoint": endpoint,
        "model": model.trim(),
        "first_token_ms": first_token_ms.unwrap_or(total_ms),
        "total_ms": total_ms,
        "reply": reply.chars().take(120).collect::<String>(),
    }))
}

/// Diagnostic probe for Settings "验证 Readwise Token" button (`GET /api/v2/auth/` -> 204 No Content).
pub async fn test_readwise_token(client: &Client, token: &str) -> Result<Value> {
    let clean = token.trim();
    if clean.is_empty() || clean.contains('•') {
        return Err(anyhow!("请先填写 Readwise Access Token"));
    }
    let started = std::time::Instant::now();
    let resp = client
        .get("https://readwise.io/api/v2/auth/")
        .header("Authorization", format!("Token {clean}"))
        .send()
        .await
        .map_err(|e| anyhow!("连接 Readwise 失败：{e:#}"))?;
    let latency_ms = started.elapsed().as_millis() as u64;
    if resp.status().as_u16() == 204 || resp.status().is_success() {
        Ok(json!({
            "ok": true,
            "latency_ms": latency_ms,
        }))
    } else {
        let code = resp.status();
        let txt = resp.text().await.unwrap_or_default();
        Err(anyhow!("Readwise Token 无效 ({code})：{txt}"))
    }
}

// ============================================================================
// Unified SRT / JSON / Bracketed Timestamp Subtitle Parser
// (Fixes 2-line pure-English SRT misdetection & duplicate timestamp crash!)
// ============================================================================

pub fn parse_srt_or_json_subtitles(raw: &str) -> Vec<SubtitleSegment> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return Vec::new();
    }

    // 1. Try valid JSON array (NOT `[0:05] ...` bracketed text!)
    if trimmed.starts_with('[') && (trimmed.starts_with("[{") || trimmed.starts_with("[\n")) {
        if let Ok(arr) = serde_json::from_str::<Vec<Value>>(trimmed) {
            let mut segs = Vec::with_capacity(arr.len());
            for (idx, item) in arr.iter().enumerate() {
                let start = item
                    .get("start_sec")
                    .or_else(|| item.get("start"))
                    .or_else(|| item.get("startTime"))
                    .and_then(|v| v.as_f64())
                    .unwrap_or(idx as f64 * 3.0);
                let dur = item.get("duration").and_then(|v| v.as_f64());
                let end = item
                    .get("end_sec")
                    .or_else(|| item.get("end"))
                    .or_else(|| item.get("endTime"))
                    .and_then(|v| v.as_f64())
                    .or_else(|| dur.map(|d| start + d))
                    .unwrap_or(start + 3.5);
                let en = item
                    .get("en")
                    .or_else(|| item.get("original"))
                    .or_else(|| item.get("text"))
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .trim()
                    .to_string();
                let zh = item
                    .get("zh")
                    .or_else(|| item.get("translation"))
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .trim()
                    .to_string();
                if !en.is_empty() || !zh.is_empty() {
                    segs.push(SubtitleSegment {
                        id: format!("seg_{idx}_{}", (start * 1000.0) as i64),
                        index: idx,
                        start_sec: start,
                        end_sec: end.max(start + 0.3),
                        en,
                        zh,
                    });
                }
            }
            if !segs.is_empty() {
                return segs;
            }
        }
    }

    // 2. Standard SRT format (`00:00:01,000 --> 00:00:04,000`)
    if trimmed.contains("-->") {
        let mut out = Vec::new();
        let blocks: Vec<&str> = Regex::new(r"\r?\n\s*\r?\n")
            .unwrap()
            .split(trimmed)
            .collect();
        for (idx, block) in blocks.into_iter().enumerate() {
            let lines: Vec<&str> = block.lines().map(|l| l.trim()).filter(|l| !l.is_empty()).collect();
            if lines.is_empty() {
                continue;
            }
            let Some((t_line_idx, cap)) = lines
                .iter()
                .enumerate()
                .find_map(|(li, l)| SRT_TIME_RE.captures(l).map(|c| (li, c)))
            else {
                continue;
            };
            let parse_t = |h: &str, m: &str, s: &str, ms: &str| -> f64 {
                let hh: f64 = h.parse().unwrap_or(0.0);
                let mm: f64 = m.parse().unwrap_or(0.0);
                let ss: f64 = s.parse().unwrap_or(0.0);
                let mms: f64 = match ms.len() {
                    1 => ms.parse::<f64>().unwrap_or(0.0) * 100.0,
                    2 => ms.parse::<f64>().unwrap_or(0.0) * 10.0,
                    _ => ms.parse::<f64>().unwrap_or(0.0),
                };
                hh * 3600.0 + mm * 60.0 + ss + mms / 1000.0
            };
            let start_sec = parse_t(&cap["sh"], &cap["sm"], &cap["ss"], &cap["sms"]);
            let end_sec = parse_t(&cap["eh"], &cap["em"], &cap["es"], &cap["ems"]);

            let text_lines = &lines[t_line_idx + 1..];
            if text_lines.is_empty() {
                continue;
            }

            // Smart CJK vs English detection (fixes 2-line pure-English wrap bug!)
            let mut zh_parts = Vec::new();
            let mut en_parts = Vec::new();
            for tl in text_lines {
                if CJK_RE.is_match(tl) {
                    zh_parts.push(*tl);
                } else {
                    en_parts.push(*tl);
                }
            }
            let idx_num = out.len();
            out.push(SubtitleSegment {
                id: format!("seg_{idx_num}_{idx}"),
                index: idx_num,
                start_sec,
                end_sec: end_sec.max(start_sec + 0.3),
                en: en_parts.join(" "),
                zh: zh_parts.join(" "),
            });
        }
        return out;
    }

    // 3. Bracketed `[m:ss] text` format
    let mut out = Vec::new();
    for (idx, line) in trimmed.lines().enumerate() {
        if let Some(cap) = BRACKET_TIME_RE.captures(line.trim()) {
            let m: f64 = cap["m"].parse().unwrap_or(0.0);
            let s: f64 = cap["s"].parse().unwrap_or(0.0);
            let start = m * 60.0 + s;
            let txt = cap["txt"].trim();
            let (en, zh) = if CJK_RE.is_match(txt) {
                (String::new(), txt.to_string())
            } else {
                (txt.to_string(), String::new())
            };
            let idx_num = out.len();
            out.push(SubtitleSegment {
                id: format!("seg_{idx_num}_{idx}"),
                index: idx_num,
                start_sec: start,
                end_sec: start + 4.0,
                en,
                zh,
            });
        }
    }
    let _ = parse_tags_flexible;
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_resolve_models_endpoint_variants() {
        assert_eq!(
            resolve_models_endpoint("https://tokenwell.net/v1"),
            "https://tokenwell.net/v1/models"
        );
        assert_eq!(
            resolve_models_endpoint("https://tokenwell.net/v1/"),
            "https://tokenwell.net/v1/models"
        );
        assert_eq!(
            resolve_models_endpoint("https://tokenwell.net"),
            "https://tokenwell.net/v1/models"
        );
        assert_eq!(
            resolve_models_endpoint("https://openrouter.ai/api/v1/chat/completions"),
            "https://openrouter.ai/api/v1/models"
        );
        assert_eq!(
            resolve_models_endpoint("https://openrouter.ai/api/v1"),
            "https://openrouter.ai/api/v1/models"
        );
        assert_eq!(
            resolve_models_endpoint("https://example.com/v1/models"),
            "https://example.com/v1/models"
        );
    }

    #[test]
    fn test_parse_models_response_formats() {
        let openai_style = json!({
            "object": "list",
            "data": [
                { "id": "deepseek-v4-flash", "owned_by": "deepseek" },
                { "id": "gpt-4o-mini", "owned_by": "openai", "name": "GPT-4o Mini" },
                { "id": "deepseek-v4-flash", "owned_by": "duplicate" }
            ]
        });
        let parsed = parse_models_response_json(&openai_style);
        assert_eq!(parsed.len(), 2);
        assert_eq!(parsed[0]["id"], "deepseek-v4-flash");
        assert_eq!(parsed[1]["display_name"], "GPT-4o Mini");

        let gemini_style = json!({
            "models": [
                { "name": "models/gemini-2.5-pro", "displayName": "Gemini 2.5 Pro" }
            ]
        });
        let parsed_gem = parse_models_response_json(&gemini_style);
        assert_eq!(parsed_gem.len(), 1);
        assert_eq!(parsed_gem[0]["id"], "gemini-2.5-pro");
        assert_eq!(parsed_gem[0]["display_name"], "Gemini 2.5 Pro");
    }

    #[test]
    fn test_v3_and_v2_pagination_preserve_filters_across_cursors() {
        let v3_page2 = build_v3_list_url(
            Some("new"),
            Some("2026-11-30T06:34:13Z"),
            true,
            Some("cursor_page_2"),
        )
        .unwrap();
        assert!(v3_page2.contains("location=new"));
        assert!(v3_page2.contains("updatedAfter=2026-11-30T06%3A34%3A13Z"));
        assert!(v3_page2.contains("withHtmlContent=true"));
        assert!(v3_page2.contains("pageCursor=cursor_page_2"));

        let v2_page2 = build_v2_export_url(
            Some("2026-11-30T06:34:13Z"),
            Some("v2_cursor_2"),
        )
        .unwrap();
        assert!(v2_page2.contains("updatedAfter=2026-11-30T06%3A34%3A13Z"));
        assert!(v2_page2.contains("pageCursor=v2_cursor_2"));
    }
}
