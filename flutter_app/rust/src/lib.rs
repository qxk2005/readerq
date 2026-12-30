pub mod agent_codex;
pub mod agent_image;
pub mod agent_quest;
pub mod agent_rag;
pub mod agent_store;
pub mod bark_notifier;
pub mod compression;
pub mod db;
pub mod fsrs_zen;
pub mod html_ast;
pub mod models;
pub mod oss_vault;
pub mod sync_ai;
pub mod tts_engine;
pub mod work_context;
pub mod zonos_tts;

use anyhow::{anyhow, Result};
use db::{
    empty_trash, get_aligned_highlights_for_document, get_document_full, get_library_stats,
    get_settings, get_tag_stats, load_subtitles, migrate_legacy_db, move_documents, open_db,
    open_read_db, query_documents, query_highlights, save_cold_asset, save_settings_map,
    update_reading_progress, upsert_documents_batch, upsert_highlights_batch, DocumentInput,
    HighlightInput,
};
use fsrs_zen::{
    build_default_zen_questions, get_local_review_dashboard, recommend_zen_cards,
    record_fsrs_review, save_zen_rating,
};
use models::{DocumentQuery, OssConfig};
use once_cell::sync::Lazy;
use rusqlite::params;
use oss_vault::{
    apply_merged_profile_to_db, build_http_client, export_local_cloud_profile,
    oss_config_from_settings, pull_doc_assets_from_oss, pull_encrypted_settings_vault,
    push_doc_assets_to_oss, push_encrypted_settings_vault, sync_profile_with_oss,
    upload_highlight_image_to_oss,
};
use serde_json::{json, Value};
use std::collections::HashMap;
use std::ffi::{CStr, CString};
use std::os::raw::c_char;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, RwLock};

static DB_PATH: Lazy<RwLock<Option<PathBuf>>> = Lazy::new(|| RwLock::new(None));
static TOKIO_RT: Lazy<tokio::runtime::Runtime> = Lazy::new(|| {
    tokio::runtime::Builder::new_multi_thread()
        .worker_threads(4)
        .enable_all()
        .build()
        .expect("Failed to initialize Tokio runtime")
});
static ACTIVE_TASKS: Lazy<Mutex<HashMap<i64, Arc<AtomicBool>>>> =
    Lazy::new(|| Mutex::new(HashMap::new()));
static SYNC_MUTEX: Lazy<tokio::sync::Mutex<()>> = Lazy::new(|| tokio::sync::Mutex::new(()));

fn current_db_path() -> Result<PathBuf> {
    DB_PATH
        .read()
        .map_err(|_| anyhow!("DB path lock poisoned"))?
        .clone()
        .ok_or_else(|| anyhow!("Rust 核心数据库尚未初始化 (rq_init)"))
}

fn ok_json<T: serde::Serialize>(data: T) -> String {
    json!({ "ok": true, "data": data }).to_string()
}

fn err_json(msg: impl std::fmt::Display) -> String {
    json!({ "ok": false, "error": msg.to_string() }).to_string()
}

fn to_c_char(s: String) -> *mut c_char {
    CString::new(s)
        .unwrap_or_else(|_| CString::new("{\"ok\":false,\"error\":\"NUL byte\"}").unwrap())
        .into_raw()
}

/// Callback signature for streaming events back to Dart (`NativeCallable.listener`):
/// `is_done == 1` marks final completion of `request_id`.
pub type RqAsyncCallback = extern "C" fn(request_id: i64, is_done: i32, payload_json: *mut c_char);

#[no_mangle]
pub extern "C" fn rq_free_string(ptr: *mut c_char) {
    if !ptr.is_null() {
        unsafe {
            let _ = CString::from_raw(ptr);
        }
    }
}

#[no_mangle]
pub extern "C" fn rq_init(db_path_ptr: *const c_char) -> *mut c_char {
    let result = std::panic::catch_unwind(|| -> Result<Value> {
        if db_path_ptr.is_null() {
            return Err(anyhow!("db_path_ptr is null"));
        }
        let path_str = unsafe { CStr::from_ptr(db_path_ptr) }.to_string_lossy();
        let pb = PathBuf::from(path_str.as_ref());
        let conn = open_db(&pb)?;
        agent_image::heal_orphan_codex_chat_images_sync(&pb);
        let stats = get_library_stats(&conn)?;
        *DB_PATH
            .write()
            .map_err(|_| anyhow!("DB path write lock error"))? = Some(pb.clone());
        let pb_bg = pb.clone();
        TOKIO_RT.spawn(async move {
            let _ = agent_codex::ensure_desktop_gateway_state(&pb_bg).await;
            agent_image::heal_orphan_codex_chat_images_oss(&pb_bg).await;
        });
        Ok(json!({
            "db_path": pb.display().to_string(),
            "stats": stats
        }))
    });

    match result {
        Ok(Ok(v)) => to_c_char(ok_json(v)),
        Ok(Err(e)) => to_c_char(err_json(e)),
        Err(_) => to_c_char(err_json("Rust panic inside rq_init")),
    }
}

#[no_mangle]
pub extern "C" fn rq_cancel_task(request_id: i64) {
    if let Ok(map) = ACTIVE_TASKS.lock() {
        if let Some(flag) = map.get(&request_id) {
            flag.store(true, Ordering::Relaxed);
        }
    }
}

/// Synchronous fast-path FFI (called from Dart's background Worker Isolate — 0ms UI jank!).
#[no_mangle]
pub extern "C" fn rq_invoke_sync(
    method_ptr: *const c_char,
    payload_ptr: *const c_char,
) -> *mut c_char {
    let res = std::panic::catch_unwind(|| -> Result<String> {
        let method = unsafe { CStr::from_ptr(method_ptr) }.to_string_lossy();
        let payload_str = if payload_ptr.is_null() {
            "{}".into()
        } else {
            unsafe { CStr::from_ptr(payload_ptr) }.to_string_lossy()
        };
        let payload: Value = serde_json::from_str(&payload_str).unwrap_or_else(|_| json!({}));
        let db_path = current_db_path()?;
        dispatch_sync(&db_path, &method, payload)
    });

    match res {
        Ok(Ok(json_out)) => to_c_char(json_out),
        Ok(Err(e)) => to_c_char(err_json(e)),
        Err(_) => to_c_char(err_json("Rust panic inside rq_invoke_sync")),
    }
}

use std::cell::RefCell;

thread_local! {
    static WORKER_READ_CONN: RefCell<Option<(PathBuf, rusqlite::Connection)>> = const { RefCell::new(None) };
}

fn with_read_conn<T, F>(db_path: &Path, f: F) -> Result<T>
where
    F: FnOnce(&rusqlite::Connection) -> Result<T>,
{
    WORKER_READ_CONN.with(|slot| {
        let mut borrow = slot.borrow_mut();
        let needs_reopen = match borrow.as_ref() {
            Some((cached_path, _)) => cached_path != db_path,
            None => true,
        };
        if needs_reopen {
            let c = open_read_db(db_path)?;
            *borrow = Some((db_path.to_path_buf(), c));
        }
        let (_, ref conn) = borrow.as_ref().unwrap();
        f(conn)
    })
}

