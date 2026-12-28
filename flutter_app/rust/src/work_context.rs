use crate::agent_codex::{extract_block_text, run_smart_agent};
use crate::agent_store::{
    compute_work_profile_hash, get_doc_work_insight, list_work_topics, upsert_doc_work_insight,
    upsert_work_topic,
};
use crate::db::{
    get_document_full, get_settings, open_db, query_work_topic_candidates,
    query_work_topic_resonances,
};
use crate::models::{
    AppSettings, BlockWorkAnnotation, DocWorkInsight, DocumentMeta, WorkRecommendationItem,
    WorkTopic,
};
use anyhow::{anyhow, Result};
use chrono::Utc;
use rusqlite::{params, Connection, OptionalExtension};
use serde_json::Value;
use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::atomic::AtomicBool;
use std::sync::Arc;

/// Collects strictly read-only local signals on desktop (`~/.codex` recent session prompts,
/// authorized Git repos `git log` & READMEs, recent Markdown headings) + ReaderQ's own recent highlights.
pub async fn collect_readonly_work_signals(
    db_path: &Path,
    settings: &AppSettings,
) -> Result<String> {
    let mut report = String::new();

    // 1. ReaderQ internal recent highlights & reading activity (works on all 6 platforms!)
    {
        let conn = open_db(db_path)?;
        let mut stmt = conn.prepare(
            "SELECT d.title, d.tags_csv, COALESCE(d.summary, '')
             FROM documents_meta d
             WHERE d.reading_progress > 0.12 OR d.highlights_count > 0
             ORDER BY d.last_activity_at DESC
             LIMIT 16",
        )?;
        let rows = stmt.query_map([], |r| {
            Ok((
                r.get::<_, String>(0)?,
                r.get::<_, String>(1)?,
                r.get::<_, String>(2)?,
            ))
        })?;
        let mut recent_docs = Vec::new();
        for r in rows.flatten() {
            recent_docs.push(format!(
                "- 《{}》 [标签: {}] {}",
                r.0,
                r.1.replace('\t', ", "),
                r.2.chars().take(90).collect::<String>()
            ));
        }
        if !recent_docs.is_empty() {
            report.push_str("### 近期在 ReaderQ 深度阅读与划线的文章：\n");
            report.push_str(&recent_docs.join("\n"));
            report.push_str("\n\n");
        }

        let mut hl_stmt = conn.prepare(
            "SELECT h.text, h.note, COALESCE(d.title, '')
             FROM highlights h
             LEFT JOIN documents_meta d ON d.id = h.document_id
             ORDER BY h.created_at DESC
             LIMIT 18",
        )?;
        let hl_rows = hl_stmt.query_map([], |r| {
            Ok((
                r.get::<_, String>(0)?,
                r.get::<_, String>(1)?,
                r.get::<_, String>(2)?,
            ))
        })?;
        let mut recent_hls = Vec::new();
        for h in hl_rows.flatten() {
            recent_hls.push(format!(
                "- [《{}》] {} {}",
                h.2,
                h.0.chars().take(120).collect::<String>(),
                if h.1.is_empty() {
                    String::new()
                } else {
                    format!("（思考批注：{}）", h.1.chars().take(80).collect::<String>())
                }
            ));
        }
        if !recent_hls.is_empty() {
            report.push_str("### 近期核心划线与思考批注：\n");
            report.push_str(&recent_hls.join("\n"));
            report.push_str("\n\n");
        }
    }

    // 2. Desktop read-only local signals (`~/.codex` + authorized `work_watch_dirs_json`)
    #[cfg(not(any(target_os = "ios", target_os = "android")))]
    {
        if settings.work_scan_codex_history {
            if let Some(codex_summary) = scan_local_codex_recent_topics_readonly() {
                if !codex_summary.is_empty() {
                    report.push_str("### 本机 ~/.codex 近期编码与调研会话主题（脱敏只读摘要）：\n");
                    report.push_str(&codex_summary);
                    report.push_str("\n\n");
                }
            }
        }

        let watch_dirs: Vec<String> =
            serde_json::from_str(&settings.work_watch_dirs_json).unwrap_or_default();
        for dir_str in watch_dirs.iter().take(8) {
            let p = PathBuf::from(dir_str.trim());
            if !p.is_dir() {
                continue;
            }
            let dir_name = p
                .file_name()
                .map(|n| n.to_string_lossy().to_string())
                .unwrap_or_else(|| dir_str.clone());
            let mut dir_notes = Vec::new();

            // Read git recent commits if it's a git repo (strictly read-only!)
            if p.join(".git").exists() {
                if let Ok(out) = tokio::process::Command::new("git")
                    .args(["-C", dir_str.trim(), "log", "-n", "10", "--oneline"])
                    .output()
                    .await
                {
                    let log_txt = String::from_utf8_lossy(&out.stdout).trim().to_string();
                    if !log_txt.is_empty() {
                        dir_notes.push(format!("近期 Git 提交:\n{log_txt}"));
                    }
                }
            }

            // Read top-level README heading/summary or recent `.md` filenames
            let readme = p.join("README.md");
            if readme.is_file() {
                if let Ok(txt) = std::fs::read_to_string(&readme) {
                    dir_notes.push(format!(
                        "项目简介节选: {}",
                        txt.chars().take(360).collect::<String>().replace('\n', " ")
                    ));
                }
            }

            if let Ok(entries) = std::fs::read_dir(&p) {
                let mut md_titles = Vec::new();
                for e in entries.flatten().take(40) {
                    let ep = e.path();
                    if ep.extension().and_then(|x| x.to_str()) == Some("md") {
                        if let Some(stem) = ep.file_stem().and_then(|s| s.to_str()) {
                            if !stem.eq_ignore_ascii_case("readme") {
                                md_titles.push(stem.to_string());
                            }
                        }
                    }
                }
                if !md_titles.is_empty() {
                    dir_notes.push(format!("近期文档标题: {}", md_titles.join(", ")));
                }
            }

            if !dir_notes.is_empty() {
                report.push_str(&format!("### 本地授权工作目录 `{dir_name}`：\n"));
                report.push_str(&dir_notes.join("\n"));
                report.push_str("\n\n");
            }
        }
    }

    Ok(report)
}

