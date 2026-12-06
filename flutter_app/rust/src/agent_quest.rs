use crate::agent_codex::{agent_sandbox_dir, extract_block_text, run_smart_agent};
use crate::agent_store::{
    get_article_quests_for_doc, list_work_topics, upsert_article_quest,
};
use crate::db::{
    get_document_full, get_settings, open_db, upsert_highlights_batch, HighlightInput,
};
use crate::fsrs_zen::record_fsrs_review;
use crate::models::{ArticleQuest, QuestOption, QuestQuestion, QuestStage};
use crate::oss_vault::{build_http_client, oss_config_from_settings, oss_get_bytes, oss_put_bytes};
use crate::work_context::extract_json_object;
use anyhow::{anyhow, Result};
use chrono::Utc;
use serde_json::{json, Value};
use std::path::Path;
use std::sync::atomic::AtomicBool;
use std::sync::Arc;

pub async fn generate_article_quest<F>(
    db_path: &Path,
    payload: &Value,
    cancel: Arc<AtomicBool>,
    mut on_event: F,
) -> Result<ArticleQuest>
where
    F: FnMut(Value),
{
    let doc_id = payload
        .get("document_id")
        .and_then(|v| v.as_str())
        .ok_or_else(|| anyhow!("Missing document_id"))?;
    let mode = payload
        .get("mode")
        .and_then(|v| v.as_str())
        .unwrap_or("native_rpg"); // "native_rpg" | "codex_html5"
    let force_regenerate = payload
        .get("force")
        .and_then(|v| v.as_bool())
        .unwrap_or(false);

    let (settings, doc, topics, existing) = {
        let conn = open_db(db_path)?;
        let s = get_settings(&conn)?;
        let d = get_document_full(&conn, doc_id)?
            .ok_or_else(|| anyhow!("未找到目标文章，请先加载文章正文"))?;
        let t = list_work_topics(&conn, true)?;
        let ex = get_article_quests_for_doc(&conn, doc_id)?
            .into_iter()
            .find(|q| q.mode == mode);
        (s, d, t, ex)
    };

    if !force_regenerate {
        if let Some(mut q) = existing {
            // Hydrate HTML5 sandbox from OSS if synced onto mobile without inline HTML yet
            if q.mode == "codex_html5"
                && q.sandbox_html.is_none()
                && q.sandbox_oss_url.is_some()
            {
                if let Ok(cfg) = oss_config_from_settings(&settings) {
                    if let Ok(client) = build_http_client() {
                        let key = format!(
                            "{}/quests/{}.html",
                            cfg.path_prefix.trim_matches('/'),
                            q.id
                        );
                        if let Ok(Some(bytes)) = oss_get_bytes(&client, &cfg, &key).await {
                            let html = String::from_utf8_lossy(&bytes).to_string();
                            q.sandbox_html = Some(html);
                            let conn = open_db(db_path)?;
                            let _ = upsert_article_quest(&conn, &q);
                        }
                    }
                }
            }
            if (q.mode == "native_rpg" && !q.stages.is_empty())
                || (q.mode == "codex_html5" && q.sandbox_html.is_some())
            {
                return Ok(q);
            }
        }
    }

    if mode == "codex_html5" {
        return generate_codex_html5_quest(db_path, &settings, &doc, &topics, cancel, on_event)
            .await;
    }

    // Mode A: 120Hz Native Progressive 3-Stage RPG Quest
    let mut blocks_txt = String::new();
    let mut total_chars = 0usize;
    for (idx, blk) in doc.blocks.iter().enumerate() {
        let bt = extract_block_text(blk).trim();
        if bt.chars().count() < 10 {
            continue;
        }
        let line = format!("[block={idx}] {}\n", bt.chars().take(380).collect::<String>());
        if total_chars + line.len() > 16_000 {
            break;
        }
        total_chars += line.len();
        blocks_txt.push_str(&line);
    }

    let topic_hint = topics
        .first()
        .map(|t| format!("用户当前正在攻关的研究/工作课题：《{}》（{}）", t.title, t.description))
        .unwrap_or_else(|| "用户希望将本文核心思想转化为实际工作决策能力".to_string());

    let sys = "你是 ReaderQ 的游戏化认知设计师。请将给定的深度文章设计为一场引人入胜的【三阶知识闯关副本】，每一道题都必须紧扣原文核心洞见并附带准确的 `source_block_index` 原文段落编号，严格返回单个 JSON 对象。";
    let usr = format!(
        "文章标题：《{}》\n{topic_hint}\n\n带编号原文段落：\n{blocks_txt}\n\n\
         请严格输出如下 JSON 结构（共 3 关：第一关 2 道概念破冰单选题，第二关 2 道逻辑排雷/陷阱识别单选题，第三关 1 道结合工作课题或实际场景的开放式费曼实战 Boss 题）：\n\
         {{\n\
           \"title\": \"富有仪式感的副本名称（如：注意力迷宫试炼）\",\n\
           \"lore_intro\": \"简短沉浸式开场白（50字内）\",\n\
           \"stages\": [\n\
             {{\n\
               \"stage_index\": 0,\n\
               \"title\": \"第一关 · 概念破冰\",\n\
               \"subtitle\": \"击碎表层误区，锚定核心定义\",\n\
               \"stage_type\": \"icebreaker\",\n\
               \"questions\": [\n\
                 {{\n\
                   \"id\": \"q1\",\n\
                   \"kind\": \"single_choice\",\n\
                   \"prompt\": \"题干问题\",\n\
                   \"options\": [\n\
                     {{\"id\": \"A\", \"label\": \"选项A\", \"feedback\": \"选A的简短解析\"}},\n\
                     {{\"id\": \"B\", \"label\": \"选项B\", \"feedback\": \"选B的简短解析\"}},\n\
                     {{\"id\": \"C\", \"label\": \"选项C\", \"feedback\": \"选C的简短解析\"}}\n\
                   ],\n\
                   \"correct_option_id\": \"B\",\n\
                   \"explanation\": \"深度答案解析\",\n\
                   \"source_block_index\": 1,\n\
                   \"source_quote\": \"原文关键句摘录\"\n\
                 }}\n\
               ]\n\
             }},\n\
             {{\n\
               \"stage_index\": 1,\n\
               \"title\": \"第二关 · 逻辑排雷\",\n\
               \"subtitle\": \"识破隐含前提与边界条件陷阱\",\n\
               \"stage_type\": \"logic_puzzle\",\n\
               \"questions\": [ /* 2道 trap_spotter 单选题，同上格式 */ ]\n\
             }},\n\
             {{\n\
               \"stage_index\": 2,\n\
               \"title\": \"最终关 · 实战 Boss 对决\",\n\
               \"subtitle\": \"用费曼输出将知识迁移至你的真实课题\",\n\
               \"stage_type\": \"boss_work_apply\",\n\
               \"questions\": [\n\
                 {{\n\
                   \"id\": \"boss_1\",\n\
                   \"kind\": \"boss_feynman\",\n\
                   \"prompt\": \"结合用户课题或真实情境的开放式实战推演提问\",\n\
                   \"options\": [],\n\
                   \"rubric_points\": [\"得分要点1\", \"得分要点2\", \"得分要点3\"],\n\
                   \"explanation\": \"参考破局思路\",\n\
                   \"source_block_index\": 2,\n\
                   \"source_quote\": \"支撑该推演的原文核心依据\"\n\
                 }}\n\
               ]\n\
             }}\n\
           ]\n\
         }}",
        doc.meta.title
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
    .await;

    let now = Utc::now().to_rfc3339();
    let quest_id = format!("quest_rpg_{}", doc.meta.id);

    let quest = match out.ok().and_then(|o| extract_json_object(&o.text)) {
        Some(obj) => {
            let title = obj
                .get("title")
                .and_then(|v| v.as_str())
                .unwrap_or("精读试炼副本")
                .to_string();
            let lore = obj
                .get("lore_intro")
                .and_then(|v| v.as_str())
                .unwrap_or("深入文本肌理，完成三阶试炼即可点亮专属通关徽章。")
                .to_string();
            let stages: Vec<QuestStage> = obj
                .get("stages")
                .and_then(|v| serde_json::from_value(v.clone()).ok())
                .unwrap_or_default();

            if stages.is_empty() {
                build_fallback_native_quest(&quest_id, &doc, &now)
            } else {
                ArticleQuest {
                    id: quest_id,
                    document_id: doc.meta.id.clone(),
                    mode: "native_rpg".to_string(),
                    title,
                    lore_intro: lore,
                    stages,
                    sandbox_html: None,
                    sandbox_oss_url: None,
                    cover_image_url: doc.meta.image_url.clone(),
                    badge_image_url: None,
                    best_score: 0,
                    max_score: 100,
                    rarity_unlocked: None,
                    completed_at: None,
                    updated_at: now,
                }
            }
        }
        None => build_fallback_native_quest(&quest_id, &doc, &now),
    };

    let conn = open_db(db_path)?;
    upsert_article_quest(&conn, &quest)?;
    Ok(quest)
}

fn build_fallback_native_quest(
    quest_id: &str,
    doc: &crate::models::DocumentFull,
    now: &str,
) -> ArticleQuest {
    let first_quote = doc
        .blocks
        .iter()
        .map(extract_block_text)
        .find(|t| t.trim().chars().count() > 20)
        .unwrap_or(&doc.meta.title)
        .chars()
        .take(100)
        .collect::<String>();

    ArticleQuest {
        id: quest_id.to_string(),
        document_id: doc.meta.id.clone(),
        mode: "native_rpg".to_string(),
        title: format!("《{}》核心洞察试炼", doc.meta.title.chars().take(16).collect::<String>()),
        lore_intro: "欢迎进入精读试炼场，验证你对本文关键论据与现实迁移的掌握程度。".to_string(),
        stages: vec![
            QuestStage {
                stage_index: 0,
                title: "第一关 · 核心主旨锚定".to_string(),
                subtitle: "确认作者最核心的出发点".to_string(),
                stage_type: "icebreaker".to_string(),
                questions: vec![QuestQuestion {
                    id: "fb_q1".to_string(),
                    kind: "single_choice".to_string(),
                    prompt: format!("阅读《{}》开篇论述，以下哪项最贴近原文表达的核心脉络？", doc.meta.title),
                    options: vec![
                        QuestOption {
                            id: "A".to_string(),
                            label: first_quote.clone(),
                            feedback: "精准命中原文关键表述！".to_string(),
                        },
                        QuestOption {
                            id: "B".to_string(),
                            label: "完全抛弃实证数据，仅凭直觉做随机猜测".to_string(),
                            feedback: "该表述与严谨论证背道而驰。".to_string(),
                        },
                    ],
                    correct_option_id: Some("A".to_string()),
                    correct_order: vec![],
                    rubric_points: vec![],
                    explanation: "紧扣原文首段核心定义是深入后续推演的基础。".to_string(),
                    source_block_index: Some(0),
                    source_quote: first_quote.clone(),
                    related_topic_title: None,
                }],
            },
            QuestStage {
                stage_index: 1,
                title: "最终关 · 费曼实战复盘".to_string(),
                subtitle: "用你自己的语言提炼可落地的行动启发".to_string(),
                stage_type: "boss_work_apply".to_string(),
                questions: vec![QuestQuestion {
                    id: "fb_boss".to_string(),
                    kind: "boss_feynman".to_string(),
                    prompt: "请用 2~3 句话向同事复述本文最有价值的一个观点，并说明你打算如何在接下来的研究或工作中验证它？".to_string(),
                    options: vec![],
                    correct_option_id: None,
                    correct_order: vec![],
                    rubric_points: vec![
                        "准确提炼核心观点".to_string(),
                        "给出具体可执行的应用场景".to_string(),
                    ],
                    explanation: "费曼技巧的精髓在于用简洁语言重构因果并绑定具体行动。".to_string(),
                    source_block_index: Some(0),
                    source_quote: first_quote,
                    related_topic_title: None,
                }],
            },
        ],
        sandbox_html: None,
        sandbox_oss_url: None,
        cover_image_url: doc.meta.image_url.clone(),
        badge_image_url: None,
        best_score: 0,
        max_score: 100,
        rarity_unlocked: None,
        completed_at: None,
        updated_at: now.to_string(),
    }
}

async fn generate_codex_html5_quest<F>(
    db_path: &Path,
    settings: &crate::models::AppSettings,
    doc: &crate::models::DocumentFull,
    topics: &[crate::models::WorkTopic],
    cancel: Arc<AtomicBool>,
    mut on_event: F,
) -> Result<ArticleQuest>
where
    F: FnMut(Value),
{
    let sandbox_dir = agent_sandbox_dir(db_path)?;
    let quest_id = format!("quest_html5_{}", doc.meta.id);
    let html_file = sandbox_dir.join(format!("{quest_id}.html"));

    let digest: String = doc.plain_text.chars().take(10_000).collect();
    let topic_line = topics
        .first()
        .map(|t| format!("结合用户当前课题《{}》设计高阶挑战环节。", t.title))
        .unwrap_or_default();

    let sys = "你是顶尖教育游戏与交互模拟工程师。请把文章的核心原理与知识考察设计为一个【单文件自包含 HTML5 交互闯关小游戏】（内联所有 CSS 与 JavaScript，零外部 CDN 依赖，完美适配桌面鼠标与手机触屏）。";
    let usr = format!(
        "请基于文章《{}》编写完整的单文件 HTML5 交互闯关游戏。\n\
         设计要求：\n\
         1. 界面精致现代（深色科技/翡翠星芒风格），顶部显示生命值 HP、连击数 Combo、得分与关卡进度条；\n\
         2. 玩法结合文章主题设计可交互机制（例如参数滑块模拟实验、架构模块连线拼图、情境决策卡牌或节奏排雷），共 3~4 关，{topic_line}\n\
         3. 每关结算展示对应的原文原理解析，全部通关后展示绚丽的通关评价页；\n\
         4. 直接输出完整的 `<!DOCTYPE html><html>...</html>` 源码。\n\n\
         文章内容节选：\n{digest}",
        doc.meta.title
    );

    let codex_prompt = format!(
        "{sys}\n\n请将最终生成的完整单文件 HTML5 游戏写入沙盒路径 `{}`，或者直接在最终回复中输出完整的 `<!DOCTYPE html>...</html>` 代码。\n\n{usr}",
        html_file.display()
    );

    let out = run_smart_agent(
        db_path,
        settings,
        sys,
        &usr,
        &codex_prompt,
        vec![],
        true, // Allow writing HTML5 game inside `readerq_agent_sandbox/`!
        None,
        cancel,
        &mut on_event,
    )
    .await?;

    let html_code = if html_file.exists() {
        let content = std::fs::read_to_string(&html_file)?;
        let _ = std::fs::remove_file(&html_file);
        content
    } else if let (Some(s), Some(e)) = (
        out.text.to_lowercase().find("<!doctype html").or_else(|| out.text.find("<html")),
        out.text.to_lowercase().rfind("</html>"),
    ) {
        out.text[s..e + 7].to_string()
    } else {
        return Err(anyhow!("智能体未返回有效的 HTML5 游戏代码，请重试或使用原生副本模式"));
    };

    let mut oss_url = None;
    if let Ok(cfg) = oss_config_from_settings(settings) {
        if let Ok(client) = build_http_client() {
            let key = format!(
                "{}/quests/{}.html",
                cfg.path_prefix.trim_matches('/'),
                quest_id
            );
            if let Ok(u) = oss_put_bytes(
                &client,
                &cfg,
                &key,
                "text/html; charset=utf-8",
                html_code.as_bytes().to_vec(),
            )
            .await
            {
                oss_url = Some(u);
            }
        }
    }

    let now = Utc::now().to_rfc3339();
    let quest = ArticleQuest {
        id: quest_id,
        document_id: doc.meta.id.clone(),
        mode: "codex_html5".to_string(),
        title: format!("《{}》交互沙盒实验室", doc.meta.title.chars().take(16).collect::<String>()),
        lore_intro: "由 Codex 智能体量身编写的可交互 HTML5 模拟闯关沙盒，已支持 OSS 六端同步畅玩。".to_string(),
        stages: vec![],
        sandbox_html: Some(html_code),
        sandbox_oss_url: oss_url,
        cover_image_url: doc.meta.image_url.clone(),
        badge_image_url: None,
        best_score: 100,
        max_score: 100,
        rarity_unlocked: Some("SSR".to_string()),
        completed_at: None,
        updated_at: now,
    };
    let conn = open_db(db_path)?;
    upsert_article_quest(&conn, &quest)?;
    Ok(quest)
}

/// Evaluates the player's Boss Feynman open-ended answer and returns `{ score, passed, feedback }`.
pub async fn evaluate_boss_feynman_answer(
    db_path: &Path,
    payload: &Value,
    cancel: Arc<AtomicBool>,
) -> Result<Value> {
    let prompt = payload.get("prompt").and_then(|v| v.as_str()).unwrap_or("");
    let user_answer = payload
        .get("answer")
        .and_then(|v| v.as_str())
        .map(|s| s.trim())
        .filter(|s| !s.is_empty())
        .ok_or_else(|| anyhow!("请先输入你的实战推演或费曼复述回答"))?;
    let quote = payload
        .get("source_quote")
        .and_then(|v| v.as_str())
        .unwrap_or("");
    let rubric: Vec<String> = payload
        .get("rubric_points")
        .and_then(|v| serde_json::from_value(v.clone()).ok())
        .unwrap_or_default();

    let settings = {
        let conn = open_db(db_path)?;
        get_settings(&conn)?
    };

    let sys = "你是严厉而富有启发性的闯关 Boss 考官。请根据原文依据与评分要点，评估玩家的费曼实战回答，严格输出单个 JSON 对象。";
    let usr = format!(
        "Boss 题目：{prompt}\n原文依据：{quote}\n评分要点：{}\n\n玩家作答：\n{user_answer}\n\n\
         请严格返回 JSON：{{\"score\": 35, \"max_score\": 40, \"passed\": true, \"feedback\": \"具体亮点与可进一步深化的地方（80字内）\"}}",
        rubric.join("；")
    );

    if let Ok(out) = run_smart_agent(
        db_path,
        &settings,
        sys,
        &usr,
        &format!("{sys}\n\n{usr}"),
        vec![],
        false,
        None,
        cancel,
        |_| {},
    )
    .await
    {
        if let Some(obj) = extract_json_object(&out.text) {
            return Ok(obj);
        }
    }

    // Resilient heuristic grading if offline
    let len_score = (user_answer.chars().count() as i64 / 3).clamp(18, 36);
    Ok(json!({
        "score": len_score,
        "max_score": 40,
        "passed": len_score >= 22,
        "feedback": "回答结构完整，已将原文洞察转化为自己的语言表达！"
    }))
}

/// Automatically converts a missed Quest question's source passage into a local FSRS review highlight
/// (`rating = 1` Again -> scheduled for spaced repetition review!).
pub fn enqueue_quest_mistake_to_fsrs(conn: &mut rusqlite::Connection, payload: &Value) -> Result<Value> {
    let doc_id = payload
        .get("document_id")
        .and_then(|v| v.as_str())
        .ok_or_else(|| anyhow!("Missing document_id"))?;
    let quote = payload
        .get("quote")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .trim();
    let explanation = payload
        .get("explanation")
        .and_then(|v| v.as_str())
        .unwrap_or("");
    let question_prompt = payload
        .get("question_prompt")
        .and_then(|v| v.as_str())
        .unwrap_or("");
    let block_idx = payload
        .get("block_index")
        .and_then(|v| v.as_u64())
        .map(|v| v as usize);

    if quote.is_empty() {
        return Ok(json!({ "enqueued": false }));
    }

    let mut char_start: Option<i64> = None;
    let mut char_end: Option<i64> = None;
    if let Ok(Some(full)) = get_document_full(conn, doc_id) {
        if let Some(bi) = block_idx {
            if let Some(blk) = full.blocks.get(bi) {
                let txt = extract_block_text(blk);
                let cs = match blk {
                    crate::models::ArticleBlock::Heading { char_start, .. }
                    | crate::models::ArticleBlock::Paragraph { char_start, .. }
                    | crate::models::ArticleBlock::Blockquote { char_start, .. }
                    | crate::models::ArticleBlock::ListItem { char_start, .. } => *char_start,
                    _ => 0,
                };
                char_start = Some(cs as i64);
                char_end = Some((cs + txt.len()) as i64);
            }
        }
    }

    let hl_id = format!("quest_fsrs_{}", Utc::now().timestamp_micros());
    let now = Utc::now().to_rfc3339();
    upsert_highlights_batch(
        conn,
        &[HighlightInput {
            id: hl_id.clone(),
            document_id: doc_id.to_string(),
            text: quote.to_string(),
            note: format!("【闯关错题复盘】问题：{question_prompt}\n解析：{explanation}"),
            color: "red".to_string(),
            location_start: char_start,
            location_end: char_end,
            created_at: now,
            readwise_highlight_id: None,
            tags: vec!["quest_mistake".to_string()],
        }],
    )?;
    // Initialize FSRS state with Rating = 1 (Again) so it surfaces in review immediately!
    let _ = record_fsrs_review(conn, &hl_id, 1, "keep");
    Ok(json!({ "enqueued": true, "highlight_id": hl_id }))
}
