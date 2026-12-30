use crate::compression::{compress_text, decompress_text, text_fingerprint};
use crate::html_ast::{
    align_highlights_to_plain_text, detect_article_noise_hint, parse_html_to_blocks,
    parse_markdown_to_blocks, protected_highlight_block_indices, rebuild_blocks_excluding_indices,
};
use crate::models::{
    AppSettings, CarPlayCatalogItem, CarPlayCatalogResponse, CleanedBodySpec, DocumentFull,
    DocumentMeta, DocumentQuery, Highlight, LibraryStats, MigrationReport, RssDirectoryTree,
    RssFeedGroupNode, RssFeedSourceNode, SubtitleSegment, TagStat,
};
use anyhow::{Context, Result};
use chrono::Utc;
use once_cell::sync::Lazy;
use rusqlite::{params, Connection, OpenFlags, OptionalExtension};
use serde_json::Value;
use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::Mutex;

static INITIALIZED_DB_PATHS: Lazy<Mutex<HashSet<PathBuf>>> =
    Lazy::new(|| Mutex::new(HashSet::new()));

pub fn open_db(db_path: &Path) -> Result<Connection> {
    if let Some(parent) = db_path.parent() {
        std::fs::create_dir_all(parent).ok();
    }
    let conn = Connection::open(db_path)
        .with_context(|| format!("Failed to open SQLite DB at {}", db_path.display()))?;

    let needs_schema = {
        let guard = INITIALIZED_DB_PATHS.lock().unwrap();
        !guard.contains(db_path)
    };

    if needs_schema {
        conn.execute_batch(
            "
            PRAGMA journal_mode = WAL;
            PRAGMA synchronous = NORMAL;
            PRAGMA temp_store = MEMORY;
            PRAGMA cache_size = -64000;
            PRAGMA mmap_size = 268435456;
            PRAGMA foreign_keys = ON;
            PRAGMA busy_timeout = 6000;
            ",
        )?;
        init_schema(&conn)?;
        if let Ok(mut guard) = INITIALIZED_DB_PATHS.lock() {
            guard.insert(db_path.to_path_buf());
        }
    } else {
        conn.execute_batch(
            "
            PRAGMA synchronous = NORMAL;
            PRAGMA temp_store = MEMORY;
            PRAGMA cache_size = -32000;
            PRAGMA mmap_size = 268435456;
            PRAGMA foreign_keys = ON;
            PRAGMA busy_timeout = 6000;
            ",
        )?;
    }

    Ok(conn)
}

/// Lock-free WAL snapshot reader connection: never blocks on background 100k sync write transactions!
pub fn open_read_db(db_path: &Path) -> Result<Connection> {
    let is_ready = {
        let guard = INITIALIZED_DB_PATHS.lock().unwrap();
        guard.contains(db_path)
    };
    if !is_ready {
        let _ = open_db(db_path)?;
    }

    let conn = Connection::open_with_flags(
        db_path,
        OpenFlags::SQLITE_OPEN_READ_ONLY | OpenFlags::SQLITE_OPEN_NO_MUTEX,
    )
    .with_context(|| format!("Failed to open read-only SQLite DB at {}", db_path.display()))?;

    let _ = conn.execute_batch(
        "
        PRAGMA temp_store = MEMORY;
        PRAGMA cache_size = -32000;
        PRAGMA mmap_size = 268435456;
        ",
    );
    Ok(conn)
}

