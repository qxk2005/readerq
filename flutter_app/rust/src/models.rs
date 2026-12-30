use serde::{Deserialize, Serialize};
use std::collections::HashMap;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct DocumentMeta {
    pub id: String,
    pub url: Option<String>,
    pub source_url: Option<String>,
    pub title: String,
    pub author: Option<String>,
    pub source: Option<String>,
    pub category: String,
    pub location: String,
    pub site_name: Option<String>,
    pub word_count: i64,
    pub reading_time: Option<String>,
    pub created_at: Option<String>,
    pub updated_at: Option<String>,
    pub published_date: Option<String>,
    pub summary: Option<String>,
    pub notes: Option<String>,
    pub image_url: Option<String>,
    pub parent_id: Option<String>,
    pub reading_progress: f64,
    pub last_activity_at: String,
    #[serde(default)]
    pub last_highlighted_at: String,
    pub highlights_count: i64,
    pub has_body: bool,
    pub has_blog: bool,
    pub has_subtitles: bool,
    pub tags: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct DocumentFull {
    pub meta: DocumentMeta,
    pub html_content: Option<String>,
    pub blog_markdown: Option<String>,
    pub plain_text: String,
    pub blocks: Vec<ArticleBlock>,
    pub blog_blocks: Vec<ArticleBlock>,
    pub highlights: Vec<Highlight>,
    #[serde(default)]
    pub is_cleaned: bool,
    #[serde(default)]
    pub has_clean_cache: bool,
    #[serde(default)]
    pub cleaned_removed_count: usize,
    #[serde(default)]
    pub has_noise_hint: bool,
    #[serde(default)]
    pub clean_inspected: bool,
    #[serde(default)]
    pub clean_summary_reason: Option<String>,
    #[serde(default)]
    pub clean_engine_used: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct CleanedBodySpec {
    #[serde(default)]
    pub remove_indices: Vec<usize>,
    #[serde(default = "default_true_bool")]
    pub active: bool,
    #[serde(default)]
    pub engine_used: String,
    #[serde(default)]
    pub summary_reason: String,
    #[serde(default)]
    pub raw_block_count: usize,
    #[serde(default)]
    pub updated_at: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum ArticleBlock {
    Heading {
        level: u8,
        text: String,
        char_start: usize,
        char_end: usize,
        spans: Vec<InlineSpan>,
    },
    Paragraph {
        text: String,
        char_start: usize,
        char_end: usize,
        spans: Vec<InlineSpan>,
    },
    Blockquote {
        text: String,
        char_start: usize,
        char_end: usize,
        spans: Vec<InlineSpan>,
    },
    ListItem {
        ordered: bool,
        index: usize,
        text: String,
        char_start: usize,
        char_end: usize,
        spans: Vec<InlineSpan>,
    },
    CodeBlock {
        language: Option<String>,
        code: String,
        char_start: usize,
        char_end: usize,
    },
    MathBlock {
        latex: String,
        char_start: usize,
        char_end: usize,
    },
    Image {
        src: String,
        alt: String,
        char_start: usize,
        char_end: usize,
    },
    Table {
        headers: Vec<String>,
        rows: Vec<Vec<String>>,
        char_start: usize,
        char_end: usize,
    },
    Divider,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct InlineSpan {
    pub text: String,
    pub bold: bool,
    pub italic: bool,
    pub code: bool,
    pub math: bool,
    pub link: Option<String>,
    pub char_start: usize,
    pub char_end: usize,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Highlight {
    pub id: String,
    pub document_id: String,
    pub text: String,
    pub note: String,
    pub color: String,
    pub location_start: Option<i64>,
    pub location_end: Option<i64>,
    pub created_at: String,
    pub updated_at: String,
    pub readwise_highlight_id: Option<String>,
    pub tags: Vec<String>,
    pub document_title: Option<String>,
    pub document_author: Option<String>,
    pub source_url: Option<String>,
    pub category: Option<String>,
    // FSRS v4.5 spaced repetition state
    pub fsrs_stability: f64,
    pub fsrs_difficulty: f64,
    pub fsrs_due_at: Option<String>,
    pub fsrs_reps: i64,
    pub fsrs_lapses: i64,
    pub fsrs_state: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TagStat {
    pub key: String,
    pub name: String,
    pub document_count: i64,
    pub highlight_count: i64,
    pub total_count: i64,
    pub last_used_at: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct LibraryStats {
    pub total_documents: i64,
    pub total_highlights: i64,
    pub total_tags: i64,
    pub cold_storage_bytes: i64,
    pub cached_bodies_count: i64,
    pub pending_outbox_count: i64,
    pub by_location: HashMap<String, i64>,
    pub by_category: HashMap<String, i64>,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct DocumentQuery {
    pub location: Option<String>,
    pub category: Option<String>,
    pub tag: Option<String>,
    pub search: Option<String>,
    pub prioritize_inbox: Option<bool>,
    pub only_with_highlights: Option<bool>,
    #[serde(default)]
    pub feed_filter: Option<String>,
    #[serde(default)]
    pub unread_only: Option<bool>,
    #[serde(default)]
    pub only_with_blog: Option<bool>,
    pub limit: Option<i64>,
    pub offset: Option<i64>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct CarPlayCatalogItem {
    pub id: String,
    pub title: String,
    pub author: String,
    pub site_name: String,
    pub location: String,
    pub reading_progress: f64,
    pub word_count: i64,
    pub reading_time: String,
    pub has_body: bool,
    pub has_blog: bool,
    pub image_url: String,
    pub source_url: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct CarPlayCatalogResponse {
    pub reading: Vec<CarPlayCatalogItem>,
    pub inbox: Vec<CarPlayCatalogItem>,
    pub ai_blog: Vec<CarPlayCatalogItem>,
    pub feeds: Vec<CarPlayCatalogItem>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct RssFeedSourceNode {
    pub feed_key: String,
    pub title: String,
    pub domain: String,
    pub group_key: String,
    pub total_count: i64,
    pub unread_count: i64,
    pub latest_activity_at: String,
    pub sample_image_url: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct RssFeedGroupNode {
    pub group_key: String,
    pub label: String,
    pub total_count: i64,
    pub unread_count: i64,
    pub source_count: usize,
    pub feeds: Vec<RssFeedSourceNode>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct RssDirectoryTree {
    pub total_articles: i64,
    pub total_unread: i64,
    pub total_sources: usize,
    pub has_more_cloud_history: bool,
    pub groups: Vec<RssFeedGroupNode>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SubtitleSegment {
    pub id: String,
    pub index: usize,
    pub start_sec: f64,
    pub end_sec: f64,
    pub en: String,
    pub zh: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ZenQuestionOption {
    pub id: String,
    pub label: String,
    pub subtitle: String,
    pub focus_tag: Option<String>,
    pub explore_mode: Option<String>,
    pub max_minutes: Option<i64>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ZenQuestion {
    pub id: String,
    pub title: String,
    pub options: Vec<ZenQuestionOption>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ZenCard {
    pub card_id: String,
    pub document_id: String,
    pub rarity: String,
    pub is_unread: bool,
    pub is_inbox: bool,
    pub is_completed: bool,
    pub match_percentage: i64,
    pub reason_title: String,
    pub detailed_reason: String,
    pub zen_summary: String,
    pub zen_bullets: Vec<String>,
    pub user_rating: Option<i64>,
    pub document: DocumentMeta,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ReviewDashboard {
    pub today_date: String,
    pub today_reviewed_count: i64,
    pub target_count: i64,
    pub streak_days: i64,
    pub best_streak: i64,
    pub total_highlights: i64,
    pub due_fsrs_count: i64,
    pub source: String, // "readwise_official" | "local_fsrs"
    pub cards: Vec<Highlight>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MigrationReport {
    pub source_path: String,
    pub migrated_documents: usize,
    pub migrated_highlights: usize,
    pub migrated_subtitles: usize,
    pub migrated_blogs: usize,
    pub cleaned_orphan_docs: usize,
    pub merged_v3_notes: usize,
    pub deduplicated_highlights: usize,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct OssConfig {
    pub region: String,
    pub bucket: String,
    pub access_key_id: String,
    pub access_key_secret: String,
    pub custom_domain: Option<String>,
    pub path_prefix: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct AppSettings {
    pub readwise_token: Option<String>,
    pub openai_api_key: Option<String>,
    pub openai_base_url: Option<String>,
    pub openai_model: Option<String>,
    pub oss_region: Option<String>,
    pub oss_bucket: Option<String>,
    pub oss_access_key_id: Option<String>,
    pub oss_access_key_secret: Option<String>,
    pub oss_custom_domain: Option<String>,
    pub oss_path_prefix: Option<String>,
    pub youtube_cookie: Option<String>,
    pub bilibili_cookie: Option<String>,
    pub theme: String, // "light" | "dark" | "sepia" | "zen"
    pub font_size: f64,
    pub line_height: f64,
    pub content_width: f64,
    pub font_family: String,
    pub doc_list_mode: String, // "full" | "slim"
    pub cold_cache_quota_mb: i64,
    pub desktop_mirror_all_bodies: bool,
    pub auto_add_readerq_tag: bool,
    pub daily_review_target: i64,
    pub tts_provider: String, // "edge" | "openai_tts" | "doubao_tts" | "zonos_local" | "system_offline"
    pub tts_voice: Option<String>,
    pub tts_speed: f64,
    #[serde(default = "default_true_bool")]
    pub tts_openai_reuse_ai_config: bool,
    #[serde(default)]
    pub tts_openai_base_url: Option<String>,
    #[serde(default)]
    pub tts_openai_api_key: Option<String>,
    #[serde(default = "default_tts_openai_model")]
    pub tts_openai_model: String,
    #[serde(default)]
    pub tts_doubao_app_id: Option<String>,
    #[serde(default)]
    pub tts_doubao_access_token: Option<String>,
    #[serde(default = "default_tts_doubao_resource_id")]
    pub tts_doubao_resource_id: String,
    #[serde(default = "default_tts_zonos_voice")]
    pub tts_zonos_voice: String,
    #[serde(default)]
    pub tts_zonos_mirror_url: Option<String>,
    #[serde(default)]
    pub tts_zonos_low_memory: bool,
    #[serde(default = "default_true_bool")]
    pub icloud_sync_enabled: bool,
    #[serde(default)]
    pub icloud_last_sync_at: Option<String>,
    #[serde(default)]
    pub icloud_last_device: Option<String>,
    #[serde(default)]
    pub icloud_applied_ms: i64,
    #[serde(default = "default_wallpaper_mode")]
    pub wallpaper_mode: String, // "daily" | "fixed" | "custom" | "off"
    #[serde(default = "default_wallpaper_id")]
    pub wallpaper_id: String,
    #[serde(default)]
    pub wallpaper_custom_path: Option<String>,
    #[serde(default = "default_glass_opacity")]
    pub wallpaper_glass_opacity: f64,
    #[serde(default = "default_reader_glass_opacity")]
    pub reader_glass_opacity: f64,
    #[serde(default = "default_folded_cols")]
    pub home_folded_columns: i64,
    #[serde(default = "default_unfolded_cols")]
    pub home_unfolded_columns: i64,
    #[serde(default = "default_true_bool")]
    pub offline_inbox: bool,
    #[serde(default)]
    pub offline_later: bool,
    #[serde(default)]
    pub offline_archive: bool,
    #[serde(default)]
    pub offline_feed: bool,
    #[serde(default = "default_true_bool")]
    pub haptics_enabled: bool,
    #[serde(default = "default_unfolded_reader_split_ratio")]
    pub unfolded_reader_split_ratio: f64,
    #[serde(default = "default_unfolded_rss_split_ratio")]
    pub unfolded_rss_split_ratio: f64,

    // Agentic ReaderQ & Codex / Readwise MCP / Multi-Modal Vision Settings
    #[serde(default = "default_agent_mode")]
    pub agent_mode: String, // "auto" | "codex_only" | "builtin_only"
    #[serde(default)]
    pub codex_cli_path: Option<String>,
    #[serde(default)]
    pub codex_model: Option<String>,
    #[serde(default)]
    pub desktop_gateway_enabled: bool,
    #[serde(default = "default_gateway_port")]
    pub desktop_gateway_port: i64,
    #[serde(default)]
    pub desktop_gateway_token: Option<String>,
    #[serde(default)]
    pub mobile_gateway_url: Option<String>,
    #[serde(default)]
    pub tailscale_gateway_url: Option<String>,
    #[serde(default = "default_true_bool")]
    pub oss_relay_enabled: bool,
    #[serde(default = "default_empty_json_array")]
    pub work_watch_dirs_json: String,
    #[serde(default = "default_true_bool")]
    pub work_scan_codex_history: bool,
    #[serde(default = "default_true_bool")]
    pub work_use_external_mcp: bool,
    #[serde(default = "default_work_refresh_hours")]
    pub work_refresh_interval_hours: i64,
    #[serde(default = "default_true_bool")]
    pub work_auto_reading_hints: bool,
    #[serde(default = "default_image_provider")]
    pub image_provider: String, // "auto" | "openai_image" | "gemini_imagen" | "doubao_seedream" | "codex_mcp" | "svg_vector_only"
    #[serde(default = "default_true_bool")]
    pub image_reuse_ai_config: bool,
    #[serde(default)]
    pub image_base_url: Option<String>,
    #[serde(default)]
    pub image_api_key: Option<String>,
    #[serde(default = "default_image_model")]
    pub image_model: String,
    #[serde(default)]
    pub agent_auto_visual: bool,
    #[serde(default = "default_true_bool")]
    pub auto_clean_article_noise: bool,
    /// Per-client local-only JSON array of pinned reader top-bar action IDs
    /// (e.g. `["view_reader","view_blog","tts"]`). `None` = use device-form default;
    /// `Some("[]")` = user explicitly unpinned all top-bar actions. Never cloud-synced.
    #[serde(default)]
    pub pinned_reader_actions: Option<String>,
    #[serde(default = "default_true_bool")]
    pub list_swipe_enabled: bool,
    #[serde(default)]
    pub list_swipe_actions: Option<String>,

    // Bark iPhone Push Notification Settings (server_url & device_key are secrets: E2EE vault & iCloud only!)
    #[serde(default)]
    pub bark_enabled: bool,
    #[serde(default)]
    pub bark_server_url: Option<String>,
    #[serde(default)]
    pub bark_device_key: Option<String>,
    #[serde(default = "default_bark_group")]
    pub bark_group: String,
    #[serde(default = "default_true_bool")]
    pub bark_is_archive: bool,
    #[serde(default = "default_true_bool")]
    pub bark_notify_blog_complete: bool,
    #[serde(default = "default_true_bool")]
    pub bark_notify_blog_error: bool,
    #[serde(default = "default_true_bool")]
    pub bark_notify_sync_error: bool,
    #[serde(default)]
    pub bark_notify_in_mobile_foreground: bool,
    #[serde(default = "default_bark_complete_level")]
    pub bark_complete_level: String,
    #[serde(default = "default_bark_complete_sound")]
    pub bark_complete_sound: String,
    #[serde(default = "default_bark_error_level")]
    pub bark_error_level: String,
    #[serde(default = "default_bark_error_sound")]
    pub bark_error_sound: String,
    #[serde(default)]
    pub bark_icon: Option<String>,
    #[serde(default)]
    pub bark_custom_url: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct AgentCitation {
    pub cite_id: String,
    pub document_id: String,
    pub document_title: String,
    pub source_type: String, // "reader" | "blog" | "highlight" | "subtitle" | "readwise_mcp"
    pub block_index: Option<usize>,
    pub highlight_id: Option<String>,
    pub timestamp_sec: Option<f64>,
    pub quote: String,
    pub verified: bool,
    #[serde(default)]
    pub char_start: Option<usize>,
    #[serde(default)]
    pub source_url: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct AgentToolStep {
    pub step_id: String,
    pub tool_name: String,
    pub label: String,
    pub status: String, // "running" | "done" | "error"
    #[serde(default)]
    pub detail: String,
    #[serde(default)]
    pub duration_ms: Option<i64>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct AgentMessage {
    pub id: String,
    pub session_id: String,
    pub role: String, // "user" | "assistant"
    pub content: String,
    #[serde(default)]
    pub citations: Vec<AgentCitation>,
    #[serde(default)]
    pub tool_steps: Vec<AgentToolStep>,
    #[serde(default)]
    pub generated_assets: Vec<GeneratedAsset>,
    #[serde(default)]
    pub engine_used: String, // "codex_cli" | "desktop_gateway" | "rust_builtin"
    pub created_at: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct AgentSession {
    pub id: String,
    pub bound_doc_id: Option<String>,
    pub bound_doc_title: Option<String>,
    pub title: String,
    pub pinned: bool,
    pub message_count: i64,
    pub created_at: String,
    pub updated_at: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct WorkTopic {
    pub id: String,
    pub title: String,
    pub description: String,
    #[serde(default)]
    pub keywords: Vec<String>,
    pub source_type: String, // "manual" | "auto_codex" | "git_notes" | "mcp"
    pub priority: i64,       // 1..=5
    pub status: String,      // "active" | "paused" | "archived"
    pub updated_at: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct BlockWorkAnnotation {
    pub block_index: usize,
    pub topic_id: String,
    pub topic_title: String,
    pub badge_label: String,
    pub insight: String,
    pub quote_snippet: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct DocWorkInsight {
    pub document_id: String,
    pub profile_hash: String,
    pub relevance_score: i64, // 0..=100
    #[serde(default)]
    pub matched_topics: Vec<String>,
    pub top_summary: String,
    pub actionable_takeaway: String,
    #[serde(default)]
    pub block_annotations: Vec<BlockWorkAnnotation>,
    pub updated_at: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct WorkRecommendationItem {
    pub document: DocumentMeta,
    pub matched_topic_id: String,
    pub matched_topic_title: String,
    pub score: i64,
    pub reason: String,
    #[serde(default)]
    pub is_external_candidate: bool,
    #[serde(default)]
    pub external_url: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct GeneratedAsset {
    pub id: String,
    pub document_id: Option<String>,
    pub highlight_id: Option<String>,
    pub asset_type: String, // "diagram" | "sketchnote" | "quote_card" | "cover" | "quest_art" | "quest_badge" | "chat_image"
    pub render_format: String, // "bitmap" | "svg"
    pub title: String,
    pub prompt: String,
    #[serde(default)]
    pub local_path: Option<String>,
    #[serde(default)]
    pub oss_url: Option<String>,
    #[serde(default)]
    pub svg_markup: Option<String>,
    pub created_at: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct QuestOption {
    pub id: String,
    pub label: String,
    #[serde(default)]
    pub feedback: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct QuestQuestion {
    pub id: String,
    pub kind: String, // "single_choice" | "trap_spotter" | "sequence_order" | "boss_feynman"
    pub prompt: String,
    #[serde(default)]
    pub options: Vec<QuestOption>,
    #[serde(default)]
    pub correct_option_id: Option<String>,
    #[serde(default)]
    pub correct_order: Vec<String>,
    #[serde(default)]
    pub rubric_points: Vec<String>,
    pub explanation: String,
    #[serde(default)]
    pub source_block_index: Option<usize>,
    #[serde(default)]
    pub source_quote: String,
    #[serde(default)]
    pub related_topic_title: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct QuestStage {
    pub stage_index: usize,
    pub title: String,
    pub subtitle: String,
    pub stage_type: String, // "icebreaker" | "logic_puzzle" | "boss_work_apply"
    pub questions: Vec<QuestQuestion>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ArticleQuest {
    pub id: String,
    pub document_id: String,
    pub mode: String, // "native_rpg" | "codex_html5"
    pub title: String,
    pub lore_intro: String,
    #[serde(default)]
    pub stages: Vec<QuestStage>,
    #[serde(default)]
    pub sandbox_html: Option<String>,
    #[serde(default)]
    pub sandbox_oss_url: Option<String>,
    #[serde(default)]
    pub cover_image_url: Option<String>,
    #[serde(default)]
    pub badge_image_url: Option<String>,
    pub best_score: i64,
    pub max_score: i64,
    #[serde(default)]
    pub rarity_unlocked: Option<String>, // "SSR" | "SR" | "R"
    #[serde(default)]
    pub completed_at: Option<String>,
    pub updated_at: String,
}

fn default_agent_mode() -> String {
    "auto".to_string()
}

fn default_gateway_port() -> i64 {
    17890
}

fn default_empty_json_array() -> String {
    "[]".to_string()
}

fn default_work_refresh_hours() -> i64 {
    6
}

fn default_image_provider() -> String {
    "auto".to_string()
}

fn default_image_model() -> String {
    "gpt-image-1".to_string()
}

fn default_true_bool() -> bool {
    true
}

fn default_tts_openai_model() -> String {
    "gpt-4o-mini-tts".to_string()
}

fn default_tts_doubao_resource_id() -> String {
    "seed-tts-2.0".to_string()
}

fn default_tts_zonos_voice() -> String {
    "Meilin_zh-energetic_F_1".to_string()
}

fn default_unfolded_reader_split_ratio() -> f64 {
    0.36
}

fn default_unfolded_rss_split_ratio() -> f64 {
    0.34
}

fn default_wallpaper_mode() -> String {
    "daily".to_string()
}

fn default_wallpaper_id() -> String {
    "vermeer_pearl".to_string()
}

fn default_glass_opacity() -> f64 {
    0.82
}

fn default_reader_glass_opacity() -> f64 {
    0.85
}

fn default_folded_cols() -> i64 {
    2
}

fn default_unfolded_cols() -> i64 {
    3
}

fn default_bark_group() -> String {
    "ReaderQ".to_string()
}

fn default_bark_complete_level() -> String {
    "active".to_string()
}

fn default_bark_complete_sound() -> String {
    "minuet".to_string()
}

fn default_bark_error_level() -> String {
    "timeSensitive".to_string()
}

fn default_bark_error_sound() -> String {
    "alarm".to_string()
}