#[cfg(not(any(target_os = "ios", target_os = "android")))]
fn scan_local_codex_recent_topics_readonly() -> Option<String> {
    let home = std::env::var("HOME")
        .or_else(|_| std::env::var("USERPROFILE"))
        .ok()?;
    let codex_dir = Path::new(&home).join(".codex");
    if !codex_dir.is_dir() {
        return None;
    }

    let mut snippets = Vec::new();
    // Check `history.jsonl` if present (tail lines only, extracting user prompt summaries without code blocks)
    let hist_file = codex_dir.join("history.jsonl");
    if hist_file.is_file() {
        if let Ok(raw) = std::fs::read_to_string(&hist_file) {
            for line in raw.lines().rev().take(25) {
                if let Ok(v) = serde_json::from_str::<Value>(line) {
                    if let Some(txt) = v
                        .get("text")
                        .or_else(|| v.get("prompt"))
                        .and_then(|x| x.as_str())
                    {
                        let clean = txt.trim().replace('\n', " ");
                        if clean.chars().count() >= 6 && !clean.starts_with('/') {
                            snippets.push(format!(
                                "- {}",
                                clean.chars().take(110).collect::<String>()
                            ));
                        }
                    }
                }
                if snippets.len() >= 12 {
                    break;
                }
            }
        }
    }

    if snippets.is_empty() {
        None
    } else {
        Some(snippets.join("\n"))
    }
}