fn dispatch_sync(db_path: &Path, method: &str, payload: Value) -> Result<String> {
    // Fast lock-free WAL read path: never blocks on concurrent `sync_readwise` writes!
    match method {
        "query_documents" => {
            let q: DocumentQuery = serde_json::from_value(payload)?;
            return with_read_conn(db_path, |conn| Ok(ok_json(query_documents(conn, &q)?)));
        }
        "get_document_full" => {
            let id = payload
                .get("id")
                .and_then(|v| v.as_str())
                .ok_or_else(|| anyhow!("Missing document id"))?;
            return with_read_conn(db_path, |conn| Ok(ok_json(get_document_full(conn, id)?)));
        }
        "get_library_stats" => {
            return with_read_conn(db_path, |conn| Ok(ok_json(get_library_stats(conn)?)));
        }
        "get_widget_briefing" => {
            return with_read_conn(db_path, |conn| {
                Ok(ok_json(crate::db::get_widget_briefing(conn)?))
            });
        }
        "get_carplay_catalog" => {
            let limit = payload.get("limit").and_then(|v| v.as_i64()).unwrap_or(24);
            return with_read_conn(db_path, |conn| {
                Ok(ok_json(crate::db::get_carplay_catalog(conn, limit)?))
            });
        }
        "get_offline_and_sync_status" => {
            return with_read_conn(db_path, |conn| {
                Ok(ok_json(crate::db::get_offline_and_sync_status(conn)?))
            });
        }
        "get_rss_directory_tree" => {
            return with_read_conn(db_path, |conn| {
                Ok(ok_json(crate::db::get_rss_directory_tree(conn)?))
            });
        }
        "get_tag_stats" => {
            return with_read_conn(db_path, |conn| Ok(ok_json(get_tag_stats(conn)?)));
        }
        "query_highlights" => {
            let search = payload.get("search").and_then(|v| v.as_str());
            let tag = payload.get("tag").and_then(|v| v.as_str());
            let limit = payload.get("limit").and_then(|v| v.as_i64()).unwrap_or(80);
            let offset = payload.get("offset").and_then(|v| v.as_i64()).unwrap_or(0);
            return with_read_conn(db_path, |conn| {
                Ok(ok_json(query_highlights(conn, search, tag, limit, offset)?))
            });
        }
        "get_subtitles" => {
            let doc_id = payload.get("id").and_then(|v| v.as_str()).unwrap_or("");
            return with_read_conn(db_path, |conn| Ok(ok_json(load_subtitles(conn, doc_id)?)));
        }
        "get_zen_questions" => {
            return with_read_conn(db_path, |conn| {
                Ok(ok_json(build_default_zen_questions(conn)?))
            });
        }
        "recommend_zen_cards" => {
            let mode = payload
                .get("explore_mode")
                .and_then(|v| v.as_str())
                .unwrap_or("balanced");
            let tag = payload.get("focus_tag").and_then(|v| v.as_str());
            let max_min = payload.get("max_minutes").and_then(|v| v.as_i64());
            return with_read_conn(db_path, |conn| {
                Ok(ok_json(recommend_zen_cards(conn, mode, tag, max_min)?))
            });
        }
        "get_review_dashboard" => {
            let tag = payload.get("tag").and_then(|v| v.as_str());
            let limit = payload.get("limit").and_then(|v| v.as_i64()).unwrap_or(15);
            return with_read_conn(db_path, |conn| {
                Ok(ok_json(get_local_review_dashboard(conn, None, tag, limit)?))
            });
        }
        "get_settings" => {
            return with_read_conn(db_path, |conn| Ok(ok_json(get_settings(conn)?)));
        }
        "get_tts_cache_stats" => {
            let stats = tts_engine::get_tts_cache_stats(db_path);
            return Ok(ok_json(tts_engine::serialize_tts_stats_map(&stats)));
        }
        "clear_tts_cache" => {
            let stats = tts_engine::clear_tts_cache(db_path)?;
            return Ok(ok_json(tts_engine::serialize_tts_stats_map(&stats)));
        }
        "get_zonos_status" => {
            let status = zonos_tts::get_zonos_status(db_path);
            return Ok(ok_json(status));
        }
        "unload_local_tts_model" => {
            zonos_tts::unload_zonos_runtime();
            return Ok(ok_json(zonos_tts::get_zonos_status(db_path)));
        }
        "delete_zonos_models" => {
            let status = zonos_tts::delete_zonos_models(db_path)?;
            return Ok(ok_json(status));
        }
        "import_zonos_model_file" => {
            let source_path = payload
                .get("path")
                .and_then(|v| v.as_str())
                .map(|s| s.trim())
                .filter(|s| !s.is_empty())
                .ok_or_else(|| anyhow!("请提供待导入的本地模型文件路径"))?;
            let status = zonos_tts::import_zonos_model_file(db_path, source_path)?;
            return Ok(ok_json(status));
        }
        "get_cached_ai_models" => {
            let base_url = payload
                .get("base_url")
                .and_then(|v| v.as_str())
                .unwrap_or("https://api.openai.com/v1");
            return with_read_conn(db_path, |conn| {
                Ok(ok_json(sync_ai::read_cached_ai_models(conn, base_url)?))
            });
        }
        "list_work_topics" => {
            let active_only = payload
                .get("active_only")
                .and_then(|v| v.as_bool())
                .unwrap_or(false);
            return with_read_conn(db_path, |conn| {
                Ok(ok_json(agent_store::list_work_topics(conn, active_only)?))
            });
        }
        "list_agent_sessions" => {
            let doc_id = payload.get("bound_doc_id").and_then(|v| v.as_str());
            let limit = payload.get("limit").and_then(|v| v.as_u64()).unwrap_or(40) as usize;
            return with_read_conn(db_path, |conn| {
                Ok(ok_json(agent_store::list_agent_sessions(conn, doc_id, limit)?))
            });
        }
        "list_agent_messages" => {
            let session_id = payload
                .get("session_id")
                .and_then(|v| v.as_str())
                .unwrap_or("");
            return with_read_conn(db_path, |conn| {
                Ok(ok_json(agent_store::list_agent_messages(conn, session_id)?))
            });
        }
        "get_doc_work_insight" => {
            let doc_id = payload
                .get("document_id")
                .and_then(|v| v.as_str())
                .unwrap_or("");
            return with_read_conn(db_path, |conn| {
                Ok(ok_json(agent_store::get_doc_work_insight(conn, doc_id)?))
            });
        }
        "get_article_quests" => {
            let doc_id = payload
                .get("document_id")
                .and_then(|v| v.as_str())
                .unwrap_or("");
            return with_read_conn(db_path, |conn| {
                Ok(ok_json(agent_store::get_article_quests_for_doc(conn, doc_id)?))
            });
        }
        "list_generated_assets" => {
            let doc_id = payload.get("document_id").and_then(|v| v.as_str());
            let limit = payload.get("limit").and_then(|v| v.as_u64()).unwrap_or(50) as usize;
            return with_read_conn(db_path, |conn| {
                Ok(ok_json(agent_store::list_generated_assets(conn, doc_id, limit)?))
            });
        }
        "recommend_work_articles" => {
            let loc = payload.get("location").and_then(|v| v.as_str());
            let limit = payload.get("limit").and_then(|v| v.as_u64()).unwrap_or(8) as usize;
            return with_read_conn(db_path, |conn| {
                Ok(ok_json(work_context::recommend_work_articles(conn, loc, limit)?))
            });
        }
        "browse_work_topic_articles" => {
            let limit = payload.get("limit_per_topic").and_then(|v| v.as_u64()).unwrap_or(24);
            return with_read_conn(db_path, |conn| {
                Ok(ok_json(work_context::browse_work_topic_articles(conn, limit.clamp(1, 80) as usize)?))
            });
        }
        _ => {}
    }

    // Write path
    let mut conn = open_db(db_path)?;
    match method {
        "seed_document_stub" => {
            let id = payload
                .get("id")
                .and_then(|v| v.as_str())
                .unwrap_or("")
                .trim();
            if id.is_empty() || id.starts_with("sample_") {
                return Ok(ok_json(Option::<crate::models::DocumentFull>::None));
            }
            let exists: bool = conn
                .query_row(
                    "SELECT 1 FROM documents_meta WHERE id = ?1",
                    rusqlite::params![id],
                    |_| Ok(true),
                )
                .unwrap_or(false);
            if !exists {
                let title = payload
                    .get("title")
                    .and_then(|v| v.as_str())
                    .map(|s| s.trim().to_string())
                    .filter(|s| !s.is_empty());
                if title.is_some() {
                    let src_url = payload
                        .get("source_url")
                        .or_else(|| payload.get("url"))
                        .and_then(|v| v.as_str())
                        .map(|s| s.to_string());
                    let _ = upsert_documents_batch(
                        &mut conn,
                        &[DocumentInput {
                            id: id.to_string(),
                            url: src_url.clone(),
                            source_url: src_url,
                            title,
                            author: payload
                                .get("author")
                                .and_then(|v| v.as_str())
                                .map(|s| s.to_string()),
                            source: payload
                                .get("site_name")
                                .and_then(|v| v.as_str())
                                .map(|s| s.to_string()),
                            category: payload
                                .get("category")
                                .and_then(|v| v.as_str())
                                .map(|s| s.to_string()),
                            location: payload
                                .get("location")
                                .and_then(|v| v.as_str())
                                .map(|s| s.to_string()),
                            site_name: payload
                                .get("site_name")
                                .and_then(|v| v.as_str())
                                .map(|s| s.to_string()),
                            word_count: payload.get("word_count").and_then(|v| v.as_i64()),
                            reading_time: payload
                                .get("reading_time")
                                .and_then(|v| v.as_str())
                                .map(|s| s.to_string()),
                            created_at: payload
                                .get("published_at")
                                .and_then(|v| v.as_str())
                                .map(|s| s.to_string()),
                            updated_at: None,
                            published_date: payload
                                .get("published_at")
                                .and_then(|v| v.as_str())
                                .map(|s| s.to_string()),
                            saved_at: None,
                            summary: payload
                                .get("summary")
                                .and_then(|v| v.as_str())
                                .map(|s| s.to_string()),
                            notes: None,
                            image_url: payload
                                .get("image_url")
                                .and_then(|v| v.as_str())
                                .map(|s| s.to_string()),
                            parent_id: None,
                            reading_progress: payload
                                .get("reading_progress")
                                .and_then(|v| v.as_f64()),
                            html_content: None,
                            blog_markdown: None,
                            tags: vec![],
                        }],
                    );
                }
            }
            Ok(ok_json(get_document_full(&conn, id)?))
        }
        "toggle_article_clean_mode" => {
            let id = payload
                .get("document_id")
                .or_else(|| payload.get("id"))
                .and_then(|v| v.as_str())
                .unwrap_or("")
                .trim();
            let active = payload
                .get("active")
                .and_then(|v| v.as_bool())
                .unwrap_or(true);
            if id.is_empty() {
                return Err(anyhow!("Missing document_id"));
            }
            let updated = crate::db::set_cleaned_body_active(&conn, id, active)?;
            let bg_db = db_path.to_path_buf();
            TOKIO_RT.spawn(async move {
                let _ = crate::oss_vault::sync_local_profile_with_oss_best_effort(&bg_db).await;
            });
            Ok(ok_json(updated))
        }
        "update_reading_progress" => {
            // Never stall the UI worker isolate if a massive sync batch holds the write lock right now
            let _ = conn.execute_batch("PRAGMA busy_timeout = 150;");
            let id = payload.get("id").and_then(|v| v.as_str()).unwrap_or("");
            let prog = payload
                .get("progress")
                .and_then(|v| v.as_f64())
                .unwrap_or(0.0);
            let changed = update_reading_progress(&conn, id, prog).unwrap_or(false);
            Ok(ok_json(changed))
        }
        "move_documents" => {
            let ids: Vec<String> = payload
                .get("ids")
                .and_then(|v| serde_json::from_value(v.clone()).ok())
                .unwrap_or_default();
            let loc = payload
                .get("location")
                .and_then(|v| v.as_str())
                .unwrap_or("archive");
            let n = move_documents(&mut conn, &ids, loc)?;
            Ok(ok_json(n))
        }
        "empty_trash" => Ok(ok_json(empty_trash(&mut conn)?)),
        "update_document_metadata" => {
            let id = payload
                .get("id")
                .and_then(|v| v.as_str())
                .ok_or_else(|| anyhow!("Missing document id"))?;
            let title = payload.get("title").and_then(|v| v.as_str());
            let author = payload.get("author").and_then(|v| v.as_str());
            let summary = payload.get("summary").and_then(|v| v.as_str());
            let notes = payload.get("notes").and_then(|v| v.as_str());
            let tags: Option<Vec<String>> = payload
                .get("tags")
                .and_then(|v| serde_json::from_value(v.clone()).ok());
            let updated = crate::db::update_document_metadata(
                &mut conn,
                id,
                title,
                author,
                summary,
                notes,
                tags.as_deref(),
            )?;
            Ok(ok_json(updated))
        }
        "create_highlight" => {
            let doc_id = payload
                .get("document_id")
                .and_then(|v| v.as_str())
                .ok_or_else(|| anyhow!("Missing document_id"))?
                .to_string();
            let text = payload
                .get("text")
                .and_then(|v| v.as_str())
                .ok_or_else(|| anyhow!("Missing text"))?
                .to_string();
            let note = payload
                .get("note")
                .and_then(|v| v.as_str())
                .unwrap_or("")
                .to_string();
            let color = payload
                .get("color")
                .and_then(|v| v.as_str())
                .unwrap_or("yellow")
                .to_string();
            let loc_start = payload.get("location_start").and_then(|v| v.as_i64());
            let loc_end = payload.get("location_end").and_then(|v| v.as_i64());
            let mut tags: Vec<String> = payload
                .get("tags")
                .and_then(|v| serde_json::from_value(v.clone()).ok())
                .unwrap_or_default();
            let settings = get_settings(&conn)?;
            if settings.auto_add_readerq_tag
                && !tags.iter().any(|t| t.eq_ignore_ascii_case("readerq"))
            {
                tags.push("readerq".to_string());
            }
            let hl_id = payload
                .get("id")
                .and_then(|v| v.as_str())
                .map(|s| s.trim())
                .filter(|s| !s.is_empty())
                .map(|s| s.to_string())
                .unwrap_or_else(|| format!("local_{}", chrono::Utc::now().timestamp_micros()));
            let now = crate::db::now_iso_utc();
            let parent_doc_info: Option<(String, Option<String>, Option<String>, String)> = conn
                .query_row(
                    "SELECT title, author, COALESCE(source_url, url), category FROM documents_meta WHERE id = ?1",
                    params![doc_id],
                    |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)),
                )
                .ok();
            let outbox_payload = json!({
                "document_id": doc_id,
                "text": text,
                "note": note,
                "color": color,
                "tags": tags,
                "title": parent_doc_info.as_ref().map(|d| d.0.clone()).unwrap_or_else(|| "ReaderQ 精读摘录".to_string()),
                "author": parent_doc_info.as_ref().and_then(|d| d.1.clone()),
                "source_url": parent_doc_info.as_ref().and_then(|d| d.2.clone()),
                "category": parent_doc_info.as_ref().map(|d| d.3.clone()).unwrap_or_else(|| "articles".to_string()),
                "location_start": loc_start,
                "highlighted_at": now,
            });
            upsert_highlights_batch(
                &mut conn,
                &[HighlightInput {
                    id: hl_id.clone(),
                    document_id: doc_id.clone(),
                    text,
                    note,
                    color,
                    location_start: loc_start,
                    location_end: loc_end,
                    created_at: now,
                    readwise_highlight_id: None,
                    tags,
                }],
            )?;
            let _ = crate::db::enqueue_outbox_mutation(
                &conn,
                "highlight",
                &hl_id,
                "create",
                &outbox_payload,
            );
            Ok(ok_json(get_aligned_highlights_for_document(&conn, &doc_id)?))
        }
        "update_highlight" => {
            let hl_id = payload
                .get("id")
                .and_then(|v| v.as_str())
                .ok_or_else(|| anyhow!("Missing highlight id"))?;
            let new_text_opt = payload
                .get("text")
                .and_then(|v| v.as_str())
                .map(str::trim)
                .filter(|s| !s.is_empty());
            let note = payload.get("note").and_then(|v| v.as_str()).unwrap_or("");
            let color = payload
                .get("color")
                .and_then(|v| v.as_str())
                .unwrap_or("yellow");
            let tags: Vec<String> = payload
                .get("tags")
                .and_then(|v| serde_json::from_value(v.clone()).ok())
                .unwrap_or_default();
            let now = crate::db::now_iso_utc();

            let existing: Option<(String, Option<String>, String)> = conn
                .query_row(
                    "SELECT document_id, readwise_highlight_id, text FROM highlights WHERE id = ?1",
                    params![hl_id],
                    |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
                )
                .ok();
            if let Some(updated_text) = new_text_opt {
                conn.execute(
                    "UPDATE highlights SET text = ?2, note = ?3, color = ?4, tags_csv = ?5, updated_at = ?6 WHERE id = ?1",
                    params![hl_id, updated_text, note, color, tags.join("\t"), now],
                )?;
            } else {
                conn.execute(
                    "UPDATE highlights SET note = ?2, color = ?3, tags_csv = ?4, updated_at = ?5 WHERE id = ?1",
                    params![hl_id, note, color, tags.join("\t"), now],
                )?;
            }
            conn.execute("DELETE FROM highlight_tags WHERE highlight_id = ?1", params![hl_id])?;
            for t in &tags {
                let clean = t.trim().trim_start_matches('#').trim();
                let key = clean.to_lowercase();
                if !key.is_empty() {
                    conn.execute(
                        "INSERT OR REPLACE INTO tags (key, name) VALUES (?1, ?2)",
                        params![key, clean],
                    )?;
                    conn.execute(
                        "INSERT OR IGNORE INTO highlight_tags (highlight_id, tag_key, used_at) VALUES (?1, ?2, ?3)",
                        params![hl_id, key, now],
                    )?;
                }
            }
            if let Some((doc_id, rw_id, old_hl_text)) = existing {
                let eff_text = new_text_opt.unwrap_or(old_hl_text.as_str());
                let _ = conn.execute(
                    "UPDATE documents_meta
                     SET last_highlighted_at = MAX(last_highlighted_at, ?2),
                         last_activity_at = MAX(last_activity_at, ?2)
                     WHERE id = ?1",
                    params![doc_id, now],
                );
                let _ = conn.execute(
                    "DELETE FROM highlights_fts WHERE hl_id = ?1 OR rowid = (SELECT rowid FROM highlights WHERE id = ?1)",
                    params![hl_id],
                );
                let _ = conn.execute(
                    "INSERT INTO highlights_fts (rowid, hl_id, doc_id, text, note, tags_text)
                     VALUES ((SELECT rowid FROM highlights WHERE id = ?1), ?1, ?2, ?3, ?4, ?5)",
                    params![hl_id, doc_id, eff_text, note, tags.join(" ")],
                );
                if let Some(rid) = rw_id {
                    let mut mut_payload = json!({ "readwise_id": rid, "note": note, "tags": tags });
                    if let Some(ut) = new_text_opt {
                        if let Some(obj) = mut_payload.as_object_mut() {
                            obj.insert("text".to_string(), json!(ut));
                        }
                    }
                    crate::db::enqueue_outbox_mutation(
                        &conn,
                        "highlight",
                        hl_id,
                        "update_note",
                        &mut_payload,
                    )?;
                } else {
                    // Update pending `create` outbox mutation if highlight hasn't flushed to Readwise yet
                    if let Ok(raw_existing) = conn.query_row(
                        "SELECT id, payload_json FROM outbox_mutations
                         WHERE entity_type = 'highlight' AND entity_id = ?1 AND action = 'create'
                         ORDER BY id DESC LIMIT 1",
                        params![hl_id],
                        |r| Ok((r.get::<_, i64>(0)?, r.get::<_, String>(1)?)),
                    ) {
                        let (mut_row_id, p_str) = raw_existing;
                        if let Ok(mut p_val) = serde_json::from_str::<Value>(&p_str) {
                            if let Some(obj) = p_val.as_object_mut() {
                                if let Some(ut) = new_text_opt {
                                    obj.insert("text".to_string(), json!(ut));
                                }
                                obj.insert("note".to_string(), json!(note));
                                obj.insert("color".to_string(), json!(color));
                                obj.insert("tags".to_string(), json!(tags));
                                let _ = conn.execute(
                                    "UPDATE outbox_mutations SET payload_json = ?2 WHERE id = ?1",
                                    params![mut_row_id, p_val.to_string()],
                                );
                            }
                        }
                    }
                }
                return Ok(ok_json(get_aligned_highlights_for_document(&conn, &doc_id)?));
            }
            Ok(ok_json(Vec::<models::Highlight>::new()))
        }
        "delete_highlight" => {
            let hl_id = payload
                .get("id")
                .and_then(|v| v.as_str())
                .ok_or_else(|| anyhow!("Missing highlight id"))?;
            let existing: Option<(String, Option<String>)> = conn
                .query_row(
                    "SELECT document_id, readwise_highlight_id FROM highlights WHERE id = ?1",
                    params![hl_id],
                    |r| Ok((r.get(0)?, r.get(1)?)),
                )
                .ok();
            conn.execute(
                "DELETE FROM highlights_fts WHERE hl_id = ?1 OR rowid = (SELECT rowid FROM highlights WHERE id = ?1)",
                params![hl_id],
            )?;
            conn.execute("DELETE FROM highlights WHERE id = ?1", params![hl_id])?;
            if let Some((ref did, ref rw_id)) = existing {
                if let Some(rid) = rw_id {
                    let _ = crate::db::enqueue_outbox_mutation(
                        &conn,
                        "highlight",
                        hl_id,
                        "delete",
                        &json!({ "readwise_id": rid }),
                    );
                }
                conn.execute(
                    "UPDATE documents_meta
                     SET highlights_count = (SELECT COUNT(*) FROM highlights WHERE document_id = ?1),
                         last_highlighted_at = COALESCE((SELECT MAX(created_at) FROM highlights WHERE document_id = ?1), '')
                     WHERE id = ?1",
                    params![did],
                )?;
                return Ok(ok_json(get_aligned_highlights_for_document(&conn, did)?));
            }
            Ok(ok_json(Vec::<models::Highlight>::new()))
        }
        "save_subtitles_raw" => {
            let doc_id = payload.get("id").and_then(|v| v.as_str()).unwrap_or("");
            let content = payload
                .get("content")
                .and_then(|v| v.as_str())
                .unwrap_or("");
            let segs = sync_ai::parse_srt_or_json_subtitles(content);
            if segs.is_empty() {
                return Err(anyhow!("未能从输入文本中解析出有效的时间轴字幕"));
            }
            save_cold_asset(&conn, doc_id, None, None, Some(&segs))?;
            Ok(ok_json(segs))
        }
        "rate_zen_card" => {
            let doc_id = payload
                .get("document_id")
                .and_then(|v| v.as_str())
                .unwrap_or("");
            let rating = payload.get("rating").and_then(|v| v.as_i64()).unwrap_or(5);
            let comment = payload
                .get("comment")
                .and_then(|v| v.as_str())
                .unwrap_or("");
            let tags: Vec<String> = payload
                .get("tags")
                .and_then(|v| serde_json::from_value(v.clone()).ok())
                .unwrap_or_default();
            save_zen_rating(&conn, doc_id, rating, comment, &tags)?;
            Ok(ok_json(true))
        }
        "record_fsrs_review" => {
            let hl_id = payload
                .get("highlight_id")
                .and_then(|v| v.as_str())
                .unwrap_or("");
            let rating = payload.get("rating").and_then(|v| v.as_i64()).unwrap_or(3);
            let action = payload
                .get("action")
                .and_then(|v| v.as_str())
                .unwrap_or("keep");
            Ok(ok_json(record_fsrs_review(&mut conn, hl_id, rating, action)?))
        }
        "save_settings" => {
            let map: HashMap<String, String> = serde_json::from_value(payload)?;
            save_settings_map(&conn, &map)?;
            let pb_bg = db_path.to_path_buf();
            TOKIO_RT.spawn(async move {
                let _ = agent_codex::ensure_desktop_gateway_state(&pb_bg).await;
            });
            Ok(ok_json(get_settings(&conn)?))
        }
        "set_client_runtime_state" => {
            let is_fg = payload.get("is_foreground").and_then(|v| v.as_bool());
            let platform = payload.get("platform").and_then(|v| v.as_str());
            let device_name = payload.get("device_name").and_then(|v| v.as_str());
            bark_notifier::set_client_runtime_state(is_fg, platform, device_name);
            Ok(ok_json(true))
        }
        "upsert_work_topic" => {
            let now = chrono::Utc::now().to_rfc3339();
            let id = payload
                .get("id")
                .and_then(|v| v.as_str())
                .filter(|s| !s.trim().is_empty())
                .map(|s| s.to_string())
                .unwrap_or_else(|| format!("topic_{}", chrono::Utc::now().timestamp_micros()));
            let title = payload
                .get("title")
                .and_then(|v| v.as_str())
                .ok_or_else(|| anyhow!("请输入课题标题"))?
                .trim()
                .to_string();
            let description = payload
                .get("description")
                .and_then(|v| v.as_str())
                .unwrap_or("")
                .trim()
                .to_string();
            let keywords: Vec<String> = payload
                .get("keywords")
                .and_then(|v| serde_json::from_value(v.clone()).ok())
                .unwrap_or_default();
            let source_type = payload
                .get("source_type")
                .and_then(|v| v.as_str())
                .unwrap_or("manual")
                .to_string();
            let priority = payload.get("priority").and_then(|v| v.as_i64()).unwrap_or(4);
            let status = payload
                .get("status")
                .and_then(|v| v.as_str())
                .unwrap_or("active")
                .to_string();
            let topic = models::WorkTopic {
                id,
                title,
                description,
                keywords,
                source_type,
                priority,
                status,
                updated_at: now,
            };
            agent_store::upsert_work_topic(&conn, &topic)?;
            Ok(ok_json(agent_store::list_work_topics(&conn, false)?))
        }
        "delete_work_topic" => {
            let id = payload
                .get("id")
                .and_then(|v| v.as_str())
                .ok_or_else(|| anyhow!("Missing topic id"))?;
            agent_store::delete_work_topic(&conn, id)?;
            Ok(ok_json(agent_store::list_work_topics(&conn, false)?))
        }
        "delete_agent_session" => {
            let sid = payload
                .get("session_id")
                .and_then(|v| v.as_str())
                .ok_or_else(|| anyhow!("Missing session_id"))?;
            agent_store::delete_agent_session(&conn, sid)?;
            Ok(ok_json(true))
        }
        "toggle_pin_agent_session" => {
            let sid = payload
                .get("session_id")
                .and_then(|v| v.as_str())
                .ok_or_else(|| anyhow!("Missing session_id"))?;
            let pinned = payload.get("pinned").and_then(|v| v.as_bool()).unwrap_or(true);
            agent_store::toggle_pin_agent_session(&conn, sid, pinned)?;
            Ok(ok_json(true))
        }
        "record_quest_score" => {
            let qid = payload
                .get("quest_id")
                .and_then(|v| v.as_str())
                .ok_or_else(|| anyhow!("Missing quest_id"))?;
            let score = payload.get("score").and_then(|v| v.as_i64()).unwrap_or(0);
            let rarity = payload.get("rarity").and_then(|v| v.as_str());
            let badge_url = payload.get("badge_url").and_then(|v| v.as_str());
            agent_store::record_quest_score(&conn, qid, score, rarity, badge_url)?;
            Ok(ok_json(true))
        }
        "set_document_image_url" => {
            let id = payload
                .get("id")
                .and_then(|v| v.as_str())
                .ok_or_else(|| anyhow!("Missing document id"))?;
            let img_url = payload
                .get("image_url")
                .and_then(|v| v.as_str())
                .unwrap_or("");
            let restore = payload
                .get("restore_default")
                .and_then(|v| v.as_bool())
                .unwrap_or(false);
            let (saved, locked) =
                db::apply_document_custom_cover(&mut conn, id, Some(img_url), restore)?;
            Ok(ok_json(json!({
                "ok": true,
                "image_url": saved,
                "is_custom_cover": locked,
            })))
        }
        "enqueue_quest_mistake_fsrs" => {
            let res = agent_quest::enqueue_quest_mistake_to_fsrs(&mut conn, &payload)?;
            Ok(ok_json(res))
        }
        "migrate_legacy_db" => {
            let legacy_path = payload
                .get("path")
                .and_then(|v| v.as_str())
                .ok_or_else(|| anyhow!("Missing legacy db path"))?;
            let rep = migrate_legacy_db(&mut conn, Path::new(legacy_path))?;
            Ok(ok_json(rep))
        }
        "clear_bucket_offline_bodies" => {
            let bucket = payload
                .get("bucket")
                .and_then(|v| v.as_str())
                .unwrap_or("");
            let cleared = crate::db::clear_bucket_offline_bodies(&mut conn, bucket)?;
            Ok(ok_json(json!({
                "cleared": cleared,
                "status": crate::db::get_offline_and_sync_status(&conn)?
            })))
        }
        _ => Err(anyhow!("Unknown sync method: {method}")),
    }
}

