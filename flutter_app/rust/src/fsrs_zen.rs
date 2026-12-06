use crate::db::{query_documents, row_to_highlight};
use crate::models::{
    DocumentMeta, DocumentQuery, Highlight, ReviewDashboard, ZenCard, ZenQuestion,
    ZenQuestionOption,
};
use anyhow::Result;
use chrono::{Duration, FixedOffset, Utc};
use rand::seq::SliceRandom;
use rusqlite::{params, Connection, OptionalExtension};
use std::collections::HashMap;

/// Local calendar date in China Standard Time (UTC+8) — fixes the 00:00~08:00 UTC yesterday streak bug!
pub fn local_today_cst() -> String {
    let cst = FixedOffset::east_opt(8 * 3600).unwrap();
    Utc::now().with_timezone(&cst).format("%Y-%m-%d").to_string()
}

pub fn local_yesterday_cst(today_str: &str) -> String {
    if let Ok(naive) = chrono::NaiveDate::parse_from_str(today_str, "%Y-%m-%d") {
        if let Some(prev) = naive.pred_opt() {
            return prev.format("%Y-%m-%d").to_string();
        }
    }
    let cst = FixedOffset::east_opt(8 * 3600).unwrap();
    (Utc::now().with_timezone(&cst) - Duration::days(1))
        .format("%Y-%m-%d")
        .to_string()
}

// ============================================================================
// FSRS v4.5 Spaced Repetition Engine for 100,000+ Highlights
// ============================================================================

/// Rating: 1 = Again (遗忘), 2 = Hard (吃力), 3 = Good (记得), 4 = Easy (熟稔)
pub fn compute_next_fsrs(
    prev_stability: f64,
    prev_difficulty: f64,
    prev_reps: i64,
    prev_lapses: i64,
    rating: i64,
) -> (f64, f64, i64, i64, i64, i64) {
    let r = rating.clamp(1, 4);
    if prev_reps == 0 || prev_stability <= 0.01 {
        // Initial FSRS parameters
        let init_s: f64 = match r {
            1 => 0.4,
            2 => 1.2,
            3 => 3.2,
            _ => 8.5,
        };
        let init_d = (7.0 - (r - 1) as f64 * 1.3).clamp(1.0, 10.0);
        let interval_days = init_s.round().max(1.0) as i64;
        let state = if r == 1 { 1 } else { 2 };
        return (init_s, init_d, 1, if r == 1 { 1 } else { 0 }, state, interval_days);
    }

    let next_d = (prev_difficulty - 0.8 * (r as f64 - 3.0)).clamp(1.0, 10.0);
    if r == 1 {
        let next_s = (prev_stability * 0.28).max(0.5);
        return (next_s, next_d, prev_reps + 1, prev_lapses + 1, 3, 1);
    }

    let hard_penalty = if r == 2 { 0.82 } else { 1.0 };
    let easy_bonus = if r == 4 { 1.35 } else { 1.0 };
    let growth = 1.0 + (11.0 - next_d) * 0.22 * prev_stability.powf(-0.18) * hard_penalty * easy_bonus;
    let next_s = (prev_stability * growth).clamp(1.0, 3650.0);
    let interval_days = next_s.round().max(1.0) as i64;
    (next_s, next_d, prev_reps + 1, prev_lapses, 2, interval_days)
}