/// Incrementally refreshes the user's Research & Work Topic Board (respecting cooldown unless `force == true`).
/// Preserves all `manual` topics created/edited by the user while updating auto-discovered topics.
pub async fn refresh_work_research_profile<F>(
    db_path: &Path,
    force: bool,
    cancel: Arc<AtomicBool>,
    mut on_event: F,
) -> Result<Vec<WorkTopic>>
where
    F: FnMut(Value),
{
    let (settings, existing_topics, should_skip) = {
        let conn = open_db(db_path)?;
        let s = get_settings(&conn)?;
        let topics = list_work_topics(&conn, false)?;
        let last_ts: i64 = conn
            .query_row(
                "SELECT value FROM sync_state WHERE key = 'work_profile_last_refresh_epoch'",
                [],
                |r| r.get::<_, String>(0),
            )
            .optional()?
            .and_then(|v| v.parse::<i64>().ok())
            .unwrap_or(0);
        let now_sec = Utc::now().timestamp();
        let cooldown_sec = s.work_refresh_interval_hours.max(1) * 3600;
        let skip = !force && !topics.is_empty() && (now_sec - last_ts) < cooldown_sec;
        (s, topics, skip)
    };

    if should_skip {
        return Ok(existing_topics);
    }

    let signals = collect_readonly_work_signals(db_path, &settings).await?;

    if signals.trim().is_empty() && existing_topics.is_empty() {
        return Ok(vec![]);
    }

    let manual_summary: String = existing_topics
        .iter()
        .filter(|t| t.source_type == "manual" && t.status == "active")
        .map(|t| format!("- 手动置顶课题《{}》：{}", t.title, t.description))
        .collect::<Vec<_>>()
        .join("\n");

    let system_prompt = "你是 ReaderQ 的研究与工作画像提炼智能体。请根据用户的近期工作/编码动态、外部协作上下文与深度阅读记录，提炼出 2~5 个用户当前正在推进的核心【研究与工作课题】，严格输出 JSON 数组，不含任何多余代码围栏外的废话。";

    let user_prompt = format!(
        "请分析以下近期多源工作与阅读信号，归纳出 2~5 个结构化的当前研究/工作课题（不要与已有的手动课题重复；每个课题需具备高区分度的中英文关键词簇以便检索文章）：\n\n\
         已有手动课题（请勿重复覆盖）：\n{}\n\n\
         近期只读感知信号：\n{}\n\n\
         请严格返回如下 JSON 数组格式：\n\
         [\n  {{\n    \"title\": \"课题简短名称（14字以内）\",\n    \"description\": \"当前正在攻克的核心问题或关注方向（60字以内，脱敏摘要）\",\n    \"keywords\": [\"中文关键词1\", \"EnglishKeyword2\", \"核心技术词3\"],\n    \"source_type\": \"auto_codex\",\n    \"priority\": 4\n  }}\n]",
        if manual_summary.is_empty() { "（暂无）" } else { &manual_summary },
        signals
    );

    let mut codex_prompt = format!("{system_prompt}\n\n{user_prompt}");
    if settings.work_use_external_mcp {
        codex_prompt.push_str(
            "\n补充说明：如果当前 Codex 环境挂载了外部协作类只读 MCP（如邮件、日历、GitHub、Notion、飞书、视频分析等），你也可以快速只读查看近期主题以补充课题画像（严禁执行任何发送邮件或修改外部数据的写操作！）。",
        );
    }

    let exec_out = run_smart_agent(
        db_path,
        &settings,
        system_prompt,
        &user_prompt,
        &codex_prompt,
        vec![],
        false,
        None,
        cancel,
        &mut on_event,
    )
    .await?;

    let parsed_arr = extract_json_array(&exec_out.text);
    let now_iso = Utc::now().to_rfc3339();
    let now_epoch = Utc::now().timestamp().to_string();

    let conn = open_db(db_path)?;
    if let Some(items) = parsed_arr {
        // Archive stale `auto_codex` topics before inserting fresh ones (preserving all `manual` topics!)
        conn.execute(
            "UPDATE work_topics SET status = 'archived', updated_at = ?1 WHERE source_type != 'manual' AND status = 'active'",
            params![now_iso],
        )?;

        for (idx, item) in items.iter().take(5).enumerate() {
            let Some(title) = item.get("title").and_then(|v| v.as_str()).map(|s| s.trim()).filter(|s| !s.is_empty()) else {
                continue;
            };
            let desc = item
                .get("description")
                .and_then(|v| v.as_str())
                .unwrap_or("")
                .trim()
                .to_string();
            let kws: Vec<String> = item
                .get("keywords")
                .and_then(|v| serde_json::from_value(v.clone()).ok())
                .unwrap_or_default();
            let prio = item
                .get("priority")
                .and_then(|v| v.as_i64())
                .unwrap_or(4)
                .clamp(1, 5);
            let slug = format!(
                "auto_{}_{}",
                Utc::now().timestamp_millis(),
                idx
            );
            let topic = WorkTopic {
                id: slug,
                title: title.to_string(),
                description: desc,
                keywords: kws,
                source_type: "auto_codex".to_string(),
                priority: prio,
                status: "active".to_string(),
                updated_at: now_iso.clone(),
            };
            upsert_work_topic(&conn, &topic)?;
        }
    }

    conn.execute(
        "INSERT OR REPLACE INTO sync_state (key, value) VALUES ('work_profile_last_refresh_epoch', ?1)",
        params![now_epoch],
    )?;

    list_work_topics(&conn, false)
}

// ============================================================================
// 0ms Local Keyword / BM25 Relevance Gate (Zero Embedding, Zero Token Waste!)
// ============================================================================

pub fn score_document_against_topics_0ms(
    meta: &DocumentMeta,
    plain_head: &str,
    topics: &[WorkTopic],
) -> (i64, Vec<(String, String, Vec<String>)>) {
    let scores = score_work_topic_matches(meta, plain_head, topics);
    let best = scores.iter().map(|hit| hit.score).max().unwrap_or(0);
    let matches = scores
        .into_iter()
        .map(|hit| (hit.topic.id.clone(), hit.topic.title.clone(), hit.keywords))
        .collect();
    (best, matches)
}

struct ScoredWorkTopic<'a> {
    topic: &'a WorkTopic,
    score: i64,
    keywords: Vec<String>,
}