fn init_schema(conn: &Connection) -> Result<()> {
    conn.execute_batch(
        "
        -- 1. Hot metadata table (NO inline html_content or blog_content!)
        CREATE TABLE IF NOT EXISTS documents_meta (
            id TEXT PRIMARY KEY,
            url TEXT,
            source_url TEXT,
            title TEXT NOT NULL DEFAULT '',
            author TEXT,
            source TEXT,
            category TEXT NOT NULL DEFAULT 'article',
            location TEXT NOT NULL DEFAULT 'new',
            site_name TEXT,
            word_count INTEGER NOT NULL DEFAULT 0,
            reading_time TEXT,
            created_at TEXT,
            updated_at TEXT,
            published_date TEXT,
            saved_at TEXT NOT NULL DEFAULT '',
            summary TEXT,
            notes TEXT,
            image_url TEXT,
            original_image_url TEXT,
            custom_cover_locked INTEGER NOT NULL DEFAULT 0,
            parent_id TEXT,
            reading_progress REAL NOT NULL DEFAULT 0.0,
            last_activity_at TEXT NOT NULL DEFAULT '',
            last_highlighted_at TEXT NOT NULL DEFAULT '',
            highlights_count INTEGER NOT NULL DEFAULT 0,
            has_body INTEGER NOT NULL DEFAULT 0,
            has_blog INTEGER NOT NULL DEFAULT 0,
            has_subtitles INTEGER NOT NULL DEFAULT 0,
            tags_csv TEXT NOT NULL DEFAULT '',
            synced_at TEXT
        );

        -- Covering & composite indexes for sub-millisecond 100k+ queries
        CREATE INDEX IF NOT EXISTS idx_docs_loc_activity
            ON documents_meta(location, last_activity_at DESC);
        CREATE INDEX IF NOT EXISTS idx_docs_active_activity
            ON documents_meta(last_activity_at DESC)
            WHERE parent_id IS NULL AND location NOT IN ('trash', 'archive');
        CREATE INDEX IF NOT EXISTS idx_docs_cat_activity
            ON documents_meta(category, last_activity_at DESC);
        CREATE INDEX IF NOT EXISTS idx_docs_source_url
            ON documents_meta(source_url) WHERE source_url IS NOT NULL AND source_url != '';
        CREATE INDEX IF NOT EXISTS idx_docs_url
            ON documents_meta(url) WHERE url IS NOT NULL AND url != '';
        CREATE INDEX IF NOT EXISTS idx_docs_title
            ON documents_meta(title) WHERE title != '';
        CREATE INDEX IF NOT EXISTS idx_docs_highlighted
            ON documents_meta(highlights_count, last_activity_at DESC) WHERE highlights_count > 0;

        -- 2. Cold compressed body storage (zlib RQZ1 blobs)
        CREATE TABLE IF NOT EXISTS document_bodies (
            document_id TEXT PRIMARY KEY REFERENCES documents_meta(id) ON DELETE CASCADE,
            html_z BLOB,
            blog_z BLOB,
            subtitles_z BLOB,
            cleaned_blocks_z BLOB,
            html_bytes INTEGER NOT NULL DEFAULT 0,
            last_accessed_at TEXT NOT NULL,
            pinned INTEGER NOT NULL DEFAULT 0,
            updated_at TEXT NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_bodies_lru
            ON document_bodies(pinned, last_accessed_at ASC);

        -- 3. Highlights table with O(1) fingerprint deduplication & FSRS v4.5 state
        CREATE TABLE IF NOT EXISTS highlights (
            id TEXT PRIMARY KEY,
            document_id TEXT NOT NULL REFERENCES documents_meta(id) ON DELETE CASCADE,
            text TEXT NOT NULL,
            text_fp TEXT NOT NULL,
            note TEXT NOT NULL DEFAULT '',
            color TEXT NOT NULL DEFAULT 'yellow',
            location_start INTEGER,
            location_end INTEGER,
            created_at TEXT NOT NULL,
            updated_at TEXT NOT NULL,
            readwise_highlight_id TEXT,
            tags_csv TEXT NOT NULL DEFAULT '',
            fsrs_stability REAL NOT NULL DEFAULT 0.0,
            fsrs_difficulty REAL NOT NULL DEFAULT 5.0,
            fsrs_due_at TEXT,
            fsrs_reps INTEGER NOT NULL DEFAULT 0,
            fsrs_lapses INTEGER NOT NULL DEFAULT 0,
            fsrs_state INTEGER NOT NULL DEFAULT 0
        );
        CREATE INDEX IF NOT EXISTS idx_hl_doc_loc
            ON highlights(document_id, location_start ASC, created_at ASC);
        CREATE INDEX IF NOT EXISTS idx_hl_doc_fp
            ON highlights(document_id, text_fp);
        CREATE INDEX IF NOT EXISTS idx_hl_rw_id
            ON highlights(readwise_highlight_id) WHERE readwise_highlight_id IS NOT NULL;
        CREATE INDEX IF NOT EXISTS idx_hl_created
            ON highlights(created_at DESC);
        CREATE INDEX IF NOT EXISTS idx_hl_fsrs_due
            ON highlights(fsrs_due_at ASC);

        -- 4. Normalized tags & join tables (eliminates 200k JSON.parse loops!)
        CREATE TABLE IF NOT EXISTS tags (
            key TEXT PRIMARY KEY,
            name TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS document_tags (
            document_id TEXT NOT NULL REFERENCES documents_meta(id) ON DELETE CASCADE,
            tag_key TEXT NOT NULL,
            used_at TEXT,
            PRIMARY KEY (document_id, tag_key)
        );
        CREATE INDEX IF NOT EXISTS idx_doctags_tag ON document_tags(tag_key, document_id);

        CREATE TABLE IF NOT EXISTS highlight_tags (
            highlight_id TEXT NOT NULL REFERENCES highlights(id) ON DELETE CASCADE,
            tag_key TEXT NOT NULL,
            used_at TEXT,
            PRIMARY KEY (highlight_id, tag_key)
        );
        CREATE INDEX IF NOT EXISTS idx_hltags_tag ON highlight_tags(tag_key, highlight_id);

        -- 5. FTS5 trigram full-text indexes (instant CJK + English search across 100k+ rows!)
        CREATE VIRTUAL TABLE IF NOT EXISTS documents_fts USING fts5(
            doc_id UNINDEXED,
            title,
            author,
            summary,
            notes,
            tags_text,
            tokenize = 'trigram'
        );
        CREATE VIRTUAL TABLE IF NOT EXISTS highlights_fts USING fts5(
            hl_id UNINDEXED,
            doc_id UNINDEXED,
            text,
            note,
            tags_text,
            tokenize = 'trigram'
        );

        -- 6. Offline Outbox Mutation Queue (prevents optimistic race regressions)
        CREATE TABLE IF NOT EXISTS outbox_mutations (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            entity_type TEXT NOT NULL,
            entity_id TEXT NOT NULL,
            action TEXT NOT NULL,
            payload_json TEXT NOT NULL,
            created_at TEXT NOT NULL,
            retry_count INTEGER NOT NULL DEFAULT 0,
            last_error TEXT
        );

        -- 7. Daily Review & Zen Reading & Settings & Sync State
        CREATE TABLE IF NOT EXISTS daily_reviews (
            id TEXT PRIMARY KEY,
            review_date TEXT NOT NULL,
            highlight_id TEXT NOT NULL,
            rating INTEGER NOT NULL DEFAULT 3,
            action TEXT NOT NULL,
            created_at TEXT NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_daily_rev_date ON daily_reviews(review_date, highlight_id);

        CREATE TABLE IF NOT EXISTS review_stats (
            review_date TEXT PRIMARY KEY,
            reviewed_count INTEGER NOT NULL DEFAULT 0,
            target_count INTEGER NOT NULL DEFAULT 15,
            streak_days INTEGER NOT NULL DEFAULT 0,
            completed_at TEXT
        );

        CREATE TABLE IF NOT EXISTS zen_sessions (
            id TEXT PRIMARY KEY,
            questions_json TEXT NOT NULL,
            answers_json TEXT NOT NULL,
            cards_json TEXT NOT NULL,
            created_at TEXT NOT NULL,
            updated_at TEXT NOT NULL
        );

        CREATE TABLE IF NOT EXISTS zen_ratings (
            document_id TEXT PRIMARY KEY,
            rating INTEGER NOT NULL,
            comment TEXT NOT NULL DEFAULT '',
            feedback_tags_json TEXT NOT NULL DEFAULT '[]',
            updated_at TEXT NOT NULL
        );

        CREATE TABLE IF NOT EXISTS settings (
            key TEXT PRIMARY KEY,
            value TEXT NOT NULL
        );

        CREATE TABLE IF NOT EXISTS sync_state (
            key TEXT PRIMARY KEY,
            value TEXT NOT NULL
        );

        -- 8. Agentic ReaderQ Tables (Work/Research Topics, Reading Insights, Sessions, Quests & Assets)
        CREATE TABLE IF NOT EXISTS work_topics (
            id TEXT PRIMARY KEY,
            title TEXT NOT NULL,
            description TEXT NOT NULL DEFAULT '',
            keywords_json TEXT NOT NULL DEFAULT '[]',
            source_type TEXT NOT NULL DEFAULT 'manual',
            priority INTEGER NOT NULL DEFAULT 3,
            status TEXT NOT NULL DEFAULT 'active',
            updated_at TEXT NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_work_topics_status
            ON work_topics(status, priority DESC, updated_at DESC);

        CREATE TABLE IF NOT EXISTS doc_work_insights (
            document_id TEXT PRIMARY KEY,
            profile_hash TEXT NOT NULL DEFAULT '',
            relevance_score INTEGER NOT NULL DEFAULT 0,
            matched_topics_json TEXT NOT NULL DEFAULT '[]',
            top_summary TEXT NOT NULL DEFAULT '',
            actionable_takeaway TEXT NOT NULL DEFAULT '',
            block_annotations_json TEXT NOT NULL DEFAULT '[]',
            updated_at TEXT NOT NULL
        );

        CREATE TABLE IF NOT EXISTS agent_sessions (
            id TEXT PRIMARY KEY,
            bound_doc_id TEXT,
            bound_doc_title TEXT,
            title TEXT NOT NULL DEFAULT '新对话',
            pinned INTEGER NOT NULL DEFAULT 0,
            created_at TEXT NOT NULL,
            updated_at TEXT NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_agent_sessions_doc
            ON agent_sessions(bound_doc_id, updated_at DESC);
        CREATE INDEX IF NOT EXISTS idx_agent_sessions_updated
            ON agent_sessions(pinned DESC, updated_at DESC);

        CREATE TABLE IF NOT EXISTS agent_messages (
            id TEXT PRIMARY KEY,
            session_id TEXT NOT NULL REFERENCES agent_sessions(id) ON DELETE CASCADE,
            role TEXT NOT NULL,
            content TEXT NOT NULL DEFAULT '',
            citations_json TEXT NOT NULL DEFAULT '[]',
            tool_steps_json TEXT NOT NULL DEFAULT '[]',
            generated_assets_json TEXT NOT NULL DEFAULT '[]',
            engine_used TEXT NOT NULL DEFAULT '',
            created_at TEXT NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_agent_messages_session
            ON agent_messages(session_id, created_at ASC);

        CREATE TABLE IF NOT EXISTS article_quests (
            id TEXT PRIMARY KEY,
            document_id TEXT NOT NULL,
            mode TEXT NOT NULL DEFAULT 'native_rpg',
            title TEXT NOT NULL DEFAULT '',
            lore_intro TEXT NOT NULL DEFAULT '',
            stages_json TEXT NOT NULL DEFAULT '[]',
            sandbox_html TEXT,
            sandbox_oss_url TEXT,
            cover_image_url TEXT,
            badge_image_url TEXT,
            best_score INTEGER NOT NULL DEFAULT 0,
            max_score INTEGER NOT NULL DEFAULT 100,
            rarity_unlocked TEXT,
            completed_at TEXT,
            updated_at TEXT NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_article_quests_doc
            ON article_quests(document_id, mode);

        CREATE TABLE IF NOT EXISTS generated_assets (
            id TEXT PRIMARY KEY,
            document_id TEXT,
            highlight_id TEXT,
            asset_type TEXT NOT NULL,
            render_format TEXT NOT NULL DEFAULT 'bitmap',
            title TEXT NOT NULL DEFAULT '',
            prompt TEXT NOT NULL DEFAULT '',
            local_path TEXT,
            oss_url TEXT,
            svg_markup TEXT,
            created_at TEXT NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_generated_assets_doc
            ON generated_assets(document_id, created_at DESC);
        ",
    )?;

    // Seamless idempotent migration for existing databases (never clears user data!)
    let (has_last_hl_col, has_saved_at_col, has_orig_img_col, has_cover_lock_col): (bool, bool, bool, bool) = {
        let mut s = conn.prepare("PRAGMA table_info(documents_meta)")?;
        let cols: Vec<String> = s
            .query_map([], |r| r.get::<_, String>(1))?
            .filter_map(|r| r.ok())
            .collect();
        (
            cols.iter().any(|c| c == "last_highlighted_at"),
            cols.iter().any(|c| c == "saved_at"),
            cols.iter().any(|c| c == "original_image_url"),
            cols.iter().any(|c| c == "custom_cover_locked"),
        )
    };
    if !has_last_hl_col {
        conn.execute_batch(
            "ALTER TABLE documents_meta ADD COLUMN last_highlighted_at TEXT NOT NULL DEFAULT '';",
        )?;
    }
    if !has_saved_at_col {
        conn.execute_batch(
            "ALTER TABLE documents_meta ADD COLUMN saved_at TEXT NOT NULL DEFAULT '';",
        )?;
    }
    if !has_orig_img_col {
        conn.execute_batch("ALTER TABLE documents_meta ADD COLUMN original_image_url TEXT;")?;
    }
    if !has_cover_lock_col {
        conn.execute_batch(
            "ALTER TABLE documents_meta ADD COLUMN custom_cover_locked INTEGER NOT NULL DEFAULT 0;",
        )?;
    }

    let has_cleaned_blocks_col: bool = {
        let mut s = conn.prepare("PRAGMA table_info(document_bodies)")?;
        let cols: Vec<String> = s
            .query_map([], |r| r.get::<_, String>(1))?
            .filter_map(|r| r.ok())
            .collect();
        cols.iter().any(|c| c == "cleaned_blocks_z")
    };
    if !has_cleaned_blocks_col {
        conn.execute_batch(
            "ALTER TABLE document_bodies ADD COLUMN cleaned_blocks_z BLOB;",
        )?;
    }

    // Purge any literal `"null"` / `"undefined"` strings in optional settings & auto-heal `https://null/` asset URLs!
    conn.execute_batch(
        "DELETE FROM settings WHERE TRIM(value) IN ('null', '\"null\"', 'undefined', '\"undefined\"');",
    )?;
    heal_null_domain_oss_urls_in_db(conn);
    conn.execute_batch(
        "
        CREATE INDEX IF NOT EXISTS idx_docs_last_hl
            ON documents_meta(last_highlighted_at DESC, id DESC)
            WHERE highlights_count > 0;
        CREATE INDEX IF NOT EXISTS idx_docs_saved_created
            ON documents_meta(location, saved_at DESC, created_at DESC, id DESC)
            WHERE parent_id IS NULL AND location NOT IN ('trash', 'archive');
        UPDATE documents_meta
        SET saved_at = COALESCE(created_at, '')
        WHERE saved_at = '' AND created_at IS NOT NULL AND created_at != '';
        UPDATE documents_meta
        SET last_highlighted_at = COALESCE(
            (SELECT MAX(created_at) FROM highlights h WHERE h.document_id = documents_meta.id),
            ''
        )
        WHERE highlights_count > 0 AND last_highlighted_at = '';
        ",
    )?;

    // One-time canonical UTC millisecond normalization (`YYYY-MM-DDTHH:MM:SS.sssZ`) across all existing
    // `highlights` & `documents_meta` rows so V3 (`+00:00`) and V2 (`Z`) timestamps sort 100% identically!
    let sort_norm_done: bool = conn
        .query_row(
            "SELECT 1 FROM settings WHERE key = 'cloud_sort_norm_v2'",
            [],
            |_| Ok(true),
        )
        .unwrap_or(false);
    if !sort_norm_done {
        normalize_existing_timestamps_in_place(conn)?;
        conn.execute(
            "INSERT OR REPLACE INTO settings (key, value) VALUES ('cloud_sort_norm_v2', 'true')",
            [],
        )?;
    }

    // One-time seamless upgrade of legacy default `tts_provider = "system"` -> `"edge"` (`zh-CN-XiaoxiaoNeural`)
    let tts_migrated: bool = conn
        .query_row(
            "SELECT 1 FROM settings WHERE key = 'tts_neural_v1_migrated'",
            [],
            |_| Ok(true),
        )
        .unwrap_or(false);
    if !tts_migrated {
        let cur_prov: Option<String> = conn
            .query_row(
                "SELECT value FROM settings WHERE key = 'tts_provider'",
                [],
                |r| r.get(0),
            )
            .ok();
        let unquoted_prov = cur_prov
            .as_deref()
            .and_then(|s| serde_json::from_str::<String>(s).ok())
            .or(cur_prov);
        if unquoted_prov.as_deref().unwrap_or("system") == "system" {
            conn.execute(
                "INSERT OR REPLACE INTO settings (key, value) VALUES ('tts_provider', 'edge')",
                [],
            )?;
            conn.execute(
                "INSERT OR IGNORE INTO settings (key, value) VALUES ('tts_voice', 'zh-CN-XiaoxiaoNeural')",
                [],
            )?;
        }
        conn.execute(
            "INSERT OR REPLACE INTO settings (key, value) VALUES ('tts_neural_v1_migrated', 'true')",
            [],
        )?;
    }

    // Non-destructively repair any historical FTS5 rowid drift (e.g., from legacy update_highlight /
    // update_document_metadata inserts that omitted `rowid`) so creating new highlights or syncing
    // documents can never fail with SQLITE_CONSTRAINT (`constraint failed`).
    let _ = heal_fts5_rowid_drift_in_db(conn);

    Ok(())
}

/// Non-destructively repairs any `highlights_fts` / `documents_fts` rowid drift so every FTS5 rowid
/// matches its parent row's `rowid` 1:1. Leaves all user data tables untouched.
pub fn heal_fts5_rowid_drift_in_db(conn: &Connection) -> Result<(usize, usize)> {
    let hl_drifted: bool = conn
        .query_row(
            "SELECT EXISTS(
                SELECT 1 FROM highlights_fts f
                LEFT JOIN highlights h ON h.rowid = f.rowid
                WHERE h.rowid IS NULL OR h.id != f.hl_id
                LIMIT 1
            ) OR EXISTS(
                SELECT 1 FROM highlights h
                LEFT JOIN highlights_fts f ON f.rowid = h.rowid
                WHERE f.rowid IS NULL
                LIMIT 1
            )",
            [],
            |r| r.get::<_, i64>(0),
        )
        .map(|v| v != 0)
        .unwrap_or(false);

    let mut hl_healed = 0usize;
    if hl_drifted {
        conn.execute_batch("BEGIN IMMEDIATE;")?;
        let res: Result<usize> = (|| {
            let bad_rowids: Vec<i64> = {
                let mut stmt = conn.prepare(
                    "SELECT f.rowid FROM highlights_fts f
                     LEFT JOIN highlights h ON h.rowid = f.rowid
                     WHERE h.rowid IS NULL OR h.id != f.hl_id",
                )?;
                let rows = stmt.query_map([], |r| r.get(0))?;
                rows.filter_map(|r| r.ok()).collect()
            };
            {
                let mut del = conn.prepare("DELETE FROM highlights_fts WHERE rowid = ?1")?;
                for rid in &bad_rowids {
                    del.execute(params![rid])?;
                }
            }
            let inserted = conn.execute(
                "INSERT INTO highlights_fts (rowid, hl_id, doc_id, text, note, tags_text)
                 SELECT h.rowid, h.id, h.document_id, h.text, h.note, REPLACE(h.tags_csv, char(9), ' ')
                 FROM highlights h
                 LEFT JOIN highlights_fts f ON f.rowid = h.rowid
                 WHERE f.rowid IS NULL",
                [],
            )?;
            Ok(bad_rowids.len() + inserted)
        })();
        match res {
            Ok(n) => {
                conn.execute_batch("COMMIT;")?;
                hl_healed = n;
            }
            Err(e) => {
                let _ = conn.execute_batch("ROLLBACK;");
                return Err(e);
            }
        }
    }

    let doc_drifted: bool = conn
        .query_row(
            "SELECT EXISTS(
                SELECT 1 FROM documents_fts f
                LEFT JOIN documents_meta d ON d.rowid = f.rowid
                WHERE d.rowid IS NULL OR d.id != f.doc_id
                LIMIT 1
            ) OR EXISTS(
                SELECT 1 FROM documents_meta d
                LEFT JOIN documents_fts f ON f.rowid = d.rowid
                WHERE f.rowid IS NULL
                LIMIT 1
            )",
            [],
            |r| r.get::<_, i64>(0),
        )
        .map(|v| v != 0)
        .unwrap_or(false);

    let mut doc_healed = 0usize;
    if doc_drifted {
        conn.execute_batch("BEGIN IMMEDIATE;")?;
        let res: Result<usize> = (|| {
            let bad_rowids: Vec<i64> = {
                let mut stmt = conn.prepare(
                    "SELECT f.rowid FROM documents_fts f
                     LEFT JOIN documents_meta d ON d.rowid = f.rowid
                     WHERE d.rowid IS NULL OR d.id != f.doc_id",
                )?;
                let rows = stmt.query_map([], |r| r.get(0))?;
                rows.filter_map(|r| r.ok()).collect()
            };
            {
                let mut del = conn.prepare("DELETE FROM documents_fts WHERE rowid = ?1")?;
                for rid in &bad_rowids {
                    del.execute(params![rid])?;
                }
            }
            let inserted = conn.execute(
                "INSERT INTO documents_fts (rowid, doc_id, title, author, summary, notes, tags_text)
                 SELECT d.rowid, d.id, d.title, COALESCE(d.author, ''), COALESCE(d.summary, ''), COALESCE(d.notes, ''), REPLACE(d.tags_csv, char(9), ' ')
                 FROM documents_meta d
                 LEFT JOIN documents_fts f ON f.rowid = d.rowid
                 WHERE f.rowid IS NULL",
                [],
            )?;
            Ok(bad_rowids.len() + inserted)
        })();
        match res {
            Ok(n) => {
                conn.execute_batch("COMMIT;")?;
                doc_healed = n;
            }
            Err(e) => {
                let _ = conn.execute_batch("ROLLBACK;");
                return Err(e);
            }
        }
    }

    Ok((hl_healed, doc_healed))
}

/// Normalizes any ISO-8601 / RFC3339 timestamp to fixed UTC `YYYY-MM-DDTHH:MM:SS.sssZ`
/// so SQLite lexicographical `ORDER BY ... DESC` and `MAX(...)` never mis-order `+00:00` vs `Z`.
pub fn normalize_iso_utc(raw: &str) -> String {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return String::new();
    }
    if let Ok(dt) = chrono::DateTime::parse_from_rfc3339(trimmed) {
        return dt
            .with_timezone(&Utc)
            .to_rfc3339_opts(chrono::SecondsFormat::Millis, true);
    }
    trimmed.to_string()
}

pub fn now_iso_utc() -> String {
    Utc::now().to_rfc3339_opts(chrono::SecondsFormat::Millis, true)
}

fn heal_null_domain_oss_urls_in_db(conn: &Connection) {
    let read_opt = |k: &str| -> Option<String> {
        conn.query_row("SELECT value FROM settings WHERE key = ?1", params![k], |r| {
            r.get::<_, String>(0)
        })
        .ok()
        .map(|v| serde_json::from_str::<String>(&v).unwrap_or(v))
        .map(|v| v.trim().to_string())
        .filter(|v| !v.is_empty() && !v.eq_ignore_ascii_case("null"))
    };
    let Some(bucket) = read_opt("oss_bucket") else {
        return;
    };
    let Some(region) = read_opt("oss_region") else {
        return;
    };
    let custom = read_opt("oss_custom_domain").filter(|d| d.contains('.'));
    let good_prefix = if let Some(dom) = custom {
        let d = dom.trim_end_matches('/');
        if d.starts_with("http://") || d.starts_with("https://") {
            format!("{d}/")
        } else {
            format!("https://{d}/")
        }
    } else {
        let clean_reg = region.trim_end_matches(".aliyuncs.com");
        format!("https://{bucket}.{clean_reg}.aliyuncs.com/")
    };

    for bad in ["https://null/", "http://null/"] {
        let _ = conn.execute(
            "UPDATE generated_assets SET oss_url = REPLACE(oss_url, ?1, ?2) WHERE oss_url LIKE ?3",
            params![bad, good_prefix, format!("{bad}%")],
        );
        let _ = conn.execute(
            "UPDATE agent_messages SET generated_assets_json = REPLACE(generated_assets_json, ?1, ?2) WHERE generated_assets_json LIKE ?3",
            params![bad, good_prefix, format!("%{bad}%")],
        );
        let _ = conn.execute(
            "UPDATE documents_meta SET image_url = REPLACE(image_url, ?1, ?2) WHERE image_url LIKE ?3",
            params![bad, good_prefix, format!("{bad}%")],
        );
        let _ = conn.execute(
            "UPDATE article_quests SET cover_image_url = REPLACE(cover_image_url, ?1, ?2) WHERE cover_image_url LIKE ?3",
            params![bad, good_prefix, format!("{bad}%")],
        );
        let _ = conn.execute(
            "UPDATE article_quests SET badge_image_url = REPLACE(badge_image_url, ?1, ?2) WHERE badge_image_url LIKE ?3",
            params![bad, good_prefix, format!("{bad}%")],
        );
    }
}

fn normalize_existing_timestamps_in_place(conn: &Connection) -> Result<()> {
    conn.execute_batch("BEGIN IMMEDIATE;")?;
    let res: Result<()> = (|| {
        {
            let mut sel_hl = conn.prepare("SELECT id, created_at FROM highlights")?;
            let rows: Vec<(String, String)> = sel_hl
                .query_map([], |r| Ok((r.get(0)?, r.get(1)?)))?
                .filter_map(|r| r.ok())
                .collect();
            let mut upd_hl =
                conn.prepare("UPDATE highlights SET created_at = ?2 WHERE id = ?1")?;
            for (id, ca) in rows {
                let norm = normalize_iso_utc(&ca);
                if !norm.is_empty() && norm != ca {
                    upd_hl.execute(params![id, norm])?;
                }
            }
        }
        {
            let mut sel_doc = conn.prepare(
                "SELECT id, COALESCE(created_at, ''), COALESCE(updated_at, ''), COALESCE(saved_at, ''), last_activity_at FROM documents_meta",
            )?;
            let rows: Vec<(String, String, String, String, String)> = sel_doc
                .query_map([], |r| {
                    Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?, r.get(4)?))
                })?
                .filter_map(|r| r.ok())
                .collect();
            let mut upd_doc = conn.prepare(
                "UPDATE documents_meta
                 SET created_at = CASE WHEN ?2 != '' THEN ?2 ELSE created_at END,
                     updated_at = CASE WHEN ?3 != '' THEN ?3 ELSE updated_at END,
                     saved_at = CASE WHEN ?4 != '' THEN ?4 ELSE saved_at END,
                     last_activity_at = CASE WHEN ?5 != '' THEN ?5 ELSE last_activity_at END
                 WHERE id = ?1",
            )?;
            for (id, ca, ua, sa, la) in rows {
                let n_ca = normalize_iso_utc(&ca);
                let n_ua = normalize_iso_utc(&ua);
                let raw_sa = if sa.trim().is_empty() { &ca } else { &sa };
                let n_sa = normalize_iso_utc(raw_sa);
                let n_la = normalize_iso_utc(&la);
                if n_ca != ca || n_ua != ua || n_sa != sa || n_la != la {
                    upd_doc.execute(params![id, n_ca, n_ua, n_sa, n_la])?;
                }
            }
        }
        conn.execute_batch(
            "UPDATE documents_meta
             SET highlights_count = (SELECT COUNT(*) FROM highlights h WHERE h.document_id = documents_meta.id),
                 last_highlighted_at = COALESCE(
                     (SELECT MAX(created_at) FROM highlights h WHERE h.document_id = documents_meta.id),
                     ''
                 );",
        )?;
        Ok(())
    })();

    match res {
        Ok(()) => {
            conn.execute_batch("COMMIT;")?;
            Ok(())
        }
        Err(e) => {
            let _ = conn.execute_batch("ROLLBACK;");
            Err(e)
        }
    }
}

/// Parse all 3 historical tag formats (`{"tag": 1}`, `["tag"]`, `{"tag": {"name": "tag"}}`) cleanly.
pub fn parse_tags_flexible(raw: Option<&str>) -> Vec<String> {
    let Some(s) = raw else { return Vec::new() };
    let trimmed = s.trim();
    if trimmed.is_empty() || trimmed == "{}" || trimmed == "[]" || trimmed == "null" {
        return Vec::new();
    }
    let Ok(val) = serde_json::from_str::<Value>(trimmed) else {
        return Vec::new();
    };
    extract_tags_from_value(&val)
}

pub fn extract_tags_from_value(val: &Value) -> Vec<String> {
    let mut out = Vec::new();
    let mut seen = HashSet::new();
    match val {
        Value::Array(arr) => {
            for item in arr {
                let name = match item {
                    Value::String(s) => Some(s.as_str()),
                    Value::Object(map) => map.get("name").and_then(|v| v.as_str()),
                    _ => None,
                };
                if let Some(n) = name {
                    let clean = n.trim().trim_start_matches('#').to_string();
                    if !clean.is_empty() && clean != "0" && seen.insert(clean.to_lowercase()) {
                        out.push(clean);
                    }
                }
            }
        }
        Value::Object(map) => {
            for (k, v) in map {
                let candidate = if let Value::Object(inner) = v {
                    inner
                        .get("name")
                        .and_then(|n| n.as_str())
                        .unwrap_or(k.as_str())
                } else {
                    k.as_str()
                };
                let clean = candidate.trim().trim_start_matches('#').to_string();
                if !clean.is_empty() && clean != "0" && seen.insert(clean.to_lowercase()) {
                    out.push(clean);
                }
            }
        }
        _ => {}
    }
    out
}

pub fn infer_video_category(category: Option<&str>, url: Option<&str>, source_url: Option<&str>) -> String {
    if let Some("video") = category {
        return "video".to_string();
    }
    for u in [source_url, url].into_iter().flatten() {
        let lower = u.to_lowercase();
        if lower.contains("youtube.com/watch")
            || lower.contains("youtu.be/")
            || lower.contains("youtube.com/shorts/")
            || lower.contains("bilibili.com/video/")
        {
            return "video".to_string();
        }
    }
    category
        .filter(|s| !s.trim().is_empty())
        .unwrap_or("article")
        .to_string()
}

pub fn upsert_documents_batch(
    conn: &mut Connection,
    docs: &[DocumentInput],
) -> Result<usize> {
    let tx = conn.transaction()?;
    let now = Utc::now().to_rfc3339();
    let mut count = 0usize;

    {
        let mut meta_stmt = tx.prepare_cached(
            "
            INSERT INTO documents_meta (
                id, url, source_url, title, author, source, category, location,
                site_name, word_count, reading_time, created_at, updated_at,
                published_date, saved_at, summary, notes, image_url, parent_id,
                reading_progress, last_activity_at, has_body, has_blog, tags_csv, synced_at
            ) VALUES (
                ?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8,
                ?9, ?10, ?11, ?12, ?13,
                ?14, ?15, ?16, ?17, ?18, ?19,
                ?20, ?21, ?22, ?23, ?24, ?25
            )
            ON CONFLICT(id) DO UPDATE SET
                url = COALESCE(excluded.url, documents_meta.url),
                source_url = COALESCE(excluded.source_url, documents_meta.source_url),
                title = CASE WHEN excluded.title != '' THEN excluded.title ELSE documents_meta.title END,
                author = COALESCE(excluded.author, documents_meta.author),
                source = COALESCE(excluded.source, documents_meta.source),
                category = CASE WHEN documents_meta.has_subtitles = 1 THEN 'video' ELSE excluded.category END,
                location = CASE
                    WHEN EXISTS (
                        SELECT 1 FROM outbox_mutations m
                        WHERE m.entity_type = 'document'
                          AND m.entity_id = documents_meta.id
                          AND m.action = 'move'
                          AND m.retry_count < 5
                    ) THEN documents_meta.location
                    ELSE COALESCE(excluded.location, documents_meta.location)
                END,
                site_name = COALESCE(excluded.site_name, documents_meta.site_name),
                word_count = CASE WHEN excluded.word_count > 0 THEN excluded.word_count ELSE documents_meta.word_count END,
                reading_time = COALESCE(excluded.reading_time, documents_meta.reading_time),
                created_at = COALESCE(NULLIF(excluded.created_at, ''), documents_meta.created_at),
                updated_at = COALESCE(NULLIF(excluded.updated_at, ''), documents_meta.updated_at),
                published_date = COALESCE(excluded.published_date, documents_meta.published_date),
                saved_at = COALESCE(NULLIF(excluded.saved_at, ''), NULLIF(documents_meta.saved_at, ''), COALESCE(NULLIF(excluded.created_at, ''), '')),
                summary = COALESCE(excluded.summary, documents_meta.summary),
                notes = COALESCE(excluded.notes, documents_meta.notes),
                image_url = CASE
                    WHEN documents_meta.custom_cover_locked = 1 THEN documents_meta.image_url
                    ELSE COALESCE(NULLIF(excluded.image_url, ''), documents_meta.image_url)
                END,
                parent_id = COALESCE(excluded.parent_id, documents_meta.parent_id),
                reading_progress = MAX(documents_meta.reading_progress, excluded.reading_progress),
                last_activity_at = MAX(documents_meta.last_activity_at, excluded.last_activity_at),
                has_body = MAX(documents_meta.has_body, excluded.has_body),
                has_blog = MAX(documents_meta.has_blog, excluded.has_blog),
                tags_csv = excluded.tags_csv,
                synced_at = excluded.synced_at
            ",
        )?;

        let mut del_fts = tx.prepare_cached(
            "DELETE FROM documents_fts WHERE doc_id = ?1 OR rowid = (SELECT rowid FROM documents_meta WHERE id = ?1)",
        )?;
        let mut find_colliding_doc_fts = tx.prepare_cached(
            "SELECT doc_id FROM documents_fts
             WHERE rowid = (SELECT rowid FROM documents_meta WHERE id = ?1) AND doc_id != ?1
             LIMIT 1",
        )?;
        let mut reinsert_doc_fts = tx.prepare_cached(
            "INSERT OR IGNORE INTO documents_fts (rowid, doc_id, title, author, summary, notes, tags_text)
             SELECT d.rowid, d.id, d.title, COALESCE(d.author, ''), COALESCE(d.summary, ''), COALESCE(d.notes, ''), REPLACE(d.tags_csv, char(9), ' ')
             FROM documents_meta d
             WHERE d.id = ?1",
        )?;
        let mut ins_fts = tx.prepare_cached(
            "INSERT INTO documents_fts (rowid, doc_id, title, author, summary, notes, tags_text)
             VALUES ((SELECT rowid FROM documents_meta WHERE id = ?1), ?1, ?2, ?3, ?4, ?5, ?6)",
        )?;
        let mut del_doc_tags =
            tx.prepare_cached("DELETE FROM document_tags WHERE document_id = ?1")?;
        let mut ins_tag =
            tx.prepare_cached("INSERT OR IGNORE INTO tags (key, name) VALUES (?1, ?2)")?;
        let mut ins_doc_tag = tx.prepare_cached(
            "INSERT OR REPLACE INTO document_tags (document_id, tag_key, used_at) VALUES (?1, ?2, ?3)",
        )?;
        let mut upsert_body = tx.prepare_cached(
            "
            INSERT INTO document_bodies (document_id, html_z, blog_z, html_bytes, last_accessed_at, pinned, updated_at)
            VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?5)
            ON CONFLICT(document_id) DO UPDATE SET
                html_z = COALESCE(excluded.html_z, document_bodies.html_z),
                blog_z = COALESCE(excluded.blog_z, document_bodies.blog_z),
                html_bytes = CASE WHEN excluded.html_bytes > 0 THEN excluded.html_bytes ELSE document_bodies.html_bytes END,
                pinned = MAX(document_bodies.pinned, excluded.pinned),
                updated_at = excluded.updated_at
            ",
        )?;

        for doc in docs {
            if doc.id.trim().is_empty() {
                continue;
            }
            let category = infer_video_category(
                doc.category.as_deref(),
                doc.url.as_deref(),
                doc.source_url.as_deref(),
            );
            let location = doc
                .location
                .as_deref()
                .filter(|s| !s.is_empty())
                .unwrap_or("new");
            let norm_created_opt = doc
                .created_at
                .as_deref()
                .map(normalize_iso_utc)
                .filter(|s| !s.is_empty());
            let norm_updated_opt = doc
                .updated_at
                .as_deref()
                .map(normalize_iso_utc)
                .filter(|s| !s.is_empty());
            let norm_saved = doc
                .saved_at
                .as_deref()
                .map(normalize_iso_utc)
                .filter(|s| !s.is_empty())
                .or_else(|| norm_created_opt.clone())
                .unwrap_or_default();

            let raw_activity = doc
                .saved_at
                .as_deref()
                .or(doc.created_at.as_deref())
                .or(doc.updated_at.as_deref())
                .unwrap_or(&now);
            let normalized_act = normalize_iso_utc(raw_activity);
            let activity = if normalized_act.is_empty() {
                now_iso_utc()
            } else {
                normalized_act
            };

            let has_body = doc
                .html_content
                .as_deref()
                .map(|s| !s.trim().is_empty())
                .unwrap_or(false) as i64;
            let has_blog = doc
                .blog_markdown
                .as_deref()
                .map(|s| !s.trim().is_empty())
                .unwrap_or(false) as i64;
            let tags_csv = doc.tags.join("\t");
            let tags_space = doc.tags.join(" ");

            meta_stmt.execute(params![
                doc.id,
                doc.url,
                doc.source_url,
                doc.title.as_deref().unwrap_or(""),
                doc.author,
                doc.source,
                category,
                location,
                doc.site_name,
                doc.word_count.unwrap_or(0),
                doc.reading_time,
                norm_created_opt,
                norm_updated_opt,
                doc.published_date,
                norm_saved,
                doc.summary,
                doc.notes,
                doc.image_url,
                doc.parent_id,
                doc.reading_progress.unwrap_or(0.0),
                activity,
                has_body,
                has_blog,
                tags_csv,
                now,
            ])?;

            let displaced_doc_id: Option<String> = find_colliding_doc_fts
                .query_row(params![doc.id], |r| r.get(0))
                .optional()?;
            del_fts.execute(params![doc.id])?;
            ins_fts.execute(params![
                doc.id,
                doc.title.as_deref().unwrap_or(""),
                doc.author.as_deref().unwrap_or(""),
                doc.summary.as_deref().unwrap_or(""),
                doc.notes.as_deref().unwrap_or(""),
                tags_space,
            ])?;
            if let Some(other_id) = displaced_doc_id {
                let _ = del_fts.execute(params![other_id]);
                let _ = reinsert_doc_fts.execute(params![other_id]);
            }

            del_doc_tags.execute(params![doc.id])?;
            for t in &doc.tags {
                let key = t.trim().to_lowercase();
                if !key.is_empty() {
                    ins_tag.execute(params![key, t.trim()])?;
                    ins_doc_tag.execute(params![doc.id, key, activity])?;
                }
            }

            if has_body == 1 || has_blog == 1 {
                let html_z = match doc.html_content.as_deref().filter(|s| !s.trim().is_empty()) {
                    Some(h) => Some(compress_text(h)?),
                    None => None,
                };
                let blog_z = match doc.blog_markdown.as_deref().filter(|s| !s.trim().is_empty()) {
                    Some(b) => Some(compress_text(b)?),
                    None => None,
                };
                let html_bytes = html_z.as_ref().map(|v| v.len() as i64).unwrap_or(0);
                let pinned = (location == "new" || location == "later" || has_blog == 1) as i64;
                upsert_body.execute(params![doc.id, html_z, blog_z, html_bytes, now, pinned])?;
            }

            count += 1;
        }
    }

    tx.commit()?;
    Ok(count)
}

#[derive(Debug, Clone, Default)]
pub struct DocumentInput {
    pub id: String,
    pub url: Option<String>,
    pub source_url: Option<String>,
    pub title: Option<String>,
    pub author: Option<String>,
    pub source: Option<String>,
    pub category: Option<String>,
    pub location: Option<String>,
    pub site_name: Option<String>,
    pub word_count: Option<i64>,
    pub reading_time: Option<String>,
    pub created_at: Option<String>,
    pub updated_at: Option<String>,
    pub published_date: Option<String>,
    pub saved_at: Option<String>,
    pub summary: Option<String>,
    pub notes: Option<String>,
    pub image_url: Option<String>,
    pub parent_id: Option<String>,
    pub reading_progress: Option<f64>,
    pub html_content: Option<String>,
    pub blog_markdown: Option<String>,
    pub tags: Vec<String>,
}

#[derive(Debug, Clone)]
pub struct HighlightInput {
    pub id: String,
    pub document_id: String,
    pub text: String,
    pub note: String,
    pub color: String,
    pub location_start: Option<i64>,
    pub location_end: Option<i64>,
    pub created_at: String,
    pub readwise_highlight_id: Option<String>,
    pub tags: Vec<String>,
}

fn id_priority(id: &str) -> u8 {
    if id.starts_with("local_") {
        1
    } else if id.starts_with("readwise-v2-") || id.chars().all(|c| c.is_ascii_digit()) {
        2
    } else {
        3 // Readwise V3 ULID / UUID
    }
}

/// O(1) indexed highlight batch upsert with automatic deduplication across V3 ULID and V2 integer IDs.
pub fn upsert_highlights_batch(
    conn: &mut Connection,
    items: &[HighlightInput],
) -> Result<(usize, usize)> {
    let tx = conn.transaction()?;
    let now = Utc::now().to_rfc3339();
    let mut upserted = 0usize;
    let mut deduplicated = 0usize;
    let mut affected_docs: HashSet<String> = HashSet::new();

    {
        let mut find_dup = tx.prepare_cached(
            "SELECT id, note, tags_csv, readwise_highlight_id, location_start, location_end FROM highlights WHERE document_id = ?1 AND text_fp = ?2 LIMIT 1",
        )?;
        let mut find_by_rwid = tx.prepare_cached(
            "SELECT id, note, tags_csv, location_start, location_end FROM highlights WHERE readwise_highlight_id = ?1 LIMIT 1",
        )?;
        let mut upsert_stmt = tx.prepare_cached(
            "
            INSERT INTO highlights (
                id, document_id, text, text_fp, note, color, location_start, location_end,
                created_at, updated_at, readwise_highlight_id, tags_csv, fsrs_due_at
            ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?9)
            ON CONFLICT(id) DO UPDATE SET
                document_id = excluded.document_id,
                text = excluded.text,
                text_fp = excluded.text_fp,
                note = CASE WHEN excluded.note != '' THEN excluded.note ELSE highlights.note END,
                color = COALESCE(excluded.color, highlights.color),
                location_start = COALESCE(excluded.location_start, highlights.location_start),
                location_end = COALESCE(excluded.location_end, highlights.location_end),
                created_at = excluded.created_at,
                updated_at = excluded.updated_at,
                readwise_highlight_id = COALESCE(excluded.readwise_highlight_id, highlights.readwise_highlight_id),
                tags_csv = excluded.tags_csv
            ",
        )?;
        let mut del_hl = tx.prepare_cached("DELETE FROM highlights WHERE id = ?1")?;
        let mut del_fts_by_rowid = tx.prepare_cached(
            "DELETE FROM highlights_fts WHERE hl_id = ?1 OR rowid = (SELECT rowid FROM highlights WHERE id = ?1)",
        )?;
        let mut find_colliding_hl_fts = tx.prepare_cached(
            "SELECT hl_id FROM highlights_fts
             WHERE rowid = (SELECT rowid FROM highlights WHERE id = ?1) AND hl_id != ?1
             LIMIT 1",
        )?;
        let mut reinsert_hl_fts = tx.prepare_cached(
            "INSERT OR IGNORE INTO highlights_fts (rowid, hl_id, doc_id, text, note, tags_text)
             SELECT h.rowid, h.id, h.document_id, h.text, h.note, REPLACE(h.tags_csv, char(9), ' ')
             FROM highlights h
             WHERE h.id = ?1",
        )?;
        let mut ins_fts = tx.prepare_cached(
            "INSERT INTO highlights_fts (rowid, hl_id, doc_id, text, note, tags_text)
             VALUES ((SELECT rowid FROM highlights WHERE id = ?1), ?1, ?2, ?3, ?4, ?5)",
        )?;
        let mut del_hl_tags =
            tx.prepare_cached("DELETE FROM highlight_tags WHERE highlight_id = ?1")?;
        let mut ins_tag =
            tx.prepare_cached("INSERT OR IGNORE INTO tags (key, name) VALUES (?1, ?2)")?;
        let mut ins_hl_tag = tx.prepare_cached(
            "INSERT OR REPLACE INTO highlight_tags (highlight_id, tag_key, used_at) VALUES (?1, ?2, ?3)",
        )?;

        for hl in items {
            if hl.document_id.is_empty() || hl.text.trim().is_empty() {
                continue;
            }
            let fp = text_fingerprint(&hl.text);
            let mut target_id = hl.id.clone();
            let mut merged_note = hl.note.clone();
            let mut merged_rw_id = hl.readwise_highlight_id.clone();
            let mut merged_loc_start = hl.location_start;
            let mut merged_loc_end = hl.location_end;
            let mut merged_tags: Vec<String> = hl.tags.clone();

            // Check duplicate by readwise_highlight_id or (document_id, text_fp)
            let existing: Option<(String, String, String, Option<String>, Option<i64>, Option<i64>)> =
                if let Some(ref rwid) = hl.readwise_highlight_id {
                    find_by_rwid
                        .query_row(params![rwid], |r| {
                            Ok((
                                r.get(0)?,
                                r.get(1)?,
                                r.get(2)?,
                                Some(rwid.clone()),
                                r.get(3)?,
                                r.get(4)?,
                            ))
                        })
                        .optional()?
                } else {
                    None
                }
                .or(find_dup
                    .query_row(params![hl.document_id, fp], |r| {
                        Ok((
                            r.get(0)?,
                            r.get(1)?,
                            r.get(2)?,
                            r.get(3)?,
                            r.get(4)?,
                            r.get(5)?,
                        ))
                    })
                    .optional()?);

            if let Some((ex_id, ex_note, ex_tags_csv, ex_rwid, ex_ls, ex_le)) = existing {
                if ex_id != hl.id {
                    deduplicated += 1;
                    if merged_note.is_empty() {
                        merged_note = ex_note;
                    }
                    if merged_rw_id.is_none() {
                        merged_rw_id = ex_rwid;
                    }
                    if merged_loc_start.is_none() {
                        merged_loc_start = ex_ls;
                    }
                    if merged_loc_end.is_none() {
                        merged_loc_end = ex_le;
                    }
                    for t in ex_tags_csv.split('\t').filter(|s| !s.is_empty()) {
                        if !merged_tags.iter().any(|m| m.eq_ignore_ascii_case(t)) {
                            merged_tags.push(t.to_string());
                        }
                    }
                    if id_priority(&ex_id) >= id_priority(&hl.id) {
                        target_id = ex_id;
                    } else {
                        del_fts_by_rowid.execute(params![ex_id])?;
                        del_hl.execute(params![ex_id])?;
                    }
                }
            }

            let tags_csv = merged_tags.join("\t");
            let tags_space = merged_tags.join(" ");
            let normalized_created = {
                let n = normalize_iso_utc(&hl.created_at);
                if n.is_empty() {
                    now_iso_utc()
                } else {
                    n
                }
            };

            upsert_stmt.execute(params![
                target_id,
                hl.document_id,
                hl.text,
                fp,
                merged_note,
                if hl.color.is_empty() {
                    "yellow"
                } else {
                    &hl.color
                },
                merged_loc_start,
                merged_loc_end,
                normalized_created,
                now,
                merged_rw_id,
                tags_csv,
            ])?;

            let displaced_hl_id: Option<String> = find_colliding_hl_fts
                .query_row(params![target_id], |r| r.get(0))
                .optional()?;
            del_fts_by_rowid.execute(params![target_id])?;
            ins_fts.execute(params![
                target_id,
                hl.document_id,
                hl.text,
                merged_note,
                tags_space
            ])?;
            if let Some(other_id) = displaced_hl_id {
                let _ = del_fts_by_rowid.execute(params![other_id]);
                let _ = reinsert_hl_fts.execute(params![other_id]);
            }

            del_hl_tags.execute(params![target_id])?;
            for t in &merged_tags {
                let key = t.trim().to_lowercase();
                if !key.is_empty() {
                    ins_tag.execute(params![key, t.trim()])?;
                    ins_hl_tag.execute(params![target_id, key, normalized_created])?;
                }
            }

            affected_docs.insert(hl.document_id.clone());
            upserted += 1;
        }

        // Maintain precomputed highlights_count, last_highlighted_at & last_activity_at on affected documents!
        let mut sync_doc_stats = tx.prepare_cached(
            "
            UPDATE documents_meta
            SET highlights_count = (SELECT COUNT(*) FROM highlights WHERE document_id = ?1),
                last_highlighted_at = COALESCE(
                    (SELECT MAX(created_at) FROM highlights WHERE document_id = ?1),
                    ''
                ),
                last_activity_at = MAX(
                    documents_meta.last_activity_at,
                    COALESCE((SELECT MAX(created_at) FROM highlights WHERE document_id = ?1), '')
                )
            WHERE id = ?1
            ",
        )?;
        for doc_id in affected_docs {
            sync_doc_stats.execute(params![doc_id])?;
        }
    }

    tx.commit()?;
    Ok((upserted, deduplicated))
}

/// Sub-millisecond paginated document query across 100,000+ rows!
pub fn query_documents(conn: &Connection, q: &DocumentQuery) -> Result<Vec<DocumentMeta>> {
    let limit = q.limit.unwrap_or(50).clamp(1, 500);
    let offset = q.offset.unwrap_or(0).max(0);

    let mut from_and_joins = String::from("FROM documents_meta d ");
    let mut where_clauses = vec!["d.parent_id IS NULL".to_string(), "d.title != ''".to_string()];
    let mut bind_values: Vec<rusqlite::types::Value> = Vec::new();

    // Tag join (uses covering index idx_doctags_tag!)
    if let Some(ref tag) = q.tag.as_ref().map(|s| s.trim()).filter(|s| !s.is_empty()) {
        from_and_joins.push_str("INNER JOIN document_tags dt ON dt.document_id = d.id ");
        bind_values.push(rusqlite::types::Value::Text(tag.to_lowercase()));
        where_clauses.push(format!("dt.tag_key = ?{}", bind_values.len()));
    }

    // FTS5 trigram search (>= 3 chars uses FTS5 index; 1-2 chars uses fast substring fallback)
    if let Some(ref raw_search) = q.search.as_ref().map(|s| s.trim()).filter(|s| !s.is_empty()) {
        let char_count = raw_search.chars().count();
        if char_count >= 3 {
            let escaped = format!("\"{}\"", raw_search.replace('"', "\"\""));
            bind_values.push(rusqlite::types::Value::Text(escaped));
            let p_idx = bind_values.len();
            where_clauses.push(format!(
                "d.id IN (SELECT doc_id FROM documents_fts WHERE documents_fts MATCH ?{p_idx})"
            ));
        } else {
            let pat = format!("%{raw_search}%");
            bind_values.push(rusqlite::types::Value::Text(pat));
            let p_idx = bind_values.len();
            where_clauses.push(format!(
                "(d.title LIKE ?{p_idx} OR d.author LIKE ?{p_idx} OR d.tags_csv LIKE ?{p_idx})"
            ));
        }
    }

    let explicit_loc = q
        .location
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty() && *s != "all" && *s != "home");

    if let Some(loc) = explicit_loc {
        bind_values.push(rusqlite::types::Value::Text(loc.to_string()));
        where_clauses.push(format!("d.location = ?{}", bind_values.len()));
    } else {
        // Pure Curated Stream (`all` / `home`): excludes trash, archive, and unhighlighted RSS noise,
        // while automatically surfacing ANY RSS article that the user has highlighted/annotated!
        where_clauses.push("d.location NOT IN ('trash', 'archive')".to_string());
        if q.search.as_deref().map(str::trim).unwrap_or("").is_empty() {
            where_clauses.push("(d.location != 'feed' OR d.highlights_count > 0)".to_string());
        }
    }

    if let Some(ref cat) = q
        .category
        .as_ref()
        .map(|s| s.trim())
        .filter(|s| !s.is_empty() && *s != "all")
    {
        bind_values.push(rusqlite::types::Value::Text(cat.to_string()));
        where_clauses.push(format!("d.category = ?{}", bind_values.len()));
    }

    if q.only_with_highlights == Some(true) {
        where_clauses.push("d.highlights_count > 0".to_string());
    }

    if q.unread_only == Some(true) {
        where_clauses.push("d.reading_progress < 0.85".to_string());
    }

    if q.only_with_blog == Some(true) {
        where_clauses.push("d.has_blog = 1".to_string());
    }

    let where_sql = where_clauses.join(" AND ");
    let base_cols = "d.id, d.url, d.source_url, d.title, d.author, d.source, d.category, d.location,
                     d.site_name, d.word_count, d.reading_time, d.created_at, d.updated_at,
                     d.published_date, d.summary, d.notes, d.image_url, d.parent_id,
                     d.reading_progress, d.last_activity_at, d.highlights_count,
                     d.has_body, d.has_blog, d.has_subtitles, d.tags_csv, d.last_highlighted_at";

    let mut sql = match explicit_loc {
        Some("archive") | Some("trash") => {
            format!(
                "SELECT {base_cols} {from_and_joins} WHERE {where_sql}
                 ORDER BY COALESCE(NULLIF(d.updated_at, ''), d.last_activity_at) DESC, d.id DESC"
            )
        }
        Some("feed") => {
            format!(
                "SELECT {base_cols} {from_and_joins} WHERE {where_sql}
                 ORDER BY
                    (CASE WHEN d.highlights_count > 0 AND d.last_highlighted_at != '' THEN 0 ELSE 1 END) ASC,
                    (CASE WHEN d.highlights_count > 0 AND d.last_highlighted_at != '' THEN d.last_highlighted_at ELSE '' END) DESC,
                    COALESCE(NULLIF(d.published_date, ''), NULLIF(d.saved_at, ''), NULLIF(d.created_at, ''), d.last_activity_at) DESC,
                    d.id DESC"
            )
        }
        Some(_) => {
            // Explicit Inbox (`new`), Later (`later`), or Shortlist (`shortlist`):
            // Pure cloud saved_at / created_at order so macOS & iOS Library tabs match 100%!
            if q.only_with_highlights == Some(true) {
                format!(
                    "SELECT {base_cols} {from_and_joins} WHERE {where_sql}
                     ORDER BY d.last_highlighted_at DESC, COALESCE(NULLIF(d.saved_at, ''), NULLIF(d.created_at, ''), '') DESC, d.id DESC"
                )
            } else {
                format!(
                    "SELECT {base_cols} {from_and_joins} WHERE {where_sql}
                     ORDER BY COALESCE(NULLIF(d.saved_at, ''), NULLIF(d.created_at, ''), '') DESC, d.id DESC"
                )
            }
        }
        None => {
            if q.only_with_highlights == Some(true) {
                format!(
                    "SELECT {base_cols} {from_and_joins} WHERE {where_sql}
                     ORDER BY d.last_highlighted_at DESC, d.id DESC"
                )
            } else {
                // Curated Home Stream (`探索`: Top 6 `今日精选` = top 6 most recently highlighted;
                // Row 7+ `探索馆藏` = pure cloud `saved_at / created_at` DESC so 2024 highlighted books
                // never bury newly saved 2026 articles, and macOS & iOS stay 100% identical!)
                let inbox_tier = if q.prioritize_inbox == Some(true) {
                    "(CASE WHEN location = 'new' THEN 0 ELSE 1 END) ASC,"
                } else {
                    ""
                };
                format!(
                    "WITH filtered AS (
                        SELECT {base_cols}, d.saved_at,
                               CASE
                                   WHEN d.highlights_count > 0 AND d.last_highlighted_at != ''
                                   THEN ROW_NUMBER() OVER (
                                       PARTITION BY (CASE WHEN d.highlights_count > 0 AND d.last_highlighted_at != '' THEN 1 ELSE 0 END)
                                       ORDER BY d.last_highlighted_at DESC, d.id DESC
                                   )
                                   ELSE 999999
                               END AS hl_rank
                        {from_and_joins}
                        WHERE {where_sql}
                    )
                    SELECT id, url, source_url, title, author, source, category, location,
                           site_name, word_count, reading_time, created_at, updated_at,
                           published_date, summary, notes, image_url, parent_id,
                           reading_progress, last_activity_at, highlights_count,
                           has_body, has_blog, has_subtitles, tags_csv, last_highlighted_at
                    FROM filtered
                    ORDER BY
                        (CASE WHEN hl_rank <= 6 THEN 0 ELSE 1 END) ASC,
                        (CASE WHEN hl_rank <= 6 THEN hl_rank ELSE 999999 END) ASC,
                        {inbox_tier}
                        COALESCE(NULLIF(saved_at, ''), NULLIF(created_at, ''), '') DESC,
                        id DESC"
                )
            }
        }
    };

    let active_feed_filter = q
        .feed_filter
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty() && *s != "all");

    if let Some(ff) = active_feed_filter {
        let mut stmt = conn.prepare(&sql)?;
        let rows = stmt.query_map(rusqlite::params_from_iter(bind_values), row_to_doc_meta)?;
        let mut out = Vec::new();
        let mut skipped = 0usize;
        let skip_target = offset.max(0) as usize;
        let take_target = limit.max(1) as usize;
        for r in rows {
            let doc = r?;
            if matches_rss_feed_filter(&doc, ff) {
                if skipped < skip_target {
                    skipped += 1;
                    continue;
                }
                out.push(doc);
                if out.len() >= take_target {
                    break;
                }
            }
        }
        return Ok(out);
    }

    bind_values.push(rusqlite::types::Value::Integer(limit));
    let lim_idx = bind_values.len();
    bind_values.push(rusqlite::types::Value::Integer(offset));
    let off_idx = bind_values.len();
    sql.push_str(&format!(" LIMIT ?{lim_idx} OFFSET ?{off_idx}"));

    let mut stmt = conn.prepare(&sql)?;
    let rows = stmt.query_map(rusqlite::params_from_iter(bind_values), row_to_doc_meta)?;
    let mut out = Vec::new();
    for r in rows {
        out.push(r?);
    }
    Ok(out)
}