/// Build Daily Review Dashboard: combines any Readwise Official queue passed in with local FSRS due highlights!
pub fn get_local_review_dashboard(
    conn: &Connection,
    official_cards: Option<Vec<Highlight>>,
    tag_filter: Option<&str>,
    limit: i64,
) -> Result<ReviewDashboard> {
    let today = local_today_cst();
    let now_iso = Utc::now().to_rfc3339();
    let target: i64 = conn
        .query_row(
            "SELECT value FROM settings WHERE key = 'daily_review_target'",
            [],
            |r| r.get::<_, String>(0),
        )
        .optional()?
        .and_then(|s| s.trim_matches('"').parse::<i64>().ok())
        .unwrap_or(limit.max(15));

    let total_highlights: i64 =
        conn.query_row("SELECT COUNT(*) FROM highlights", [], |r| r.get(0))?;
    let due_fsrs_count: i64 = conn.query_row(
        "SELECT COUNT(*) FROM highlights WHERE fsrs_due_at IS NULL OR fsrs_due_at <= ?1",
        params![now_iso],
        |r| r.get(0),
    )?;

    let (today_reviewed_count, local_today_streak): (i64, i64) = conn
        .query_row(
            "SELECT reviewed_count, streak_days FROM review_stats WHERE review_date = ?1",
            params![today],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .optional()?
        .unwrap_or((0, 0));

    let yesterday = local_yesterday_cst(&today);
    let yesterday_streak: i64 = conn
        .query_row(
            "SELECT streak_days FROM review_stats WHERE review_date = ?1",
            params![yesterday],
            |r| r.get(0),
        )
        .optional()?
        .unwrap_or(0);

    let streak_days = if local_today_streak > 0 {
        local_today_streak
    } else {
        yesterday_streak // Do NOT fake `1` when user hasn't reviewed yet!
    };

    let best_streak: i64 = conn
        .query_row(
            "SELECT COALESCE(MAX(streak_days), 0) FROM review_stats",
            [],
            |r| r.get::<_, i64>(0),
        )?
        .max(streak_days);

    if let Some(cards) = official_cards.filter(|c| !c.is_empty()) {
        return Ok(ReviewDashboard {
            today_date: today,
            today_reviewed_count,
            target_count: target,
            streak_days,
            best_streak,
            total_highlights,
            due_fsrs_count,
            source: "readwise_official".to_string(),
            cards,
        });
    }

    // Fast indexed FSRS due query (NO `ORDER BY RANDOM()` full scan across 100k rows!)
    let fetch_n = limit.clamp(5, 50);
    let mut cards = Vec::new();
    let sql = if tag_filter.map(|t| !t.trim().is_empty()).unwrap_or(false) {
        "
        SELECT h.id, h.document_id, h.text, h.note, h.color, h.location_start, h.location_end,
               h.created_at, h.updated_at, h.readwise_highlight_id, h.tags_csv,
               d.title, d.author, d.source_url, d.category,
               h.fsrs_stability, h.fsrs_difficulty, h.fsrs_due_at, h.fsrs_reps, h.fsrs_lapses, h.fsrs_state
        FROM highlights h
        INNER JOIN highlight_tags ht ON ht.highlight_id = h.id AND ht.tag_key = ?3
        LEFT JOIN documents_meta d ON d.id = h.document_id
        WHERE h.id NOT IN (SELECT highlight_id FROM daily_reviews WHERE review_date = ?1)
          AND (h.fsrs_due_at IS NULL OR h.fsrs_due_at <= ?2)
        ORDER BY h.fsrs_reps ASC, h.fsrs_due_at ASC
        LIMIT ?4
        "
    } else {
        "
        SELECT h.id, h.document_id, h.text, h.note, h.color, h.location_start, h.location_end,
               h.created_at, h.updated_at, h.readwise_highlight_id, h.tags_csv,
               d.title, d.author, d.source_url, d.category,
               h.fsrs_stability, h.fsrs_difficulty, h.fsrs_due_at, h.fsrs_reps, h.fsrs_lapses, h.fsrs_state
        FROM highlights h
        LEFT JOIN documents_meta d ON d.id = h.document_id
        WHERE h.id NOT IN (SELECT highlight_id FROM daily_reviews WHERE review_date = ?1)
          AND (h.fsrs_due_at IS NULL OR h.fsrs_due_at <= ?2)
        ORDER BY h.fsrs_reps ASC, h.fsrs_due_at ASC
        LIMIT ?3
        "
    };

    let mut stmt = conn.prepare(sql)?;
    if let Some(tf) = tag_filter.map(|t| t.trim().to_lowercase()).filter(|t| !t.is_empty()) {
        let rows = stmt.query_map(params![today, now_iso, tf, fetch_n * 3], row_to_highlight)?;
        for r in rows {
            cards.push(r?);
        }
    } else {
        let rows = stmt.query_map(params![today, now_iso, fetch_n * 3], row_to_highlight)?;
        for r in rows {
            cards.push(r?);
        }
    }

    cards.shuffle(&mut rand::thread_rng());
    cards.truncate(fetch_n as usize);

    Ok(ReviewDashboard {
        today_date: today,
        today_reviewed_count,
        target_count: target,
        streak_days,
        best_streak,
        total_highlights,
        due_fsrs_count,
        source: "local_fsrs".to_string(),
        cards,
    })
}

pub fn record_fsrs_review(
    conn: &mut Connection,
    highlight_id: &str,
    rating: i64,
    action: &str,
) -> Result<ReviewDashboard> {
    let today = local_today_cst();
    let now = Utc::now();
    let now_str = now.to_rfc3339();

    let tx = conn.transaction()?;
    if let Some((s, d, reps, lapses)) = tx
        .query_row(
            "SELECT fsrs_stability, fsrs_difficulty, fsrs_reps, fsrs_lapses FROM highlights WHERE id = ?1",
            params![highlight_id],
            |r| Ok((r.get::<_, f64>(0)?, r.get::<_, f64>(1)?, r.get::<_, i64>(2)?, r.get::<_, i64>(3)?)),
        )
        .optional()?
    {
        let (ns, nd, nreps, nlapses, nstate, interval_days) =
            compute_next_fsrs(s, d, reps, lapses, rating);
        let due_at = (now + Duration::days(interval_days)).to_rfc3339();
        tx.execute(
            "UPDATE highlights SET fsrs_stability = ?2, fsrs_difficulty = ?3, fsrs_reps = ?4,
                    fsrs_lapses = ?5, fsrs_state = ?6, fsrs_due_at = ?7, updated_at = ?8
             WHERE id = ?1",
            params![highlight_id, ns, nd, nreps, nlapses, nstate, due_at, now_str],
        )?;
    }

    let rev_id = format!("{today}_{highlight_id}");
    tx.execute(
        "INSERT OR REPLACE INTO daily_reviews (id, review_date, highlight_id, rating, action, created_at)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6)",
        params![rev_id, today, highlight_id, rating, action, now_str],
    )?;

    let reviewed_today: i64 = tx.query_row(
        "SELECT COUNT(DISTINCT highlight_id) FROM daily_reviews WHERE review_date = ?1",
        params![today],
        |r| r.get(0),
    )?;
    let yesterday = local_yesterday_cst(&today);
    let yesterday_streak: i64 = tx
        .query_row(
            "SELECT streak_days FROM review_stats WHERE review_date = ?1",
            params![yesterday],
            |r| r.get(0),
        )
        .optional()?
        .unwrap_or(0);
    let streak = yesterday_streak + 1;
    let target: i64 = tx
        .query_row(
            "SELECT target_count FROM review_stats WHERE review_date = ?1",
            params![today],
            |r| r.get(0),
        )
        .optional()?
        .unwrap_or(15);
    let completed_at = if reviewed_today >= target {
        Some(now_str)
    } else {
        None
    };

    tx.execute(
        "INSERT OR REPLACE INTO review_stats (review_date, reviewed_count, target_count, streak_days, completed_at)
         VALUES (?1, ?2, ?3, ?4, COALESCE((SELECT completed_at FROM review_stats WHERE review_date = ?1), ?5))",
        params![today, reviewed_today, target, streak, completed_at],
    )?;
    tx.commit()?;

    get_local_review_dashboard(conn, None, None, 15)
}

// ============================================================================
// Zen Reading Questionnaire & 100k-Aware Smart Gacha Card Engine
// ============================================================================

pub fn build_default_zen_questions(conn: &Connection) -> Result<Vec<ZenQuestion>> {
    // Pull user's top active tags dynamically from SQL
    let mut top_tags: Vec<String> = Vec::new();
    {
        let mut s = conn.prepare(
            "SELECT t.name FROM tags t
             INNER JOIN document_tags dt ON dt.tag_key = t.key
             GROUP BY t.key ORDER BY COUNT(*) DESC LIMIT 3",
        )?;
        let rows = s.query_map([], |r| r.get::<_, String>(0))?;
        for r in rows {
            top_tags.push(r?);
        }
    }

    let mut tag_opts = Vec::new();
    for (i, t) in top_tags.iter().enumerate() {
        tag_opts.push(ZenQuestionOption {
            id: format!("tag_{i}"),
            label: format!("深潜「{t}」专题"),
            subtitle: "优先从你高频收藏的核心领域解封灵感".to_string(),
            focus_tag: Some(t.clone()),
            explore_mode: None,
            max_minutes: None,
        });
    }
    tag_opts.push(ZenQuestionOption {
        id: "tag_random".to_string(),
        label: "随缘漫游全库".to_string(),
        subtitle: "打破信息茧房，跨学科偶遇意想不到的连接".to_string(),
        focus_tag: None,
        explore_mode: None,
        max_minutes: None,
    });

    Ok(vec![
        ZenQuestion {
            id: "q_mode".to_string(),
            title: "此刻你的心境更倾向于哪种阅读波段？".to_string(),
            options: vec![
                ZenQuestionOption {
                    id: "m_work".to_string(),
                    label: "🎯 课题研究攻坚".to_string(),
                    subtitle: "精准打捞与你最近研究/工作课题高度契合的文章与遗珠".to_string(),
                    focus_tag: None,
                    explore_mode: Some("work_focus".to_string()),
                    max_minutes: None,
                },
                ZenQuestionOption {
                    id: "m_unread".to_string(),
                    label: "开荒未知新知".to_string(),
                    subtitle: "清理收件箱积压，探索尚未涉足的精选文章".to_string(),
                    focus_tag: None,
                    explore_mode: Some("unread".to_string()),
                    max_minutes: None,
                },
                ZenQuestionOption {
                    id: "m_balanced".to_string(),
                    label: "温故知新平衡".to_string(),
                    subtitle: "3 篇未读宝藏搭配 2 篇曾划线共鸣的经典佳作".to_string(),
                    focus_tag: None,
                    explore_mode: Some("balanced".to_string()),
                    max_minutes: None,
                },
                ZenQuestionOption {
                    id: "m_read".to_string(),
                    label: "重温高光经典".to_string(),
                    subtitle: "回访曾留下深刻划线笔记的压箱底长文".to_string(),
                    focus_tag: None,
                    explore_mode: Some("read".to_string()),
                    max_minutes: None,
                },
            ],
        },
        ZenQuestion {
            id: "q_topic".to_string(),
            title: "今天想聚焦哪个知识象限？".to_string(),
            options: tag_opts,
        },
        ZenQuestion {
            id: "q_time".to_string(),
            title: "你准备留给这段禅定阅读多少时间？".to_string(),
            options: vec![
                ZenQuestionOption {
                    id: "t_5".to_string(),
                    label: "5 分钟轻读".to_string(),
                    subtitle: "1500 字以内短小精悍的洞察快讯".to_string(),
                    focus_tag: None,
                    explore_mode: None,
                    max_minutes: Some(5),
                },
                ZenQuestionOption {
                    id: "t_15".to_string(),
                    label: "15 分钟沉浸".to_string(),
                    subtitle: "中等篇幅深度好文，一杯茶的专注时光".to_string(),
                    focus_tag: None,
                    explore_mode: None,
                    max_minutes: Some(15),
                },
                ZenQuestionOption {
                    id: "t_99".to_string(),
                    label: "不限时长深度研读".to_string(),
                    subtitle: "纳入万字长文、论文与深度访谈".to_string(),
                    focus_tag: None,
                    explore_mode: None,
                    max_minutes: Some(99),
                },
            ],
        },
    ])
}

/// Fast 100k-scale ZenRead recommender (honors `max_minutes`, real `highlights_count`, AND latest rating!).
pub fn recommend_zen_cards(
    conn: &Connection,
    explore_mode: &str,
    focus_tag: Option<&str>,
    max_minutes: Option<i64>,
) -> Result<Vec<ZenCard>> {
    // Latest rating per document (fixes the old chronological overwrite bug!)
    let mut ratings_map: HashMap<String, i64> = HashMap::new();
    {
        let mut s = conn.prepare("SELECT document_id, rating FROM zen_ratings")?;
        let rows = s.query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, i64>(1)?)))?;
        for r in rows {
            let (id, rt) = r?;
            ratings_map.insert(id, rt);
        }
    }

    if explore_mode == "work_focus" {
        if let Ok(work_recs) = crate::work_context::recommend_work_articles(conn, None, 5) {
            if !work_recs.is_empty() {
                let mut cards = Vec::with_capacity(work_recs.len());
                for (idx, rec) in work_recs.into_iter().enumerate() {
                    let rarity = match idx {
                        0 => "SSR",
                        1 | 2 => "SR",
                        _ => "R",
                    }
                    .to_string();
                    let doc = rec.document;
                    let is_completed =
                        doc.reading_progress >= 0.85 || ratings_map.contains_key(&doc.id);
                    cards.push(ZenCard {
                        card_id: format!("zen_work_{}_{}", doc.id, idx),
                        document_id: doc.id.clone(),
                        rarity,
                        is_unread: doc.reading_progress < 0.12,
                        is_inbox: doc.location == "new",
                        is_completed,
                        match_percentage: rec.score.clamp(68, 99),
                        reason_title: format!("🎯 课题攻坚：{}", rec.matched_topic_title),
                        detailed_reason: rec.reason,
                        zen_summary: doc
                            .summary
                            .clone()
                            .unwrap_or_else(|| "与你当前活跃研究与工作课题存在直接共鸣，点击开启深度阅读。".to_string()),
                        zen_bullets: doc.tags.iter().take(3).cloned().collect(),
                        user_rating: ratings_map.get(&doc.id).copied(),
                        document: doc,
                    });
                }
                return Ok(cards);
            }
        }
    }

    let mut candidates = query_documents(
        conn,
        &DocumentQuery {
            tag: focus_tag.map(|s| s.to_string()),
            prioritize_inbox: Some(true),
            only_with_highlights: if explore_mode == "read" {
                Some(true)
            } else {
                None
            },
            limit: Some(300),
            offset: Some(0),
            ..Default::default()
        },
    )?;

    if candidates.len() < 5 && focus_tag.is_some() {
        candidates = query_documents(
            conn,
            &DocumentQuery {
                prioritize_inbox: Some(true),
                limit: Some(300),
                offset: Some(0),
                ..Default::default()
            },
        )?;
    }

    let max_words = match max_minutes.unwrap_or(99) {
        0..=6 => 1800,
        7..=18 => 5500,
        _ => i64::MAX,
    };

    let score_doc = |d: &DocumentMeta| -> i64 {
        let mut s = 55i64;
        if let Some(&rt) = ratings_map.get(&d.id) {
            if rt <= 2 {
                s -= 45;
            } else if rt >= 4 {
                s += 15;
            }
        }
        if d.location == "new" {
            s += 28;
        }
        if d.word_count > 0 && d.word_count <= max_words {
            s += 18;
        } else if d.word_count > max_words {
            s -= 25;
        }
        if d.summary.as_deref().map(|v| v.len() > 40).unwrap_or(false) {
            s += 8;
        }
        if d.image_url.is_some() {
            s += 5;
        }
        s + (rand::random::<u8>() % 14) as i64
    };

    let mut unread: Vec<(DocumentMeta, i64)> = Vec::new();
    let mut read_pool: Vec<(DocumentMeta, i64)> = Vec::new();
    for d in candidates {
        let sc = score_doc(&d);
        let is_read = d.reading_progress >= 0.12 || d.highlights_count > 0 || d.location == "archive";
        if is_read {
            read_pool.push((d, sc));
        } else {
            unread.push((d, sc));
        }
    }
    unread.sort_by(|a, b| b.1.cmp(&a.1));
    read_pool.sort_by(|a, b| b.1.cmp(&a.1));

    let mut picked: Vec<(DocumentMeta, i64)> = Vec::new();
    match explore_mode {
        "unread" => {
            picked.extend(unread.into_iter().take(5));
            if picked.len() < 5 {
                picked.extend(read_pool.into_iter().take(5 - picked.len()));
            }
        }
        "read" => {
            picked.extend(read_pool.into_iter().take(5));
            if picked.len() < 5 {
                picked.extend(unread.into_iter().take(5 - picked.len()));
            }
        }
        _ => {
            picked.extend(unread.iter().cloned().take(3));
            picked.extend(read_pool.iter().cloned().take(5 - picked.len()));
            if picked.len() < 5 {
                for item in unread.into_iter().skip(3) {
                    if picked.len() >= 5 {
                        break;
                    }
                    picked.push(item);
                }
            }
        }
    }

    let mut cards = Vec::with_capacity(picked.len());
    for (idx, (doc, score)) in picked.into_iter().enumerate() {
        let rarity = match idx {
            0 => "SSR",
            1 | 2 => "SR",
            _ => "R",
        }
        .to_string();
        let is_unread = doc.reading_progress < 0.12 && doc.highlights_count == 0;
        let is_inbox = doc.location == "new";
        let user_rating = ratings_map.get(&doc.id).copied();
        let is_completed = user_rating.is_some() || doc.reading_progress >= 0.85;
        let reason_title = if is_inbox {
            "收件箱未读精选".to_string()
        } else if is_unread {
            "未知领域探索".to_string()
        } else {
            format!("经典复盘 · {} 处高亮", doc.highlights_count)
        };
        let summary_src = doc
            .summary
            .as_deref()
            .filter(|s| !s.trim().is_empty())
            .unwrap_or(&doc.title);
        let bullets = extract_zen_bullets(summary_src, &doc.title);
        cards.push(ZenCard {
            card_id: format!("zen_{}_{}", doc.id, idx),
            document_id: doc.id.clone(),
            rarity,
            is_unread,
            is_inbox,
            is_completed,
            match_percentage: score.clamp(82, 99),
            reason_title,
            detailed_reason: format!(
                "结合你的心境波段与预计阅读时长（{}），从存量文库中精准匹配解封。",
                doc.reading_time.as_deref().unwrap_or("约 5 分钟")
            ),
            zen_summary: summary_src.chars().take(150).collect(),
            zen_bullets: bullets,
            user_rating,
            document: doc,
        });
    }

    Ok(cards)
}

fn extract_zen_bullets(summary: &str, title: &str) -> Vec<String> {
    let parts: Vec<String> = summary
        .split(['。', '！', '？', '\n', '•', '·', '.'])
        .map(|s| s.trim())
        .filter(|s| s.chars().count() >= 8)
        .take(3)
        .map(|s| {
            let t: String = s.chars().take(48).collect();
            t
        })
        .collect();
    if parts.is_empty() {
        vec![format!("核心命题：{title}")]
    } else {
        parts
    }
}

pub fn save_zen_rating(
    conn: &Connection,
    doc_id: &str,
    rating: i64,
    comment: &str,
    tags: &[String],
) -> Result<()> {
    conn.execute(
        "INSERT OR REPLACE INTO zen_ratings (document_id, rating, comment, feedback_tags_json, updated_at)
         VALUES (?1, ?2, ?3, ?4, ?5)",
        params![
            doc_id,
            rating.clamp(1, 5),
            comment,
            serde_json::to_string(tags)?,
            Utc::now().to_rfc3339()
        ],
    )?;
    Ok(())
}