fn score_work_topic_matches<'a>(
    meta: &DocumentMeta,
    plain_head: &str,
    topics: &'a [WorkTopic],
) -> Vec<ScoredWorkTopic<'a>> {
    let title_lower = meta.title.to_lowercase();
    let tags_lower = meta.tags.join(" ").to_lowercase();
    let summary_lower = meta.summary.as_deref().unwrap_or("").to_lowercase();
    let body_lower = plain_head.chars().take(3600).collect::<String>().to_lowercase();

    let mut matched = Vec::new();

    for topic in topics.iter().filter(|t| t.status == "active") {
        let mut topic_score = 0i64;
        let mut hit_kws = Vec::new();

        let mut terms: Vec<String> = topic
            .keywords
            .iter()
            .map(|k| k.trim().to_lowercase())
            .filter(|k| k.chars().count() >= 2)
            .collect();
        let clean_title = topic.title.trim().to_lowercase();
        if clean_title.chars().count() >= 2 && !terms.contains(&clean_title) {
            terms.push(clean_title);
        }

        for kw in &terms {
            let mut kw_hit = false;
            if title_lower.contains(kw) {
                topic_score += 22;
                kw_hit = true;
            }
            if tags_lower.contains(kw) {
                topic_score += 16;
                kw_hit = true;
            }
            if summary_lower.contains(kw) {
                topic_score += 12;
                kw_hit = true;
            }
            if !body_lower.is_empty() && body_lower.contains(kw) {
                topic_score += 10;
                kw_hit = true;
            }
            if kw_hit && hit_kws.len() < 4 {
                hit_kws.push(kw.clone());
            }
        }

        if topic_score > 0 {
            matched.push(ScoredWorkTopic {
                topic,
                score: (topic_score + topic.priority * 3).clamp(0, 99),
                keywords: hit_kws,
            });
        }
    }

    matched
}

