use crate::models::{
    AgentCitation, AgentMessage, AgentSession, AgentToolStep, ArticleQuest, BlockWorkAnnotation,
    DocWorkInsight, GeneratedAsset, QuestStage, WorkTopic,
};
use anyhow::Result;
use chrono::Utc;
use rusqlite::{params, Connection, OptionalExtension};
use sha2::{Digest, Sha256};

pub fn compute_work_profile_hash(topics: &[WorkTopic]) -> String {
    let mut active: Vec<&WorkTopic> = topics.iter().filter(|t| t.status == "active").collect();
    active.sort_by(|a, b| a.id.cmp(&b.id));
    let mut hasher = Sha256::new();
    for t in active {
        hasher.update(t.id.as_bytes());
        hasher.update(b":");
        hasher.update(t.title.as_bytes());
        hasher.update(b":");
        hasher.update(t.description.as_bytes());
        for kw in &t.keywords {
            hasher.update(b",");
            hasher.update(kw.as_bytes());
        }
        hasher.update(b"|");
    }
    let hex_str = hex::encode(hasher.finalize());
    hex_str[..16].to_string()
}

// ============================================================================
// 1. Work & Research Topics Board CRUD
// ============================================================================

pub fn list_work_topics(conn: &Connection, active_only: bool) -> Result<Vec<WorkTopic>> {
    let sql = if active_only {
        "SELECT id, title, description, keywords_json, source_type, priority, status, updated_at
         FROM work_topics
         WHERE status = 'active'
         ORDER BY priority DESC, updated_at DESC"
    } else {
        "SELECT id, title, description, keywords_json, source_type, priority, status, updated_at
         FROM work_topics
         WHERE status != 'deleted'
         ORDER BY CASE WHEN status = 'active' THEN 0 ELSE 1 END, priority DESC, updated_at DESC"
    };
    let mut stmt = conn.prepare(sql)?;
    let rows = stmt.query_map([], |r| {
        let kw_json: String = r.get(3)?;
        let keywords: Vec<String> = serde_json::from_str(&kw_json).unwrap_or_default();
        Ok(WorkTopic {
            id: r.get(0)?,
            title: r.get(1)?,
            description: r.get(2)?,
            keywords,
            source_type: r.get(4)?,
            priority: r.get(5)?,
            status: r.get(6)?,
            updated_at: r.get(7)?,
        })
    })?;
    let mut out = Vec::new();
    for r in rows {
        out.push(r?);
    }
    Ok(out)
}

pub fn upsert_work_topic(conn: &Connection, topic: &WorkTopic) -> Result<()> {
    let kw_json = serde_json::to_string(&topic.keywords)?;
    conn.execute(
        "INSERT INTO work_topics (id, title, description, keywords_json, source_type, priority, status, updated_at)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)
         ON CONFLICT(id) DO UPDATE SET
            title = CASE WHEN excluded.updated_at >= work_topics.updated_at THEN excluded.title ELSE work_topics.title END,
            description = CASE WHEN excluded.updated_at >= work_topics.updated_at THEN excluded.description ELSE work_topics.description END,
            keywords_json = CASE WHEN excluded.updated_at >= work_topics.updated_at THEN excluded.keywords_json ELSE work_topics.keywords_json END,
            source_type = CASE WHEN excluded.updated_at >= work_topics.updated_at THEN excluded.source_type ELSE work_topics.source_type END,
            priority = CASE WHEN excluded.updated_at >= work_topics.updated_at THEN excluded.priority ELSE work_topics.priority END,
            status = CASE WHEN excluded.updated_at >= work_topics.updated_at THEN excluded.status ELSE work_topics.status END,
            updated_at = MAX(work_topics.updated_at, excluded.updated_at)",
        params![
            topic.id,
            topic.title,
            topic.description,
            kw_json,
            topic.source_type,
            topic.priority.clamp(1, 5),
            topic.status,
            topic.updated_at,
        ],
    )?;
    Ok(())
}

pub fn delete_work_topic(conn: &Connection, id: &str) -> Result<()> {
    // Soft-delete with updated_at so OSS LWW merge propagates deletion cleanly across devices!
    let now = Utc::now().to_rfc3339();
    conn.execute(
        "UPDATE work_topics SET status = 'deleted', updated_at = ?2 WHERE id = ?1",
        params![id, now],
    )?;
    Ok(())
}