const WORK_TOPIC_DOCUMENT_COLUMNS: &str =
    "d.id, d.url, d.source_url, d.title, d.author, d.source, d.category, d.location,
     d.site_name, d.word_count, d.reading_time, d.created_at, d.updated_at,
     d.published_date, d.summary, d.notes, d.image_url, d.parent_id,
     d.reading_progress, d.last_activity_at, d.highlights_count,
     d.has_body, d.has_blog, d.has_subtitles, d.tags_csv, d.last_highlighted_at";

/// Cross-device deterministic candidate lookup for Work/Research Topic recommendations:
/// matches ONLY pure cloud metadata (`title`, `summary`, `tags_csv`) — NEVER locally downloaded
/// body FTS or device-local `last_activity_at` — and orders strictly by canonical cloud
/// `published_date / saved_at / created_at DESC, id DESC` so macOS and iOS yield identical sets.
pub fn query_work_topic_candidates(
    conn: &Connection,
    keyword: Option<&str>,
    location_filter: Option<&str>,
    limit: usize,
) -> Result<Vec<DocumentMeta>> {
    let mut where_clauses = vec!["d.parent_id IS NULL".to_string(), "d.title != ''".to_string()];
    let mut bind_values: Vec<rusqlite::types::Value> = Vec::new();

    let explicit_loc = location_filter
        .map(str::trim)
        .filter(|s| !s.is_empty() && *s != "all" && *s != "home");
    if let Some(loc) = explicit_loc {
        bind_values.push(rusqlite::types::Value::Text(loc.to_string()));
        where_clauses.push(format!("d.location = ?{}", bind_values.len()));
    } else {
        where_clauses.push("d.location NOT IN ('trash', 'archive')".to_string());
    }

    if let Some(kw) = keyword.map(str::trim).filter(|s| !s.is_empty()) {
        let pat = format!("%{}%", kw.to_lowercase());
        bind_values.push(rusqlite::types::Value::Text(pat));
        let p = bind_values.len();
        where_clauses.push(format!(
            "(LOWER(d.title) LIKE ?{p} OR LOWER(COALESCE(d.summary, '')) LIKE ?{p} OR LOWER(COALESCE(d.tags_csv, '')) LIKE ?{p})"
        ));
    }

    bind_values.push(rusqlite::types::Value::Integer(limit.clamp(1, 300) as i64));
    let lim_idx = bind_values.len();

    let sql = format!(
        "SELECT {WORK_TOPIC_DOCUMENT_COLUMNS}
         FROM documents_meta d
         WHERE {}
         ORDER BY COALESCE(NULLIF(d.published_date, ''), NULLIF(d.saved_at, ''), NULLIF(d.created_at, ''), '') DESC, d.id DESC
         LIMIT ?{lim_idx}",
        where_clauses.join(" AND ")
    );

    let mut stmt = conn.prepare(&sql)?;
    let rows = stmt.query_map(rusqlite::params_from_iter(bind_values), row_to_doc_meta)?;
    let mut out = Vec::new();
    for r in rows {
        out.push(r?);
    }
    Ok(out)
}

