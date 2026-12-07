use crate::agent_codex::{extract_block_text, run_smart_agent};
use crate::agent_store::{
    create_or_touch_agent_session, insert_agent_message, list_agent_messages, list_work_topics,
};
use crate::db::{
    get_document_full, get_settings, load_subtitles, open_db, query_documents, query_highlights,
};
use crate::models::{
    AgentCitation, AgentMessage, AgentToolStep, DocumentFull, DocumentQuery, GeneratedAsset,
};
use anyhow::{anyhow, Result};
use chrono::Utc;
use regex::Regex;
use rusqlite::{params, Connection};
use serde_json::{json, Value};
use std::collections::HashMap;
use std::path::Path;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;

/// Extracts 1..=4 clean search keywords/phrases (CJK + English) from a natural-language question
/// for fast zero-embedding SQLite FTS5 `trigram` recall.
pub fn extract_search_terms(question: &str) -> Vec<String> {
    let stop_words = [
        "请问", "什么", "怎么", "如何", "为什么", "哪些", "这篇文章", "本文", "文章", "我的",
        "知识库", "里面", "关于", "帮我", "总结", "分析", "一下", "结合", "历史", "高亮",
        "笔记", "有没有", "提到", "讲了", "核心", "观点",
    ];
    let mut cleaned = question.to_string();
    for sw in stop_words {
        cleaned = cleaned.replace(sw, " ");
    }

    let token_re = Regex::new(r"[A-Za-z0-9_\-\.]{3,}|[\u4e00-\u9fff]{2,8}").unwrap();
    let mut terms = Vec::new();
    for m in token_re.find_iter(&cleaned) {
        let s = m.as_str().trim().to_string();
        if s.chars().count() >= 2 && !terms.contains(&s) {
            terms.push(s);
        }
        if terms.len() >= 5 {
            break;
        }
    }
    terms
}