/// Analyzes an open article to surface the Top Topic Resonance Card + Block-Anchored Margin Capsules
/// (`block_index` level ONLY — never touches character offsets!).
pub async fn analyze_document_work_insights<F>(
    db_path: &Path,
    doc_id: &str,
    force: bool,
    cancel: Arc<AtomicBool>,
    mut on_event: F,
) -> Result<Option<DocWorkInsight>>
where
    F: FnMut(Value),
{
    let (settings, doc, active_topics, cached) = {
        let conn = open_db(db_path)?;
        let s = get_settings(&conn)?;
        let d = get_document_full(&conn, doc_id)?
            .ok_or_else(|| anyhow!("未找到目标文章"))?;
        let topics = list_work_topics(&conn, true)?;
        let c = get_doc_work_insight(&conn, doc_id)?;
        (s, d, topics, c)
    };

    if active_topics.is_empty() {
        return Ok(None);
    }

    let current_hash = compute_work_profile_hash(&active_topics);
    if !force {
        if let Some(existing) = cached {
            if existing.profile_hash == current_hash {
                return Ok(if existing.relevance_score >= 20 {
                    Some(existing)
                } else {
                    None
                });
            }
        }
    }

    // 0ms Local Gate!
    let (gate_score, matched_meta) =
        score_document_against_topics_0ms(&doc.meta, &doc.plain_text, &active_topics);
    if !force && gate_score < 22 {
        // Record low score in cache for this profile_hash so reopening is 0ms and 0 tokens!
        let low = DocWorkInsight {
            document_id: doc_id.to_string(),
            profile_hash: current_hash,
            relevance_score: gate_score,
            matched_topics: vec![],
            top_summary: String::new(),
            actionable_takeaway: String::new(),
            block_annotations: vec![],
            updated_at: Utc::now().to_rfc3339(),
        };
        let conn = open_db(db_path)?;
        let _ = upsert_doc_work_insight(&conn, &low);
        return Ok(None);
    }

    // Build numbered blocks digest
    let mut blocks_txt = String::new();
    let mut chars_used = 0usize;
    for (idx, blk) in doc.blocks.iter().enumerate() {
        let t = extract_block_text(blk).trim();
        if t.chars().count() < 12 {
            continue;
        }
        let line = format!("[block={idx}] {}\n", t.chars().take(360).collect::<String>());
        if chars_used + line.len() > 16_000 {
            break;
        }
        chars_used += line.len();
        blocks_txt.push_str(&line);
    }

    let topics_txt: String = active_topics
        .iter()
        .map(|t| {
            format!(
                "- [id={}] 课题《{}》：{}（关键词：{}）",
                t.id,
                t.title,
                t.description,
                t.keywords.join("、")
            )
        })
        .collect::<Vec<_>>()
        .join("\n");

    let sys = "你是 ReaderQ 的「课题共鸣透镜」分析智能体。请精准找出当前文章中哪些具体段落与用户的【研究与工作课题】高度相关，并给出可直接落地的启发，严格返回单个 JSON 对象。";
    let usr = format!(
        "用户当前活跃的研究与工作课题：\n{topics_txt}\n\n\
         当前阅读文章：《{}》\n带编号段落：\n{blocks_txt}\n\n\
         请严格返回如下 JSON 对象（挑选最关键的 1~4 个关联段落 `block_index`）：\n\
         {{\n\
           \"relevance_score\": 85,\n\
           \"matched_topics\": [\"命中的课题名称\"],\n\
           \"top_summary\": \"一句话点透这篇文章对用户当前课题的核心参考价值（60字内）\",\n\
           \"actionable_takeaway\": \"建议用户在工作/研究中如何借鉴或验证（70字内）\",\n\
           \"block_annotations\": [\n\
             {{\n\
               \"block_index\": 3,\n\
               \"topic_id\": \"对应课题id\",\n\
               \"topic_title\": \"课题名称\",\n\
               \"badge_label\": \"架构借鉴 / 实验启发 / 避坑指南\",\n\
               \"insight\": \"该段内容与你课题的具体关联与启发（65字内）\",\n\
               \"quote_snippet\": \"该段中的核心原句短语\"\n\
             }}\n\
           ]\n\
         }}",
        doc.meta.title
    );

    let exec_res = run_smart_agent(
        db_path,
        &settings,
        sys,
        &usr,
        &format!("{sys}\n\n{usr}"),
        vec![],
        false,
        None,
        cancel,
        &mut on_event,
    )
    .await;

    let now = Utc::now().to_rfc3339();
    let insight = match exec_res.ok().and_then(|o| extract_json_object(&o.text)) {
        Some(obj) => {
            let score = obj
                .get("relevance_score")
                .and_then(|v| v.as_i64())
                .unwrap_or(gate_score.max(65))
                .clamp(0, 100);
            let matched_topics: Vec<String> = obj
                .get("matched_topics")
                .and_then(|v| serde_json::from_value(v.clone()).ok())
                .unwrap_or_else(|| matched_meta.iter().map(|m| m.1.clone()).collect());
            let top_summary = obj
                .get("top_summary")
                .and_then(|v| v.as_str())
                .unwrap_or("")
                .trim()
                .to_string();
            let takeaway = obj
                .get("actionable_takeaway")
                .and_then(|v| v.as_str())
                .unwrap_or("")
                .trim()
                .to_string();
            let raw_anns: Vec<BlockWorkAnnotation> = obj
                .get("block_annotations")
                .and_then(|v| serde_json::from_value(v.clone()).ok())
                .unwrap_or_default();
            let valid_anns: Vec<BlockWorkAnnotation> = raw_anns
                .into_iter()
                .filter(|a| a.block_index < doc.blocks.len() && !a.insight.trim().is_empty())
                .take(5)
                .collect();

            DocWorkInsight {
                document_id: doc_id.to_string(),
                profile_hash: current_hash,
                relevance_score: score,
                matched_topics,
                top_summary,
                actionable_takeaway: takeaway,
                block_annotations: valid_anns,
                updated_at: now,
            }
        }
        None => {
            // Resilient deterministic fallback when offline or unconfigured AI key!
            let first_topic = matched_meta
                .first()
                .cloned()
                .unwrap_or_else(|| {
                    (
                        active_topics[0].id.clone(),
                        active_topics[0].title.clone(),
                        active_topics[0].keywords.clone(),
                    )
                });
            let mut auto_anns = Vec::new();
            for (bi, blk) in doc.blocks.iter().enumerate() {
                let bt = extract_block_text(blk);
                let bt_low = bt.to_lowercase();
                if let Some(kw) = first_topic.2.iter().find(|k| bt_low.contains(k.as_str())) {
                    auto_anns.push(BlockWorkAnnotation {
                        block_index: bi,
                        topic_id: first_topic.0.clone(),
                        topic_title: first_topic.1.clone(),
                        badge_label: "课题关键词共鸣".to_string(),
                        insight: format!(
                            "本段直接涉及课题《{}》关注的核心概念「{}」，建议精读对比。",
                            first_topic.1, kw
                        ),
                        quote_snippet: bt.chars().take(48).collect(),
                    });
                    if auto_anns.len() >= 3 {
                        break;
                    }
                }
            }
            DocWorkInsight {
                document_id: doc_id.to_string(),
                profile_hash: current_hash,
                relevance_score: gate_score.max(60),
                matched_topics: matched_meta.into_iter().map(|m| m.1).collect(),
                top_summary: format!(
                    "本文多处触及你正在推进的课题《{}》。",
                    first_topic.1
                ),
                actionable_takeaway: "点击下方段落灵犀胶囊可快速定位关键论述或一键转为划线批注。".to_string(),
                block_annotations: auto_anns,
                updated_at: now,
            }
        }
    };

    let conn = open_db(db_path)?;
    upsert_doc_work_insight(&conn, &insight)?;
    Ok(if insight.relevance_score >= 20 || force {
        Some(insight)
    } else {
        None
    })
}

fn canonical_doc_sort_date(doc: &DocumentMeta) -> &str {
    doc.published_date
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .or_else(|| {
            doc.created_at
                .as_deref()
                .map(str::trim)
                .filter(|s| !s.is_empty())
        })
        .unwrap_or("")
}