pub fn query_work_topic_resonances(
    conn: &Connection,
    profile_hash: &str,
) -> Result<Vec<(DocumentMeta, i64, Vec<String>)>> {
    let mut stmt = conn.prepare(&format!(
        "SELECT {WORK_TOPIC_DOCUMENT_COLUMNS}, i.relevance_score, i.matched_topics_json
         FROM doc_work_insights i JOIN documents_meta d ON d.id = i.document_id
         WHERE i.profile_hash = ?1 AND i.relevance_score >= 20
           AND d.parent_id IS NULL AND d.title != ''
           AND d.location NOT IN ('trash', 'archive')"
    ))?;
    let rows = stmt.query_map([profile_hash], |row| {
        let topics: String = row.get(27)?;
        Ok((
            row_to_doc_meta(row)?,
            row.get(26)?,
            serde_json::from_str(&topics).unwrap_or_default(),
        ))
    })?;
    Ok(rows.collect::<rusqlite::Result<_>>()?)
}

pub fn row_to_doc_meta(row: &rusqlite::Row) -> rusqlite::Result<DocumentMeta> {
    let tags_csv: String = row.get(24)?;
    let tags = if tags_csv.is_empty() {
        Vec::new()
    } else {
        tags_csv.split('\t').map(|s| s.to_string()).collect()
    };
    let last_highlighted_at: String = row.get(25).unwrap_or_default();
    Ok(DocumentMeta {
        id: row.get(0)?,
        url: row.get(1)?,
        source_url: row.get(2)?,
        title: row.get(3)?,
        author: row.get(4)?,
        source: row.get(5)?,
        category: row.get(6)?,
        location: row.get(7)?,
        site_name: row.get(8)?,
        word_count: row.get(9)?,
        reading_time: row.get(10)?,
        created_at: row.get(11)?,
        updated_at: row.get(12)?,
        published_date: row.get(13)?,
        summary: row.get(14)?,
        notes: row.get(15)?,
        image_url: row.get(16)?,
        parent_id: row.get(17)?,
        reading_progress: row.get(18)?,
        last_activity_at: row.get(19)?,
        last_highlighted_at,
        highlights_count: row.get(20)?,
        has_body: row.get::<_, i64>(21)? != 0,
        has_blog: row.get::<_, i64>(22)? != 0,
        has_subtitles: row.get::<_, i64>(23)? != 0,
        tags,
    })
}

/// Fetch full article + decompressed HTML/Blog + pre-parsed AST blocks + aligned highlights!
pub fn get_document_full(conn: &Connection, doc_id: &str) -> Result<Option<DocumentFull>> {
    let meta = conn
        .query_row(
            "SELECT id, url, source_url, title, author, source, category, location,
                    site_name, word_count, reading_time, created_at, updated_at,
                    published_date, summary, notes, image_url, parent_id,
                    reading_progress, last_activity_at, highlights_count,
                    has_body, has_blog, has_subtitles, tags_csv, last_highlighted_at
             FROM documents_meta WHERE id = ?1",
            params![doc_id],
            row_to_doc_meta,
        )
        .optional()?;

    let Some(meta) = meta else {
        return Ok(None);
    };

    let now = Utc::now().to_rfc3339();
    let body_row: Option<(Option<Vec<u8>>, Option<Vec<u8>>, Option<Vec<u8>>)> = conn
        .query_row(
            "SELECT html_z, blog_z, cleaned_blocks_z FROM document_bodies WHERE document_id = ?1",
            params![doc_id],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
        )
        .optional()?;

    if body_row.is_some() {
        let _ = conn.execute(
            "UPDATE document_bodies SET last_accessed_at = ?2 WHERE document_id = ?1",
            params![doc_id, now],
        );
    }

    let html_content = match body_row.as_ref().and_then(|b| b.0.as_deref()) {
        Some(bytes) if !bytes.is_empty() => Some(decompress_text(bytes)?),
        _ => None,
    };
    let blog_markdown = match body_row.as_ref().and_then(|b| b.1.as_deref()) {
        Some(bytes) if !bytes.is_empty() => Some(decompress_text(bytes)?),
        _ => None,
    };
    let cleaned_spec_opt: Option<CleanedBodySpec> = body_row
        .as_ref()
        .and_then(|b| b.2.as_deref())
        .filter(|bytes| !bytes.is_empty())
        .and_then(|bytes| decompress_text(bytes).ok())
        .and_then(|json_str| serde_json::from_str::<CleanedBodySpec>(&json_str).ok());

    let base_url = meta.source_url.as_deref().or(meta.url.as_deref());
    let (raw_plain, raw_blocks) = match html_content.as_deref() {
        Some(html) if !html.trim().is_empty() => parse_html_to_blocks(html, base_url),
        _ => {
            let fallback = meta.summary.as_deref().unwrap_or("");
            parse_markdown_to_blocks(fallback, base_url)
        }
    };

    let (_, blog_blocks) = match blog_markdown.as_deref() {
        Some(md) if !md.trim().is_empty() => parse_markdown_to_blocks(md, base_url),
        _ => (String::new(), Vec::new()),
    };

    let has_noise_hint = detect_article_noise_hint(&raw_blocks, &meta.title);
    let mut highlights = get_highlights_for_document(conn, doc_id)?;

    let mut is_cleaned = false;
    let mut has_clean_cache = false;
    let mut clean_inspected = false;
    let mut cleaned_removed_count = 0usize;
    let mut clean_summary_reason: Option<String> = None;
    let mut clean_engine_used: Option<String> = None;

    let (plain_text, blocks) = if let Some(spec) = cleaned_spec_opt {
        let count_matches = spec.raw_block_count == 0 || spec.raw_block_count == raw_blocks.len();
        if count_matches && !raw_blocks.is_empty() {
            let is_heuristic = spec.engine_used.to_ascii_lowercase().contains("heuristic");
            // Only mark `clean_inspected = true` once a real Codex/AI agent inspected the article!
            // Old `heuristic_fallback` caches keep displaying temporarily while auto-upgrading on next open.
            clean_inspected = !is_heuristic;
            if !spec.engine_used.trim().is_empty() {
                clean_engine_used = Some(spec.engine_used.clone());
            }
            if !spec.summary_reason.trim().is_empty() {
                clean_summary_reason = Some(spec.summary_reason.clone());
            }
            let protected =
                protected_highlight_block_indices(&raw_plain, &raw_blocks, &highlights);
            let valid_remove: HashSet<usize> = spec
                .remove_indices
                .iter()
                .copied()
                .filter(|&idx| idx < raw_blocks.len() && !protected.contains(&idx))
                .collect();
            if !valid_remove.is_empty() && valid_remove.len() < raw_blocks.len() {
                has_clean_cache = true;
                cleaned_removed_count = valid_remove.len();
                if spec.active {
                    is_cleaned = true;
                    rebuild_blocks_excluding_indices(&raw_blocks, &valid_remove)
                } else {
                    (raw_plain, raw_blocks)
                }
            } else {
                (raw_plain, raw_blocks)
            }
        } else {
            (raw_plain, raw_blocks)
        }
    } else {
        (raw_plain, raw_blocks)
    };

    align_highlights_to_plain_text(&plain_text, &mut highlights);

    Ok(Some(DocumentFull {
        meta,
        html_content,
        blog_markdown,
        plain_text,
        blocks,
        blog_blocks,
        highlights,
        is_cleaned,
        has_clean_cache,
        cleaned_removed_count,
        has_noise_hint,
        clean_inspected,
        clean_summary_reason,
        clean_engine_used,
    }))
}

pub fn get_aligned_highlights_for_document(
    conn: &Connection,
    doc_id: &str,
) -> Result<Vec<Highlight>> {
    let mut highlights = get_highlights_for_document(conn, doc_id)?;
    if highlights.is_empty() {
        return Ok(highlights);
    }

    // Fast path: if every non-AI-blog highlight already carries resolved `[location_start, location_end)`,
    // skip redundant Zstd HTML decompression & full DOM AST re-parsing on highlight CRUD!
    let needs_align = highlights.iter().any(|h| {
        let is_ai_blog = h.tags.iter().any(|t| t.trim().eq_ignore_ascii_case("ai_blog"));
        !is_ai_blog && (h.location_start.is_none() || h.location_end.is_none())
    });
    if !needs_align {
        return Ok(highlights);
    }

    let meta_opt: Option<(Option<String>, Option<String>, Option<String>)> = conn
        .query_row(
            "SELECT source_url, url, summary FROM documents_meta WHERE id = ?1",
            params![doc_id],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
        )
        .optional()?;

    let body_pair: Option<(Option<Vec<u8>>, Option<Vec<u8>>)> = conn
        .query_row(
            "SELECT html_z, cleaned_blocks_z FROM document_bodies WHERE document_id = ?1",
            params![doc_id],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .optional()?;

    let (source_url, url, summary) = meta_opt.unwrap_or((None, None, None));
    let base_url = source_url.as_deref().or(url.as_deref());

    let (raw_plain, raw_blocks) = match body_pair.as_ref().and_then(|p| p.0.as_deref()) {
        Some(bytes) if !bytes.is_empty() => {
            let html = decompress_text(bytes)?;
            if !html.trim().is_empty() {
                parse_html_to_blocks(&html, base_url)
            } else {
                parse_markdown_to_blocks(summary.as_deref().unwrap_or(""), base_url)
            }
        }
        _ => parse_markdown_to_blocks(summary.as_deref().unwrap_or(""), base_url),
    };

    let cleaned_spec_opt: Option<CleanedBodySpec> = body_pair
        .as_ref()
        .and_then(|p| p.1.as_deref())
        .filter(|bytes| !bytes.is_empty())
        .and_then(|bytes| decompress_text(bytes).ok())
        .and_then(|json_str| serde_json::from_str::<CleanedBodySpec>(&json_str).ok());

    let plain_text = if let Some(spec) = cleaned_spec_opt {
        let count_matches = spec.raw_block_count == 0 || spec.raw_block_count == raw_blocks.len();
        if spec.active && count_matches && !raw_blocks.is_empty() {
            let protected =
                protected_highlight_block_indices(&raw_plain, &raw_blocks, &highlights);
            let valid_remove: HashSet<usize> = spec
                .remove_indices
                .iter()
                .copied()
                .filter(|&idx| idx < raw_blocks.len() && !protected.contains(&idx))
                .collect();
            if !valid_remove.is_empty() && valid_remove.len() < raw_blocks.len() {
                rebuild_blocks_excluding_indices(&raw_blocks, &valid_remove).0
            } else {
                raw_plain
            }
        } else {
            raw_plain
        }
    } else {
        raw_plain
    };

    if !plain_text.is_empty() {
        align_highlights_to_plain_text(&plain_text, &mut highlights);
    }
    Ok(highlights)
}

pub fn get_highlights_for_document(conn: &Connection, doc_id: &str) -> Result<Vec<Highlight>> {
    let mut stmt = conn.prepare(
        "SELECT h.id, h.document_id, h.text, h.note, h.color, h.location_start, h.location_end,
                h.created_at, h.updated_at, h.readwise_highlight_id, h.tags_csv,
                d.title, d.author, d.source_url, d.category,
                h.fsrs_stability, h.fsrs_difficulty, h.fsrs_due_at, h.fsrs_reps, h.fsrs_lapses, h.fsrs_state
         FROM highlights h
         LEFT JOIN documents_meta d ON d.id = h.document_id
         WHERE h.document_id = ?1
         ORDER BY COALESCE(h.location_start, 999999999) ASC, h.created_at ASC",
    )?;
    let rows = stmt.query_map(params![doc_id], row_to_highlight)?;
    let mut out = Vec::new();
    for r in rows {
        out.push(r?);
    }
    Ok(out)
}

pub fn query_highlights(
    conn: &Connection,
    search: Option<&str>,
    tag: Option<&str>,
    limit: i64,
    offset: i64,
) -> Result<Vec<Highlight>> {
    let mut sql = String::from(
        "SELECT h.id, h.document_id, h.text, h.note, h.color, h.location_start, h.location_end,
                h.created_at, h.updated_at, h.readwise_highlight_id, h.tags_csv,
                d.title, d.author, d.source_url, d.category,
                h.fsrs_stability, h.fsrs_difficulty, h.fsrs_due_at, h.fsrs_reps, h.fsrs_lapses, h.fsrs_state
         FROM highlights h
         LEFT JOIN documents_meta d ON d.id = h.document_id ",
    );
    let mut wheres = vec!["1=1".to_string()];
    let mut binds: Vec<rusqlite::types::Value> = Vec::new();

    if let Some(t) = tag.map(|s| s.trim()).filter(|s| !s.is_empty()) {
        sql.push_str("INNER JOIN highlight_tags ht ON ht.highlight_id = h.id ");
        binds.push(rusqlite::types::Value::Text(t.to_lowercase()));
        wheres.push(format!("ht.tag_key = ?{}", binds.len()));
    }

    if let Some(q) = search.map(|s| s.trim()).filter(|s| !s.is_empty()) {
        if q.chars().count() >= 3 {
            let escaped = format!("\"{}\"", q.replace('"', "\"\""));
            binds.push(rusqlite::types::Value::Text(escaped));
            wheres.push(format!(
                "h.id IN (SELECT hl_id FROM highlights_fts WHERE highlights_fts MATCH ?{})",
                binds.len()
            ));
        } else {
            binds.push(rusqlite::types::Value::Text(format!("%{q}%")));
            let idx = binds.len();
            wheres.push(format!("(h.text LIKE ?{idx} OR h.note LIKE ?{idx})"));
        }
    }

    sql.push_str("WHERE ");
    sql.push_str(&wheres.join(" AND "));
    binds.push(rusqlite::types::Value::Integer(limit.clamp(1, 500)));
    let l_idx = binds.len();
    binds.push(rusqlite::types::Value::Integer(offset.max(0)));
    let o_idx = binds.len();
    sql.push_str(&format!(" ORDER BY h.created_at DESC LIMIT ?{l_idx} OFFSET ?{o_idx}"));

    let mut stmt = conn.prepare(&sql)?;
    let rows = stmt.query_map(rusqlite::params_from_iter(binds), row_to_highlight)?;
    let mut out = Vec::new();
    for r in rows {
        out.push(r?);
    }
    Ok(out)
}

pub fn row_to_highlight(row: &rusqlite::Row) -> rusqlite::Result<Highlight> {
    let tags_csv: String = row.get(10)?;
    let tags = if tags_csv.is_empty() {
        Vec::new()
    } else {
        tags_csv.split('\t').map(|s| s.to_string()).collect()
    };
    Ok(Highlight {
        id: row.get(0)?,
        document_id: row.get(1)?,
        text: row.get(2)?,
        note: row.get(3)?,
        color: row.get(4)?,
        location_start: row.get(5)?,
        location_end: row.get(6)?,
        created_at: row.get(7)?,
        updated_at: row.get(8)?,
        readwise_highlight_id: row.get(9)?,
        tags,
        document_title: row.get(11)?,
        document_author: row.get(12)?,
        source_url: row.get(13)?,
        category: row.get(14)?,
        fsrs_stability: row.get(15)?,
        fsrs_difficulty: row.get(16)?,
        fsrs_due_at: row.get(17)?,
        fsrs_reps: row.get(18)?,
        fsrs_lapses: row.get(19)?,
        fsrs_state: row.get(20)?,
    })
}

/// Instant SQL-aggregated tag statistics (replaces the old 200,000x JSON.parse loop!).
pub fn get_tag_stats(conn: &Connection) -> Result<Vec<TagStat>> {
    let mut stmt = conn.prepare(
        "
        SELECT t.key,
               t.name,
               COALESCE(dc.cnt, 0) AS doc_cnt,
               COALESCE(hc.cnt, 0) AS hl_cnt,
               COALESCE(dc.cnt, 0) + COALESCE(hc.cnt, 0) AS total_cnt,
               MAX(COALESCE(dc.max_used, ''), COALESCE(hc.max_used, '')) AS last_used
        FROM tags t
        LEFT JOIN (
            SELECT tag_key, COUNT(*) AS cnt, MAX(used_at) AS max_used
            FROM document_tags GROUP BY tag_key
        ) dc ON dc.tag_key = t.key
        LEFT JOIN (
            SELECT tag_key, COUNT(*) AS cnt, MAX(used_at) AS max_used
            FROM highlight_tags GROUP BY tag_key
        ) hc ON hc.tag_key = t.key
        WHERE COALESCE(dc.cnt, 0) + COALESCE(hc.cnt, 0) > 0
        ORDER BY last_used DESC, total_cnt DESC
        ",
    )?;
    let rows = stmt.query_map([], |r| {
        let last: String = r.get(5)?;
        Ok(TagStat {
            key: r.get(0)?,
            name: r.get(1)?,
            document_count: r.get(2)?,
            highlight_count: r.get(3)?,
            total_count: r.get(4)?,
            last_used_at: if last.is_empty() { None } else { Some(last) },
        })
    })?;
    let mut out = Vec::new();
    for r in rows {
        out.push(r?);
    }
    Ok(out)
}

pub fn get_library_stats(conn: &Connection) -> Result<LibraryStats> {
    let total_documents: i64 = conn.query_row(
        "SELECT COUNT(*) FROM documents_meta WHERE parent_id IS NULL AND location != 'trash' AND title != ''",
        [],
        |r| r.get(0),
    )?;
    let total_highlights: i64 =
        conn.query_row("SELECT COUNT(*) FROM highlights", [], |r| r.get(0))?;
    let total_tags: i64 = conn.query_row("SELECT COUNT(*) FROM tags", [], |r| r.get(0))?;
    let (cached_bodies_count, cold_storage_bytes): (i64, i64) = conn.query_row(
        "SELECT COUNT(*), COALESCE(SUM(html_bytes + COALESCE(length(blog_z),0) + COALESCE(length(subtitles_z),0)), 0) FROM document_bodies",
        [],
        |r| Ok((r.get(0)?, r.get(1)?)),
    )?;
    let pending_outbox_count: i64 =
        conn.query_row("SELECT COUNT(*) FROM outbox_mutations", [], |r| r.get(0))?;

    let mut by_location = HashMap::new();
    {
        let mut s = conn.prepare(
            "SELECT location, COUNT(*) FROM documents_meta WHERE parent_id IS NULL AND title != '' GROUP BY location",
        )?;
        let rows = s.query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, i64>(1)?)))?;
        for r in rows {
            let (k, v) = r?;
            by_location.insert(k, v);
        }
    }

    let mut by_category = HashMap::new();
    {
        let mut s = conn.prepare(
            "SELECT category, COUNT(*) FROM documents_meta WHERE parent_id IS NULL AND location != 'trash' AND title != '' GROUP BY category",
        )?;
        let rows = s.query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, i64>(1)?)))?;
        for r in rows {
            let (k, v) = r?;
            by_category.insert(k, v);
        }
    }

    Ok(LibraryStats {
        total_documents,
        total_highlights,
        total_tags,
        cold_storage_bytes,
        cached_bodies_count,
        pending_outbox_count,
        by_location,
        by_category,
    })
}

/// Save compressed HTML, Blog Markdown, or Subtitles into cold storage.
pub fn save_cold_asset(
    conn: &Connection,
    doc_id: &str,
    html: Option<&str>,
    blog_md: Option<&str>,
    subtitles: Option<&[SubtitleSegment]>,
) -> Result<()> {
    let now = Utc::now().to_rfc3339();
    let html_z = match html.filter(|s| !s.trim().is_empty()) {
        Some(h) => Some(compress_text(h)?),
        None => None,
    };
    let blog_z = match blog_md.filter(|s| !s.trim().is_empty()) {
        Some(b) => Some(compress_text(b)?),
        None => None,
    };
    let sub_z = match subtitles.filter(|s| !s.is_empty()) {
        Some(segs) => Some(compress_text(&serde_json::to_string(segs)?)?),
        None => None,
    };
    let html_bytes = html_z.as_ref().map(|v| v.len() as i64).unwrap_or(0);
    let pin = (blog_z.is_some() || sub_z.is_some()) as i64;

    conn.execute(
        "
        INSERT INTO document_bodies (document_id, html_z, blog_z, subtitles_z, html_bytes, last_accessed_at, pinned, updated_at)
        VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?6)
        ON CONFLICT(document_id) DO UPDATE SET
            html_z = COALESCE(excluded.html_z, document_bodies.html_z),
            blog_z = COALESCE(excluded.blog_z, document_bodies.blog_z),
            subtitles_z = COALESCE(excluded.subtitles_z, document_bodies.subtitles_z),
            html_bytes = CASE WHEN excluded.html_bytes > 0 THEN excluded.html_bytes ELSE document_bodies.html_bytes END,
            last_accessed_at = excluded.last_accessed_at,
            pinned = MAX(document_bodies.pinned, excluded.pinned),
            updated_at = excluded.updated_at
        ",
        params![doc_id, html_z, blog_z, sub_z, html_bytes, now, pin],
    )?;

    conn.execute(
        "UPDATE documents_meta SET
            has_body = CASE WHEN ?2 = 1 THEN 1 ELSE has_body END,
            has_blog = CASE WHEN ?3 = 1 THEN 1 ELSE has_blog END,
            has_subtitles = CASE WHEN ?4 = 1 THEN 1 ELSE has_subtitles END,
            category = CASE WHEN ?4 = 1 THEN 'video' ELSE category END
         WHERE id = ?1",
        params![
            doc_id,
            html_z.is_some() as i64,
            blog_z.is_some() as i64,
            sub_z.is_some() as i64
        ],
    )?;
    Ok(())
}