// ============================================================================
// 2. Document Work/Research Insights Cache CRUD
// ============================================================================

pub fn get_doc_work_insight(conn: &Connection, doc_id: &str) -> Result<Option<DocWorkInsight>> {
    conn.query_row(
        "SELECT document_id, profile_hash, relevance_score, matched_topics_json, top_summary, actionable_takeaway, block_annotations_json, updated_at
         FROM doc_work_insights WHERE document_id = ?1",
        params![doc_id],
        |r| {
            let matched_json: String = r.get(3)?;
            let anns_json: String = r.get(6)?;
            Ok(DocWorkInsight {
                document_id: r.get(0)?,
                profile_hash: r.get(1)?,
                relevance_score: r.get(2)?,
                matched_topics: serde_json::from_str(&matched_json).unwrap_or_default(),
                top_summary: r.get(4)?,
                actionable_takeaway: r.get(5)?,
                block_annotations: serde_json::from_str::<Vec<BlockWorkAnnotation>>(&anns_json)
                    .unwrap_or_default(),
                updated_at: r.get(7)?,
            })
        },
    )
    .optional()
    .map_err(Into::into)
}

pub fn upsert_doc_work_insight(conn: &Connection, ins: &DocWorkInsight) -> Result<()> {
    let matched_json = serde_json::to_string(&ins.matched_topics)?;
    let anns_json = serde_json::to_string(&ins.block_annotations)?;
    conn.execute(
        "INSERT INTO doc_work_insights (document_id, profile_hash, relevance_score, matched_topics_json, top_summary, actionable_takeaway, block_annotations_json, updated_at)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)
         ON CONFLICT(document_id) DO UPDATE SET
            profile_hash = CASE WHEN excluded.updated_at >= doc_work_insights.updated_at THEN excluded.profile_hash ELSE doc_work_insights.profile_hash END,
            relevance_score = CASE WHEN excluded.updated_at >= doc_work_insights.updated_at THEN excluded.relevance_score ELSE doc_work_insights.relevance_score END,
            matched_topics_json = CASE WHEN excluded.updated_at >= doc_work_insights.updated_at THEN excluded.matched_topics_json ELSE doc_work_insights.matched_topics_json END,
            top_summary = CASE WHEN excluded.updated_at >= doc_work_insights.updated_at THEN excluded.top_summary ELSE doc_work_insights.top_summary END,
            actionable_takeaway = CASE WHEN excluded.updated_at >= doc_work_insights.updated_at THEN excluded.actionable_takeaway ELSE doc_work_insights.actionable_takeaway END,
            block_annotations_json = CASE WHEN excluded.updated_at >= doc_work_insights.updated_at THEN excluded.block_annotations_json ELSE doc_work_insights.block_annotations_json END,
            updated_at = MAX(doc_work_insights.updated_at, excluded.updated_at)",
        params![
            ins.document_id,
            ins.profile_hash,
            ins.relevance_score,
            matched_json,
            ins.top_summary,
            ins.actionable_takeaway,
            anns_json,
            ins.updated_at,
        ],
    )?;
    Ok(())
}

pub fn export_recent_doc_work_insights(
    conn: &Connection,
    limit: usize,
) -> Result<Vec<DocWorkInsight>> {
    let mut stmt = conn.prepare(
        "SELECT document_id, profile_hash, relevance_score, matched_topics_json, top_summary, actionable_takeaway, block_annotations_json, updated_at
         FROM doc_work_insights
         ORDER BY updated_at DESC
         LIMIT ?1",
    )?;
    let rows = stmt.query_map(params![limit as i64], |r| {
        let matched_json: String = r.get(3)?;
        let anns_json: String = r.get(6)?;
        Ok(DocWorkInsight {
            document_id: r.get(0)?,
            profile_hash: r.get(1)?,
            relevance_score: r.get(2)?,
            matched_topics: serde_json::from_str(&matched_json).unwrap_or_default(),
            top_summary: r.get(4)?,
            actionable_takeaway: r.get(5)?,
            block_annotations: serde_json::from_str(&anns_json).unwrap_or_default(),
            updated_at: r.get(7)?,
        })
    })?;
    let mut out = Vec::new();
    for r in rows {
        out.push(r?);
    }
    Ok(out)
}