/// Gold-mines local Readwise Library (Inbox / Later) + RSS Feeds for articles matching active Work/Research Topics!
/// Uses 100% cross-device deterministic metadata matching & canonical sorting (`score DESC -> published_date DESC -> id DESC`)
/// with ZERO dependence on local `reading_progress`, local `last_activity_at`, or locally cached body text.
pub fn recommend_work_articles(
    conn: &Connection,
    location_filter: Option<&str>,
    limit: usize,
) -> Result<Vec<WorkRecommendationItem>> {
    let topics = list_work_topics(conn, true)?;
    if topics.is_empty() {
        return Ok(vec![]);
    }

    let candidates = work_article_candidates(conn, &topics, location_filter);
    let mut scored: Vec<WorkRecommendationItem> = Vec::new();
    for doc in candidates {
        let (score, matched) = score_document_against_topics_0ms(&doc, "", &topics);
        if score < 18 || matched.is_empty() {
            continue;
        }
        // Strictly stable score (NO volatile `unread_boost` so opening/reading never reshuffles the queue!)
        let final_score = score.clamp(1, 99);
        let best = &matched[0];
        let kw_display = if best.2.is_empty() {
            best.1.clone()
        } else {
            best.2.join(" · ")
        };
        let reason = metadata_recommendation_reason(&doc, &best.1, &kw_display);
        scored.push(WorkRecommendationItem {
            document: doc,
            matched_topic_id: best.0.clone(),
            matched_topic_title: best.1.clone(),
            score: final_score,
            reason,
            is_external_candidate: false,
            external_url: None,
        });
    }

    sort_work_recommendations(&mut scored);
    scored.truncate(limit.max(1));
    Ok(scored)
}

fn work_article_candidates(
    conn: &Connection,
    topics: &[WorkTopic],
    location_filter: Option<&str>,
) -> Vec<DocumentMeta> {
    let mut candidate_map: HashMap<String, DocumentMeta> = HashMap::new();

    // 1. Pull candidate documents via pure-metadata queries ordered strictly by cloud published_date/saved_at
    for t in topics {
        let mut terms = t.keywords.clone();
        terms.push(t.title.clone());
        let mut seen_terms: HashSet<String> = HashSet::new();
        for kw in terms.iter() {
            let trimmed = kw.trim();
            if trimmed.chars().count() < 2 || !seen_terms.insert(trimmed.to_lowercase()) {
                continue;
            }
            if let Ok(found) = query_work_topic_candidates(conn, Some(trimmed), location_filter, 80)
            {
                for d in found {
                    if d.location != "trash" {
                        candidate_map.entry(d.id.clone()).or_insert(d);
                    }
                }
            }
        }
    }

    // 2. Also scan recent cloud-dated items across Inbox / Later / RSS in case multi-term metadata matches
    if let Ok(recent) = query_work_topic_candidates(conn, None, location_filter, 120) {
        for d in recent {
            if d.location != "trash" {
                candidate_map.entry(d.id.clone()).or_insert(d);
            }
        }
    }

    candidate_map.into_values().collect()
}

fn metadata_recommendation_reason(doc: &DocumentMeta, topic: &str, keywords: &str) -> String {
    let source = match doc.location.as_str() {
        "feed" => "RSS 订阅流",
        "archive" => "归档遗珠",
        "later" => "稍后读",
        _ => "待读收件箱",
    };
    format!("来自{source} · 契合课题《{topic}》（命中：{keywords}）")
}

fn sort_work_recommendations(items: &mut [WorkRecommendationItem]) {
    items.sort_by(|a, b| {
        b.score
            .cmp(&a.score)
            .then_with(|| {
                canonical_doc_sort_date(&b.document).cmp(canonical_doc_sort_date(&a.document))
            })
            .then_with(|| b.document.id.cmp(&a.document.id))
    });
}

#[derive(serde::Serialize)]
pub struct WorkTopicRecommendations {
    topic: WorkTopic,
    articles: Vec<WorkRecommendationItem>,
}

/// Explore and the reading companion retain all active topics, including empty ones.
pub fn browse_work_topic_articles(
    conn: &Connection,
    limit_per_topic: usize,
) -> Result<Vec<WorkTopicRecommendations>> {
    let topics = list_work_topics(conn, true)?;
    if topics.is_empty() {
        return Ok(vec![]);
    }

    let mut groups: HashMap<String, HashMap<String, WorkRecommendationItem>> = HashMap::new();
    for doc in work_article_candidates(conn, &topics, None) {
        for hit in score_work_topic_matches(&doc, "", &topics) {
            if hit.score < 18 {
                continue;
            }
            let reason =
                metadata_recommendation_reason(&doc, &hit.topic.title, &hit.keywords.join(" · "));
            groups.entry(hit.topic.id.clone()).or_default().insert(
                doc.id.clone(),
                WorkRecommendationItem {
                    document: doc.clone(),
                    matched_topic_id: hit.topic.id.clone(),
                    matched_topic_title: hit.topic.title.clone(),
                    score: hit.score,
                    reason,
                    is_external_candidate: false,
                    external_url: None,
                },
            );
        }
    }

    let profile_hash = compute_work_profile_hash(&topics);
    for (doc, score, titles) in query_work_topic_resonances(conn, &profile_hash)? {
        for topic in topics.iter().filter(|topic| titles.contains(&topic.title)) {
            groups
                .entry(topic.id.clone())
                .or_default()
                .entry(doc.id.clone())
                .or_insert_with(|| WorkRecommendationItem {
                    document: doc.clone(),
                    matched_topic_id: topic.id.clone(),
                    matched_topic_title: topic.title.clone(),
                    score: score.clamp(1, 99),
                    reason: format!("正文分析 · 共鸣课题《{}》", topic.title),
                    is_external_candidate: false,
                    external_url: None,
                });
        }
    }

    Ok(topics
        .into_iter()
        .map(|topic| {
            let mut articles: Vec<_> = groups
                .remove(&topic.id)
                .unwrap_or_default()
                .into_values()
                .collect();
            sort_work_recommendations(&mut articles);
            articles.truncate(limit_per_topic);
            WorkTopicRecommendations { topic, articles }
        })
        .collect())
}