pub fn load_cleaned_body_spec(conn: &Connection, doc_id: &str) -> Option<CleanedBodySpec> {
    let raw: Option<Vec<u8>> = conn
        .query_row(
            "SELECT cleaned_blocks_z FROM document_bodies WHERE document_id = ?1",
            params![doc_id],
            |r| r.get(0),
        )
        .optional()
        .ok()
        .flatten()
        .flatten();
    raw.filter(|b| !b.is_empty())
        .and_then(|b| decompress_text(&b).ok())
        .and_then(|s| serde_json::from_str::<CleanedBodySpec>(&s).ok())
}

pub fn save_cleaned_body_spec(
    conn: &Connection,
    doc_id: &str,
    spec: &CleanedBodySpec,
) -> Result<()> {
    let now = Utc::now().to_rfc3339();
    let encoded = compress_text(&serde_json::to_string(spec)?)?;
    conn.execute(
        "INSERT INTO document_bodies (document_id, cleaned_blocks_z, html_bytes, last_accessed_at, pinned, updated_at)
         VALUES (?1, ?2, 0, ?3, 0, ?3)
         ON CONFLICT(document_id) DO UPDATE SET
            cleaned_blocks_z = excluded.cleaned_blocks_z,
            updated_at = excluded.updated_at",
        params![doc_id, encoded, now],
    )?;
    // Invalidate cached Work Radar block annotations so block indices re-align on next view
    let _ = conn.execute(
        "DELETE FROM doc_work_insights WHERE document_id = ?1",
        params![doc_id],
    );
    Ok(())
}

pub fn set_cleaned_body_active(
    conn: &Connection,
    doc_id: &str,
    active: bool,
) -> Result<Option<DocumentFull>> {
    if let Some(mut spec) = load_cleaned_body_spec(conn, doc_id) {
        spec.active = active;
        spec.updated_at = Utc::now().to_rfc3339();
        save_cleaned_body_spec(conn, doc_id, &spec)?;
    }
    get_document_full(conn, doc_id)
}

pub fn load_subtitles(conn: &Connection, doc_id: &str) -> Result<Vec<SubtitleSegment>> {
    let raw: Option<Vec<u8>> = conn
        .query_row(
            "SELECT subtitles_z FROM document_bodies WHERE document_id = ?1",
            params![doc_id],
            |r| r.get(0),
        )
        .optional()?
        .flatten();
    let Some(bytes) = raw else {
        return Ok(Vec::new());
    };
    let json_str = decompress_text(&bytes)?;
    Ok(serde_json::from_str(&json_str).unwrap_or_default())
}

/// LRU cold-body quota eviction for mobile/iPad:
/// Evicts ONLY `html_z` of archived/old read articles while NEVER deleting metadata, highlights,
/// `blog_z`, `subtitles_z`, Inbox (`new`), Later (`later`), or highlighted articles!
pub fn evict_cold_bodies_to_quota(conn: &mut Connection, max_bytes: i64) -> Result<usize> {
    if max_bytes <= 0 {
        return Ok(0);
    }
    let current_bytes: i64 = conn.query_row(
        "SELECT COALESCE(SUM(html_bytes), 0) FROM document_bodies",
        [],
        |r| r.get(0),
    )?;
    if current_bytes <= max_bytes {
        return Ok(0);
    }

    let mut freed = 0i64;
    let need_to_free = current_bytes - max_bytes;
    let mut candidates = Vec::new();
    {
        let mut stmt = conn.prepare(
            "
            SELECT b.document_id, b.html_bytes
            FROM document_bodies b
            INNER JOIN documents_meta d ON d.id = b.document_id
            WHERE b.pinned = 0
              AND b.html_bytes > 0
              AND d.location NOT IN ('new', 'later')
              AND d.highlights_count = 0
            ORDER BY b.last_accessed_at ASC
            LIMIT 2000
            ",
        )?;
        let rows = stmt.query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, i64>(1)?)))?;
        for r in rows {
            let (id, sz) = r?;
            candidates.push((id, sz));
            freed += sz;
            if freed >= need_to_free {
                break;
            }
        }
    }

    let tx = conn.transaction()?;
    for (doc_id, _) in &candidates {
        tx.execute(
            "UPDATE document_bodies SET html_z = NULL, html_bytes = 0 WHERE document_id = ?1",
            params![doc_id],
        )?;
        tx.execute(
            "UPDATE documents_meta SET has_body = 0 WHERE id = ?1",
            params![doc_id],
        )?;
    }
    tx.commit()?;
    Ok(candidates.len())
}

pub fn enqueue_outbox_mutation(
    conn: &Connection,
    entity_type: &str,
    entity_id: &str,
    action: &str,
    payload: &Value,
) -> Result<()> {
    conn.execute(
        "INSERT INTO outbox_mutations (entity_type, entity_id, action, payload_json, created_at)
         VALUES (?1, ?2, ?3, ?4, ?5)",
        params![
            entity_type,
            entity_id,
            action,
            serde_json::to_string(payload)?,
            Utc::now().to_rfc3339()
        ],
    )?;
    Ok(())
}

pub fn update_reading_progress(conn: &Connection, doc_id: &str, progress: f64) -> Result<bool> {
    if doc_id.trim().is_empty() {
        return Ok(false);
    }
    let clamped = progress.clamp(0.0, 1.0);
    let existing_prog: Option<f64> = conn
        .query_row(
            "SELECT reading_progress FROM documents_meta WHERE id = ?1",
            params![doc_id],
            |r| r.get(0),
        )
        .optional()?;
    let Some(cur) = existing_prog else {
        return Ok(false);
    };
    if clamped <= cur + 0.004 && !(clamped >= 0.99 && cur < 0.99) {
        return Ok(false);
    }

    let now = now_iso_utc();
    // Do NOT overwrite `last_activity_at` on local scroll so opening/scrolling an article on one device
    // never scrambles document ordering relative to other devices!
    conn.execute(
        "UPDATE documents_meta SET reading_progress = MAX(reading_progress, ?2) WHERE id = ?1",
        params![doc_id, clamped],
    )?;

    if !doc_id.starts_with("rw_book_") {
        let rounded = (clamped * 1000.0).round() / 1000.0;
        let _ = conn.execute(
            "DELETE FROM outbox_mutations WHERE entity_type = 'document' AND entity_id = ?1 AND action = 'progress'",
            params![doc_id],
        );
        let _ = conn.execute(
            "INSERT INTO outbox_mutations (entity_type, entity_id, action, payload_json, created_at)
             VALUES ('document', ?1, 'progress', ?2, ?3)",
            params![
                doc_id,
                serde_json::json!({
                    "reading_progress": rounded,
                    "seen": true
                })
                .to_string(),
                now
            ],
        );
    }
    Ok(true)
}

pub fn update_document_metadata(
    conn: &mut Connection,
    id: &str,
    title: Option<&str>,
    author: Option<&str>,
    summary: Option<&str>,
    notes: Option<&str>,
    tags: Option<&[String]>,
) -> Result<DocumentMeta> {
    let existing = conn
        .query_row(
            "SELECT id, url, source_url, title, author, source, category, location,
                    site_name, word_count, reading_time, created_at, updated_at,
                    published_date, summary, notes, image_url, parent_id,
                    reading_progress, last_activity_at, highlights_count,
                    has_body, has_blog, has_subtitles, tags_csv, last_highlighted_at
             FROM documents_meta WHERE id = ?1",
            params![id],
            row_to_doc_meta,
        )
        .optional()?
        .ok_or_else(|| anyhow::anyhow!("未找到对应文章: {id}"))?;

    let final_title = match title.map(str::trim).filter(|s| !s.is_empty()) {
        Some(t) => t.to_string(),
        None => existing.title.clone(),
    };
    let final_author = match author {
        Some(a) => {
            let trimmed = a.trim();
            if trimmed.is_empty() {
                None
            } else {
                Some(trimmed.to_string())
            }
        }
        None => existing.author.clone(),
    };
    let final_summary = match summary {
        Some(s) => {
            let trimmed = s.trim();
            if trimmed.is_empty() {
                None
            } else {
                Some(trimmed.to_string())
            }
        }
        None => existing.summary.clone(),
    };
    let final_notes = match notes {
        Some(n) => {
            let trimmed = n.trim();
            if trimmed.is_empty() {
                None
            } else {
                Some(trimmed.to_string())
            }
        }
        None => existing.notes.clone(),
    };
    let final_tags: Vec<String> = match tags {
        Some(list) => {
            let mut deduped: Vec<String> = Vec::new();
            for raw in list {
                let clean = raw.trim().trim_start_matches('#').trim();
                if !clean.is_empty()
                    && !deduped.iter().any(|e| e.eq_ignore_ascii_case(clean))
                {
                    deduped.push(clean.to_string());
                }
            }
            deduped
        }
        None => existing.tags.clone(),
    };

    let tags_csv = final_tags.join("\t");
    let tags_space = final_tags.join(" ");
    let now = Utc::now().to_rfc3339();

    let tx = conn.transaction()?;
    tx.execute(
        "UPDATE documents_meta
         SET title = ?2,
             author = ?3,
             summary = ?4,
             notes = ?5,
             tags_csv = ?6,
             updated_at = ?7,
             last_activity_at = ?7
         WHERE id = ?1",
        params![
            id,
            final_title,
            final_author,
            final_summary,
            final_notes,
            tags_csv,
            now
        ],
    )?;

    tx.execute(
        "DELETE FROM documents_fts WHERE doc_id = ?1 OR rowid = (SELECT rowid FROM documents_meta WHERE id = ?1)",
        params![id],
    )?;
    tx.execute(
        "INSERT INTO documents_fts (rowid, doc_id, title, author, summary, notes, tags_text)
         VALUES ((SELECT rowid FROM documents_meta WHERE id = ?1), ?1, ?2, ?3, ?4, ?5, ?6)",
        params![
            id,
            final_title,
            final_author.as_deref().unwrap_or(""),
            final_summary.as_deref().unwrap_or(""),
            final_notes.as_deref().unwrap_or(""),
            tags_space
        ],
    )?;

    tx.execute("DELETE FROM document_tags WHERE document_id = ?1", params![id])?;
    for t in &final_tags {
        let key = t.to_lowercase();
        tx.execute(
            "INSERT OR REPLACE INTO tags (key, name) VALUES (?1, ?2)",
            params![key, t],
        )?;
        tx.execute(
            "INSERT OR IGNORE INTO document_tags (document_id, tag_key, used_at) VALUES (?1, ?2, ?3)",
            params![id, key, now],
        )?;
    }

    let mut rw_payload = serde_json::Map::new();
    if title.is_some() {
        rw_payload.insert("title".to_string(), Value::String(final_title.clone()));
    }
    if author.is_some() {
        rw_payload.insert(
            "author".to_string(),
            Value::String(final_author.clone().unwrap_or_default()),
        );
    }
    if summary.is_some() {
        rw_payload.insert(
            "summary".to_string(),
            Value::String(final_summary.clone().unwrap_or_default()),
        );
    }
    if notes.is_some() {
        rw_payload.insert(
            "notes".to_string(),
            Value::String(final_notes.clone().unwrap_or_default()),
        );
    }
    if tags.is_some() {
        rw_payload.insert(
            "tags".to_string(),
            Value::Array(final_tags.iter().cloned().map(Value::String).collect()),
        );
    }

    if !rw_payload.is_empty() {
        tx.execute(
            "INSERT INTO outbox_mutations (entity_type, entity_id, action, payload_json, created_at)
             VALUES ('document', ?1, 'update', ?2, ?3)",
            params![id, Value::Object(rw_payload).to_string(), now],
        )?;
    }
    tx.commit()?;

    conn.query_row(
        "SELECT id, url, source_url, title, author, source, category, location,
                site_name, word_count, reading_time, created_at, updated_at,
                published_date, summary, notes, image_url, parent_id,
                reading_progress, last_activity_at, highlights_count,
                has_body, has_blog, has_subtitles, tags_csv, last_highlighted_at
         FROM documents_meta WHERE id = ?1",
        params![id],
        row_to_doc_meta,
    )
    .map_err(Into::into)
}

/// Sets or restores a custom cover image on `doc_id`:
/// - First time a custom cover is set (`custom_cover_locked == 0`), backs up existing `image_url` into `original_image_url`.
/// - Locks `custom_cover_locked = 1` so Readwise delta/reconcile sync never overwrites it with an older RSS/article thumbnail.
/// - Enqueues `outbox_mutations` (`action = 'update'`, `{"image_url": ...}`) so Readwise Cloud V3 updates too!
/// - When `restore_default == true`, restores `original_image_url` and clears `custom_cover_locked = 0`.
pub fn apply_document_custom_cover(
    conn: &mut Connection,
    doc_id: &str,
    new_image_url: Option<&str>,
    restore_default: bool,
) -> Result<(Option<String>, bool)> {
    let tx = conn.transaction()?;
    let now = now_iso_utc();

    let existing_row: Option<(Option<String>, Option<String>, i64)> = tx
        .query_row(
            "SELECT image_url, original_image_url, custom_cover_locked FROM documents_meta WHERE id = ?1",
            params![doc_id],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
        )
        .optional()?;
    let Some((cur_img, orig_img, cur_locked)) = existing_row else {
        anyhow::bail!("未找到对应文章 ({doc_id})");
    };

    let (effective_img, next_locked) = if restore_default {
        let restored = orig_img
            .and_then(|s| {
                let t = s.trim().to_string();
                if t.is_empty() {
                    None
                } else {
                    Some(t)
                }
            });
        tx.execute(
            "UPDATE documents_meta
             SET image_url = ?2, custom_cover_locked = 0, updated_at = ?3
             WHERE id = ?1",
            params![doc_id, restored, now],
        )?;
        (restored, false)
    } else {
        let url_clean = new_image_url
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .ok_or_else(|| anyhow::anyhow!("封面图片地址为空"))?
            .to_string();
        let backup_orig = if cur_locked == 0 && orig_img.is_none() {
            Some(cur_img.unwrap_or_default())
        } else {
            orig_img
        };
        tx.execute(
            "UPDATE documents_meta
             SET image_url = ?2, original_image_url = ?3, custom_cover_locked = 1, updated_at = ?4
             WHERE id = ?1",
            params![doc_id, url_clean, backup_orig, now],
        )?;
        (Some(url_clean), true)
    };

    if !doc_id.starts_with("rw_book_") && !doc_id.starts_with("local_") {
        let sync_url = effective_img.as_deref().unwrap_or("");
        if restore_default || sync_url.starts_with("http://") || sync_url.starts_with("https://") {
            let payload_json = serde_json::json!({
                "image_url": sync_url
            })
            .to_string();
            let _ = tx.execute(
                "INSERT INTO outbox_mutations (entity_type, entity_id, action, payload_json, created_at)
                 VALUES ('document', ?1, 'update', ?2, ?3)",
                params![doc_id, payload_json, now],
            );
        }
    }

    tx.commit()?;
    Ok((effective_img, next_locked))
}

pub fn move_documents(conn: &mut Connection, ids: &[String], location: &str) -> Result<usize> {
    let tx = conn.transaction()?;
    let now = now_iso_utc();
    for id in ids {
        tx.execute(
            "UPDATE documents_meta SET location = ?2, updated_at = ?3, last_activity_at = ?3 WHERE id = ?1",
            params![id, location, now],
        )?;
        tx.execute(
            "DELETE FROM outbox_mutations WHERE entity_type = 'document' AND entity_id = ?1 AND action = 'move'",
            params![id],
        )?;
        if matches!(location, "new" | "later" | "archive" | "feed") && !id.starts_with("rw_book_")
        {
            let payload = if location == "archive" {
                serde_json::json!({ "location": location, "seen": true })
            } else {
                serde_json::json!({ "location": location })
            };
            tx.execute(
                "INSERT INTO outbox_mutations (entity_type, entity_id, action, payload_json, created_at)
                 VALUES ('document', ?1, 'move', ?2, ?3)",
                params![id, payload.to_string(), now],
            )?;
        }
    }
    tx.commit()?;
    Ok(ids.len())
}

pub fn empty_trash(conn: &mut Connection) -> Result<usize> {
    let trash_ids: Vec<String> = {
        let mut s = conn.prepare("SELECT id FROM documents_meta WHERE location = 'trash'")?;
        let rows = s.query_map([], |r| r.get(0))?;
        rows.collect::<rusqlite::Result<Vec<_>>>()?
    };
    let tx = conn.transaction()?;
    let now = Utc::now().to_rfc3339();
    for id in &trash_ids {
        tx.execute(
            "DELETE FROM documents_fts WHERE doc_id = ?1 OR rowid = (SELECT rowid FROM documents_meta WHERE id = ?1)",
            params![id],
        )?;
        tx.execute(
            "DELETE FROM highlights_fts WHERE doc_id = ?1 OR rowid IN (SELECT rowid FROM highlights WHERE document_id = ?1)",
            params![id],
        )?;
        tx.execute("DELETE FROM documents_meta WHERE id = ?1", params![id])?;
        tx.execute(
            "INSERT INTO outbox_mutations (entity_type, entity_id, action, payload_json, created_at)
             VALUES ('document', ?1, 'delete', '{}', ?2)",
            params![id, now],
        )?;
    }
    tx.commit()?;
    Ok(trash_ids.len())
}