// ============================================================================
// 3. Multi-Session Agent Conversations & Traceable Messages CRUD
// ============================================================================

pub fn list_agent_sessions(
    conn: &Connection,
    bound_doc_id: Option<&str>,
    limit: usize,
) -> Result<Vec<AgentSession>> {
    let mut out = Vec::new();
    if let Some(doc_id) = bound_doc_id.filter(|s| !s.trim().is_empty()) {
        let mut stmt = conn.prepare(
            "SELECT s.id, s.bound_doc_id, s.bound_doc_title, s.title, s.pinned,
                    (SELECT COUNT(*) FROM agent_messages m WHERE m.session_id = s.id),
                    s.created_at, s.updated_at
             FROM agent_sessions s
             WHERE s.bound_doc_id = ?1 OR s.pinned = 1
             ORDER BY CASE WHEN s.bound_doc_id = ?1 THEN 0 ELSE 1 END, s.pinned DESC, s.updated_at DESC
             LIMIT ?2",
        )?;
        let rows = stmt.query_map(params![doc_id, limit as i64], |r| {
            Ok(AgentSession {
                id: r.get(0)?,
                bound_doc_id: r.get(1)?,
                bound_doc_title: r.get(2)?,
                title: r.get(3)?,
                pinned: r.get::<_, i64>(4)? != 0,
                message_count: r.get(5)?,
                created_at: r.get(6)?,
                updated_at: r.get(7)?,
            })
        })?;
        for r in rows {
            out.push(r?);
        }
    } else {
        let mut stmt = conn.prepare(
            "SELECT s.id, s.bound_doc_id, s.bound_doc_title, s.title, s.pinned,
                    (SELECT COUNT(*) FROM agent_messages m WHERE m.session_id = s.id),
                    s.created_at, s.updated_at
             FROM agent_sessions s
             ORDER BY s.pinned DESC, s.updated_at DESC
             LIMIT ?1",
        )?;
        let rows = stmt.query_map(params![limit as i64], |r| {
            Ok(AgentSession {
                id: r.get(0)?,
                bound_doc_id: r.get(1)?,
                bound_doc_title: r.get(2)?,
                title: r.get(3)?,
                pinned: r.get::<_, i64>(4)? != 0,
                message_count: r.get(5)?,
                created_at: r.get(6)?,
                updated_at: r.get(7)?,
            })
        })?;
        for r in rows {
            out.push(r?);
        }
    }
    Ok(out)
}

pub fn create_or_touch_agent_session(
    conn: &Connection,
    session_id: &str,
    bound_doc_id: Option<&str>,
    bound_doc_title: Option<&str>,
    title: &str,
) -> Result<AgentSession> {
    let now = Utc::now().to_rfc3339();
    conn.execute(
        "INSERT INTO agent_sessions (id, bound_doc_id, bound_doc_title, title, pinned, created_at, updated_at)
         VALUES (?1, ?2, ?3, ?4, 0, ?5, ?5)
         ON CONFLICT(id) DO UPDATE SET
            updated_at = excluded.updated_at,
            title = CASE WHEN agent_sessions.title = '新对话' AND excluded.title != '新对话' THEN excluded.title ELSE agent_sessions.title END",
        params![session_id, bound_doc_id, bound_doc_title, title, now],
    )?;
    conn.query_row(
        "SELECT id, bound_doc_id, bound_doc_title, title, pinned,
                (SELECT COUNT(*) FROM agent_messages m WHERE m.session_id = agent_sessions.id),
                created_at, updated_at
         FROM agent_sessions WHERE id = ?1",
        params![session_id],
        |r| {
            Ok(AgentSession {
                id: r.get(0)?,
                bound_doc_id: r.get(1)?,
                bound_doc_title: r.get(2)?,
                title: r.get(3)?,
                pinned: r.get::<_, i64>(4)? != 0,
                message_count: r.get(5)?,
                created_at: r.get(6)?,
                updated_at: r.get(7)?,
            })
        },
    )
    .map_err(Into::into)
}

pub fn toggle_pin_agent_session(conn: &Connection, session_id: &str, pinned: bool) -> Result<()> {
    let now = Utc::now().to_rfc3339();
    conn.execute(
        "UPDATE agent_sessions SET pinned = ?2, updated_at = ?3 WHERE id = ?1",
        params![session_id, if pinned { 1 } else { 0 }, now],
    )?;
    Ok(())
}