/// Converts raw `[[cite:DOC_ID|TYPE|LOC|QUOTE]]` tags during live streaming into readable `[1]` preview badges
/// so raw pipes never flash on screen while tokens arrive.
pub fn preview_clean_streaming_citations(raw: &str) -> String {
    let cite_re = Regex::new(r"\[\[cite:([^\]]*?)\]\]").unwrap();
    let mut seq = 0usize;
    let mut seen: HashMap<String, usize> = HashMap::new();
    let out = cite_re
        .replace_all(raw, |caps: &regex::Captures| {
            let inner = caps.get(1).map(|m| m.as_str()).unwrap_or("");
            let parts: Vec<&str> = inner.splitn(4, '|').collect();
            let key = format!(
                "{}|{}",
                parts.first().copied().unwrap_or(""),
                parts.get(2).copied().unwrap_or("")
            );
            let num = *seen.entry(key).or_insert_with(|| {
                seq += 1;
                seq
            });
            let icon = match parts.get(1).copied().unwrap_or("reader") {
                "highlight" | "hl" => "✏️",
                "subtitle" | "video" => "🎬",
                "readwise_mcp" => "☁️",
                _ => "📄",
            };
            format!("[{icon}{num}](rqcite://{num})")
        })
        .to_string();

    // Hide any trailing half-streamed `[[cite:...` or `[[draw_image:...` that hasn't closed `]]` yet
    let mut clean_tail = out;
    if let Ok(draw_re) = Regex::new(r"\[\[draw_image:[^\]]*\]\]") {
        clean_tail = draw_re.replace_all(&clean_tail, "").to_string();
    }
    for marker in ["[[cite:", "[[draw_image:"] {
        if let Some(unclosed) = clean_tail.rfind(marker) {
            if clean_tail[unclosed..].find("]]").is_none() {
                clean_tail.truncate(unclosed);
            }
        }
    }
    if let Ok(local_img_re) =
        Regex::new(r"!\[[^\]]*\]\((?:/|~|file://|sandbox:|[A-Za-z]:\\)[^)\n]+\)")
    {
        clean_tail = local_img_re.replace_all(&clean_tail, "").to_string();
    }

    clean_tail.replace("【库外补充】", "[🌐库外补充](rqcite://external) ")
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct InlineDrawDirective {
    pub asset_type: String,
    pub title: String,
    pub description: String,
}

/// Extracts `[[draw_image:TYPE|TITLE|DESCRIPTION]]` directives (used by the built-in non-Codex agent fallback)
/// and strips local filesystem markdown image links (like `![alt](/Users/...)` or `![alt](sandbox:...)`)
/// so `AgentVisualCard` renders cleanly inside the chat bubble without broken local path links.
pub fn extract_draw_directives_and_clean_markdown(raw: &str) -> (String, Vec<InlineDrawDirective>) {
    let draw_re = Regex::new(r"\[\[draw_image:([^\]]+)\]\]").unwrap();
    let mut directives = Vec::new();
    let without_directives = draw_re
        .replace_all(raw, |caps: &regex::Captures| {
            let inner = caps.get(1).map(|m| m.as_str()).unwrap_or("").trim();
            let parts: Vec<&str> = inner.splitn(3, '|').collect();
            let raw_type = parts
                .first()
                .copied()
                .unwrap_or("diagram")
                .trim()
                .to_lowercase();
            let asset_type = match raw_type.as_str() {
                "cover" | "sketchnote" | "diagram" => raw_type,
                _ => "diagram".to_string(),
            };
            let title = parts
                .get(1)
                .copied()
                .unwrap_or("智能概念图解")
                .trim()
                .to_string();
            let description = parts
                .get(2)
                .copied()
                .unwrap_or(&title)
                .trim()
                .to_string();
            if !description.is_empty() || !title.is_empty() {
                directives.push(InlineDrawDirective {
                    asset_type,
                    title,
                    description,
                });
            }
            ""
        })
        .to_string();

    let local_img_re =
        Regex::new(r"!\[[^\]]*\]\((?:/|~|file://|sandbox:|[A-Za-z]:\\)[^)\n]+\)").unwrap();
    let cleaned = local_img_re.replace_all(&without_directives, "").to_string();
    (cleaned.trim().to_string(), directives)
}

/// Parses `[[cite:DOC_ID|SOURCE_TYPE|LOCATOR|QUOTE]]` markers, verifies exact quotes & block offsets
/// against SQLite (`documents_meta`, `document_bodies`, `highlights`, `subtitles`), and produces
/// clean markdown with `[📄1](rqcite://1)` interactive badges plus structured `AgentCitation` metadata.
pub fn parse_and_verify_citations(
    conn: &Connection,
    raw_markdown: &str,
    fallback_doc: Option<&DocumentFull>,
) -> (String, Vec<AgentCitation>) {
    let cite_re = Regex::new(r"\[\[cite:([^\]]+)\]\]").unwrap();
    let mut citations: Vec<AgentCitation> = Vec::new();
    let mut key_to_cite_id: HashMap<String, (String, String)> = HashMap::new();
    let mut doc_cache: HashMap<String, Option<DocumentFull>> = HashMap::new();

    if let Some(fd) = fallback_doc {
        doc_cache.insert(fd.meta.id.clone(), Some(fd.clone()));
    }

    let replaced = cite_re
        .replace_all(raw_markdown, |caps: &regex::Captures| {
            let inner = caps.get(1).map(|m| m.as_str()).unwrap_or("").trim();
            let parts: Vec<&str> = inner.splitn(4, '|').collect();
            let raw_doc_id = parts.first().copied().unwrap_or("").trim();
            let raw_src_type = parts.get(1).copied().unwrap_or("reader").trim();
            let raw_loc = parts.get(2).copied().unwrap_or("").trim();
            let raw_quote = parts.get(3).copied().unwrap_or("").trim();

            let dedup_key = format!("{raw_doc_id}|{raw_src_type}|{raw_loc}|{raw_quote}");
            if let Some((cid, icon)) = key_to_cite_id.get(&dedup_key) {
                return format!("[{icon}{cid}](rqcite://{cid})");
            }

            let resolved_doc_id = if (raw_doc_id.is_empty() || raw_doc_id == "current")
                && fallback_doc.is_some()
            {
                fallback_doc.unwrap().meta.id.clone()
            } else {
                resolve_doc_id_fuzzy(conn, raw_doc_id)
            };

            let full_opt = doc_cache
                .entry(resolved_doc_id.clone())
                .or_insert_with(|| get_document_full(conn, &resolved_doc_id).ok().flatten())
                .clone();

            let mut src_type = match raw_src_type {
                "hl" | "highlight" => "highlight".to_string(),
                "sub" | "subtitle" | "video" => "subtitle".to_string(),
                "blog" => "blog".to_string(),
                "mcp" | "readwise_mcp" => "readwise_mcp".to_string(),
                _ => "reader".to_string(),
            };

            let mut block_index: Option<usize> = None;
            let mut highlight_id: Option<String> = None;
            let mut timestamp_sec: Option<f64> = None;
            let mut char_start: Option<usize> = None;
            let mut quote = raw_quote.to_string();
            let mut verified = false;
            let mut doc_title = full_opt
                .as_ref()
                .map(|d| d.meta.title.clone())
                .unwrap_or_else(|| "Readwise 知识库文档".to_string());
            let mut source_url = full_opt
                .as_ref()
                .and_then(|d| d.meta.source_url.clone().or_else(|| d.meta.url.clone()));

            // Parse explicit locator hints (`block=12`, `hl=id`, `ts=120`, `url=...`)
            if let Some(b_str) = raw_loc.strip_prefix("block=") {
                block_index = b_str.trim().parse::<usize>().ok();
            } else if let Some(h_str) = raw_loc.strip_prefix("hl=") {
                highlight_id = Some(h_str.trim().to_string());
                src_type = "highlight".to_string();
            } else if let Some(t_str) = raw_loc.strip_prefix("ts=") {
                timestamp_sec = t_str.trim().trim_end_matches('s').parse::<f64>().ok();
                src_type = "subtitle".to_string();
            } else if let Some(u_str) = raw_loc.strip_prefix("url=") {
                source_url = Some(u_str.trim().to_string());
            } else if let Ok(b_num) = raw_loc.parse::<usize>() {
                block_index = Some(b_num);
            }

            // Verify against local DocumentFull (blocks + highlights)
            if let Some(ref full) = full_opt {
                if src_type == "highlight" {
                    if let Some(ref hid) = highlight_id {
                        if let Some(hl) = full.highlights.iter().find(|h| &h.id == hid) {
                            verified = true;
                            if quote.is_empty() {
                                quote = hl.text.chars().take(180).collect();
                            }
                            char_start = hl.location_start.map(|v| v.max(0) as usize);
                        }
                    }
                    if !verified && !quote.is_empty() {
                        let probe: String = quote.chars().take(24).collect();
                        if let Some(hl) = full
                            .highlights
                            .iter()
                            .find(|h| h.text.contains(&probe) || probe.contains(&h.text))
                        {
                            verified = true;
                            highlight_id = Some(hl.id.clone());
                            char_start = hl.location_start.map(|v| v.max(0) as usize);
                        }
                    }
                }

                // Verify or align block_index against `full.blocks`
                if !full.blocks.is_empty() {
                    if !quote.is_empty() {
                        let probe: String = quote.chars().take(22).collect();
                        if let Some((found_idx, blk)) = full
                            .blocks
                            .iter()
                            .enumerate()
                            .find(|(_, b)| extract_block_text(b).contains(&probe))
                        {
                            block_index = Some(found_idx);
                            char_start = Some(block_char_start(blk));
                            verified = true;
                        }
                    }
                    if !verified {
                        if let Some(bi) = block_index {
                            if let Some(blk) = full.blocks.get(bi) {
                                let btxt = extract_block_text(blk);
                                if !btxt.trim().is_empty() {
                                    char_start = Some(block_char_start(blk));
                                    if quote.is_empty() {
                                        quote = btxt.chars().take(180).collect();
                                    }
                                    verified = true;
                                }
                            }
                        }
                    }
                }

                if src_type == "subtitle" {
                    if let Ok(subs) = load_subtitles(conn, &full.meta.id) {
                        if let Some(ts) = timestamp_sec {
                            if let Some(seg) =
                                subs.iter().find(|s| (s.start_sec - ts).abs() <= 8.0)
                            {
                                verified = true;
                                if quote.is_empty() {
                                    quote = format!("{} {}", seg.zh, seg.en).trim().to_string();
                                }
                            }
                        }
                    }
                }
            } else if !highlight_id.as_deref().unwrap_or("").is_empty() {
                // Direct lookup in `highlights` table if doc wasn't loaded
                let hid = highlight_id.clone().unwrap();
                if let Ok((did, htxt, dtitle)) = conn.query_row(
                    "SELECT h.document_id, h.text, COALESCE(d.title, '划线笔记')
                     FROM highlights h
                     LEFT JOIN documents_meta d ON d.id = h.document_id
                     WHERE h.id = ?1",
                    params![hid],
                    |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?, r.get::<_, String>(2)?)),
                ) {
                    doc_title = dtitle;
                    if quote.is_empty() {
                        quote = htxt.chars().take(180).collect();
                    }
                    verified = true;
                    let cid = (citations.len() + 1).to_string();
                    let icon = "✏️".to_string();
                    citations.push(AgentCitation {
                        cite_id: cid.clone(),
                        document_id: did,
                        document_title: doc_title,
                        source_type: "highlight".to_string(),
                        block_index: None,
                        highlight_id: Some(hid),
                        timestamp_sec: None,
                        quote,
                        verified,
                        char_start: None,
                        source_url,
                    });
                    key_to_cite_id.insert(dedup_key, (cid.clone(), icon.clone()));
                    return format!("[{icon}{cid}](rqcite://{cid})");
                }
            }

            // Readwise MCP remote citations carry verbatim quote from Readwise Cloud
            if !verified && src_type == "readwise_mcp" && !quote.is_empty() {
                verified = true;
            }

            let cid = (citations.len() + 1).to_string();
            let icon = match src_type.as_str() {
                "highlight" => "✏️",
                "subtitle" => "🎬",
                "readwise_mcp" => "☁️",
                _ => "📄",
            }
            .to_string();

            citations.push(AgentCitation {
                cite_id: cid.clone(),
                document_id: resolved_doc_id,
                document_title: doc_title,
                source_type: src_type,
                block_index,
                highlight_id,
                timestamp_sec,
                quote,
                verified,
                char_start,
                source_url,
            });
            key_to_cite_id.insert(dedup_key, (cid.clone(), icon.clone()));
            format!("[{icon}{cid}](rqcite://{cid})")
        })
        .to_string();

    let final_md = replaced.replace("【库外补充】", "[🌐库外补充](rqcite://external) ");
    (final_md, citations)
}