pub fn get_settings(conn: &Connection) -> Result<AppSettings> {
    let mut map = HashMap::new();
    {
        let mut stmt = conn.prepare("SELECT key, value FROM settings")?;
        let rows = stmt.query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?)))?;
        for r in rows {
            let (k, v) = r?;
            let unquoted = serde_json::from_str::<String>(&v).unwrap_or(v);
            if unquoted.trim().eq_ignore_ascii_case("null")
                || unquoted.trim().eq_ignore_ascii_case("undefined")
            {
                continue;
            }
            map.insert(k, unquoted);
        }
    }
    Ok(AppSettings {
        readwise_token: map.get("readwise_token").cloned().filter(|s| !s.is_empty()),
        openai_api_key: map.get("openai_api_key").cloned().filter(|s| !s.is_empty()),
        openai_base_url: map
            .get("openai_base_url")
            .cloned()
            .filter(|s| !s.is_empty())
            .or_else(|| Some("https://api.openai.com/v1".to_string())),
        openai_model: map
            .get("openai_model")
            .cloned()
            .filter(|s| !s.is_empty())
            .or_else(|| Some("gpt-4o-mini".to_string())),
        oss_region: map.get("oss_region").cloned().filter(|s| !s.is_empty()),
        oss_bucket: map.get("oss_bucket").cloned().filter(|s| !s.is_empty()),
        oss_access_key_id: map
            .get("oss_access_key_id")
            .cloned()
            .filter(|s| !s.is_empty()),
        oss_access_key_secret: map
            .get("oss_access_key_secret")
            .cloned()
            .filter(|s| !s.is_empty()),
        oss_custom_domain: map
            .get("oss_custom_domain")
            .cloned()
            .filter(|s| !s.is_empty()),
        oss_path_prefix: Some(
            map.get("oss_path_prefix")
                .cloned()
                .filter(|s| !s.is_empty())
                .unwrap_or_else(|| "readerq".to_string()),
        ),
        youtube_cookie: map.get("youtube_cookie").cloned().filter(|s| !s.is_empty()),
        bilibili_cookie: map.get("bilibili_cookie").cloned().filter(|s| !s.is_empty()),
        theme: map
            .get("theme")
            .cloned()
            .unwrap_or_else(|| "light".to_string()),
        font_size: map
            .get("font_size")
            .and_then(|s| s.parse().ok())
            .unwrap_or(17.0),
        line_height: map
            .get("line_height")
            .and_then(|s| s.parse().ok())
            .unwrap_or(1.75),
        content_width: map
            .get("content_width")
            .and_then(|s| s.parse().ok())
            .unwrap_or(720.0),
        font_family: map
            .get("font_family")
            .cloned()
            .unwrap_or_else(|| "serif".to_string()),
        doc_list_mode: map
            .get("doc_list_mode")
            .cloned()
            .unwrap_or_else(|| "full".to_string()),
        cold_cache_quota_mb: map
            .get("cold_cache_quota_mb")
            .and_then(|s| s.parse().ok())
            .unwrap_or(2048),
        desktop_mirror_all_bodies: map
            .get("desktop_mirror_all_bodies")
            .map(|s| s == "true")
            .unwrap_or(false),
        auto_add_readerq_tag: map
            .get("auto_add_readerq_tag")
            .map(|s| s == "true")
            .unwrap_or(false),
        daily_review_target: map
            .get("daily_review_target")
            .and_then(|s| s.parse().ok())
            .unwrap_or(15),
        tts_provider: map
            .get("tts_provider")
            .cloned()
            .filter(|s| !s.is_empty())
            .unwrap_or_else(|| "edge".to_string()),
        tts_voice: map
            .get("tts_voice")
            .cloned()
            .filter(|s| !s.is_empty())
            .or_else(|| Some("zh-CN-XiaoxiaoNeural".to_string())),
        tts_speed: map
            .get("tts_speed")
            .and_then(|s| s.parse().ok())
            .unwrap_or(1.0),
        tts_openai_reuse_ai_config: map
            .get("tts_openai_reuse_ai_config")
            .map(|s| s != "false")
            .unwrap_or(true),
        tts_openai_base_url: map
            .get("tts_openai_base_url")
            .cloned()
            .filter(|s| !s.is_empty()),
        tts_openai_api_key: map
            .get("tts_openai_api_key")
            .cloned()
            .filter(|s| !s.is_empty()),
        tts_openai_model: map
            .get("tts_openai_model")
            .cloned()
            .filter(|s| !s.is_empty())
            .unwrap_or_else(|| "gpt-4o-mini-tts".to_string()),
        tts_doubao_app_id: map
            .get("tts_doubao_app_id")
            .cloned()
            .filter(|s| !s.is_empty()),
        tts_doubao_access_token: map
            .get("tts_doubao_access_token")
            .cloned()
            .filter(|s| !s.is_empty()),
        tts_doubao_resource_id: map
            .get("tts_doubao_resource_id")
            .cloned()
            .filter(|s| !s.is_empty())
            .unwrap_or_else(|| "seed-tts-2.0".to_string()),
        tts_zonos_voice: map
            .get("tts_zonos_voice")
            .cloned()
            .filter(|s| !s.is_empty())
            .unwrap_or_else(|| "Meilin_zh-energetic_F_1".to_string()),
        tts_zonos_mirror_url: map
            .get("tts_zonos_mirror_url")
            .cloned()
            .filter(|s| !s.is_empty()),
        tts_zonos_low_memory: map
            .get("tts_zonos_low_memory")
            .map(|s| s == "true")
            .unwrap_or(false),
        icloud_sync_enabled: map
            .get("icloud_sync_enabled")
            .map(|s| s != "false")
            .unwrap_or(true),
        icloud_last_sync_at: map
            .get("icloud_last_sync_at")
            .cloned()
            .filter(|s| !s.is_empty()),
        icloud_last_device: map
            .get("icloud_last_device")
            .cloned()
            .filter(|s| !s.is_empty()),
        icloud_applied_ms: map
            .get("icloud_applied_ms")
            .and_then(|s| s.parse().ok())
            .unwrap_or(0),
        wallpaper_mode: map
            .get("wallpaper_mode")
            .cloned()
            .filter(|s| !s.is_empty())
            .unwrap_or_else(|| "daily".to_string()),
        wallpaper_id: map
            .get("wallpaper_id")
            .cloned()
            .filter(|s| !s.is_empty())
            .unwrap_or_else(|| "vermeer_pearl".to_string()),
        wallpaper_custom_path: map
            .get("wallpaper_custom_path")
            .cloned()
            .filter(|s| !s.is_empty()),
        wallpaper_glass_opacity: map
            .get("wallpaper_glass_opacity")
            .and_then(|s| s.parse::<f64>().ok())
            .map(|v| v.clamp(0.55, 0.96))
            .unwrap_or(0.82),
        reader_glass_opacity: map
            .get("reader_glass_opacity")
            .and_then(|s| s.parse::<f64>().ok())
            .map(|v| v.clamp(0.58, 0.96))
            .unwrap_or(0.85),
        home_folded_columns: map
            .get("home_folded_columns")
            .and_then(|s| s.parse::<i64>().ok())
            .map(|v| v.clamp(1, 2))
            .unwrap_or(2),
        home_unfolded_columns: map
            .get("home_unfolded_columns")
            .and_then(|s| s.parse::<i64>().ok())
            .map(|v| v.clamp(2, 6))
            .unwrap_or(3),
        offline_inbox: map
            .get("offline_inbox")
            .map(|s| s != "false")
            .unwrap_or(true),
        offline_later: map
            .get("offline_later")
            .map(|s| s == "true")
            .unwrap_or(false),
        offline_archive: map
            .get("offline_archive")
            .map(|s| s == "true")
            .unwrap_or(false),
        offline_feed: map
            .get("offline_feed")
            .map(|s| s == "true")
            .unwrap_or(false),
        haptics_enabled: map
            .get("haptics_enabled")
            .map(|s| s != "false")
            .unwrap_or(true),
        unfolded_reader_split_ratio: map
            .get("unfolded_reader_split_ratio")
            .and_then(|s| s.parse::<f64>().ok())
            .map(|v| v.clamp(0.16, 0.58))
            .unwrap_or(0.36),
        unfolded_rss_split_ratio: map
            .get("unfolded_rss_split_ratio")
            .and_then(|s| s.parse::<f64>().ok())
            .map(|v| v.clamp(0.16, 0.54))
            .unwrap_or(0.34),
        agent_mode: map
            .get("agent_mode")
            .cloned()
            .filter(|s| !s.is_empty())
            .unwrap_or_else(|| "auto".to_string()),
        codex_cli_path: map.get("codex_cli_path").cloned().filter(|s| !s.is_empty()),
        codex_model: map.get("codex_model").cloned().filter(|s| !s.is_empty()),
        desktop_gateway_enabled: map
            .get("desktop_gateway_enabled")
            .map(|s| s != "false")
            .unwrap_or(true),
        desktop_gateway_port: map
            .get("desktop_gateway_port")
            .and_then(|s| s.parse::<i64>().ok())
            .map(|p| p.clamp(1024, 65535))
            .unwrap_or(17890),
        desktop_gateway_token: map
            .get("desktop_gateway_token")
            .cloned()
            .filter(|s| !s.is_empty()),
        mobile_gateway_url: map
            .get("mobile_gateway_url")
            .cloned()
            .filter(|s| !s.is_empty()),
        tailscale_gateway_url: map
            .get("tailscale_gateway_url")
            .cloned()
            .filter(|s| !s.is_empty()),
        oss_relay_enabled: map
            .get("oss_relay_enabled")
            .map(|s| s != "false")
            .unwrap_or(true),
        work_watch_dirs_json: map
            .get("work_watch_dirs_json")
            .cloned()
            .filter(|s| !s.trim().is_empty())
            .unwrap_or_else(|| "[]".to_string()),
        work_scan_codex_history: map
            .get("work_scan_codex_history")
            .map(|s| s != "false")
            .unwrap_or(true),
        work_use_external_mcp: map
            .get("work_use_external_mcp")
            .map(|s| s != "false")
            .unwrap_or(true),
        work_refresh_interval_hours: map
            .get("work_refresh_interval_hours")
            .and_then(|s| s.parse::<i64>().ok())
            .map(|h| h.clamp(1, 168))
            .unwrap_or(6),
        work_auto_reading_hints: map
            .get("work_auto_reading_hints")
            .map(|s| s != "false")
            .unwrap_or(true),
        image_provider: map
            .get("image_provider")
            .cloned()
            .filter(|s| !s.is_empty())
            .unwrap_or_else(|| "auto".to_string()),
        image_reuse_ai_config: map
            .get("image_reuse_ai_config")
            .map(|s| s != "false")
            .unwrap_or(true),
        image_base_url: map.get("image_base_url").cloned().filter(|s| !s.is_empty()),
        image_api_key: map.get("image_api_key").cloned().filter(|s| !s.is_empty()),
        image_model: map
            .get("image_model")
            .cloned()
            .filter(|s| !s.is_empty())
            .unwrap_or_else(|| "gpt-image-1".to_string()),
        agent_auto_visual: map
            .get("agent_auto_visual")
            .map(|s| s == "true" || s == "1")
            .unwrap_or(false),
        auto_clean_article_noise: map
            .get("auto_clean_article_noise")
            .map(|s| s != "false")
            .unwrap_or(true),
        pinned_reader_actions: map
            .get("pinned_reader_actions")
            .cloned()
            .filter(|s| !s.trim().is_empty()),
        list_swipe_enabled: map
            .get("list_swipe_enabled")
            .map(|s| s != "false")
            .unwrap_or(true),
        list_swipe_actions: map
            .get("list_swipe_actions")
            .cloned()
            .filter(|s| !s.trim().is_empty()),
        bark_enabled: map
            .get("bark_enabled")
            .map(|s| s == "true" || s == "1")
            .unwrap_or(false),
        bark_server_url: map
            .get("bark_server_url")
            .cloned()
            .filter(|s| !s.trim().is_empty()),
        bark_device_key: map
            .get("bark_device_key")
            .cloned()
            .filter(|s| !s.trim().is_empty()),
        bark_group: map
            .get("bark_group")
            .cloned()
            .filter(|s| !s.trim().is_empty())
            .unwrap_or_else(|| "ReaderQ".to_string()),
        bark_is_archive: map
            .get("bark_is_archive")
            .map(|s| s != "false" && s != "0")
            .unwrap_or(true),
        bark_notify_blog_complete: map
            .get("bark_notify_blog_complete")
            .map(|s| s != "false" && s != "0")
            .unwrap_or(true),
        bark_notify_blog_error: map
            .get("bark_notify_blog_error")
            .map(|s| s != "false" && s != "0")
            .unwrap_or(true),
        bark_notify_sync_error: map
            .get("bark_notify_sync_error")
            .map(|s| s != "false" && s != "0")
            .unwrap_or(true),
        bark_notify_in_mobile_foreground: map
            .get("bark_notify_in_mobile_foreground")
            .map(|s| s == "true" || s == "1")
            .unwrap_or(false),
        bark_complete_level: map
            .get("bark_complete_level")
            .cloned()
            .filter(|s| !s.trim().is_empty())
            .unwrap_or_else(|| "active".to_string()),
        bark_complete_sound: map
            .get("bark_complete_sound")
            .cloned()
            .unwrap_or_else(|| "minuet".to_string()),
        bark_error_level: map
            .get("bark_error_level")
            .cloned()
            .filter(|s| !s.trim().is_empty())
            .unwrap_or_else(|| "timeSensitive".to_string()),
        bark_error_sound: map
            .get("bark_error_sound")
            .cloned()
            .unwrap_or_else(|| "alarm".to_string()),
        bark_icon: map
            .get("bark_icon")
            .cloned()
            .filter(|s| !s.trim().is_empty()),
        bark_custom_url: map
            .get("bark_custom_url")
            .cloned()
            .filter(|s| !s.trim().is_empty()),
    })
}

pub fn save_settings_map(conn: &Connection, updates: &HashMap<String, String>) -> Result<()> {
    let mut stmt = conn.prepare("INSERT OR REPLACE INTO settings (key, value) VALUES (?1, ?2)")?;
    for (k, v) in updates {
        stmt.execute(params![k, v])?;
    }
    if !updates.contains_key("prefs_updated_ms")
        && updates.keys().any(|k| k != "pinned_reader_actions")
    {
        let now_ms = chrono::Utc::now().timestamp_millis().to_string();
        stmt.execute(params!["prefs_updated_ms", now_ms])?;
    }
    Ok(())
}

/// One-click lossless migration from legacy Desktop (`data/readerq.db`) OR Android Room (`readerq_database`).
/// Automatically purges ghost untitled placeholder rows, merges V3 `category='note'` rows back into parent highlights,
/// deduplicates 2x Android V3/V2 highlights, and compresses all bodies/blogs/subtitles into cold storage!
pub fn migrate_legacy_db(conn: &mut Connection, legacy_path: &Path) -> Result<MigrationReport> {
    let legacy = Connection::open_with_flags(
        legacy_path,
        rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY,
    )
    .with_context(|| format!("Cannot open legacy DB at {}", legacy_path.display()))?;

    let mut report = MigrationReport {
        source_path: legacy_path.display().to_string(),
        migrated_documents: 0,
        migrated_highlights: 0,
        migrated_subtitles: 0,
        migrated_blogs: 0,
        cleaned_orphan_docs: 0,
        merged_v3_notes: 0,
        deduplicated_highlights: 0,
    };

    // Detect optional columns in legacy documents table (Desktop vs Android Room)
    let doc_cols: HashSet<String> = {
        let mut s = legacy.prepare("PRAGMA table_info(documents)")?;
        let rows = s.query_map([], |r| r.get::<_, String>(1))?;
        rows.filter_map(|r| r.ok()).collect()
    };
    if doc_cols.is_empty() {
        return Ok(report);
    }

    let has_parent_id = doc_cols.contains("parent_id");
    let has_saved_at = doc_cols.contains("saved_at");
    let has_blog_col = doc_cols.contains("blog_content");

    let mut pending_v3_notes: HashMap<String, String> = HashMap::new();
    let mut doc_batch: Vec<DocumentInput> = Vec::with_capacity(500);

    let select_docs_sql = format!(
        "SELECT id, url, source_url, title, author, source, category, location, site_name,
                word_count, reading_time, created_at, updated_at, published_date,
                summary, notes, image_url, reading_progress, html_content, tags_json,
                {}, {}, {}
         FROM documents",
        if has_parent_id { "parent_id" } else { "NULL" },
        if has_saved_at { "saved_at" } else { "NULL" },
        if has_blog_col { "blog_content" } else { "NULL" },
    );

    {
        let mut s = legacy.prepare(&select_docs_sql)?;
        let mut rows = s.query([])?;
        while let Some(r) = rows.next()? {
            let id: String = r.get(0)?;
            let url: Option<String> = r.get(1)?;
            let source_url: Option<String> = r.get(2)?;
            let title: Option<String> = r.get(3)?;
            let category: Option<String> = r.get(6)?;
            let notes: Option<String> = r.get(15)?;
            let html_content: Option<String> = r.get(18)?;
            let tags_json: Option<String> = r.get(19)?;
            let parent_id: Option<String> = r.get(20)?;
            let saved_at: Option<String> = r.get(21)?;
            let blog_content: Option<String> = r.get(22)?;

            // Clean 1: V3 `category = 'note'` rows belong to their parent highlight!
            if category.as_deref() == Some("note") {
                if let Some(pid) = parent_id {
                    let note_body = notes
                        .or(html_content)
                        .or_else(|| r.get::<_, Option<String>>(14).ok().flatten())
                        .unwrap_or_default();
                    if !note_body.trim().is_empty() {
                        pending_v3_notes.insert(pid, note_body.trim().to_string());
                        report.merged_v3_notes += 1;
                    }
                }
                continue;
            }

            // Clean 2: Ghost untitled placeholder documents created by old `INSERT OR IGNORE INTO documents (id)`
            let title_empty = title.as_deref().map(|t| t.trim().is_empty()).unwrap_or(true);
            if title_empty && url.is_none() && source_url.is_none() && html_content.is_none() {
                report.cleaned_orphan_docs += 1;
                continue;
            }

            if blog_content
                .as_deref()
                .map(|b| !b.trim().is_empty())
                .unwrap_or(false)
            {
                report.migrated_blogs += 1;
            }

            doc_batch.push(DocumentInput {
                id,
                url,
                source_url,
                title: Some(title.unwrap_or_else(|| "无标题文档".to_string())),
                author: r.get(4)?,
                source: r.get(5)?,
                category,
                location: r.get(7)?,
                site_name: r.get(8)?,
                word_count: r.get(9)?,
                reading_time: r.get(10)?,
                created_at: r.get(11)?,
                updated_at: r.get(12)?,
                published_date: r.get(13)?,
                saved_at,
                summary: r.get(14)?,
                notes,
                image_url: r.get(16)?,
                parent_id,
                reading_progress: r.get(17)?,
                html_content,
                blog_markdown: blog_content,
                tags: parse_tags_flexible(tags_json.as_deref()),
            });

            if doc_batch.len() >= 500 {
                report.migrated_documents += upsert_documents_batch(conn, &doc_batch)?;
                doc_batch.clear();
            }
        }
    }
    if !doc_batch.is_empty() {
        report.migrated_documents += upsert_documents_batch(conn, &doc_batch)?;
    }

    // Migrate highlights (supporting both Desktop location_start/end and Android location)
    let hl_cols: HashSet<String> = {
        let mut s = legacy.prepare("PRAGMA table_info(highlights)")?;
        let rows = s.query_map([], |r| r.get::<_, String>(1))?;
        rows.filter_map(|r| r.ok()).collect()
    };
    if !hl_cols.is_empty() {
        let has_loc_start = hl_cols.contains("location_start");
        let loc_expr = if has_loc_start {
            "location_start, location_end"
        } else {
            "location, NULL"
        };
        let sql = format!(
            "SELECT id, document_id, text, note, color, {loc_expr}, created_at, tags_json, readwise_highlight_id FROM highlights"
        );
        let mut s = legacy.prepare(&sql)?;
        let mut rows = s.query([])?;
        let mut hl_batch = Vec::with_capacity(500);
        let now = Utc::now().to_rfc3339();
        while let Some(r) = rows.next()? {
            let id: String = r.get(0)?;
            let doc_id: Option<String> = r.get(1)?;
            let Some(document_id) = doc_id.filter(|d| !d.is_empty()) else {
                continue;
            };
            // Ensure parent document exists so FK never fails
            let parent_exists: bool = conn
                .query_row(
                    "SELECT 1 FROM documents_meta WHERE id = ?1",
                    params![document_id],
                    |_| Ok(true),
                )
                .optional()?
                .unwrap_or(false);
            if !parent_exists {
                continue;
            }
            let text: String = r.get::<_, Option<String>>(2)?.unwrap_or_default();
            let mut note: String = r.get::<_, Option<String>>(3)?.unwrap_or_default();
            if note.trim().is_empty() {
                if let Some(attached) = pending_v3_notes.get(&id) {
                    note = attached.clone();
                }
            }
            let tags_json: Option<String> = r.get(8)?;
            hl_batch.push(HighlightInput {
                id,
                document_id,
                text,
                note,
                color: r
                    .get::<_, Option<String>>(4)?
                    .unwrap_or_else(|| "yellow".to_string()),
                location_start: r.get(5)?,
                location_end: r.get(6)?,
                created_at: r.get::<_, Option<String>>(7)?.unwrap_or_else(|| now.clone()),
                readwise_highlight_id: r.get(9)?,
                tags: parse_tags_flexible(tags_json.as_deref()),
            });
            if hl_batch.len() >= 500 {
                let (ins, dedup) = upsert_highlights_batch(conn, &hl_batch)?;
                report.migrated_highlights += ins;
                report.deduplicated_highlights += dedup;
                hl_batch.clear();
            }
        }
        if !hl_batch.is_empty() {
            let (ins, dedup) = upsert_highlights_batch(conn, &hl_batch)?;
            report.migrated_highlights += ins;
            report.deduplicated_highlights += dedup;
        }
    }

    // Migrate Desktop `subtitles` table if present
    let has_subtitles_table: bool = legacy
        .query_row(
            "SELECT 1 FROM sqlite_master WHERE type='table' AND name='subtitles'",
            [],
            |_| Ok(true),
        )
        .optional()?
        .unwrap_or(false);
    if has_subtitles_table {
        let mut s = legacy.prepare("SELECT document_id, srt_content, bilingual_json FROM subtitles")?;
        let mut rows = s.query([])?;
        while let Some(r) = rows.next()? {
            let doc_id: String = r.get(0)?;
            let srt: String = r.get::<_, Option<String>>(1)?.unwrap_or_default();
            let bi_json: Option<String> = r.get(2)?;
            let segments = crate::sync_ai::parse_srt_or_json_subtitles(
                bi_json.as_deref().unwrap_or(&srt),
            );
            if !segments.is_empty() {
                let _ = save_cold_asset(conn, &doc_id, None, None, Some(&segments));
                report.migrated_subtitles += 1;
            }
        }
    }

    // Migrate settings (and Android `subtitle_$docId` / `blog_$docId` stuffed in settings!)
    let has_settings_table: bool = legacy
        .query_row(
            "SELECT 1 FROM sqlite_master WHERE type='table' AND name='settings'",
            [],
            |_| Ok(true),
        )
        .optional()?
        .unwrap_or(false);
    if has_settings_table {
        let mut s = legacy.prepare("SELECT key, value FROM settings")?;
        let mut rows = s.query([])?;
        let mut settings_map = HashMap::new();
        while let Some(r) = rows.next()? {
            let k: String = r.get(0)?;
            let raw_v: String = r.get::<_, Option<String>>(1)?.unwrap_or_default();
            let v = serde_json::from_str::<String>(&raw_v).unwrap_or(raw_v);
            if let Some(doc_id) = k.strip_prefix("subtitle_") {
                let segs = crate::sync_ai::parse_srt_or_json_subtitles(&v);
                if !segs.is_empty() {
                    let _ = save_cold_asset(conn, doc_id, None, None, Some(&segs));
                    report.migrated_subtitles += 1;
                }
            } else if let Some(doc_id) = k.strip_prefix("blog_") {
                if !v.trim().is_empty() {
                    let _ = save_cold_asset(conn, doc_id, None, Some(&v), None);
                    report.migrated_blogs += 1;
                }
            } else {
                settings_map.insert(k, v);
            }
        }
        save_settings_map(conn, &settings_map)?;
    }

    // Migrate ZenRead ratings if present
    let has_zen_ratings: bool = legacy
        .query_row(
            "SELECT 1 FROM sqlite_master WHERE type='table' AND name='zen_read_ratings'",
            [],
            |_| Ok(true),
        )
        .optional()?
        .unwrap_or(false);
    if has_zen_ratings {
        let mut s = legacy.prepare("SELECT document_id, rating, comment, feedback_tags_json, created_at FROM zen_read_ratings ORDER BY created_at ASC")?;
        let mut rows = s.query([])?;
        while let Some(r) = rows.next()? {
            let doc_id: Option<String> = r.get(0)?;
            if let Some(did) = doc_id.filter(|d| !d.is_empty()) {
                let rating: i64 = r.get::<_, Option<i64>>(1)?.unwrap_or(5);
                let comment: String = r.get::<_, Option<String>>(2)?.unwrap_or_default();
                let fb: String = r
                    .get::<_, Option<String>>(3)?
                    .unwrap_or_else(|| "[]".to_string());
                let ts: String = r
                    .get::<_, Option<String>>(4)?
                    .unwrap_or_else(|| Utc::now().to_rfc3339());
                let _ = conn.execute(
                    "INSERT OR REPLACE INTO zen_ratings (document_id, rating, comment, feedback_tags_json, updated_at)
                     VALUES (?1, ?2, ?3, ?4, ?5)",
                    params![did, rating, comment, fb, ts],
                );
            }
        }
    }

    Ok(report)
}