pub fn delete_agent_session(conn: &Connection, session_id: &str) -> Result<()> {
    conn.execute("DELETE FROM agent_messages WHERE session_id = ?1", params![session_id])?;
    conn.execute("DELETE FROM agent_sessions WHERE id = ?1", params![session_id])?;
    Ok(())
}

pub fn list_agent_messages(conn: &Connection, session_id: &str) -> Result<Vec<AgentMessage>> {
    let mut stmt = conn.prepare(
        "SELECT id, session_id, role, content, citations_json, tool_steps_json, generated_assets_json, engine_used, created_at
         FROM agent_messages
         WHERE session_id = ?1
         ORDER BY created_at ASC",
    )?;
    let rows = stmt.query_map(params![session_id], |r| {
        let cites_str: String = r.get(4)?;
        let steps_str: String = r.get(5)?;
        let assets_str: String = r.get(6)?;
        Ok(AgentMessage {
            id: r.get(0)?,
            session_id: r.get(1)?,
            role: r.get(2)?,
            content: r.get(3)?,
            citations: serde_json::from_str::<Vec<AgentCitation>>(&cites_str).unwrap_or_default(),
            tool_steps: serde_json::from_str::<Vec<AgentToolStep>>(&steps_str).unwrap_or_default(),
            generated_assets: serde_json::from_str::<Vec<GeneratedAsset>>(&assets_str)
                .unwrap_or_default(),
            engine_used: r.get(7)?,
            created_at: r.get(8)?,
        })
    })?;
    let mut out = Vec::new();
    for r in rows {
        out.push(r?);
    }
    Ok(out)
}

pub fn insert_agent_message(conn: &Connection, msg: &AgentMessage) -> Result<()> {
    let cites_json = serde_json::to_string(&msg.citations)?;
    let steps_json = serde_json::to_string(&msg.tool_steps)?;
    let assets_json = serde_json::to_string(&msg.generated_assets)?;
    conn.execute(
        "INSERT OR REPLACE INTO agent_messages
         (id, session_id, role, content, citations_json, tool_steps_json, generated_assets_json, engine_used, created_at)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)",
        params![
            msg.id,
            msg.session_id,
            msg.role,
            msg.content,
            cites_json,
            steps_json,
            assets_json,
            msg.engine_used,
            msg.created_at,
        ],
    )?;
    conn.execute(
        "UPDATE agent_sessions SET updated_at = ?2 WHERE id = ?1",
        params![msg.session_id, msg.created_at],
    )?;
    Ok(())
}

// ============================================================================
// 4. Article Quests (Gamification) CRUD
// ============================================================================

pub fn get_article_quests_for_doc(conn: &Connection, doc_id: &str) -> Result<Vec<ArticleQuest>> {
    let mut stmt = conn.prepare(
        "SELECT id, document_id, mode, title, lore_intro, stages_json, sandbox_html, sandbox_oss_url,
                cover_image_url, badge_image_url, best_score, max_score, rarity_unlocked, completed_at, updated_at
         FROM article_quests
         WHERE document_id = ?1
         ORDER BY updated_at DESC",
    )?;
    let rows = stmt.query_map(params![doc_id], |r| {
        let stages_str: String = r.get(5)?;
        Ok(ArticleQuest {
            id: r.get(0)?,
            document_id: r.get(1)?,
            mode: r.get(2)?,
            title: r.get(3)?,
            lore_intro: r.get(4)?,
            stages: serde_json::from_str::<Vec<QuestStage>>(&stages_str).unwrap_or_default(),
            sandbox_html: r.get(6)?,
            sandbox_oss_url: r.get(7)?,
            cover_image_url: r.get(8)?,
            badge_image_url: r.get(9)?,
            best_score: r.get(10)?,
            max_score: r.get(11)?,
            rarity_unlocked: r.get(12)?,
            completed_at: r.get(13)?,
            updated_at: r.get(14)?,
        })
    })?;
    let mut out = Vec::new();
    for r in rows {
        out.push(r?);
    }
    Ok(out)
}