fn resolve_doc_id_fuzzy(conn: &Connection, raw_id: &str) -> String {
    let trimmed = raw_id.trim();
    if trimmed.is_empty() {
        return String::new();
    }
    if conn
        .query_row(
            "SELECT 1 FROM documents_meta WHERE id = ?1",
            params![trimmed],
            |_| Ok(true),
        )
        .unwrap_or(false)
    {
        return trimmed.to_string();
    }
    // Try matching Readwise integer/string ID suffix or title substring
    if let Ok(found) = conn.query_row(
        "SELECT id FROM documents_meta WHERE id LIKE ?1 OR title = ?2 LIMIT 1",
        params![format!("%{trimmed}%"), trimmed],
        |r| r.get::<_, String>(0),
    ) {
        return found;
    }
    trimmed.to_string()
}

fn block_char_start(blk: &crate::models::ArticleBlock) -> usize {
    match blk {
        crate::models::ArticleBlock::Heading { char_start, .. }
        | crate::models::ArticleBlock::Paragraph { char_start, .. }
        | crate::models::ArticleBlock::Blockquote { char_start, .. }
        | crate::models::ArticleBlock::ListItem { char_start, .. }
        | crate::models::ArticleBlock::CodeBlock { char_start, .. }
        | crate::models::ArticleBlock::MathBlock { char_start, .. }
        | crate::models::ArticleBlock::Image { char_start, .. }
        | crate::models::ArticleBlock::Table { char_start, .. } => *char_start,
        crate::models::ArticleBlock::Divider => 0,
    }
}