/// Asynchronous streaming FFI (runs on multi-threaded Tokio runtime inside Rust, pushes progress/SSE chunks via callback!).
#[no_mangle]
pub extern "C" fn rq_invoke_async(
    request_id: i64,
    method_ptr: *const c_char,
    payload_ptr: *const c_char,
    callback: RqAsyncCallback,
) {
    let method = if method_ptr.is_null() {
        String::new()
    } else {
        unsafe { CStr::from_ptr(method_ptr) }
            .to_string_lossy()
            .into_owned()
    };
    let payload_str = if payload_ptr.is_null() {
        "{}".to_string()
    } else {
        unsafe { CStr::from_ptr(payload_ptr) }
            .to_string_lossy()
            .into_owned()
    };

    let cancel_flag = Arc::new(AtomicBool::new(false));
    if let Ok(mut map) = ACTIVE_TASKS.lock() {
        map.insert(request_id, cancel_flag.clone());
    }

    TOKIO_RT.spawn(async move {
        let payload: Value = serde_json::from_str(&payload_str).unwrap_or_else(|_| json!({}));
        let outcome = dispatch_async(request_id, &method, payload, cancel_flag, callback).await;
        if let Ok(mut map) = ACTIVE_TASKS.lock() {
            map.remove(&request_id);
        }
        let final_str = match outcome {
            Ok(v) => ok_json(v),
            Err(e) => err_json(e),
        };
        callback(request_id, 1, to_c_char(final_str));
    });
}