/// Invokes Codex (with web_search + Readwise MCP) to proactively hunt frontier external articles/papers
/// relevant to the user's active WorkTopics, returning structured candidates ready to 1-click save to Readwise!
pub async fn discover_external_work_articles<F>(
    db_path: &Path,
    topic_id: Option<&str>,
    cancel: Arc<AtomicBool>,
    mut on_event: F,
) -> Result<Vec<WorkRecommendationItem>>
where
    F: FnMut(Value),
{
    let (settings, topics, existing_urls) = {
        let conn = open_db(db_path)?;
        let s = get_settings(&conn)?;
        let all_t = list_work_topics(&conn, true)?;
        let selected: Vec<WorkTopic> = if let Some(tid) = topic_id.filter(|x| !x.is_empty()) {
            all_t.into_iter().filter(|t| t.id == tid).collect()
        } else {
            all_t
        };
        let mut urls = HashSet::new();
        let mut stmt = conn.prepare(
            "SELECT COALESCE(source_url, url, '') FROM documents_meta WHERE url IS NOT NULL OR source_url IS NOT NULL LIMIT 2000",
        )?;
        let rows = stmt.query_map([], |r| r.get::<_, String>(0))?;
        for u in rows.flatten() {
            if !u.is_empty() {
                urls.insert(u);
            }
        }
        (s, selected, urls)
    };

    if topics.is_empty() {
        return Err(anyhow!("请先在「课题看板」添加或自动提炼至少一个研究与工作课题"));
    }

    let topics_desc: String = topics
        .iter()
        .take(3)
        .map(|t| format!("- [id={}] 《{}》：{}（关键词：{}）", t.id, t.title, t.description, t.keywords.join(", ")))
        .collect::<Vec<_>>()
        .join("\n");

    let sys = "你是 ReaderQ 的前沿情报寻源智能体。请针对用户正在研究和攻关的课题，检索高质量外部技术博客、学术论文（如 ArXiv）或深度工程实践文章，返回真实可访问的 URL 列表（严格 JSON 数组）。";
    let usr = format!(
        "目标研究与工作课题：\n{topics_desc}\n\n\
         请使用联网搜索（或结合 Readwise MCP 排查尚未阅读的方向）推荐 3~5 篇高价值前沿文章/论文，严格返回 JSON 数组：\n\
         [\n  {{\n    \"title\": \"文章或论文真实标题\",\n    \"url\": \"https://...\",\n    \"author\": \"作者或机构\",\n    \"site_name\": \"来源站点（如 arxiv.org / openai.com / 博客名）\",\n    \"summary\": \"核心内容简介（60字内）\",\n    \"matched_topic_id\": \"课题id\",\n    \"matched_topic_title\": \"课题名称\",\n    \"reason\": \"为什么这篇前沿资料能直接帮助该课题（50字内）\"\n  }}\n]"
    );

    let out = run_smart_agent(
        db_path,
        &settings,
        sys,
        &usr,
        &format!("{sys}\n\n{usr}"),
        vec![],
        false,
        None,
        cancel,
        &mut on_event,
    )
    .await?;

    let mut results = Vec::new();
    if let Some(arr) = extract_json_array(&out.text) {
        let now = Utc::now().to_rfc3339();
        for (idx, item) in arr.iter().take(6).enumerate() {
            let Some(url) = item
                .get("url")
                .and_then(|v| v.as_str())
                .map(|s| s.trim())
                .filter(|s| s.starts_with("http"))
            else {
                continue;
            };
            if existing_urls.contains(url) {
                continue;
            }
            let title = item
                .get("title")
                .and_then(|v| v.as_str())
                .unwrap_or(url)
                .to_string();
            let topic_title = item
                .get("matched_topic_title")
                .and_then(|v| v.as_str())
                .unwrap_or(&topics[0].title)
                .to_string();
            let topic_id_str = item
                .get("matched_topic_id")
                .and_then(|v| v.as_str())
                .unwrap_or(&topics[0].id)
                .to_string();
            let reason = item
                .get("reason")
                .and_then(|v| v.as_str())
                .unwrap_or("前沿拓展推荐")
                .to_string();

            results.push(WorkRecommendationItem {
                document: DocumentMeta {
                    id: format!("ext_{idx}_{}", Utc::now().timestamp_millis()),
                    url: Some(url.to_string()),
                    source_url: Some(url.to_string()),
                    title,
                    author: item.get("author").and_then(|v| v.as_str()).map(|s| s.to_string()),
                    source: item.get("site_name").and_then(|v| v.as_str()).map(|s| s.to_string()),
                    category: "article".to_string(),
                    location: "external".to_string(),
                    site_name: item.get("site_name").and_then(|v| v.as_str()).map(|s| s.to_string()),
                    word_count: 0,
                    reading_time: None,
                    created_at: Some(now.clone()),
                    updated_at: Some(now.clone()),
                    published_date: None,
                    summary: item.get("summary").and_then(|v| v.as_str()).map(|s| s.to_string()),
                    notes: None,
                    image_url: None,
                    parent_id: None,
                    reading_progress: 0.0,
                    last_activity_at: now.clone(),
                    last_highlighted_at: String::new(),
                    highlights_count: 0,
                    has_body: false,
                    has_blog: false,
                    has_subtitles: false,
                    tags: vec![],
                },
                matched_topic_id: topic_id_str,
                matched_topic_title: topic_title,
                score: 92 - (idx as i64 * 3),
                reason,
                is_external_candidate: true,
                external_url: Some(url.to_string()),
            });
        }
    }

    Ok(results)
}