pub fn upsert_article_quest(conn: &Connection, quest: &ArticleQuest) -> Result<()> {
    let stages_json = serde_json::to_string(&quest.stages)?;
    conn.execute(
        "INSERT INTO article_quests
         (id, document_id, mode, title, lore_intro, stages_json, sandbox_html, sandbox_oss_url,
          cover_image_url, badge_image_url, best_score, max_score, rarity_unlocked, completed_at, updated_at)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15)
         ON CONFLICT(id) DO UPDATE SET
            title = excluded.title,
            lore_intro = excluded.lore_intro,
            stages_json = excluded.stages_json,
            sandbox_html = COALESCE(excluded.sandbox_html, article_quests.sandbox_html),
            sandbox_oss_url = COALESCE(excluded.sandbox_oss_url, article_quests.sandbox_oss_url),
            cover_image_url = COALESCE(excluded.cover_image_url, article_quests.cover_image_url),
            badge_image_url = COALESCE(excluded.badge_image_url, article_quests.badge_image_url),
            best_score = MAX(article_quests.best_score, excluded.best_score),
            max_score = excluded.max_score,
            rarity_unlocked = COALESCE(excluded.rarity_unlocked, article_quests.rarity_unlocked),
            completed_at = COALESCE(excluded.completed_at, article_quests.completed_at),
            updated_at = excluded.updated_at",
        params![
            quest.id,
            quest.document_id,
            quest.mode,
            quest.title,
            quest.lore_intro,
            stages_json,
            quest.sandbox_html,
            quest.sandbox_oss_url,
            quest.cover_image_url,
            quest.badge_image_url,
            quest.best_score,
            quest.max_score,
            quest.rarity_unlocked,
            quest.completed_at,
            quest.updated_at,
        ],
    )?;
    Ok(())
}

pub fn record_quest_score(
    conn: &Connection,
    quest_id: &str,
    score: i64,
    rarity: Option<&str>,
    badge_url: Option<&str>,
) -> Result<()> {
    let now = Utc::now().to_rfc3339();
    conn.execute(
        "UPDATE article_quests
         SET best_score = MAX(best_score, ?2),
             rarity_unlocked = COALESCE(?3, rarity_unlocked),
             badge_image_url = COALESCE(?4, badge_image_url),
             completed_at = COALESCE(completed_at, ?5),
             updated_at = ?5
         WHERE id = ?1",
        params![quest_id, score, rarity, badge_url, now],
    )?;
    Ok(())
}

pub fn export_all_quests_lightweight(conn: &Connection) -> Result<Vec<ArticleQuest>> {
    let mut stmt = conn.prepare(
        "SELECT id, document_id, mode, title, lore_intro, stages_json, sandbox_oss_url,
                cover_image_url, badge_image_url, best_score, max_score, rarity_unlocked, completed_at, updated_at
         FROM article_quests
         ORDER BY updated_at DESC
         LIMIT 200",
    )?;
    let rows = stmt.query_map([], |r| {
        let stages_str: String = r.get(5)?;
        Ok(ArticleQuest {
            id: r.get(0)?,
            document_id: r.get(1)?,
            mode: r.get(2)?,
            title: r.get(3)?,
            lore_intro: r.get(4)?,
            stages: serde_json::from_str(&stages_str).unwrap_or_default(),
            sandbox_html: None, // HTML5 payload synced separately via OSS object `sandbox_oss_url`
            sandbox_oss_url: r.get(6)?,
            cover_image_url: r.get(7)?,
            badge_image_url: r.get(8)?,
            best_score: r.get(9)?,
            max_score: r.get(10)?,
            rarity_unlocked: r.get(11)?,
            completed_at: r.get(12)?,
            updated_at: r.get(13)?,
        })
    })?;
    let mut out = Vec::new();
    for r in rows {
        out.push(r?);
    }
    Ok(out)
}

pub fn merge_remote_quest(conn: &Connection, quest: &ArticleQuest) -> Result<()> {
    upsert_article_quest(conn, quest)
}

// ============================================================================
// 5. Generated Visual Assets CRUD
// ============================================================================