pub fn get_carplay_catalog(
    conn: &Connection,
    limit_per_tab: i64,
) -> Result<CarPlayCatalogResponse> {
    let limit = limit_per_tab.clamp(1, 50);

    fn fetch_bucket(conn: &Connection, sql: &str, limit: i64) -> Result<Vec<CarPlayCatalogItem>> {
        let mut stmt = conn.prepare(sql)?;
        let rows = stmt.query_map(params![limit], |r| {
            Ok(CarPlayCatalogItem {
                id: r.get(0)?,
                title: r.get::<_, Option<String>>(1)?.unwrap_or_default(),
                author: r.get::<_, Option<String>>(2)?.unwrap_or_default(),
                site_name: r.get::<_, Option<String>>(3)?.unwrap_or_default(),
                location: r.get::<_, Option<String>>(4)?.unwrap_or_default(),
                reading_progress: r.get::<_, Option<f64>>(5)?.unwrap_or(0.0),
                word_count: r.get::<_, Option<i64>>(6)?.unwrap_or(0),
                reading_time: r.get::<_, Option<String>>(7)?.unwrap_or_default(),
                has_body: r.get::<_, i64>(8).unwrap_or(0) != 0,
                has_blog: r.get::<_, i64>(9).unwrap_or(0) != 0,
                image_url: r.get::<_, Option<String>>(10)?.unwrap_or_default(),
                source_url: r
                    .get::<_, Option<String>>(11)?
                    .filter(|s| !s.trim().is_empty())
                    .or_else(|| r.get::<_, Option<String>>(12).ok().flatten())
                    .unwrap_or_default(),
            })
        })?;
        Ok(rows.filter_map(|r| r.ok()).collect())
    }

    let cols = "id, title, author, site_name, location, reading_progress,
                word_count, reading_time, has_body, has_blog, image_url, source_url, url";

    let reading = fetch_bucket(
        conn,
        &format!(
            "SELECT {cols} FROM documents_meta
             WHERE parent_id IS NULL AND TRIM(COALESCE(title, '')) != ''
               AND location = 'later'
             ORDER BY
               CASE WHEN reading_progress > 0.01 AND reading_progress < 0.98 THEN 0 ELSE 1 END ASC,
               COALESCE(NULLIF(last_activity_at, ''), NULLIF(saved_at, ''), NULLIF(created_at, ''), '') DESC,
               id DESC
             LIMIT ?1"
        ),
        limit,
    )?;

    let inbox = fetch_bucket(
        conn,
        &format!(
            "SELECT {cols} FROM documents_meta
             WHERE parent_id IS NULL AND TRIM(COALESCE(title, '')) != ''
               AND location = 'new'
             ORDER BY
               COALESCE(NULLIF(saved_at, ''), NULLIF(created_at, ''), NULLIF(last_activity_at, ''), '') DESC,
               id DESC
             LIMIT ?1"
        ),
        limit,
    )?;

    let ai_blog = fetch_bucket(
        conn,
        &format!(
            "SELECT {cols} FROM documents_meta
             WHERE parent_id IS NULL AND TRIM(COALESCE(title, '')) != ''
               AND has_blog = 1 AND location != 'trash'
             ORDER BY
               COALESCE(NULLIF(last_activity_at, ''), NULLIF(updated_at, ''), NULLIF(created_at, ''), '') DESC,
               id DESC
             LIMIT ?1"
        ),
        limit,
    )?;

    let feeds = fetch_bucket(
        conn,
        &format!(
            "SELECT {cols} FROM documents_meta
             WHERE parent_id IS NULL AND TRIM(COALESCE(title, '')) != ''
               AND location = 'feed'
             ORDER BY
               CASE WHEN highlights_count > 0 AND COALESCE(last_highlighted_at, '') != '' THEN 0 ELSE 1 END ASC,
               CASE WHEN highlights_count > 0 AND COALESCE(last_highlighted_at, '') != '' THEN last_highlighted_at ELSE '' END DESC,
               COALESCE(NULLIF(published_date, ''), NULLIF(saved_at, ''), NULLIF(created_at, ''), NULLIF(last_activity_at, ''), '') DESC,
               id DESC
             LIMIT ?1"
        ),
        limit,
    )?;

    Ok(CarPlayCatalogResponse {
        reading,
        inbox,
        ai_blog,
        feeds,
    })
}

/// Sub-millisecond snapshot builder for the iOS "读客日报 · ReaderQ" NYT-style Home Screen Widget:
/// Extracts active theme, Readwise token, live counts, up to 6 in-progress articles (`0.02 <= progress < 0.96`),
/// and up to 10 latest unread articles (deduplicated against in-progress items).
pub fn get_widget_briefing(conn: &Connection) -> Result<serde_json::Value> {
    let settings = get_settings(conn)?;

    let in_progress_count: i64 = conn
        .query_row(
            "SELECT COUNT(*) FROM documents_meta
             WHERE parent_id IS NULL AND title != ''
               AND location NOT IN ('trash', 'archive')
               AND (highlights_count > 0 OR (reading_progress >= 0.02 AND reading_progress < 0.96))",
            [],
            |r| r.get(0),
        )
        .unwrap_or(0);

    let inbox_count: i64 = conn
        .query_row(
            "SELECT COUNT(*) FROM documents_meta
             WHERE parent_id IS NULL AND title != ''
               AND location IN ('new', 'later', 'shortlist')",
            [],
            |r| r.get(0),
        )
        .unwrap_or(0);

    let select_cols = "SELECT id, url, source_url, title, author, source, category, location,
                              site_name, word_count, reading_time, created_at, updated_at,
                              published_date, summary, notes, image_url, parent_id,
                              reading_progress, last_activity_at, highlights_count,
                              has_body, has_blog, has_subtitles, tags_csv, last_highlighted_at
                       FROM documents_meta";

    let mut reading_stmt = conn.prepare(&format!(
        "{select_cols}
         WHERE parent_id IS NULL AND title != ''
           AND location NOT IN ('trash', 'archive')
           AND highlights_count > 0 AND last_highlighted_at != ''
         ORDER BY last_highlighted_at DESC, id DESC
         LIMIT 6"
    ))?;
    let reading_docs: Vec<DocumentMeta> = reading_stmt
        .query_map([], row_to_doc_meta)?
        .filter_map(|r| r.ok())
        .collect();

    let mut seen_ids: HashSet<String> = reading_docs.iter().map(|d| d.id.clone()).collect();

    fn source_bucket_key(d: &DocumentMeta) -> String {
        if let Some(ref s) = d.site_name {
            let trimmed = s.trim().to_lowercase();
            if !trimmed.is_empty() {
                return trimmed;
            }
        }
        if let Some(ref u) = d.source_url.as_ref().or(d.url.as_ref()) {
            if let Ok(parsed) = url::Url::parse(u) {
                if let Some(host) = parsed.host_str() {
                    return host.trim_start_matches("www.").to_lowercase();
                }
            }
        }
        if let Some(ref a) = d.author {
            let trimmed = a.trim().to_lowercase();
            if !trimmed.is_empty() {
                return trimmed;
            }
        }
        format!("doc_{}", d.id)
    }

    let mut source_counts: std::collections::HashMap<String, usize> =
        std::collections::HashMap::new();
    for rd in &reading_docs {
        *source_counts.entry(source_bucket_key(rd)).or_insert(0) += 1;
    }

    // Prioritize curated Inbox / Later / Shortlist ahead of noisy RSS `feed`,
    // and enforce a per-source cap (max 2 per site/domain on first pass) so one RSS source never floods the front page!
    let mut latest_stmt = conn.prepare(&format!(
        "{select_cols}
         WHERE parent_id IS NULL AND title != ''
           AND location NOT IN ('trash', 'archive')
         ORDER BY
           CASE WHEN location = 'new' THEN 0 WHEN location IN ('later', 'shortlist') THEN 1 ELSE 2 END ASC,
           COALESCE(NULLIF(saved_at, ''), NULLIF(created_at, ''), '') DESC,
           id DESC
         LIMIT 60"
    ))?;
    let candidates: Vec<DocumentMeta> = latest_stmt
        .query_map([], row_to_doc_meta)?
        .filter_map(|r| r.ok())
        .filter(|d| !seen_ids.contains(&d.id))
        .collect();

    let mut latest_docs: Vec<DocumentMeta> = Vec::with_capacity(12);
    for cand in &candidates {
        let key = source_bucket_key(cand);
        let cnt = *source_counts.get(&key).unwrap_or(&0);
        if cnt < 2 {
            source_counts.insert(key, cnt + 1);
            seen_ids.insert(cand.id.clone());
            latest_docs.push(cand.clone());
            if latest_docs.len() >= 12 {
                break;
            }
        }
    }
    // Graceful fallback if the user's entire library has fewer than 6 articles from diverse sources
    if latest_docs.len() + reading_docs.len() < 6 {
        for cand in candidates {
            if !seen_ids.contains(&cand.id) {
                seen_ids.insert(cand.id.clone());
                latest_docs.push(cand);
                if latest_docs.len() >= 12 {
                    break;
                }
            }
        }
    }

    fn doc_to_widget_json(d: &DocumentMeta) -> serde_json::Value {
        serde_json::json!({
            "id": d.id,
            "title": d.title,
            "author": d.author,
            "site_name": d.site_name,
            "source_url": d.source_url.as_ref().or(d.url.as_ref()),
            "image_url": d.image_url,
            "reading_time": d.reading_time,
            "word_count": d.word_count,
            "reading_progress": d.reading_progress,
            "location": d.location,
            "category": d.category,
            "highlights_count": d.highlights_count,
            "published_at": d.published_date.as_ref().or(d.created_at.as_ref()),
            "summary": d.summary.as_deref().map(|s| s.chars().take(140).collect::<String>()),
        })
    }

    let reading_json: Vec<serde_json::Value> = reading_docs.iter().map(doc_to_widget_json).collect();
    let latest_json: Vec<serde_json::Value> = latest_docs.iter().map(doc_to_widget_json).collect();

    Ok(serde_json::json!({
        "generated_at_epoch": Utc::now().timestamp(),
        "theme": settings.theme,
        "readwise_token": settings.readwise_token,
        "in_progress_count": in_progress_count,
        "inbox_count": inbox_count,
        "reading_items": reading_json,
        "latest_items": latest_json,
    }))
}

/// Sub-millisecond local sync & 4-bucket offline cache summary (`inbox / later / archive / feed`).
pub fn get_offline_and_sync_status(conn: &Connection) -> Result<serde_json::Value> {
    let read_sync_key = |key: &str| -> Option<String> {
        conn.query_row(
            "SELECT value FROM sync_state WHERE key = ?1",
            params![key],
            |r| r.get::<_, String>(0),
        )
        .ok()
        .filter(|s| !s.trim().is_empty())
    };

    let last_v3_sync = read_sync_key("last_v3_sync");
    let last_v2_sync = read_sync_key("last_v2_sync");
    let last_cloud_probe_at = read_sync_key("last_cloud_probe_at");
    let v2_full_aligned = read_sync_key("v2_full_aligned").as_deref() == Some("3");
    let has_v2_cursor = read_sync_key("v2_cursor").is_some();
    let curated_reconcile_v2 = read_sync_key("curated_reconcile_ver").as_deref() == Some("2");
    let last_curated_reconcile_epoch: i64 = read_sync_key("last_curated_reconcile_epoch")
        .and_then(|s| s.parse::<i64>().ok())
        .unwrap_or(0);
    let cached_cloud: Option<serde_json::Value> = read_sync_key("cached_cloud_counts")
        .and_then(|raw| serde_json::from_str(&raw).ok());

    let local_total_docs: i64 = conn
        .query_row(
            "SELECT COUNT(*) FROM documents_meta
             WHERE parent_id IS NULL AND location != 'trash' AND id NOT LIKE 'rw_book_%'",
            [],
            |r| r.get(0),
        )
        .unwrap_or(0);

    let local_virtual_books: i64 = conn
        .query_row(
            "SELECT COUNT(*) FROM documents_meta WHERE id LIKE 'rw_book_%'",
            [],
            |r| r.get(0),
        )
        .unwrap_or(0);

    let local_highlights: i64 = conn
        .query_row("SELECT COUNT(*) FROM highlights", [], |r| r.get(0))
        .unwrap_or(0);

    let outbox_pending: i64 = conn
        .query_row(
            "SELECT COUNT(*) FROM outbox_mutations WHERE retry_count < 5",
            [],
            |r| r.get(0),
        )
        .unwrap_or(0);

    let body_cache_bytes: i64 = conn
        .query_row(
            "SELECT COALESCE(SUM(html_bytes), 0) FROM document_bodies",
            [],
            |r| r.get(0),
        )
        .unwrap_or(0);

    let mut inbox_total = 0i64;
    let mut inbox_dl = 0i64;
    let mut later_total = 0i64;
    let mut later_dl = 0i64;
    let mut archive_total = 0i64;
    let mut archive_dl = 0i64;
    let mut feed_total = 0i64;
    let mut feed_dl = 0i64;

    let mut stmt = conn.prepare(
        "SELECT location, COUNT(*), COALESCE(SUM(CASE WHEN has_body = 1 THEN 1 ELSE 0 END), 0)
         FROM documents_meta
         WHERE parent_id IS NULL AND location != 'trash' AND id NOT LIKE 'rw_book_%'
         GROUP BY location",
    )?;
    let rows = stmt.query_map([], |r| {
        Ok((
            r.get::<_, String>(0)?,
            r.get::<_, i64>(1)?,
            r.get::<_, i64>(2)?,
        ))
    })?;
    for row in rows.flatten() {
        let (loc, tot, dl) = row;
        match loc.as_str() {
            "new" | "shortlist" => {
                inbox_total += tot;
                inbox_dl += dl;
            }
            "later" => {
                later_total += tot;
                later_dl += dl;
            }
            "archive" => {
                archive_total += tot;
                archive_dl += dl;
            }
            "feed" => {
                feed_total += tot;
                feed_dl += dl;
            }
            _ => {}
        }
    }

    let now_epoch = Utc::now().timestamp();
    // Periodic full active-list ghost reconciliation runs at most once every 24h (86400s);
    // everyday saves/moves/archives are handled in <1s by `updatedAfter` realtime delta sync!
    let needs_curated_reconcile =
        !curated_reconcile_v2 || (now_epoch - last_curated_reconcile_epoch) > 86400;
    let needs_highlights_alignment = has_v2_cursor || !v2_full_aligned;

    Ok(serde_json::json!({
        "last_v3_sync": last_v3_sync,
        "last_v2_sync": last_v2_sync,
        "last_cloud_probe_at": last_cloud_probe_at,
        "v2_full_aligned": v2_full_aligned,
        "needs_curated_reconcile": needs_curated_reconcile,
        "needs_highlights_alignment": needs_highlights_alignment,
        "local_total_docs": local_total_docs,
        "local_virtual_books": local_virtual_books,
        "local_highlights": local_highlights,
        "outbox_pending": outbox_pending,
        "body_cache_bytes": body_cache_bytes,
        "cached_cloud": cached_cloud,
        "buckets": {
            "inbox": { "total_meta": inbox_total, "downloaded_bodies": inbox_dl },
            "later": { "total_meta": later_total, "downloaded_bodies": later_dl },
            "archive": { "total_meta": archive_total, "downloaded_bodies": archive_dl },
            "feed": { "total_meta": feed_total, "downloaded_bodies": feed_dl },
        }
    }))
}

/// Clears cached offline HTML bodies for a specific bucket (`inbox | later | archive | feed`)
/// when the user turns OFF that bucket's Offline toggle, preserving all article metadata, AI blogs & highlights!
pub fn clear_bucket_offline_bodies(conn: &mut Connection, bucket: &str) -> Result<usize> {
    let where_loc = match bucket {
        "inbox" | "new" => "location IN ('new', 'shortlist')",
        "later" => "location = 'later'",
        "archive" => "location = 'archive' AND id NOT LIKE 'rw_book_%'",
        "feed" => "location = 'feed'",
        _ => return Ok(0),
    };
    let tx = conn.transaction()?;
    let cleared = tx.execute(
        &format!(
            "UPDATE document_bodies
             SET html_z = NULL, html_bytes = 0
             WHERE html_z IS NOT NULL
               AND document_id IN (SELECT id FROM documents_meta WHERE parent_id IS NULL AND {where_loc})"
        ),
        [],
    )?;
    tx.execute(
        "DELETE FROM document_bodies WHERE html_z IS NULL AND blog_z IS NULL AND subtitles_z IS NULL",
        [],
    )?;
    tx.execute(
        &format!(
            "UPDATE documents_meta SET has_body = 0 WHERE parent_id IS NULL AND {where_loc}"
        ),
        [],
    )?;
    tx.commit()?;
    Ok(cleared)
}

fn extract_clean_domain(source_url: Option<&str>, url: Option<&str>) -> String {
    for candidate in [source_url, url].into_iter().flatten() {
        let trimmed = candidate.trim();
        if trimmed.is_empty() {
            continue;
        }
        if let Ok(parsed) = url::Url::parse(trimmed) {
            if let Some(host) = parsed.host_str() {
                let mut h = host.to_lowercase();
                for prefix in ["www.", "m.", "mobile."] {
                    if let Some(stripped) = h.strip_prefix(prefix) {
                        h = stripped.to_string();
                    }
                }
                if !h.is_empty() && h != "readwise.io" {
                    return h;
                }
            }
        }
    }
    String::new()
}

fn is_generic_aggregator_platform(name: &str) -> bool {
    let lower = name.trim().to_lowercase();
    matches!(
        lower.as_str(),
        "youtube"
            | "youtube.com"
            | "youtu.be"
            | "x"
            | "x.com"
            | "twitter"
            | "twitter.com"
            | "substack"
            | "substack.com"
            | "medium"
            | "medium.com"
            | "bilibili"
            | "bilibili.com"
            | "哔哩哔哩"
            | "微信公众号"
            | "weixin"
            | "mp.weixin.qq.com"
            | "reddit"
            | "reddit.com"
            | "zhihu"
            | "zhihu.com"
            | "知乎"
            | "github"
            | "github.com"
            | "xiaohongshu"
            | "小红书"
            | "weibo"
            | "weibo.com"
            | "微博"
    )
}

fn is_generic_source_label(src: &str) -> bool {
    let lower = src.trim().to_lowercase();
    matches!(
        lower.as_str(),
        "reader" | "rss" | "feed" | "readwise" | "reader rss" | "reader feed" | "web"
    )
}

/// Deterministic 2-level RSS subscription classifier shared by both `get_rss_directory_tree`
/// and `query_documents(feed_filter = ...)` so badge counts & filtered streams match 100%!
pub fn classify_rss_feed_source(
    category: &str,
    site_name: Option<&str>,
    author: Option<&str>,
    source: Option<&str>,
    url: Option<&str>,
    source_url: Option<&str>,
) -> (String, String, String, String) {
    let domain = extract_clean_domain(source_url, url);
    let cat_lower = category.trim().to_lowercase();

    let group_key = if cat_lower == "video"
        || domain.contains("youtube.com")
        || domain.contains("youtu.be")
        || domain.contains("bilibili.com")
        || domain.contains("vimeo.com")
    {
        "video"
    } else if cat_lower == "email"
        || domain.contains("substack.com")
        || domain.contains("beehiiv.com")
        || domain.contains("buttondown.email")
        || domain.contains("convertkit")
        || domain.contains("ghost.io")
    {
        "newsletter"
    } else if cat_lower == "tweet"
        || domain.contains("x.com")
        || domain.contains("twitter.com")
        || domain.contains("bsky.app")
        || domain.contains("weibo.com")
        || domain.contains("reddit.com")
        || domain.contains("threads.net")
    {
        "social"
    } else {
        "blog"
    };

    let site = site_name.unwrap_or("").trim();
    let auth = author.unwrap_or("").trim();
    let src = source.unwrap_or("").trim();

    let display_title = if !site.is_empty() && !is_generic_aggregator_platform(site) {
        site.to_string()
    } else if !auth.is_empty() {
        auth.to_string()
    } else if !site.is_empty() {
        site.to_string()
    } else if !src.is_empty() && !is_generic_source_label(src) {
        src.to_string()
    } else if !domain.is_empty() {
        domain.clone()
    } else {
        "未命名订阅源".to_string()
    };

    let norm_key = display_title.trim().to_lowercase();
    let feed_key = format!("feed::{group_key}::{norm_key}");
    (group_key.to_string(), feed_key, display_title, domain)
}

pub fn matches_rss_feed_filter(doc: &DocumentMeta, filter_key: &str) -> bool {
    let f = filter_key.trim();
    if f.is_empty() || f == "all" {
        return true;
    }
    let (group_key, feed_key, _, _) = classify_rss_feed_source(
        &doc.category,
        doc.site_name.as_deref(),
        doc.author.as_deref(),
        doc.source.as_deref(),
        doc.url.as_deref(),
        doc.source_url.as_deref(),
    );
    if let Some(wanted_group) = f.strip_prefix("group::") {
        return group_key == wanted_group;
    }
    feed_key == f
}