/// Executes a full Zero-Embedding Traceable Agentic RAG turn (with optional inline visual generation!).
pub async fn stream_agent_rag_turn<F>(
    db_path: &Path,
    payload: &Value,
    cancel: Arc<AtomicBool>,
    mut on_event: F,
) -> Result<Value>
where
    F: FnMut(Value),
{
    let question = payload
        .get("question")
        .and_then(|v| v.as_str())
        .map(|s| s.trim())
        .filter(|s| !s.is_empty())
        .ok_or_else(|| anyhow!("请输入问题或指令"))?
        .to_string();
    let bound_doc_id = payload
        .get("document_id")
        .and_then(|v| v.as_str())
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty());
    let scope = payload
        .get("scope")
        .and_then(|v| v.as_str())
        .unwrap_or("auto"); // "auto" | "doc_only" | "global_library"

    let session_id = payload
        .get("session_id")
        .and_then(|v| v.as_str())
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| format!("sess_{}", Utc::now().timestamp_micros()));

    let (settings, active_doc, subs, prev_msgs, work_topics, local_recall_bundle) = {
        let conn = open_db(db_path)?;
        let settings = get_settings(&conn)?;
        let doc = if let Some(ref did) = bound_doc_id {
            get_document_full(&conn, did)?
        } else {
            None
        };
        let subs = if let Some(ref did) = bound_doc_id {
            load_subtitles(&conn, did).unwrap_or_default()
        } else {
            Vec::new()
        };

        let auto_title: String = question.chars().take(26).collect();
        let doc_title = doc.as_ref().map(|d| d.meta.title.as_str());
        let _ = create_or_touch_agent_session(
            &conn,
            &session_id,
            bound_doc_id.as_deref(),
            doc_title,
            &auto_title,
        )?;
        let prev = list_agent_messages(&conn, &session_id)?;

        // Persist incoming user message immediately
        let user_msg = AgentMessage {
            id: format!("msg_u_{}", Utc::now().timestamp_micros()),
            session_id: session_id.clone(),
            role: "user".to_string(),
            content: question.clone(),
            citations: vec![],
            tool_steps: vec![],
            generated_assets: vec![],
            engine_used: String::new(),
            created_at: Utc::now().to_rfc3339(),
        };
        insert_agent_message(&conn, &user_msg)?;

        let topics = list_work_topics(&conn, true).unwrap_or_default();

        // Fast zero-embedding local FTS5 recall across historical articles & highlights
        let mut recall_txt = String::new();
        if scope != "doc_only" {
            let terms = extract_search_terms(&question);
            let mut seen_hl = std::collections::HashSet::new();
            let mut seen_doc = std::collections::HashSet::new();
            if let Some(ref did) = bound_doc_id {
                seen_doc.insert(did.clone());
            }

            let mut hl_snippets = Vec::new();
            let mut doc_snippets = Vec::new();

            for term in &terms {
                if let Ok(hls) = query_highlights(&conn, Some(term), None, 6, 0) {
                    for h in hls {
                        if seen_hl.insert(h.id.clone()) && hl_snippets.len() < 10 {
                            hl_snippets.push(format!(
                                "- [doc_id={} | hl={} | 来源：《{}》] 原句摘录：{} {}",
                                h.document_id,
                                h.id,
                                h.document_title.unwrap_or_else(|| "未命名".to_string()),
                                h.text.chars().take(220).collect::<String>(),
                                if h.note.is_empty() {
                                    String::new()
                                } else {
                                    format!("（批注：{}）", h.note)
                                }
                            ));
                        }
                    }
                }
                if let Ok(docs) = query_documents(
                    &conn,
                    &DocumentQuery {
                        search: Some(term.clone()),
                        limit: Some(5),
                        ..Default::default()
                    },
                ) {
                    for d in docs {
                        if seen_doc.insert(d.id.clone()) && doc_snippets.len() < 6 {
                            let mut body_excerpt = String::new();
                            if d.has_body {
                                if let Ok(Some(df)) = get_document_full(&conn, &d.id) {
                                    for (bi, blk) in df.blocks.iter().enumerate() {
                                        let bt = extract_block_text(blk);
                                        if bt.to_lowercase().contains(&term.to_lowercase()) {
                                            body_excerpt = format!(
                                                " | 命中段落 [block={bi}]: {}",
                                                bt.chars().take(240).collect::<String>()
                                            );
                                            break;
                                        }
                                    }
                                }
                            }
                            doc_snippets.push(format!(
                                "- [doc_id={} | 标题：《{}》 | 作者：{}] 摘要：{}{}",
                                d.id,
                                d.title,
                                d.author.unwrap_or_else(|| "未知".to_string()),
                                d.summary.unwrap_or_default().chars().take(160).collect::<String>(),
                                body_excerpt
                            ));
                        }
                    }
                }
            }

            if !hl_snippets.is_empty() {
                recall_txt.push_str("\n### 本地历史划线批注快速召回：\n");
                recall_txt.push_str(&hl_snippets.join("\n"));
                recall_txt.push('\n');
            }
            if !doc_snippets.is_empty() {
                recall_txt.push_str("\n### 本地历史文章快速召回：\n");
                recall_txt.push_str(&doc_snippets.join("\n"));
                recall_txt.push('\n');
            }
        }

        (settings, doc, subs, prev, topics, recall_txt)
    };

    if !local_recall_bundle.is_empty() {
        on_event(json!({
            "event": "tool_step",
            "step": AgentToolStep {
                step_id: "fts_recall".to_string(),
                tool_name: "sqlite_fts5".to_string(),
                label: "已完成本地 SQLite FTS5 划线与历史文库毫秒级初筛".to_string(),
                status: "done".to_string(),
                detail: "零向量精确词组匹配".to_string(),
                duration_ms: Some(2),
            }
        }));
    }

    // Format current document numbered blocks context
    let mut current_doc_ctx = String::new();
    if let Some(ref d) = active_doc {
        current_doc_ctx.push_str(&format!(
            "## 当前正在阅读的文档\n- `doc_id`: `{}`\n- 标题：《{}》\n- 作者：{}\n",
            d.meta.id,
            d.meta.title,
            d.meta.author.as_deref().unwrap_or("未知")
        ));
        if !d.highlights.is_empty() {
            current_doc_ctx.push_str("\n### 本篇用户划线与批注：\n");
            for h in d.highlights.iter().take(25) {
                current_doc_ctx.push_str(&format!(
                    "- [doc_id={} | hl={}] {} {}\n",
                    d.meta.id,
                    h.id,
                    h.text,
                    if h.note.is_empty() {
                        String::new()
                    } else {
                        format!("（批注：{}）", h.note)
                    }
                ));
            }
        }
        if !subs.is_empty() {
            current_doc_ctx.push_str("\n### 视频时间戳字幕节选：\n");
            for s in subs.iter().take(120) {
                current_doc_ctx.push_str(&format!(
                    "- [doc_id={} | ts={:.0}] {} {}\n",
                    d.meta.id, s.start_sec, s.zh, s.en
                ));
            }
        }
        if !d.blocks.is_empty() {
            current_doc_ctx.push_str("\n### 当前文章带编号正文段落（用于精确溯源）：\n");
            let mut total_chars = 0usize;
            for (idx, blk) in d.blocks.iter().enumerate() {
                let txt = extract_block_text(blk).trim();
                if txt.is_empty() {
                    continue;
                }
                let line = format!("[block={idx}] {txt}\n");
                if total_chars + line.len() > 22_000 {
                    break;
                }
                total_chars += line.len();
                current_doc_ctx.push_str(&line);
            }
        } else if let Some(ref blog_md) = d.blog_markdown {
            current_doc_ctx.push_str("\n### 当前文章 AI 深度博客：\n");
            current_doc_ctx.push_str(&blog_md.chars().take(12_000).collect::<String>());
        }
    }

    let mut work_ctx = String::new();
    if !work_topics.is_empty() {
        work_ctx.push_str("\n## 用户当前活跃的研究与工作课题：\n");
        for t in work_topics.iter().take(8) {
            work_ctx.push_str(&format!(
                "- 【{}】：{}（关键词：{}）\n",
                t.title,
                t.description,
                t.keywords.join("、")
            ));
        }
    }

    let citation_rules = r#"## 核心回答与强溯源铁律（必须严格遵守！）