pub fn insert_generated_asset(conn: &Connection, asset: &GeneratedAsset) -> Result<()> {
    conn.execute(
        "INSERT OR REPLACE INTO generated_assets
         (id, document_id, highlight_id, asset_type, render_format, title, prompt, local_path, oss_url, svg_markup, created_at)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11)",
        params![
            asset.id,
            asset.document_id,
            asset.highlight_id,
            asset.asset_type,
            asset.render_format,
            asset.title,
            asset.prompt,
            asset.local_path,
            asset.oss_url,
            asset.svg_markup,
            asset.created_at,
        ],
    )?;
    Ok(())
}

pub fn list_generated_assets(
    conn: &Connection,
    doc_id: Option<&str>,
    limit: usize,
) -> Result<Vec<GeneratedAsset>> {
    let mut out = Vec::new();
    if let Some(did) = doc_id.filter(|s| !s.trim().is_empty()) {
        let mut stmt = conn.prepare(
            "SELECT id, document_id, highlight_id, asset_type, render_format, title, prompt, local_path, oss_url, svg_markup, created_at
             FROM generated_assets
             WHERE document_id = ?1
             ORDER BY created_at DESC
             LIMIT ?2",
        )?;
        let rows = stmt.query_map(params![did, limit as i64], |r| {
            Ok(GeneratedAsset {
                id: r.get(0)?,
                document_id: r.get(1)?,
                highlight_id: r.get(2)?,
                asset_type: r.get(3)?,
                render_format: r.get(4)?,
                title: r.get(5)?,
                prompt: r.get(6)?,
                local_path: r.get(7)?,
                oss_url: r.get(8)?,
                svg_markup: r.get(9)?,
                created_at: r.get(10)?,
            })
        })?;
        for r in rows {
            out.push(r?);
        }
    } else {
        let mut stmt = conn.prepare(
            "SELECT id, document_id, highlight_id, asset_type, render_format, title, prompt, local_path, oss_url, svg_markup, created_at
             FROM generated_assets
             ORDER BY created_at DESC
             LIMIT ?1",
        )?;
        let rows = stmt.query_map(params![limit as i64], |r| {
            Ok(GeneratedAsset {
                id: r.get(0)?,
                document_id: r.get(1)?,
                highlight_id: r.get(2)?,
                asset_type: r.get(3)?,
                render_format: r.get(4)?,
                title: r.get(5)?,
                prompt: r.get(6)?,
                local_path: r.get(7)?,
                oss_url: r.get(8)?,
                svg_markup: r.get(9)?,
                created_at: r.get(10)?,
            })
        })?;
        for r in rows {
            out.push(r?);
        }
    }
    Ok(out)
}

pub fn export_syncable_assets(conn: &Connection, limit: usize) -> Result<Vec<GeneratedAsset>> {
    let mut stmt = conn.prepare(
        "SELECT id, document_id, highlight_id, asset_type, render_format, title, prompt, oss_url, svg_markup, created_at
         FROM generated_assets
         WHERE oss_url IS NOT NULL OR svg_markup IS NOT NULL
         ORDER BY created_at DESC
         LIMIT ?1",
    )?;
    let rows = stmt.query_map(params![limit as i64], |r| {
        Ok(GeneratedAsset {
            id: r.get(0)?,
            document_id: r.get(1)?,
            highlight_id: r.get(2)?,
            asset_type: r.get(3)?,
            render_format: r.get(4)?,
            title: r.get(5)?,
            prompt: r.get(6)?,
            local_path: None,
            oss_url: r.get(7)?,
            svg_markup: r.get(8)?,
            created_at: r.get(9)?,
        })
    })?;
    let mut out = Vec::new();
    for r in rows {
        out.push(r?);
    }
    Ok(out)
}

pub fn merge_remote_asset(conn: &Connection, asset: &GeneratedAsset) -> Result<()> {
    conn.execute(
        "INSERT INTO generated_assets
         (id, document_id, highlight_id, asset_type, render_format, title, prompt, local_path, oss_url, svg_markup, created_at)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11)
         ON CONFLICT(id) DO UPDATE SET
            oss_url = COALESCE(excluded.oss_url, generated_assets.oss_url),
            svg_markup = COALESCE(excluded.svg_markup, generated_assets.svg_markup)",
        params![
            asset.id,
            asset.document_id,
            asset.highlight_id,
            asset.asset_type,
            asset.render_format,
            asset.title,
            asset.prompt,
            asset.local_path,
            asset.oss_url,
            asset.svg_markup,
            asset.created_at,
        ],
    )?;
    Ok(())
}