/// Builds the complete 2-level RSS Subscription Directory Tree (`媒体专栏 / 视频频道 / 邮件通讯 / 社交与社区 -> 各订阅源`).
pub fn get_rss_directory_tree(conn: &Connection) -> Result<RssDirectoryTree> {
    let exhausted: bool = conn
        .query_row(
            "SELECT value FROM sync_state WHERE key = 'rss_tree_exhausted'",
            [],
            |r| r.get::<_, String>(0),
        )
        .ok()
        .map(|v| v == "1")
        .unwrap_or(false);

    let mut stmt = conn.prepare(
        "SELECT category, site_name, author, source, url, source_url,
                reading_progress,
                COALESCE(NULLIF(published_date, ''), NULLIF(created_at, ''), last_activity_at),
                image_url
         FROM documents_meta
         WHERE parent_id IS NULL AND location = 'feed'",
    )?;

    struct AccNode {
        feed_key: String,
        title: String,
        domain: String,
        group_key: String,
        total_count: i64,
        unread_count: i64,
        latest_activity_at: String,
        sample_image_url: Option<String>,
    }

    let mut nodes: HashMap<String, AccNode> = HashMap::new();
    let mut total_articles = 0i64;
    let mut total_unread = 0i64;

    let rows = stmt.query_map([], |r| {
        Ok((
            r.get::<_, String>(0)?,
            r.get::<_, Option<String>>(1)?,
            r.get::<_, Option<String>>(2)?,
            r.get::<_, Option<String>>(3)?,
            r.get::<_, Option<String>>(4)?,
            r.get::<_, Option<String>>(5)?,
            r.get::<_, f64>(6)?,
            r.get::<_, String>(7)?,
            r.get::<_, Option<String>>(8)?,
        ))
    })?;

    for row in rows {
        let (cat, site_name, author, source, url, source_url, progress, activity_at, image_url) =
            row?;
        total_articles += 1;
        let is_unread = progress < 0.85;
        if is_unread {
            total_unread += 1;
        }
        let (group_key, feed_key, display_title, domain) = classify_rss_feed_source(
            &cat,
            site_name.as_deref(),
            author.as_deref(),
            source.as_deref(),
            url.as_deref(),
            source_url.as_deref(),
        );

        let entry = nodes.entry(feed_key.clone()).or_insert_with(|| AccNode {
            feed_key,
            title: display_title,
            domain: domain.clone(),
            group_key,
            total_count: 0,
            unread_count: 0,
            latest_activity_at: activity_at.clone(),
            sample_image_url: None,
        });
        entry.total_count += 1;
        if is_unread {
            entry.unread_count += 1;
        }
        if entry.domain.is_empty() && !domain.is_empty() {
            entry.domain = domain;
        }
        if activity_at > entry.latest_activity_at {
            entry.latest_activity_at = activity_at;
        }
        if entry.sample_image_url.is_none() {
            if let Some(img) = image_url.filter(|s| s.trim().starts_with("http")) {
                entry.sample_image_url = Some(img);
            }
        }
    }

    let total_sources = nodes.len();
    let group_defs = [
        ("blog", "媒体专栏与博客"),
        ("video", "视频频道订阅"),
        ("newsletter", "邮件通讯 Newsletters"),
        ("social", "社交与社区动态"),
    ];

    let mut grouped: HashMap<String, Vec<RssFeedSourceNode>> = HashMap::new();
    for (_, acc) in nodes {
        grouped
            .entry(acc.group_key.clone())
            .or_default()
            .push(RssFeedSourceNode {
                feed_key: acc.feed_key,
                title: acc.title,
                domain: acc.domain,
                group_key: acc.group_key,
                total_count: acc.total_count,
                unread_count: acc.unread_count,
                latest_activity_at: acc.latest_activity_at,
                sample_image_url: acc.sample_image_url,
            });
    }

    let mut groups = Vec::new();
    for (g_key, g_label) in group_defs {
        let mut list = grouped.remove(g_key).unwrap_or_default();
        if list.is_empty() {
            continue;
        }
        list.sort_by(|a, b| {
            b.latest_activity_at
                .cmp(&a.latest_activity_at)
                .then_with(|| b.unread_count.cmp(&a.unread_count))
                .then_with(|| b.total_count.cmp(&a.total_count))
                .then_with(|| a.title.cmp(&b.title))
        });
        let g_total: i64 = list.iter().map(|n| n.total_count).sum();
        let g_unread: i64 = list.iter().map(|n| n.unread_count).sum();
        groups.push(RssFeedGroupNode {
            group_key: g_key.to_string(),
            label: g_label.to_string(),
            total_count: g_total,
            unread_count: g_unread,
            source_count: list.len(),
            feeds: list,
        });
    }

    Ok(RssDirectoryTree {
        total_articles,
        total_unread,
        total_sources,
        has_more_cloud_history: !exhausted,
        groups,
    })
}

#[cfg(test)]
mod rss_tree_tests {
    use super::*;

    #[test]
    fn test_rss_directory_tree_and_filtering() {
        let db_path = std::env::temp_dir().join(format!(
            "readerq_rss_tree_test_{}.db",
            rand::random::<u64>()
        ));
        let mut conn = open_db(&db_path).unwrap();

        let docs = vec![
            DocumentInput {
                id: "yt_1".into(),
                url: Some("https://readwise.io/reader/view/yt_1".into()),
                source_url: Some("https://www.youtube.com/watch?v=abc".into()),
                title: Some("Deep Learning Lecture".into()),
                author: Some("Andrej Karpathy".into()),
                source: Some("Reader RSS".into()),
                category: Some("video".into()),
                location: Some("feed".into()),
                site_name: Some("YouTube".into()),
                word_count: Some(1200),
                reading_time: Some("10 mins".into()),
                created_at: Some("2026-12-02T09:00:00Z".into()),
                updated_at: Some("2026-12-02T09:00:00Z".into()),
                published_date: Some("2026-12-02T08:00:00Z".into()),
                saved_at: None,
                summary: None,
                notes: None,
                image_url: None,
                parent_id: None,
                reading_progress: Some(0.1),
                html_content: None,
                blog_markdown: None,
                tags: vec![],
            },
            DocumentInput {
                id: "yt_2".into(),
                url: Some("https://readwise.io/reader/view/yt_2".into()),
                source_url: Some("https://www.youtube.com/watch?v=def".into()),
                title: Some("Notion 3.0 Review".into()),
                author: Some("The Organized Notebook".into()),
                source: Some("Reader RSS".into()),
                category: Some("video".into()),
                location: Some("feed".into()),
                site_name: Some("YouTube".into()),
                word_count: Some(800),
                reading_time: Some("6 mins".into()),
                created_at: Some("2026-12-02T10:00:00Z".into()),
                updated_at: Some("2026-12-02T10:00:00Z".into()),
                published_date: Some("2026-12-02T10:00:00Z".into()),
                saved_at: None,
                summary: None,
                notes: None,
                image_url: None,
                parent_id: None,
                reading_progress: Some(0.95),
                html_content: None,
                blog_markdown: None,
                tags: vec![],
            },
            DocumentInput {
                id: "blog_1".into(),
                url: Some("https://www.leiphone.com/news/1".into()),
                source_url: Some("https://www.leiphone.com/news/1".into()),
                title: Some("AI 芯片新架构深度剖析".into()),
                author: Some("张伟".into()),
                source: Some("Reader RSS".into()),
                category: Some("rss".into()),
                location: Some("feed".into()),
                site_name: Some("雷峰网".into()),
                word_count: Some(3200),
                reading_time: Some("12 mins".into()),
                created_at: Some("2026-12-02T11:00:00Z".into()),
                updated_at: Some("2026-12-02T11:00:00Z".into()),
                published_date: Some("2026-12-02T11:00:00Z".into()),
                saved_at: None,
                summary: None,
                notes: None,
                image_url: None,
                parent_id: None,
                reading_progress: Some(0.0),
                html_content: None,
                blog_markdown: None,
                tags: vec![],
            },
        ];

        upsert_documents_batch(&mut conn, &docs).unwrap();
        let tree = get_rss_directory_tree(&conn).unwrap();
        assert_eq!(tree.total_articles, 3);
        assert_eq!(tree.total_unread, 2);
        assert_eq!(tree.total_sources, 3);
        assert_eq!(tree.groups.len(), 2);

        let video_group = tree.groups.iter().find(|g| g.group_key == "video").unwrap();
        assert_eq!(video_group.source_count, 2);
        assert_eq!(video_group.total_count, 2);
        assert_eq!(video_group.unread_count, 1);

        let karpathy_docs = query_documents(
            &conn,
            &DocumentQuery {
                location: Some("feed".into()),
                category: None,
                tag: None,
                search: None,
                prioritize_inbox: None,
                only_with_highlights: None,
                feed_filter: Some("feed::video::andrej karpathy".into()),
                unread_only: None,
                only_with_blog: None,
                limit: Some(50),
                offset: Some(0),
            },
        )
        .unwrap();
        assert_eq!(karpathy_docs.len(), 1);
        assert_eq!(karpathy_docs[0].id, "yt_1");
        let _ = std::fs::remove_file(&db_path);
    }

    #[test]
    fn test_fts5_rowid_drift_self_heals_without_constraint_failed() {
        let db_path = std::env::temp_dir().join(format!(
            "readerq_fts_drift_test_{}.db",
            rand::random::<u64>()
        ));
        let mut conn = open_db(&db_path).unwrap();

        upsert_documents_batch(
            &mut conn,
            &[
                DocumentInput {
                    id: "doc_1".into(),
                    url: Some("https://example.com/1".into()),
                    source_url: Some("https://example.com/1".into()),
                    title: Some("智能路由深度访谈".into()),
                    author: Some("Z Finance".into()),
                    source: Some("Reader".into()),
                    category: Some("article".into()),
                    location: Some("new".into()),
                    site_name: Some("woshipm.com".into()),
                    word_count: Some(1000),
                    reading_time: Some("4 mins".into()),
                    created_at: Some("2026-12-07T08:00:00Z".into()),
                    updated_at: Some("2026-12-07T08:00:00Z".into()),
                    published_date: Some("2026-12-07T08:00:00Z".into()),
                    saved_at: None,
                    summary: None,
                    notes: None,
                    image_url: None,
                    parent_id: None,
                    reading_progress: Some(0.2),
                    html_content: None,
                    blog_markdown: None,
                    tags: vec!["routing".into()],
                },
                DocumentInput {
                    id: "doc_2".into(),
                    url: Some("https://example.com/2".into()),
                    source_url: Some("https://example.com/2".into()),
                    title: Some("另一篇参考文章".into()),
                    author: None,
                    source: Some("Reader".into()),
                    category: Some("article".into()),
                    location: Some("new".into()),
                    site_name: None,
                    word_count: Some(500),
                    reading_time: None,
                    created_at: Some("2026-12-07T09:00:00Z".into()),
                    updated_at: Some("2026-12-07T09:00:00Z".into()),
                    published_date: None,
                    saved_at: None,
                    summary: None,
                    notes: None,
                    image_url: None,
                    parent_id: None,
                    reading_progress: Some(0.0),
                    html_content: None,
                    blog_markdown: None,
                    tags: vec![],
                },
            ],
        )
        .unwrap();

        upsert_highlights_batch(
            &mut conn,
            &[
                HighlightInput {
                    id: "hl_1".into(),
                    document_id: "doc_1".into(),
                    text: "同一个模型由不同服务商部署，效果也会明显不同。".into(),
                    note: "".into(),
                    color: "yellow".into(),
                    location_start: Some(0),
                    location_end: Some(23),
                    created_at: "2026-12-07T10:00:00Z".into(),
                    readwise_highlight_id: None,
                    tags: vec!["readerq".into()],
                },
                HighlightInput {
                    id: "hl_2".into(),
                    document_id: "doc_1".into(),
                    text: "一个Token并不等于另一个Token。".into(),
                    note: "".into(),
                    color: "yellow".into(),
                    location_start: Some(25),
                    location_end: Some(45),
                    created_at: "2026-12-07T10:01:00Z".into(),
                    readwise_highlight_id: None,
                    tags: vec!["readerq".into()],
                },
            ],
        )
        .unwrap();

        // 1. Reproduce the exact legacy poison bug: update_highlight omitted `rowid`, shifting hl_1 to rowid=3!
        conn.execute("DELETE FROM highlights_fts WHERE hl_id = 'hl_1'", [])
            .unwrap();
        conn.execute(
            "INSERT INTO highlights_fts (hl_id, doc_id, text, note, tags_text)
             VALUES ('hl_1', 'doc_1', '同一个模型由不同服务商部署，效果也会明显不同。', '手动批注', 'readerq')",
            [],
        )
        .unwrap();

        // Even BEFORE startup self-heal, inserting hl_3 (which takes rowid=3 in `highlights`) must NOT fail!
        upsert_highlights_batch(
            &mut conn,
            &[HighlightInput {
                id: "hl_3".into(),
                document_id: "doc_1".into(),
                text: "跨过绿色洞察胶囊的新多段高亮内容。".into(),
                note: "".into(),
                color: "yellow".into(),
                location_start: Some(50),
                location_end: Some(80),
                created_at: "2026-12-07T10:02:00Z".into(),
                readwise_highlight_id: None,
                tags: vec!["readerq".into()],
            }],
        )
        .expect("upsert_highlights_batch must never throw constraint failed on drifted highlights_fts");

        // Verify all 3 highlights exist and match 1:1 in highlights_fts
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

        // 2. Poison both highlights_fts AND documents_fts and verify startup self-heal repairs both cleanly!
        conn.execute("DELETE FROM highlights_fts WHERE hl_id = 'hl_2'", [])
            .unwrap();
        conn.execute(
            "INSERT INTO highlights_fts (hl_id, doc_id, text, note, tags_text)
             VALUES ('hl_2', 'doc_1', '一个Token并不等于另一个Token。', '', 'readerq')",
            [],
        )
        .unwrap();
        conn.execute("DELETE FROM documents_fts WHERE doc_id = 'doc_1'", [])
            .unwrap();
        conn.execute(
            "INSERT INTO documents_fts (doc_id, title, author, summary, notes, tags_text)
             VALUES ('doc_1', '智能路由深度访谈', 'Z Finance', '', '', 'routing')",
            [],
        )
        .unwrap();

        let (hl_healed, doc_healed) = heal_fts5_rowid_drift_in_db(&conn).unwrap();
        assert!(hl_healed >= 2);
        assert!(doc_healed >= 2);

        // 3. Updating doc_1 metadata via update_document_metadata must keep documents_fts.rowid == documents_meta.rowid
        update_document_metadata(
            &mut conn,
            "doc_1",
            Some("智能路由深度访谈（精读版）"),
            None,
            None,
            Some("核心洞察笔记"),
            Some(&["routing".into(), "ai".into()]),
        )
        .unwrap();
        // Subsequent insert of doc_3 (rowid=3) must succeed cleanly!
        upsert_documents_batch(
            &mut conn,
            &[DocumentInput {
                id: "doc_3".into(),
                url: Some("https://example.com/3".into()),
                source_url: None,
                title: Some("第三篇文章".into()),
                author: None,
                source: None,
                category: Some("article".into()),
                location: Some("new".into()),
                site_name: None,
                word_count: Some(300),
                reading_time: None,
                created_at: Some("2026-12-07T11:00:00Z".into()),
                updated_at: Some("2026-12-07T11:00:00Z".into()),
                published_date: None,
                saved_at: None,
                summary: None,
                notes: None,
                image_url: None,
                parent_id: None,
                reading_progress: Some(0.0),
                html_content: None,
                blog_markdown: None,
                tags: vec![],
            }],
        )
        .expect("upsert_documents_batch must never throw constraint failed after update_document_metadata");

        let doc_mismatch: i64 = conn
            .query_row(
                "SELECT COUNT(*) FROM documents_fts f LEFT JOIN documents_meta d ON d.rowid = f.rowid WHERE d.rowid IS NULL OR d.id != f.doc_id",
                [],
                |r| r.get(0),
            )
            .unwrap();
        assert_eq!(doc_mismatch, 0);

        let _ = std::fs::remove_file(&db_path);
    }

    #[test]
    fn test_carplay_catalog_and_only_with_blog_filter() {
        let db_path = std::env::temp_dir().join(format!(
            "readerq_carplay_test_{}.db",
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        let _ = std::fs::remove_file(&db_path);
        let mut conn = open_db(&db_path).unwrap();

        upsert_documents_batch(
            &mut conn,
            &[
                DocumentInput {
                    id: "later_unread".into(),
                    url: Some("https://example.com/l1".into()),
                    source_url: None,
                    title: Some("Later Unread".into()),
                    author: Some("Author A".into()),
                    source: None,
                    category: Some("article".into()),
                    location: Some("later".into()),
                    site_name: Some("Site A".into()),
                    word_count: Some(1200),
                    reading_time: Some("6 min".into()),
                    created_at: Some("2026-12-20T10:00:00Z".into()),
                    updated_at: Some("2026-12-20T10:00:00Z".into()),
                    published_date: None,
                    saved_at: Some("2026-12-20T10:00:00Z".into()),
                    summary: None,
                    notes: None,
                    image_url: None,
                    parent_id: None,
                    reading_progress: Some(0.0),
                    html_content: Some("<p>body</p>".into()),
                    blog_markdown: None,
                    tags: vec![],
                },
                DocumentInput {
                    id: "later_in_progress".into(),
                    url: Some("https://example.com/l2".into()),
                    source_url: None,
                    title: Some("Later In Progress".into()),
                    author: Some("Author B".into()),
                    source: None,
                    category: Some("article".into()),
                    location: Some("later".into()),
                    site_name: Some("Site B".into()),
                    word_count: Some(1800),
                    reading_time: Some("9 min".into()),
                    created_at: Some("2026-12-19T10:00:00Z".into()),
                    updated_at: Some("2026-12-19T10:00:00Z".into()),
                    published_date: None,
                    saved_at: Some("2026-12-19T10:00:00Z".into()),
                    summary: None,
                    notes: None,
                    image_url: None,
                    parent_id: None,
                    reading_progress: Some(0.42),
                    html_content: Some("<p>body</p>".into()),
                    blog_markdown: Some("# Blog".into()),
                    tags: vec![],
                },
                DocumentInput {
                    id: "inbox_item".into(),
                    url: Some("https://example.com/n1".into()),
                    source_url: None,
                    title: Some("Inbox Article".into()),
                    author: None,
                    source: None,
                    category: Some("article".into()),
                    location: Some("new".into()),
                    site_name: None,
                    word_count: Some(800),
                    reading_time: None,
                    created_at: Some("2026-12-21T10:00:00Z".into()),
                    updated_at: Some("2026-12-21T10:00:00Z".into()),
                    published_date: None,
                    saved_at: Some("2026-12-21T10:00:00Z".into()),
                    summary: None,
                    notes: None,
                    image_url: None,
                    parent_id: None,
                    reading_progress: Some(0.0),
                    html_content: None,
                    blog_markdown: None,
                    tags: vec![],
                },
                DocumentInput {
                    id: "feed_blog".into(),
                    url: Some("https://example.com/f1".into()),
                    source_url: None,
                    title: Some("Feed Blog".into()),
                    author: None,
                    source: None,
                    category: Some("rss".into()),
                    location: Some("feed".into()),
                    site_name: Some("RSS Site".into()),
                    word_count: Some(900),
                    reading_time: None,
                    created_at: Some("2026-12-22T10:00:00Z".into()),
                    updated_at: Some("2026-12-22T10:00:00Z".into()),
                    published_date: Some("2026-12-22T10:00:00Z".into()),
                    saved_at: Some("2026-12-22T10:00:00Z".into()),
                    summary: None,
                    notes: None,
                    image_url: None,
                    parent_id: None,
                    reading_progress: Some(0.0),
                    html_content: Some("<p>feed</p>".into()),
                    blog_markdown: Some("# Feed Blog".into()),
                    tags: vec![],
                },
                DocumentInput {
                    id: "trash_blog".into(),
                    url: Some("https://example.com/t1".into()),
                    source_url: None,
                    title: Some("Trashed Blog".into()),
                    author: None,
                    source: None,
                    category: Some("article".into()),
                    location: Some("trash".into()),
                    site_name: None,
                    word_count: Some(500),
                    reading_time: None,
                    created_at: Some("2026-12-23T10:00:00Z".into()),
                    updated_at: Some("2026-12-23T10:00:00Z".into()),
                    published_date: None,
                    saved_at: Some("2026-12-23T10:00:00Z".into()),
                    summary: None,
                    notes: None,
                    image_url: None,
                    parent_id: None,
                    reading_progress: Some(0.0),
                    html_content: Some("<p>trash</p>".into()),
                    blog_markdown: Some("# Trash Blog".into()),
                    tags: vec![],
                },
            ],
        )
        .unwrap();

        let catalog = get_carplay_catalog(&conn, 24).unwrap();
        assert_eq!(catalog.reading.len(), 2);
        // In-progress article must be prioritized first in reading tab
        assert_eq!(catalog.reading[0].id, "later_in_progress");
        assert_eq!(catalog.reading[1].id, "later_unread");
        assert_eq!(catalog.inbox.len(), 1);
        assert_eq!(catalog.inbox[0].id, "inbox_item");
        assert_eq!(catalog.feeds.len(), 1);
        assert_eq!(catalog.feeds[0].id, "feed_blog");
        // ai_blog excludes trashed documents and includes only has_blog = 1
        let blog_ids: Vec<&str> = catalog.ai_blog.iter().map(|i| i.id.as_str()).collect();
        assert!(blog_ids.contains(&"later_in_progress"));
        assert!(blog_ids.contains(&"feed_blog"));
        assert!(!blog_ids.contains(&"trash_blog"));
        assert!(!blog_ids.contains(&"later_unread"));

        // Curated stream (`location: None`) excludes unhighlighted RSS feeds
        let q_res = query_documents(
            &conn,
            &DocumentQuery {
                only_with_blog: Some(true),
                limit: Some(20),
                ..Default::default()
            },
        )
        .unwrap();
        assert_eq!(q_res.len(), 1);
        assert_eq!(q_res[0].id, "later_in_progress");
        assert!(q_res.iter().all(|d| d.has_blog));

        let q_feed_blog = query_documents(
            &conn,
            &DocumentQuery {
                location: Some("feed".into()),
                only_with_blog: Some(true),
                limit: Some(20),
                ..Default::default()
            },
        )
        .unwrap();
        assert_eq!(q_feed_blog.len(), 1);
        assert_eq!(q_feed_blog[0].id, "feed_blog");

        let _ = std::fs::remove_file(&db_path);
    }
}