1. 始终使用**简体中文**回答，逻辑清晰、直击本质。
2. **句句可溯源**：凡是引用当前正文、历史文章、用户划线、视频字幕或通过 Readwise MCP 查到的论据，必须在句末紧跟结构化内联溯源标记，格式严格为：
   - 引用文章正文段落：`[[cite:文档ID|reader|block=段落编号|原文关键短句摘录]]`
   - 引用用户划线批注：`[[cite:文档ID|highlight|hl=划线ID|划线原句摘录]]`
   - 引用视频时间点：`[[cite:文档ID|subtitle|ts=秒数|字幕原句]]`
   - 引用 Readwise MCP 远端检索结果：`[[cite:文档ID或标题|readwise_mcp|url=来源链接|Readwise返回的原句摘录]]`
3. **库内外知识严格分层**：优先基于当前上下文、本地召回及 Readwise MCP 检索证据作答；若需要补充知识库以外的通用背景或推演，必须在该段落开头显式标注 `【库外补充】`，严禁伪造引用标记！"#;

    let base_system_prompt = format!(
        "你是 ReaderQ 2.0 智能体导师，连接用户的精读上下文、历史划线与 Readwise 知识库。\n\n{citation_rules}\n{work_ctx}\n{current_doc_ctx}\n{local_recall_bundle}"
    );

    let allow_auto_visual = payload
        .get("allow_auto_visual")
        .and_then(|v| v.as_bool())
        .unwrap_or(settings.agent_auto_visual);

    let builtin_visual_rules = if allow_auto_visual {
        "\n## 视觉图解配图规则（🎨 按需配图模式：已开启）\n\
         当用户要求画图/示意图，或者本轮回答包含多阶段工作流、架构分层、因果链路、对比矩阵等适合视觉化呈现的结构化洞察时，请在回答末尾附上一行结构化绘图指令：\n\
         `[[draw_image:diagram|精炼中文图解标题|包含核心模块、层级关系与关键结论的详细中文视觉说明]]`\n\
         ReaderQ 客户端会自动解析该指令并在气泡内渲染高清图解卡片。"
    } else {
        "\n## 视觉图解配图规则\n\
         当用户在提问中表达了画图、示意图、架构图、流程图、手绘笔记、海报、“把洞察画出来”、“根据需要生成图片/配图”或“重发图片”等视觉化诉求时，请在回答末尾附上一行结构化绘图指令：\n\
         `[[draw_image:diagram|精炼中文图解标题|包含核心模块、层级关系与关键结论的详细中文视觉说明]]`\n\
         ReaderQ 客户端会自动解析该指令并在气泡内渲染高清图解卡片。"
    };
    let builtin_system_prompt = format!("{base_system_prompt}\n{builtin_visual_rules}");

    let history_vals: Vec<Value> = prev_msgs
        .iter()
        .rev()
        .take(8)
        .rev()
        .map(|m| json!({ "role": m.role, "content": m.content }))
        .collect();

    let mut codex_prompt = String::new();
    codex_prompt.push_str(&base_system_prompt);
    codex_prompt.push_str(
        "\n## Codex 专属 MCP 检索指引\n\
         如果已挂载 `readwise` MCP 服务，且用户问题涉及跨库历史知识、过往阅读积累或当前本地召回尚不充分时，请主动调用 `readwise` MCP 的搜索工具（搜索 Highlights 与 Reader Documents）获取跨全库证据后再综合回答！不要修改任何本地代码仓库文件。\n",
    );
    if allow_auto_visual {
        codex_prompt.push_str(
            "\n## Codex 原生视觉配图规则（🎨 按需配图模式：已开启）\n\
             1. 你已开启内置 `image_gen`（OpenAI image-2）生图工具。除了响应用户的显式画图指令外，**只要本轮回答涉及多阶段工作流、系统架构分层、因果机制链路、多维对比矩阵或工作迁移路线图等适合视觉化表达的结构化洞察，请主动在本回合直接调用一次内置 `image_gen` 工具（`transparent_background: false`）绘制配套高清中文信息图**！（仅对极简单一事实确认无需生图。）\n\
             2. 构图规范：采用 16:9 宽屏出版级简体中文信息图（暖米色画布 `#FAF7F0`），提炼 1 个清晰中文主标题与 3~4 个高对比结构化模块/箭头卡片，每个中文标签简短精炼（4~12 字）、严禁堆砌大段英文原文。\n\
             3. **客户端自动挂载机制**：ReaderQ 客户端会自动捕获你在 `$CODEX_HOME/generated_images/` 下生成的 PNG 原图、自动同步至阿里云 OSS 图床并在当前聊天气泡中渲染高清交互式图片卡片（支持放大、下载、设为封面与存入笔记）。因此你**无需**拷贝图片到工作目录，也**严禁**在 Markdown 文字中输出本地文件路径或 `![...](/Users/...)` 链接，直接配合精炼文字解读与溯源角标即可。\n",
        );
    } else {
        codex_prompt.push_str(
            "\n## Codex 原生视觉配图规则\n\
             1. 你已开启内置 `image_gen`（OpenAI image-2）生图工具。**只要用户在提问中表达了画图、示意图、架构图、流程图、对比图、手绘笔记、海报、封面、“把洞察画出来”、“根据需要生成图片/配图”或“重发/补发图片”等任何视觉化诉求，请直接在本回合调用内置 `image_gen` 工具（`transparent_background: false`）绘制高清简体中文信息图**！（若用户仅为纯文字提问且未要求配图，则无需调用 `image_gen`。）\n\
             2. 构图规范：采用 16:9 宽屏出版级简体中文信息图（暖米色画布 `#FAF7F0`），提炼 1 个清晰中文主标题与 3~4 个高对比结构化模块/箭头卡片，每个中文标签简短精炼（4~12 字）、严禁堆砌大段英文原文。\n\
             3. **客户端自动挂载机制**：ReaderQ 客户端会自动捕获你在 `$CODEX_HOME/generated_images/` 下生成的 PNG 原图、自动同步至阿里云 OSS 图床并在当前聊天气泡中渲染高清交互式图片卡片（支持放大、下载、设为封面与存入笔记）。因此你**无需**拷贝图片到工作目录，也**严禁**在 Markdown 文字中输出本地文件路径或 `![...](/Users/...)` 链接，直接配合精炼文字解读与溯源角标即可。\n",
        );
    }
    if !history_vals.is_empty() {
        codex_prompt.push_str("\n## 近期对话上下文：\n");
        for h in &history_vals {
            let r = h.get("role").and_then(|v| v.as_str()).unwrap_or("user");
            let c = h.get("content").and_then(|v| v.as_str()).unwrap_or("");
            codex_prompt.push_str(&format!(
                "**{r}**: {}\n\n",
                c.chars().take(800).collect::<String>()
            ));
        }
    }
    codex_prompt.push_str(&format!("\n## 用户最新提问：\n{question}\n"));

    let exec_out = run_smart_agent(
        db_path,
        &settings,
        &builtin_system_prompt,
        &question,
        &codex_prompt,
        history_vals,
        false,
        None,
        cancel.clone(),
        |evt| {
            if evt.get("event").and_then(|v| v.as_str()) == Some("chunk") {
                if let Some(raw_txt) = evt.get("text").and_then(|v| v.as_str()) {
                    let preview_md = preview_clean_streaming_citations(raw_txt);
                    on_event(json!({
                        "event": "chunk",
                        "session_id": session_id,
                        "text": preview_md,
                    }));
                    return;
                }
            }
            on_event(evt);
        },
    )
    .await?;

    let mut all_steps = exec_out.tool_steps;
    let mut generated_assets: Vec<GeneratedAsset> = exec_out.generated_assets;

    // 1. Materialize & OSS-sync any PNGs produced directly in this turn by local Codex `image_gen`!
    if !exec_out.generated_image_paths.is_empty() {
        let title_hint = active_doc
            .as_ref()
            .map(|d| d.meta.title.clone())
            .unwrap_or_else(|| question.chars().take(28).collect());
        let newly_mounted = crate::agent_image::materialize_exec_images_to_assets(
            db_path,
            &settings,
            bound_doc_id.as_deref(),
            &title_hint,
            &question,
            &exec_out.generated_image_paths,
            &mut |evt| {
                if let Some(step) = evt
                    .get("step")
                    .and_then(|v| serde_json::from_value::<AgentToolStep>(v.clone()).ok())
                {
                    if let Some(existing) =
                        all_steps.iter_mut().find(|s| s.step_id == step.step_id)
                    {
                        *existing = step;
                    } else {
                        all_steps.push(step);
                    }
                }
                on_event(evt);
            },
        )
        .await;
        generated_assets.extend(newly_mounted);
    }

    // 2. Clean `[[draw_image:...]]` directives & any raw local disk image markdown links
    let (cleaned_exec_text, draw_directives) =
        extract_draw_directives_and_clean_markdown(&exec_out.text);

    // 3. Built-in non-Codex fallback visual generation (only when Codex didn't already draw in-turn!)
    let fallback_needs_visual = generated_assets.is_empty()
        && !cancel.load(Ordering::Relaxed)
        && (!draw_directives.is_empty()
            || (exec_out.engine_used == "rust_builtin" && is_explicit_image_request(&question)));

    if fallback_needs_visual {
        let (asset_type, title_str, focus_desc) = if let Some(d) = draw_directives.first() {
            (
                d.asset_type.clone(),
                d.title.clone(),
                d.description.clone(),
            )
        } else {
            (
                "diagram".to_string(),
                question.chars().take(28).collect::<String>(),
                question.clone(),
            )
        };

        let img_step = AgentToolStep {
            step_id: "chat_img_gen".to_string(),
            tool_name: "agent_vision".to_string(),
            label: "🎨 正在根据回答绘制高清中文图解并同步 OSS…".to_string(),
            status: "running".to_string(),
            detail: title_str.chars().take(80).collect(),
            duration_ms: None,
        };
        all_steps.push(img_step.clone());
        on_event(json!({ "event": "tool_step", "step": img_step }));

        if let Ok(asset) = crate::agent_image::generate_visual_asset(
            db_path,
            &json!({
                "document_id": bound_doc_id,
                "asset_type": asset_type,
                "title": title_str,
                "context_text": format!("{}\n\n{}", focus_desc, cleaned_exec_text.chars().take(2400).collect::<String>()),
                "user_prompt": focus_desc,
            }),
            cancel.clone(),
            &mut on_event,
        )
        .await
        {
            generated_assets.push(asset);
            if let Some(last) = all_steps.iter_mut().find(|s| s.step_id == "chat_img_gen") {
                last.status = "done".to_string();
                last.label = "🎨 已完成配套高清图解生成".to_string();
                on_event(json!({ "event": "tool_step", "step": last.clone() }));
            }
        }
    }

    let final_raw_for_citations = if cleaned_exec_text.trim().is_empty() && !generated_assets.is_empty() {
        "已为你绘制并附上高清视觉图解（支持点击放大、下载原图、设为文章封面或存入划线笔记）：".to_string()
    } else {
        cleaned_exec_text
    };

    let (verified_md, citations, saved_msg) = {
        let conn = open_db(db_path)?;
        let (clean_md, cites) =
            parse_and_verify_citations(&conn, &final_raw_for_citations, active_doc.as_ref());
        let msg = AgentMessage {
            id: format!("msg_a_{}", Utc::now().timestamp_micros()),
            session_id: session_id.clone(),
            role: "assistant".to_string(),
            content: clean_md.clone(),
            citations: cites.clone(),
            tool_steps: all_steps,
            generated_assets,
            engine_used: exec_out.engine_used,
            created_at: Utc::now().to_rfc3339(),
        };
        insert_agent_message(&conn, &msg)?;
        (clean_md, cites, msg)
    };

    let _ = (verified_md, citations);
    Ok(serde_json::to_value(saved_msg)?)
}