pub fn extract_json_array(raw: &str) -> Option<Vec<Value>> {
    let start = raw.find('[')?;
    let end = raw.rfind(']')?;
    if end < start {
        return None;
    }
    serde_json::from_str::<Vec<Value>>(&raw[start..=end]).ok()
}

pub fn extract_json_object(raw: &str) -> Option<Value> {
    let start = raw.find('{')?;
    let end = raw.rfind('}')?;
    if end < start {
        return None;
    }
    serde_json::from_str::<Value>(&raw[start..=end]).ok()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn browse_topics_includes_secondary_and_current_resonance_matches() {
        let path = std::env::temp_dir().join(format!(
            "readerq_topic_browse_{}.db",
            rand::random::<u64>()
        ));
        let mut conn = open_db(&path).unwrap();
        let topics = [
            ("routing", "智能路由", vec!["OpenRouter"], "active"),
            ("pricing", "平台商业模式", vec!["平台定价"], "active"),
            ("token", "业务token", vec![], "active"),
            ("empty", "没有候选", vec![], "active"),
            ("paused", "暂停研究", vec!["OpenRouter"], "paused"),
        ];
        for (id, title, keywords, status) in topics {
            upsert_work_topic(
                &conn,
                &WorkTopic {
                    id: id.into(),
                    title: title.into(),
                    description: String::new(),
                    keywords: keywords.into_iter().map(str::to_owned).collect(),
                    source_type: "manual".into(),
                    priority: 5,
                    status: status.into(),
                    updated_at: "2026-12-08".into(),
                },
            )
            .unwrap();
        }
        crate::db::upsert_documents_batch(
            &mut conn,
            &[
                ("mixed", "OpenRouter 与平台定价", "new"),
                ("cached", "数据如何交付", "later"),
                ("stale", "陈旧共鸣", "later"),
                ("archive", "已读共鸣", "archive"),
            ]
            .map(|(id, title, location)| crate::db::DocumentInput {
                id: id.into(),
                title: Some(title.into()),
                location: Some(location.into()),
                ..Default::default()
            }),
        )
        .unwrap();
        let profile = compute_work_profile_hash(&list_work_topics(&conn, true).unwrap());
        for (id, hash) in [
            ("cached", profile.as_str()),
            ("stale", "old"),
            ("archive", profile.as_str()),
        ] {
            upsert_doc_work_insight(
                &conn,
                &DocWorkInsight {
                    document_id: id.into(),
                    profile_hash: hash.into(),
                    relevance_score: 89,
                    matched_topics: vec!["业务token".into()],
                    top_summary: "根据正文识别的数据交付机会".into(),
                    actionable_takeaway: String::new(),
                    block_annotations: vec![],
                    updated_at: "2026-12-08".into(),
                },
            )
            .unwrap();
        }

        let groups = browse_work_topic_articles(&conn, 24).unwrap();
        assert_eq!(groups.len(), 4);
        let documents = |topic_id: &str| {
            groups
                .iter()
                .find(|group| group.topic.id == topic_id)
                .unwrap()
                .articles
                .iter()
                .map(|item| item.document.id.as_str())
                .collect::<Vec<_>>()
        };
        assert_eq!(documents("routing"), ["mixed"]);
        assert_eq!(documents("pricing"), ["mixed"]);
        assert_eq!(documents("token"), ["cached"]);
        assert!(documents("empty").is_empty());
        drop(conn);
        std::fs::remove_file(path).unwrap();
    }
}