async fn dispatch_async(
    request_id: i64,
    method: &str,
    payload: Value,
    cancel: Arc<AtomicBool>,
    callback: RqAsyncCallback,
) -> Result<Value> {
    let db_path = current_db_path()?;

    match method {
        "sync_readwise" => {
            let Ok(_guard) = SYNC_MUTEX.try_lock() else {
                return Ok(json!({ "status": "already_syncing" }));
            };
            let full = payload
                .get("full")
                .and_then(|v| v.as_bool())
                .unwrap_or(false);
            let is_desktop = payload
                .get("is_desktop")
                .and_then(|v| v.as_bool())
                .unwrap_or(false);
            let started = std::time::Instant::now();
            match sync_ai::run_readwise_sync(&db_path, full, is_desktop, cancel, |prog| {
                let evt = json!({ "event": "progress", "data": prog }).to_string();
                callback(request_id, 0, to_c_char(evt));
            })
            .await
            {
                Ok(v) => {
                    bark_notifier::record_sync_recovery("sync_readwise");
                    Ok(v)
                }
                Err(e) => {
                    bark_notifier::spawn_sync_error(
                        db_path.clone(),
                        "Readwise 同步".to_string(),
                        "sync_readwise".to_string(),
                        e.to_string(),
                        started.elapsed().as_secs_f64(),
                    );
                    Err(e)
                }
            }
        }
        "probe_cloud_sync_diff" => sync_ai::probe_cloud_sync_diff(&db_path).await,
        "fetch_feed_page" => {
            let cursor = payload
                .get("cursor")
                .and_then(|v| v.as_str())
                .map(|s| s.to_string());
            sync_ai::fetch_feed_stream_page(&db_path, cursor.as_deref(), cancel).await
        }
        "scan_rss_feed_directory" => {
            let max_pages = payload
                .get("max_pages")
                .and_then(|v| v.as_u64())
                .unwrap_or(6) as usize;
            let refresh_head = payload
                .get("refresh_head")
                .and_then(|v| v.as_bool())
                .unwrap_or(true);
            sync_ai::scan_rss_feed_directory(&db_path, max_pages, refresh_head, cancel, |prog| {
                let evt = json!({ "event": "progress", "data": prog }).to_string();
                callback(request_id, 0, to_c_char(evt));
            })
            .await
        }
        "sync_bucket_offline" => {
            let bucket = payload
                .get("bucket")
                .and_then(|v| v.as_str())
                .unwrap_or("inbox")
                .to_string();
            let download_bodies = payload
                .get("download_bodies")
                .and_then(|v| v.as_bool())
                .unwrap_or(true);
            let started = std::time::Instant::now();
            match sync_ai::sync_bucket_offline(&db_path, &bucket, download_bodies, cancel, |prog| {
                let evt = json!({ "event": "progress", "data": prog }).to_string();
                callback(request_id, 0, to_c_char(evt));
            })
            .await
            {
                Ok(v) => {
                    bark_notifier::record_sync_recovery("sync_bucket_offline");
                    Ok(v)
                }
                Err(e) => {
                    bark_notifier::spawn_sync_error(
                        db_path.clone(),
                        format!("离线分桶({bucket})同步"),
                        "sync_bucket_offline".to_string(),
                        e.to_string(),
                        started.elapsed().as_secs_f64(),
                    );
                    Err(e)
                }
            }
        }
        "ensure_enabled_offline_buckets" => {
            let is_desktop = payload
                .get("is_desktop")
                .and_then(|v| v.as_bool())
                .unwrap_or(false);
            let started = std::time::Instant::now();
            match sync_ai::ensure_enabled_offline_buckets(&db_path, is_desktop, cancel, |prog| {
                let evt = json!({ "event": "progress", "data": prog }).to_string();
                callback(request_id, 0, to_c_char(evt));
            })
            .await
            {
                Ok(v) => {
                    bark_notifier::record_sync_recovery("ensure_offline_buckets");
                    Ok(v)
                }
                Err(e) => {
                    bark_notifier::spawn_sync_error(
                        db_path.clone(),
                        "离线全文后台同步".to_string(),
                        "ensure_offline_buckets".to_string(),
                        e.to_string(),
                        started.elapsed().as_secs_f64(),
                    );
                    Err(e)
                }
            }
        }
        "sync_highlights_backfill" => {
            let started = std::time::Instant::now();
            match sync_ai::sync_highlights_backfill(&db_path, cancel, |prog| {
                let evt = json!({ "event": "progress", "data": prog }).to_string();
                callback(request_id, 0, to_c_char(evt));
            })
            .await
            {
                Ok(v) => {
                    bark_notifier::record_sync_recovery("sync_highlights");
                    Ok(v)
                }
                Err(e) => {
                    bark_notifier::spawn_sync_error(
                        db_path.clone(),
                        "高亮回填同步".to_string(),
                        "sync_highlights".to_string(),
                        e.to_string(),
                        started.elapsed().as_secs_f64(),
                    );
                    Err(e)
                }
            }
        }
        "fetch_document_body" => {
            let doc_id = payload
                .get("id")
                .and_then(|v| v.as_str())
                .ok_or_else(|| anyhow!("Missing document id"))?;
            let settings = {
                let conn = open_db(&db_path)?;
                get_settings(&conn)?
            };
            let client = build_http_client()?;
            // 1. Check OSS cloud cache for AI blog & subtitles if configured
            if let Ok(cfg) = oss_config_from_settings(&settings) {
                if let Ok((oss_blog, oss_subs)) =
                    pull_doc_assets_from_oss(&client, &cfg, doc_id).await
                {
                    if oss_blog.is_some() || oss_subs.is_some() {
                        let conn = open_db(&db_path)?;
                        let _ = save_cold_asset(
                            &conn,
                            doc_id,
                            None,
                            oss_blog.as_deref(),
                            oss_subs.as_deref(),
                        );
                    }
                }
            }
            // 2. Fetch Readwise HTML body if missing
            let mut remote_err: Option<anyhow::Error> = None;
            if let Some(ref token) = settings.readwise_token {
                if let Err(e) =
                    sync_ai::fetch_and_cache_single_doc_body(&db_path, &client, token, doc_id).await
                {
                    remote_err = Some(e);
                }
            }
            let conn = open_db(&db_path)?;
            let full = get_document_full(&conn, doc_id)?;
            if full.is_none() {
                if let Some(err) = remote_err {
                    return Err(err);
                }
            }
            Ok(serde_json::to_value(full)?)
        }
        "save_url" => {
            let target_url = payload
                .get("url")
                .and_then(|v| v.as_str())
                .ok_or_else(|| anyhow!("请输入有效的网页或视频链接"))?;
            let settings = {
                let conn = open_db(&db_path)?;
                get_settings(&conn)?
            };
            let token = settings
                .readwise_token
                .as_deref()
                .ok_or_else(|| anyhow!("请先配置 Readwise API Token"))?;
            let client = build_http_client()?;
            let resp = client
                .post("https://readwise.io/api/v3/save/")
                .header("Authorization", format!("Token {token}"))
                .json(&json!({ "url": target_url }))
                .send()
                .await?;
            if !resp.status().is_success() {
                return Err(anyhow!("保存 URL 失败: HTTP {}", resp.status()));
            }
            let data: Value = resp.json().await?;
            let id = data
                .get("id")
                .and_then(|v| v.as_str())
                .unwrap_or("")
                .to_string();
            if !id.is_empty() {
                let now = chrono::Utc::now().to_rfc3339();
                let mut conn = open_db(&db_path)?;
                upsert_documents_batch(
                    &mut conn,
                    &[DocumentInput {
                        id: id.clone(),
                        url: Some(target_url.to_string()),
                        source_url: Some(target_url.to_string()),
                        title: Some(
                            data.get("title")
                                .and_then(|v| v.as_str())
                                .unwrap_or(target_url)
                                .to_string(),
                        ),
                        location: Some("new".to_string()),
                        created_at: Some(now.clone()),
                        updated_at: Some(now.clone()),
                        saved_at: Some(now),
                        ..Default::default()
                    }],
                )?;
            }
            Ok(data)
        }
        "stream_ai_blog" => {
            let started = std::time::Instant::now();
            let doc_id = payload
                .get("id")
                .and_then(|v| v.as_str())
                .ok_or_else(|| anyhow!("Missing id"))?
                .to_string();
            let (settings, full_doc, subs) = {
                let conn = open_db(&db_path)?;
                (
                    get_settings(&conn)?,
                    get_document_full(&conn, &doc_id)?
                        .ok_or_else(|| anyhow!("未找到目标文档"))?,
                    load_subtitles(&conn, &doc_id)?,
                )
            };
            let doc_title = full_doc.meta.title.clone();
            let api_key = match settings.openai_api_key.as_deref() {
                Some(k) => k,
                None => {
                    let err = anyhow!("请先在设置中配置 AI API Key");
                    bark_notifier::spawn_ai_blog_error(
                        db_path.clone(),
                        doc_id.clone(),
                        doc_title,
                        err.to_string(),
                        started.elapsed().as_secs_f64(),
                    );
                    return Err(err);
                }
            };
            let base_url = settings
                .openai_base_url
                .as_deref()
                .unwrap_or("https://api.openai.com/v1");
            let model = settings.openai_model.as_deref().unwrap_or("gpt-4o-mini");

            let source_material = if !subs.is_empty() {
                subs.iter()
                    .take(600)
                    .map(|s| {
                        let m = (s.start_sec / 60.0) as i64;
                        let sec = (s.start_sec % 60.0) as i64;
                        format!("[{m:02}:{sec:02}] {} {}", s.en, s.zh)
                    })
                    .collect::<Vec<_>>()
                    .join("\n")
            } else {
                full_doc.plain_text.chars().take(18_000).collect::<String>()
            };

            let prompt = format!(
                "请将以下文章/视频内容精炼重构为一篇结构清晰、逻辑严密、排版优雅的【简体中文深度解读博客】（Markdown 格式）。\n\
                 要求：\n1. 包含核心导读摘要、分章节深度剖析、关键洞察表格或要点列表、以及总结启发；\n\
                 2. 保留专业术语与数学公式（行内 $...$，独立块 $$...$$）；\n\
                 3. 严禁输出空洞套话。\n\n标题：{}\n\n原始内容：\n{}",
                full_doc.meta.title, source_material
            );

            let ai_client = match oss_vault::build_ai_http_client() {
                Ok(c) => c,
                Err(e) => {
                    bark_notifier::spawn_ai_blog_error(
                        db_path.clone(),
                        doc_id.clone(),
                        doc_title,
                        e.to_string(),
                        started.elapsed().as_secs_f64(),
                    );
                    return Err(e);
                }
            };
            let cancel_check = cancel.clone();
            let md = match sync_ai::stream_openai_completion(
                &ai_client,
                base_url,
                api_key,
                model,
                vec![json!({ "role": "user", "content": prompt })],
                8192,
                cancel,
                |partial| {
                    let evt = json!({ "event": "chunk", "doc_id": doc_id, "markdown": partial })
                        .to_string();
                    callback(request_id, 0, to_c_char(evt));
                },
            )
            .await
            {
                Ok(m) => m,
                Err(e) => {
                    if !cancel_check.load(Ordering::Relaxed)
                        && !bark_notifier::is_cancelled_error(&e.to_string())
                    {
                        bark_notifier::spawn_ai_blog_error(
                            db_path.clone(),
                            doc_id.clone(),
                            doc_title,
                            e.to_string(),
                            started.elapsed().as_secs_f64(),
                        );
                    }
                    return Err(e);
                }
            };

            // Save to cold store AND sync to OSS if configured!
            {
                let conn = open_db(&db_path)?;
                save_cold_asset(&conn, &doc_id, None, Some(&md), None)?;
            }
            let mut oss_synced = false;
            if let Ok(cfg) = oss_config_from_settings(&settings) {
                if let Ok(oss_client) = build_http_client() {
                    if push_doc_assets_to_oss(&oss_client, &cfg, &doc_id, Some(&md), None)
                        .await
                        .is_ok()
                    {
                        oss_synced = true;
                    }
                }
            }
            bark_notifier::spawn_ai_blog_complete(
                db_path.clone(),
                doc_id.clone(),
                doc_title,
                md.chars().count(),
                started.elapsed().as_secs_f64(),
                oss_synced,
            );
            let conn = open_db(&db_path)?;
            Ok(serde_json::to_value(get_document_full(&conn, &doc_id)?)?)
        }
        "stream_ai_chat" => {
            let doc_id = payload.get("id").and_then(|v| v.as_str()).unwrap_or("");
            let question = payload
                .get("question")
                .and_then(|v| v.as_str())
                .ok_or_else(|| anyhow!("请输入问题"))?;
            let history: Vec<Value> = payload
                .get("history")
                .and_then(|v| v.as_array())
                .cloned()
                .unwrap_or_default();

            let (settings, context_txt) = {
                let conn = open_db(&db_path)?;
                let doc = get_document_full(&conn, doc_id)?;
                let ctx = doc
                    .map(|d| {
                        format!(
                            "标题：{}\n正文摘录：{}",
                            d.meta.title,
                            d.plain_text.chars().take(12_000).collect::<String>()
                        )
                    })
                    .unwrap_or_default();
                (get_settings(&conn)?, ctx)
            };
            let api_key = settings
                .openai_api_key
                .as_deref()
                .ok_or_else(|| anyhow!("请先在设置中配置 AI API Key"))?;
            let base_url = settings
                .openai_base_url
                .as_deref()
                .unwrap_or("https://api.openai.com/v1");
            let model = settings.openai_model.as_deref().unwrap_or("gpt-4o-mini");

            let mut msgs = vec![json!({
                "role": "system",
                "content": format!("你是 ReaderQ 的 GhostReader 阅读导师，请始终使用简体中文紧扣当前文章回答用户问题。\n\n{context_txt}")
            })];
            msgs.extend(history);
            msgs.push(json!({ "role": "user", "content": question }));

            let client = oss_vault::build_ai_http_client()?;
            let answer = sync_ai::stream_openai_completion(
                &client,
                base_url,
                api_key,
                model,
                msgs,
                4096,
                cancel,
                |partial| {
                    let evt = json!({ "event": "chunk", "text": partial }).to_string();
                    callback(request_id, 0, to_c_char(evt));
                },
            )
            .await?;
            Ok(json!({ "answer": answer }))
        }
        "translate_subtitles_bilingual" => {
            let doc_id = payload
                .get("id")
                .and_then(|v| v.as_str())
                .ok_or_else(|| anyhow!("Missing document id"))?;
            let (settings, mut segs) = {
                let conn = open_db(&db_path)?;
                (get_settings(&conn)?, load_subtitles(&conn, doc_id)?)
            };
            if segs.is_empty() {
                return Err(anyhow!("当前视频暂无可翻译的字幕，请先导入或提取字幕"));
            }
            let api_key = settings
                .openai_api_key
                .as_deref()
                .ok_or_else(|| anyhow!("请先在设置中配置 AI API Key"))?;
            let base_url = settings
                .openai_base_url
                .as_deref()
                .unwrap_or("https://api.openai.com/v1");
            let model = settings.openai_model.as_deref().unwrap_or("gpt-4o-mini");
            let client = oss_vault::build_ai_http_client()?;

            // Batch translate in chunks of 40 segments so max_tokens never truncates JSON!
            for chunk in segs.chunks_mut(40) {
                if cancel.load(Ordering::Relaxed) {
                    return Err(anyhow!("字幕翻译已取消"));
                }
                let src_lines: Vec<String> = chunk
                    .iter()
                    .enumerate()
                    .map(|(i, s)| format!("{i}: {}", if s.en.is_empty() { &s.zh } else { &s.en }))
                    .collect();
                let prompt = format!(
                    "请将以下编号英文字幕逐条精准翻译为自然流畅的简体中文，严格返回 JSON 数组 [\"译文0\", \"译文1\", ...]（元素个数必须与输入完全一致）：\n{}",
                    src_lines.join("\n")
                );
                let out = sync_ai::stream_openai_completion(
                    &client,
                    base_url,
                    api_key,
                    model,
                    vec![json!({ "role": "user", "content": prompt })],
                    4096,
                    cancel.clone(),
                    |_| {},
                )
                .await?;
                let json_slice = out
                    .find('[')
                    .and_then(|s| out.rfind(']').map(|e| &out[s..=e]))
                    .unwrap_or(&out);
                if let Ok(translations) = serde_json::from_str::<Vec<String>>(json_slice) {
                    for (seg, zh) in chunk.iter_mut().zip(translations.into_iter()) {
                        seg.zh = zh;
                    }
                }
            }

            {
                let conn = open_db(&db_path)?;
                save_cold_asset(&conn, doc_id, None, None, Some(&segs))?;
            }
            if let Ok(cfg) = oss_config_from_settings(&settings) {
                if let Ok(oss_client) = build_http_client() {
                    let _ = push_doc_assets_to_oss(&oss_client, &cfg, doc_id, None, Some(&segs)).await;
                }
            }
            Ok(serde_json::to_value(&segs)?)
        }
        "test_ai_connection" => {
            let api_key = payload
                .get("api_key")
                .and_then(|v| v.as_str())
                .unwrap_or("");
            let base_url = payload
                .get("base_url")
                .and_then(|v| v.as_str())
                .unwrap_or("https://api.openai.com/v1");
            let model = payload
                .get("model")
                .and_then(|v| v.as_str())
                .unwrap_or("gpt-4o-mini");
            let client = oss_vault::build_ai_http_client()?;
            sync_ai::test_ai_connection(&client, base_url, api_key, model).await
        }
        "list_ai_models" => {
            let api_key = payload
                .get("api_key")
                .and_then(|v| v.as_str())
                .unwrap_or("");
            let base_url = payload
                .get("base_url")
                .and_then(|v| v.as_str())
                .unwrap_or("https://api.openai.com/v1");
            let client = build_http_client()?;
            sync_ai::list_ai_models(&client, &db_path, base_url, api_key).await
        }
        "test_readwise_token" => {
            let token = payload
                .get("token")
                .and_then(|v| v.as_str())
                .unwrap_or("");
            let client = build_http_client()?;
            sync_ai::test_readwise_token(&client, token).await
        }
        "synthesize_tts_chunk" => {
            let res = tts_engine::synthesize_tts_chunk_with_cache(&db_path, &payload, cancel).await?;
            Ok(serde_json::to_value(res)?)
        }
        "test_tts_connection" => {
            let mut test_payload = payload.clone();
            if let Some(obj) = test_payload.as_object_mut() {
                if !obj.contains_key("text") {
                    obj.insert(
                        "text".to_string(),
                        json!("你好，这里是 ReaderQ 超拟人文章朗读试听，中英文 Mixed Reading 自然流畅。"),
                    );
                }
                obj.insert("bypass_cache".to_string(), json!(true));
                obj.insert("allow_edge_fallback".to_string(), json!(false));
            }
            let res = tts_engine::synthesize_tts_chunk_with_cache(&db_path, &test_payload, cancel).await?;
            Ok(serde_json::to_value(res)?)
        }
        "download_zonos_models" => {
            let custom_mirror = payload
                .get("mirror_url")
                .and_then(|v| v.as_str())
                .map(|s| s.trim().to_string())
                .filter(|s| !s.is_empty())
                .or_else(|| {
                    open_read_db(&db_path)
                        .ok()
                        .and_then(|c| get_settings(&c).ok())
                        .and_then(|s| s.tts_zonos_mirror_url)
                });
            let status = zonos_tts::download_zonos_models(&db_path, custom_mirror, cancel, |prog| {
                let evt = json!({ "event": "progress", "data": prog }).to_string();
                callback(request_id, 0, to_c_char(evt));
            })
            .await?;
            Ok(serde_json::to_value(status)?)
        }
        "test_oss_connection" => {
            let region = payload
                .get("region")
                .and_then(|v| v.as_str())
                .filter(|v| !v.trim().is_empty())
                .ok_or_else(|| anyhow!("请先填写 OSS Region（如 oss-cn-hangzhou）"))?
                .trim()
                .to_string();
            let bucket = payload
                .get("bucket")
                .and_then(|v| v.as_str())
                .filter(|v| !v.trim().is_empty())
                .ok_or_else(|| anyhow!("请先填写 OSS Bucket 名称"))?
                .trim()
                .to_string();
            let access_key_id = payload
                .get("access_key_id")
                .and_then(|v| v.as_str())
                .filter(|v| !v.trim().is_empty() && !v.contains('•'))
                .ok_or_else(|| anyhow!("请先填写有效的 OSS AccessKey ID"))?
                .trim()
                .to_string();
            let access_key_secret = payload
                .get("access_key_secret")
                .and_then(|v| v.as_str())
                .filter(|v| !v.trim().is_empty() && !v.contains('•'))
                .ok_or_else(|| anyhow!("请先填写有效的 OSS AccessKey Secret"))?
                .trim()
                .to_string();
            let custom_domain = payload
                .get("custom_domain")
                .and_then(|v| v.as_str())
                .map(|s| s.trim().to_string())
                .filter(|s| !s.is_empty());
            let path_prefix = payload
                .get("path_prefix")
                .and_then(|v| v.as_str())
                .filter(|v| !v.trim().is_empty())
                .unwrap_or("readerq")
                .trim_matches('/')
                .to_string();
            let cfg = models::OssConfig {
                region,
                bucket,
                access_key_id,
                access_key_secret,
                custom_domain,
                path_prefix,
            };
            let client = build_http_client()?;
            oss_vault::test_oss_connection(&client, &cfg).await
        }
        "sync_oss_cloud" => {
            let started = std::time::Instant::now();
            let (settings, local_prof) = {
                let conn = open_db(&db_path)?;
                (get_settings(&conn)?, export_local_cloud_profile(&conn)?)
            };
            let cfg = match oss_config_from_settings(&settings) {
                Ok(c) => c,
                Err(e) => {
                    bark_notifier::spawn_sync_error(
                        db_path.clone(),
                        "阿里云 OSS 云端同步".to_string(),
                        "sync_oss_cloud".to_string(),
                        e.to_string(),
                        started.elapsed().as_secs_f64(),
                    );
                    return Err(e);
                }
            };
            let client = build_http_client()?;
            let merged = match sync_profile_with_oss(&client, &cfg, &local_prof).await {
                Ok(m) => {
                    bark_notifier::record_sync_recovery("sync_oss_cloud");
                    m
                }
                Err(e) => {
                    bark_notifier::spawn_sync_error(
                        db_path.clone(),
                        "阿里云 OSS 云端同步".to_string(),
                        "sync_oss_cloud".to_string(),
                        e.to_string(),
                        started.elapsed().as_secs_f64(),
                    );
                    return Err(e);
                }
            };
            let updated_settings = {
                let mut conn = open_db(&db_path)?;
                apply_merged_profile_to_db(&mut conn, &merged)?;
                get_settings(&conn)?
            };
            Ok(json!({
                "synced_ratings": merged.zen_ratings.len(),
                "synced_progress": merged.reading_progress.len(),
                "updated_at": merged.updated_at,
                "settings": updated_settings
            }))
        }
        "test_bark_notification" => {
            bark_notifier::test_bark_notification(&db_path, &payload).await
        }
        "push_encrypted_vault" => {
            let password = payload
                .get("password")
                .and_then(|v| v.as_str())
                .ok_or_else(|| anyhow!("请输入主密码"))?;
            let settings = {
                let conn = open_db(&db_path)?;
                get_settings(&conn)?
            };
            let client = build_http_client()?;
            let url = push_encrypted_settings_vault(&client, &settings, password).await?;
            Ok(json!({ "vault_url": url }))
        }
        "pull_encrypted_vault" => {
            let password = payload
                .get("password")
                .and_then(|v| v.as_str())
                .ok_or_else(|| anyhow!("请输入主密码"))?;
            let cfg: OssConfig = serde_json::from_value(
                payload
                    .get("oss")
                    .cloned()
                    .ok_or_else(|| anyhow!("请填写阿里云 OSS 连接参数"))?,
            )?;
            let client = build_http_client()?;
            let restored = pull_encrypted_settings_vault(&client, &cfg, password).await?;
            let mut map = HashMap::new();
            let val = serde_json::to_value(&restored)?;
            if let Some(obj) = val.as_object() {
                for (k, v) in obj {
                    if !v.is_null() {
                        let s = match v {
                            Value::String(st) => st.clone(),
                            other => other.to_string(),
                        };
                        map.insert(k.clone(), s);
                    }
                }
            }
            let conn = open_db(&db_path)?;
            save_settings_map(&conn, &map)?;
            Ok(serde_json::to_value(get_settings(&conn)?)?)
        }
        "upload_highlight_image" => {
            let doc_id = payload.get("doc_id").and_then(|v| v.as_str()).unwrap_or("misc");
            let img_url = payload
                .get("image_url")
                .and_then(|v| v.as_str())
                .ok_or_else(|| anyhow!("缺少图片地址"))?;
            let src_url = payload.get("source_url").and_then(|v| v.as_str());
            let bytes_b64 = payload.get("image_bytes_b64").and_then(|v| v.as_str());
            let settings = {
                let conn = open_db(&db_path)?;
                get_settings(&conn)?
            };
            let cfg = oss_config_from_settings(&settings)?;
            let client = build_http_client()?;
            let oss_url = upload_highlight_image_to_oss(
                &client, &cfg, doc_id, img_url, src_url, bytes_b64,
            )
            .await?;
            Ok(json!({ "oss_url": oss_url }))
        }
        "flush_outbox" => {
            let started = std::time::Instant::now();
            let settings = {
                let conn = open_db(&db_path)?;
                get_settings(&conn)?
            };
            let client = build_http_client()?;
            let mut flushed = 0usize;
            if let Some(token) = settings.readwise_token.as_deref().filter(|t| !t.trim().is_empty()) {
                match sync_ai::flush_outbox_mutations(&db_path, &client, token).await {
                    Ok(n) => {
                        bark_notifier::record_sync_recovery("flush_outbox");
                        flushed = n;
                    }
                    Err(e) => {
                        bark_notifier::spawn_sync_error(
                            db_path.clone(),
                            "离线变更队列同步".to_string(),
                            "flush_outbox".to_string(),
                            e.to_string(),
                            started.elapsed().as_secs_f64(),
                        );
                    }
                }
            }
            if let Ok(oss_cfg) = oss_config_from_settings(&settings) {
                let local_prof = {
                    let conn = open_db(&db_path)?;
                    export_local_cloud_profile(&conn)?
                };
                match sync_profile_with_oss(&client, &oss_cfg, &local_prof).await {
                    Ok(merged) => {
                        bark_notifier::record_sync_recovery("sync_oss_cloud");
                        if let Ok(mut conn) = open_db(&db_path) {
                            let _ = apply_merged_profile_to_db(&mut conn, &merged);
                        }
                    }
                    Err(e) => {
                        bark_notifier::spawn_sync_error(
                            db_path.clone(),
                            "阿里云 OSS 云端同步".to_string(),
                            "sync_oss_cloud".to_string(),
                            e.to_string(),
                            started.elapsed().as_secs_f64(),
                        );
                    }
                }
            }
            Ok(json!({ "flushed": flushed }))
        }
        "sync_realtime_state" => {
            let started = std::time::Instant::now();
            let settings = {
                let conn = open_db(&db_path)?;
                get_settings(&conn)?
            };
            let client = build_http_client()?;
            let mut rw_res = json!({ "flushed": 0, "updated_docs": 0 });
            if let Some(token) = settings.readwise_token.as_deref().filter(|t| !t.trim().is_empty()) {
                match sync_ai::sync_realtime_readwise_delta(&db_path, &client, token).await {
                    Ok(val) => {
                        bark_notifier::record_sync_recovery("sync_realtime_state");
                        rw_res = val;
                    }
                    Err(e) => {
                        bark_notifier::spawn_sync_error(
                            db_path.clone(),
                            "Readwise 后台增量同步".to_string(),
                            "sync_realtime_state".to_string(),
                            e.to_string(),
                            started.elapsed().as_secs_f64(),
                        );
                    }
                }
            }
            if let Ok(oss_cfg) = oss_config_from_settings(&settings) {
                let local_prof = {
                    let conn = open_db(&db_path)?;
                    export_local_cloud_profile(&conn)?
                };
                match sync_profile_with_oss(&client, &oss_cfg, &local_prof).await {
                    Ok(merged) => {
                        bark_notifier::record_sync_recovery("sync_oss_cloud");
                        if let Ok(mut conn) = open_db(&db_path) {
                            let _ = apply_merged_profile_to_db(&mut conn, &merged);
                        }
                    }
                    Err(e) => {
                        bark_notifier::spawn_sync_error(
                            db_path.clone(),
                            "阿里云 OSS 云端同步".to_string(),
                            "sync_oss_cloud".to_string(),
                            e.to_string(),
                            started.elapsed().as_secs_f64(),
                        );
                    }
                }
            }
            Ok(rw_res)
        }
        "fetch_official_review" => {
            let settings = {
                let conn = open_db(&db_path)?;
                get_settings(&conn)?
            };
            let official = if let Some(ref token) = settings.readwise_token {
                let client = build_http_client()?;
                sync_ai::fetch_official_daily_review(&client, token)
                    .await
                    .ok()
            } else {
                None
            };
            let conn = open_db(&db_path)?;
            Ok(serde_json::to_value(get_local_review_dashboard(
                &conn, official, None, 15,
            )?)?)
        }
        "probe_codex_environment" => {
            let force_auto = payload
                .get("auto_detect_binary")
                .and_then(|v| v.as_bool())
                .unwrap_or(false);
            agent_codex::probe_codex_environment_ex(&db_path, force_auto).await
        }
        "test_mac_codex_bridge" => agent_codex::test_mac_codex_bridge(&db_path).await,
        "setup_readwise_mcp" => {
            let launch_login = payload
                .get("launch_oauth_login")
                .and_then(|v| v.as_bool())
                .unwrap_or(true);
            agent_codex::setup_readwise_mcp_in_codex(&db_path, launch_login).await
        }
        "ensure_desktop_gateway" => agent_codex::ensure_desktop_gateway_state(&db_path).await,
        "stream_agent_rag" => {
            agent_rag::stream_agent_rag_turn(&db_path, &payload, cancel, |evt| {
                callback(request_id, 0, to_c_char(evt.to_string()));
            })
            .await
        }
        "generate_visual_asset" => {
            let asset = agent_image::generate_visual_asset(&db_path, &payload, cancel, |evt| {
                callback(request_id, 0, to_c_char(evt.to_string()));
            })
            .await?;
            Ok(serde_json::to_value(asset)?)
        }
        "ensure_visual_asset_png" => agent_image::ensure_visual_asset_png(&db_path, &payload).await,
        "set_document_cover_asset" => agent_image::set_document_cover_asset(&db_path, &payload).await,
        "refresh_work_profile" => {
            let force = payload.get("force").and_then(|v| v.as_bool()).unwrap_or(true);
            let topics = work_context::refresh_work_research_profile(&db_path, force, cancel, |evt| {
                callback(request_id, 0, to_c_char(evt.to_string()));
            })
            .await?;
            Ok(serde_json::to_value(topics)?)
        }
        "analyze_doc_work_insights" => {
            let doc_id = payload
                .get("document_id")
                .and_then(|v| v.as_str())
                .ok_or_else(|| anyhow!("Missing document_id"))?;
            let force = payload.get("force").and_then(|v| v.as_bool()).unwrap_or(false);
            let ins = work_context::analyze_document_work_insights(&db_path, doc_id, force, cancel, |evt| {
                callback(request_id, 0, to_c_char(evt.to_string()));
            })
            .await?;
            Ok(serde_json::to_value(ins)?)
        }
        "discover_external_work_articles" => {
            let topic_id = payload.get("topic_id").and_then(|v| v.as_str());
            let items = work_context::discover_external_work_articles(&db_path, topic_id, cancel, |evt| {
                callback(request_id, 0, to_c_char(evt.to_string()));
            })
            .await?;
            Ok(serde_json::to_value(items)?)
        }
        "generate_article_quest" => {
            let quest = agent_quest::generate_article_quest(&db_path, &payload, cancel, |evt| {
                callback(request_id, 0, to_c_char(evt.to_string()));
            })
            .await?;
            Ok(serde_json::to_value(quest)?)
        }
        "evaluate_boss_feynman" => {
            agent_quest::evaluate_boss_feynman_answer(&db_path, &payload, cancel).await
        }
        "clean_article_noise" => {
            let cleaned = agent_codex::clean_document_noise_with_agent(
                &db_path,
                &payload,
                cancel,
                |evt| {
                    callback(request_id, 0, to_c_char(evt.to_string()));
                },
            )
            .await?;
            Ok(serde_json::to_value(cleaned)?)
        }
        _ => Err(anyhow!("Unknown async method: {method}")),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::Instant;

    #[test]
    fn test_utf16_highlight_alignment_and_currency_math_safety() {
        let html = r#"
            <article>
                <h1>DeepSeek 推理成本从 $10 降到 $50 之外的数学原理</h1>
                <p>价格区间 $10 to $50 不应被误判为公式，而真正的公式 $E = mc^2$ 会被精准识别！</p>
                <p>第一段包含重复词：知识复利。第二段再次出现：🔑 知识复利！</p>
            </article>
        "#;
        let (plain, blocks) = html_ast::parse_html_to_blocks(html, Some("https://example.com/post"));
        assert!(blocks.len() >= 3);
        // Verify currency `$10 to $50` stayed plain text while `E = mc^2` became a math span!
        if let models::ArticleBlock::Paragraph { spans, .. } = &blocks[1] {
            assert!(spans.iter().any(|s| s.math && s.text.contains("E = mc^2")));
            assert!(spans.iter().any(|s| !s.math && s.text.contains("$10 to $50")));
        } else {
            panic!("Expected paragraph block");
        }

        // Verify second occurrence of "知识复利" after emoji 🔑 keeps exact UTF-16 offset!
        let second_byte = plain.rfind("知识复利").unwrap();
        let second_u16_start = html_ast::utf16_len(&plain[..second_byte]) as i64;
        let second_u16_end = second_u16_start + html_ast::utf16_len("知识复利") as i64;

        let mut hls = vec![models::Highlight {
            id: "h1".into(),
            document_id: "d1".into(),
            text: "知识复利".into(),
            note: "".into(),
            color: "yellow".into(),
            location_start: Some(second_u16_start),
            location_end: Some(second_u16_end),
            created_at: "2026-01-01T00:00:00Z".into(),
            updated_at: "2026-01-01T00:00:00Z".into(),
            readwise_highlight_id: None,
            tags: vec![],
            document_title: None,
            document_author: None,
            source_url: None,
            category: None,
            fsrs_stability: 0.0,
            fsrs_difficulty: 5.0,
            fsrs_due_at: None,
            fsrs_reps: 0,
            fsrs_lapses: 0,
            fsrs_state: 0,
        }];
        html_ast::align_highlights_to_plain_text(&plain, &mut hls);
        assert_eq!(hls[0].location_start, Some(second_u16_start));
        assert_eq!(hls[0].location_end, Some(second_u16_end));
    }

    #[test]
    fn test_aes_gcm_vault_and_subtitle_parser() {
        let secret_json = r#"{"readwise_token":"rw_secret_123","openai_api_key":"sk-xyz"}"#;
        let enc = oss_vault::encrypt_vault_payload("MyMasterPass!", secret_json).unwrap();
        let dec = oss_vault::decrypt_vault_payload("MyMasterPass!", &enc).unwrap();
        assert_eq!(dec, secret_json);
        assert!(oss_vault::decrypt_vault_payload("WrongPass", &enc).is_err());

        // 2-line pure English SRT must NOT put line 1 into `zh`!
        let srt = "1\n00:00:01,000 --> 00:00:04,500\nHello world from line one\nand line two in English\n\n2\n00:00:05,000 --> 00:00:08,000\nThis is bilingual\n这是中文字幕\n";
        let segs = sync_ai::parse_srt_or_json_subtitles(srt);
        assert_eq!(segs.len(), 2);
        assert_eq!(segs[0].zh, "");
        assert!(segs[0].en.contains("line one") && segs[0].en.contains("line two"));
        assert_eq!(segs[1].en, "This is bilingual");
        assert_eq!(segs[1].zh, "这是中文字幕");
    }

    #[test]
    fn test_real_workspace_legacy_db_migration_and_fts5_speed() {
        let legacy_path = Path::new("/Users/niuzhidao/Documents/Program/readerq/data/readerq.db");
        if !legacy_path.exists() {
            return;
        }
        let tmp_db = std::env::temp_dir().join(format!(
            "readerq_v2_migration_test_{}.db",
            std::process::id()
        ));
        let _ = std::fs::remove_file(&tmp_db);
        let mut conn = db::open_db(&tmp_db).unwrap();

        let t0 = Instant::now();
        let report = db::migrate_legacy_db(&mut conn, legacy_path).unwrap();
        let migrate_ms = t0.elapsed().as_millis();
        println!(
            "Migrated real legacy DB in {migrate_ms}ms: {report:?}"
        );
        assert!(report.migrated_documents > 25_000);
        assert!(report.merged_v3_notes > 3_000);
        assert!(report.cleaned_orphan_docs >= 20);

        // Benchmark paginated inbox/all list query (< 5ms on 30k+ real rows!)
        let t_list = Instant::now();
        let page1 = db::query_documents(
            &conn,
            &models::DocumentQuery {
                prioritize_inbox: Some(true),
                limit: Some(50),
                offset: Some(0),
                ..Default::default()
            },
        )
        .unwrap();
        let list_us = t_list.elapsed().as_micros();
        println!("List query (50 docs) took {list_us} µs");
        assert_eq!(page1.len(), 50);
        assert!(list_us < 50_000); // Well under 50ms (typically < 2ms!)

        // Benchmark SQL tag stats (< 15ms vs old 200k JSON.parse!)
        let t_tags = Instant::now();
        let tags = db::get_tag_stats(&conn).unwrap();
        let tags_ms = t_tags.elapsed().as_millis();
        println!("Tag stats ({} tags) took {tags_ms} ms", tags.len());
        assert!(!tags.is_empty());

        let _ = std::fs::remove_file(&tmp_db);
    }

    #[test]
    fn test_document_metadata_update_and_image_ast_spans() {
        let html = r#"
            <img src="https://example.com/banner.png" alt="封面"/>
            <h3>
              三、效率涨了十倍，岗位是多还是少？再看需求
            </h3>
            <p>
              电视降价，已有电视的人大多不会因此买二十台。价格下降会带来多少新增购买，就是采访里说的<strong>需求弹性</strong>。
            </p>
            <img src="https://example.com/chart.png" alt="示意图"/>
        "#;
        let (plain, blocks) = html_ast::parse_html_to_blocks(html, Some("https://example.com"));
        assert_eq!(blocks.len(), 4);
        assert!(!plain.contains('\u{FFFC}'), "plain_text must stay pure text without U+FFFC drift");
        let plain_u16: Vec<u16> = plain.encode_utf16().collect();

        if let models::ArticleBlock::Paragraph {
            char_start,
            char_end,
            spans,
            ..
        } = &blocks[2]
        {
            for sp in spans {
                let slice = String::from_utf16(&plain_u16[sp.char_start..sp.char_end]).unwrap();
                assert_eq!(slice, sp.text, "Every InlineSpan must match plain_text UTF-16 slice");
            }
            // Simulate a highlight whose stored offset drifted -5 chars into the previous heading ("？再看需求")
            let quote = "电视降价，已有电视的人大多不会因此买二十台。价格下降会带来多少新增购买，就是采访里说的需求弹性。";
            let mut hls = vec![models::Highlight {
                id: "hl_drifted".to_string(),
                document_id: "doc_1".to_string(),
                text: quote.to_string(),
                note: String::new(),
                color: "yellow".to_string(),
                location_start: Some((*char_start as i64) - 5),
                location_end: Some((*char_end as i64) - 5),
                created_at: "2026-12-01T00:00:00Z".to_string(),
                updated_at: "2026-12-01T00:00:00Z".to_string(),
                readwise_highlight_id: None,
                tags: vec![],
                document_title: None,
                document_author: None,
                source_url: None,
                category: None,
                fsrs_stability: 0.0,
                fsrs_difficulty: 0.0,
                fsrs_due_at: None,
                fsrs_reps: 0,
                fsrs_lapses: 0,
                fsrs_state: 0,
            }];
            html_ast::align_highlights_to_plain_text(&plain, &mut hls);
            assert_eq!(hls[0].location_start, Some(*char_start as i64));
            assert_eq!(hls[0].location_end, Some(*char_end as i64));
        } else {
            panic!("Expected Paragraph block at index 2");
        }

        let tmp_db = std::env::temp_dir().join(format!(
            "readerq_meta_update_test_{}.db",
            rand::random::<u64>()
        ));
        let mut conn = db::open_db(&tmp_db).unwrap();
        db::upsert_documents_batch(
            &mut conn,
            &[db::DocumentInput {
                id: "doc_meta_1".to_string(),
                title: Some("旧标题".to_string()),
                location: Some("new".to_string()),
                category: Some("article".to_string()),
                ..Default::default()
            }],
        )
        .unwrap();

        let tags = vec!["#AI智能体".to_string(), "架构设计".to_string()];
        let updated = db::update_document_metadata(
            &mut conn,
            "doc_meta_1",
            Some("新标题"),
            Some("Owen Zanzal"),
            Some("更新后的摘要"),
            Some("整篇全局笔记"),
            Some(&tags),
        )
        .unwrap();
        assert_eq!(updated.title, "新标题");
        assert_eq!(updated.author.as_deref(), Some("Owen Zanzal"));
        assert_eq!(updated.tags, vec!["AI智能体".to_string(), "架构设计".to_string()]);

        let by_tag = db::query_documents(
            &conn,
            &models::DocumentQuery {
                tag: Some("ai智能体".to_string()),
                prioritize_inbox: Some(true),
                limit: Some(20),
                offset: Some(0),
                ..Default::default()
            },
        )
        .unwrap();
        assert_eq!(by_tag.len(), 1);

        // Verify reading progress coalesces in outbox and local archive resists stale cloud overwrite while un-flushed
        assert!(db::update_reading_progress(&conn, "doc_meta_1", 0.35).unwrap());
        assert!(db::update_reading_progress(&conn, "doc_meta_1", 0.78).unwrap());
        let prog_rows: i64 = conn
            .query_row(
                "SELECT COUNT(*) FROM outbox_mutations WHERE entity_id = 'doc_meta_1' AND action = 'progress'",
                [],
                |r| r.get(0),
            )
            .unwrap();
        assert_eq!(prog_rows, 1, "Reading progress outbox entries must coalesce to 1 per doc");

        db::move_documents(&mut conn, &["doc_meta_1".to_string()], "archive").unwrap();
        // Simulate stale cloud list response still saying "new" before outbox flushes
        db::upsert_documents_batch(
            &mut conn,
            &[db::DocumentInput {
                id: "doc_meta_1".to_string(),
                title: Some("新标题".to_string()),
                location: Some("new".to_string()),
                category: Some("article".to_string()),
                ..Default::default()
            }],
        )
        .unwrap();
        let after_stale = db::get_document_full(&conn, "doc_meta_1").unwrap().unwrap();
        assert_eq!(
            after_stale.meta.location, "archive",
            "Pending local archive must not be overwritten by stale cloud pull"
        );
        assert!((after_stale.meta.reading_progress - 0.78).abs() < 0.002);

        let _ = std::fs::remove_file(&tmp_db);
    }

    #[test]
    fn test_agentic_work_radar_quest_fsrs_and_svg_pipeline() {
        let tmp_db = std::env::temp_dir().join(format!(
            "readerq_agentic_suite_{}.db",
            rand::random::<u64>()
        ));
        let mut conn = db::open_db(&tmp_db).unwrap();

        // 1. Seed 2 articles (one matching WorkTopic, one unrelated)
        db::upsert_documents_batch(
            &mut conn,
            &[
                db::DocumentInput {
                    id: "doc_mcp_rag".to_string(),
                    title: Some("构建基于 MCP 协议的可溯源智能体架构".to_string()),
                    summary: Some("深入探讨 Model Context Protocol 与零向量 RAG 原句核验机制。".to_string()),
                    html_content: Some(
                        "<article><p>传统向量检索面临分块丢失语境的痛点。</p><p>通过官方 MCP 服务端检索配合客户端原句偏移核验，可以实现零包体膨胀与精准溯源。</p></article>"
                            .to_string(),
                    ),
                    location: Some("new".to_string()),
                    tags: vec!["MCP".to_string(), "Agent".to_string()],
                    ..Default::default()
                },
                db::DocumentInput {
                    id: "doc_cooking".to_string(),
                    title: Some("意大利手工面制作指南".to_string()),
                    summary: Some("面粉水合比例与发酵技巧。".to_string()),
                    location: Some("new".to_string()),
                    ..Default::default()
                },
            ],
        )
        .unwrap();

        // 2. Create active Work/Research Topic
        let topic = models::WorkTopic {
            id: "topic_mcp".to_string(),
            title: "可溯源 MCP 智能体研发".to_string(),
            description: "攻关 Codex 智能体与 Readwise MCP 零向量检索溯源".to_string(),
            keywords: vec!["MCP".to_string(), "溯源".to_string(), "Agent".to_string()],
            source_type: "manual".to_string(),
            priority: 5,
            status: "active".to_string(),
            updated_at: chrono::Utc::now().to_rfc3339(),
        };
        agent_store::upsert_work_topic(&conn, &topic).unwrap();

        // 3. Verify 0ms recommendation & ZenRead `work_focus` rank `doc_mcp_rag` and exclude `doc_cooking`
        let recs = work_context::recommend_work_articles(&conn, None, 5).unwrap();
        assert_eq!(recs.len(), 1);
        assert_eq!(recs[0].document.id, "doc_mcp_rag");
        assert!(recs[0].score >= 50);

        let zen_cards = fsrs_zen::recommend_zen_cards(&conn, "work_focus", None, None).unwrap();
        assert_eq!(zen_cards.len(), 1);
        assert_eq!(zen_cards[0].document_id, "doc_mcp_rag");

        // 4. Verify Quest mistake -> FSRS spaced repetition closed loop
        let enq = agent_quest::enqueue_quest_mistake_to_fsrs(
            &mut conn,
            &json!({
                "document_id": "doc_mcp_rag",
                "quote": "通过官方 MCP 服务端检索配合客户端原句偏移核验，可以实现零包体膨胀与精准溯源。",
                "explanation": "MCP 无需本地维护沉重的向量索引。",
                "question_prompt": "零向量架构的核心优势是什么？",
                "block_index": 1
            }),
        )
        .unwrap();
        assert_eq!(enq.get("enqueued").and_then(|v| v.as_bool()), Some(true));
        let hls = db::get_aligned_highlights_for_document(&conn, "doc_mcp_rag").unwrap();
        assert_eq!(hls.len(), 1);
        assert_eq!(hls[0].fsrs_reps, 1);
        assert!(hls[0].location_start.unwrap_or(0) > 0);

        // 5. Verify Crisp CJK SVG Quote Poster generation & OSS CloudSyncProfile merge
        let svg = agent_image::build_editorial_quote_card_svg(
            "构建基于 MCP 协议的可溯源智能体架构",
            "句句可溯源是知识管理工具的生命线。",
            "ReaderQ 2.0 架构笔记",
        );
        assert!(svg.starts_with("<svg"));
        assert!(svg.contains("句句可溯源是知识管理工具的生命线"));

        let prof = oss_vault::export_local_cloud_profile(&conn).unwrap();
        assert!(prof.work_topics.contains_key("topic_mcp"));

        let _ = std::fs::remove_file(&tmp_db);
    }

    #[test]
    fn test_highlight_update_then_create_never_triggers_fts_constraint() {
        let tmp_db = std::env::temp_dir().join(format!(
            "readerq_hl_fts_lifecycle_{}.db",
            rand::random::<u64>()
        ));
        let mut conn = db::open_db(&tmp_db).unwrap();
        db::upsert_documents_batch(
            &mut conn,
            &[db::DocumentInput {
                id: "doc_or".to_string(),
                title: Some("对话OpenRouter CEO".to_string()),
                html_content: Some(
                    "<article><p>Alex Atallah：同一个模型由不同服务商部署，效果也会明显不同。</p><p>Harry Stebbings：一个Token并不等于另一个Token。</p><p>Alex Atallah：我认同。OpenRouter会帮助用户发现更好的服务商。</p></article>"
                        .to_string(),
                ),
                location: Some("new".to_string()),
                ..Default::default()
            }],
        )
        .unwrap();
        drop(conn);

        // 1. Create hl_1 & hl_2
        dispatch_sync(
            &tmp_db,
            "create_highlight",
            json!({
                "id": "local_hl_1",
                "document_id": "doc_or",
                "text": "Alex Atallah：同一个模型由不同服务商部署，效果也会明显不同。",
                "color": "yellow",
                "tags": ["readerq"]
            }),
        )
        .unwrap();
        dispatch_sync(
            &tmp_db,
            "create_highlight",
            json!({
                "id": "local_hl_2",
                "document_id": "doc_or",
                "text": "Harry Stebbings：一个Token并不等于另一个Token。",
                "color": "green",
                "tags": ["work_insight"]
            }),
        )
        .unwrap();

        // 2. Update hl_1 (this previously omitted `rowid` and poisoned highlights_fts.rowid = 3!)
        dispatch_sync(
            &tmp_db,
            "update_highlight",
            json!({
                "id": "local_hl_1",
                "note": "更新批注内容",
                "color": "blue",
                "tags": ["readerq", "智能路由"]
            }),
        )
        .unwrap();

        // 3. Create hl_3 spanning across paragraphs (previously failed with SQLITE_CONSTRAINT: constraint failed!)
        let res_json = dispatch_sync(
            &tmp_db,
            "create_highlight",
            json!({
                "id": "local_hl_3",
                "document_id": "doc_or",
                "text": "Alex Atallah：我认同。OpenRouter会帮助用户发现更好的服务商。",
                "color": "yellow",
                "tags": ["readerq"]
            }),
        )
        .expect("create_highlight after update_highlight must never fail with constraint failed");
        let parsed: Value = serde_json::from_str(&res_json).unwrap();
        assert_eq!(parsed.get("ok").and_then(|v| v.as_bool()), Some(true));
        assert_eq!(
            parsed
                .get("data")
                .and_then(|v| v.as_array())
                .map(|a| a.len()),
            Some(3)
        );

        // 4. Delete hl_1 and create hl_4 — verify no stale FTS5 rows or constraint errors
        dispatch_sync(&tmp_db, "delete_highlight", json!({ "id": "local_hl_1" })).unwrap();
        dispatch_sync(
            &tmp_db,
            "create_highlight",
            json!({
                "id": "local_hl_4",
                "document_id": "doc_or",
                "text": "第四段补充划线内容。",
                "color": "yellow",
                "tags": ["readerq"]
            }),
        )
        .unwrap();

        let conn = db::open_db(&tmp_db).unwrap();
        let mismatch: i64 = conn
            .query_row(
                "SELECT COUNT(*) FROM highlights_fts f LEFT JOIN highlights h ON h.rowid = f.rowid WHERE h.rowid IS NULL OR h.id != f.hl_id",
                [],
                |r| r.get(0),
            )
            .unwrap();
        let fts_cnt: i64 = conn
            .query_row("SELECT COUNT(*) FROM highlights_fts", [], |r| r.get(0))
            .unwrap();
        assert_eq!(mismatch, 0);
        assert_eq!(fts_cnt, 3);

        let _ = std::fs::remove_file(&tmp_db);
    }

    #[test]
    fn test_bark_settings_roundtrip_and_vault_security() {
        let tmp_db = std::env::temp_dir().join(format!(
            "readerq_bark_settings_test_{}.db",
            std::process::id()
        ));
        let _ = std::fs::remove_file(&tmp_db);

        let conn = db::open_db(&tmp_db).unwrap();
        let mut updates = HashMap::new();
        updates.insert("bark_enabled".to_string(), "true".to_string());
        updates.insert(
            "bark_server_url".to_string(),
            "https://bark.example.workers.dev/privatepathxyz99".to_string(),
        );
        updates.insert("bark_device_key".to_string(), "secret_dev_key_42".to_string());
        updates.insert("bark_group".to_string(), "ReaderQ-Test".to_string());
        updates.insert("bark_is_archive".to_string(), "false".to_string());
        updates.insert("bark_notify_blog_complete".to_string(), "true".to_string());
        updates.insert("bark_notify_blog_error".to_string(), "false".to_string());
        updates.insert("bark_notify_sync_error".to_string(), "true".to_string());
        updates.insert(
            "bark_notify_in_mobile_foreground".to_string(),
            "true".to_string(),
        );
        updates.insert("bark_complete_level".to_string(), "passive".to_string());
        updates.insert("bark_complete_sound".to_string(), "chime".to_string());
        updates.insert("bark_error_level".to_string(), "critical".to_string());
        updates.insert("bark_error_sound".to_string(), "horn".to_string());
        updates.insert(
            "bark_icon".to_string(),
            "https://example.com/icon.png".to_string(),
        );
        updates.insert(
            "bark_custom_url".to_string(),
            "readerq://home".to_string(),
        );
        db::save_settings_map(&conn, &updates).unwrap();

        let loaded = db::get_settings(&conn).unwrap();
        assert!(loaded.bark_enabled);
        assert_eq!(
            loaded.bark_server_url.as_deref(),
            Some("https://bark.example.workers.dev/privatepathxyz99")
        );
        assert_eq!(loaded.bark_device_key.as_deref(), Some("secret_dev_key_42"));
        assert_eq!(loaded.bark_group, "ReaderQ-Test");
        assert!(!loaded.bark_is_archive);
        assert!(loaded.bark_notify_blog_complete);
        assert!(!loaded.bark_notify_blog_error);
        assert!(loaded.bark_notify_sync_error);
        assert!(loaded.bark_notify_in_mobile_foreground);
        assert_eq!(loaded.bark_complete_level, "passive");
        assert_eq!(loaded.bark_complete_sound, "chime");
        assert_eq!(loaded.bark_error_level, "critical");
        assert_eq!(loaded.bark_error_sound, "horn");
        assert_eq!(
            loaded.bark_icon.as_deref(),
            Some("https://example.com/icon.png")
        );
        assert_eq!(loaded.bark_custom_url.as_deref(), Some("readerq://home"));

        // Verify plaintext cloud profile NEVER leaks bark secrets
        let prof = oss_vault::export_local_cloud_profile(&conn).unwrap();
        assert!(!prof.ui_preferences.contains_key("bark_server_url"));
        assert!(!prof.ui_preferences.contains_key("bark_device_key"));

        // Verify AES-256-GCM vault preserves all Bark settings losslessly
        let raw_json = serde_json::to_string(&loaded).unwrap();
        let enc = oss_vault::encrypt_vault_payload("VaultPass#2026", &raw_json).unwrap();
        assert!(!enc.contains("privatepathxyz99"));
        assert!(!enc.contains("secret_dev_key_42"));
        let dec = oss_vault::decrypt_vault_payload("VaultPass#2026", &enc).unwrap();
        let restored: models::AppSettings = serde_json::from_str(&dec).unwrap();
        assert_eq!(restored.bark_server_url, loaded.bark_server_url);
        assert_eq!(restored.bark_device_key, loaded.bark_device_key);
        assert_eq!(restored.bark_group, "ReaderQ-Test");
        assert_eq!(restored.bark_error_level, "critical");

        // Verify runtime state FFI handler
        dispatch_sync(
            &tmp_db,
            "set_client_runtime_state",
            json!({
                "is_foreground": false,
                "platform": "ios",
                "device_name": "iPhone 17"
            }),
        )
        .unwrap();
        let (plat, label, fg) = bark_notifier::current_runtime_snapshot();
        assert_eq!(plat, "ios");
        assert_eq!(label, "📱 iPhone 17");
        assert!(!fg);

        let _ = std::fs::remove_file(&tmp_db);
    }
}