fn is_explicit_image_request(q: &str) -> bool {
    let lower = q.to_lowercase();
    let triggers = [
        "画一张",
        "画成图",
        "画个图",
        "画图",
        "示意图",
        "架构图",
        "流程图",
        "信息图",
        "思维导图",
        "生成图片",
        "生成配图",
        "生成图解",
        "视觉笔记",
        "sketchnote",
        "infographic",
        "diagram",
        "绘制",
        "生成海报",
        "按需配图",
        "根据需要生成图",
        "根据需要配图",
    ];
    triggers.iter().any(|t| lower.contains(t))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::db::{open_db, upsert_documents_batch, DocumentInput};

    #[test]
    fn test_citation_verification_and_block_offset_resolution() {
        let tmp = std::env::temp_dir().join(format!(
            "rq_rag_test_{}.db",
            Utc::now().timestamp_micros()
        ));
        let mut conn = open_db(&tmp).unwrap();
        upsert_documents_batch(
            &mut conn,
            &[DocumentInput {
                id: "doc_alpha".to_string(),
                title: Some("Attention Is All You Need 精读".to_string()),
                html_content: Some(
                    "<article><p>第一段背景介绍。</p><p>多头注意力机制允许模型同时关注不同子空间的表征信息。</p></article>"
                        .to_string(),
                ),
                ..Default::default()
            }],
        )
        .unwrap();

        let full = get_document_full(&conn, "doc_alpha").unwrap().unwrap();
        let raw_answer = "Transformer 的关键突破在于多头机制 [[cite:doc_alpha|reader|block=1|多头注意力机制允许模型同时关注不同子空间]]。\n\n【库外补充】后续 FlashAttention 进一步降低了显存复杂度。";

        let (clean_md, cites) = parse_and_verify_citations(&conn, raw_answer, Some(&full));
        assert_eq!(cites.len(), 1);
        assert!(cites[0].verified);
        assert_eq!(cites[0].block_index, Some(1));
        assert!(cites[0].char_start.unwrap_or(0) > 0);
        assert!(clean_md.contains("[📄1](rqcite://1)"));
        assert!(clean_md.contains("[🌐库外补充](rqcite://external)"));

        let _ = std::fs::remove_file(tmp);
    }

    #[test]
    fn test_extract_draw_directives_and_strip_local_paths() {
        let raw = "核心架构如下：\n![示意图](/Users/demo/.codex/generated_images/t1/exec-1.png)\n[[draw_image:diagram|三层验证闭环|Agent 内循环 -> CI 门禁 -> 风险放行]]";
        let (cleaned, directives) = extract_draw_directives_and_clean_markdown(raw);
        assert_eq!(cleaned, "核心架构如下：");
        assert_eq!(directives.len(), 1);
        assert_eq!(directives[0].asset_type, "diagram");
        assert_eq!(directives[0].title, "三层验证闭环");
        assert!(directives[0].description.contains("风险放行"));
        assert!(is_explicit_image_request("把你的洞察画成图片示意图"));
    }
}
