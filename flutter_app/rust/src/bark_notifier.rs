//! Bark iPhone push notification engine for ReaderQ (cross-platform Rust Core).
//!
//! Reference: https://bark.day.app/#/params
//!
//! Design goals:
//! - Compatible with both Cloudflare Worker private-path URLs (with optional `device_key`)
//!   and direct full Bark push endpoints.
//! - Proxy-first with automatic direct (`no_proxy`) fallback and 10s timeout.
//! - Zero secret leakage: all logged/returned URLs pass through `mask_bark_url`.
//! - Smart multi-device anti-spam: desktop always notifies, mobile defaults to background-only,
//!   and sync errors are deduplicated with a 15-minute cooldown window per normalized signature.

use anyhow::{anyhow, Result};
use once_cell::sync::Lazy;
use reqwest::Client;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Mutex;
use std::time::{Duration, SystemTime, UNIX_EPOCH};
use url::Url;

use crate::db::{get_settings, open_db};
use crate::models::AppSettings;

pub const BARK_LEVEL_CHOICES: &[&str] = &["active", "timeSensitive", "passive", "critical"];

pub const BARK_SOUND_CHOICES: &[&str] = &[
    "",
    "minuet",
    "anticipate",
    "alarm",
    "bell",
    "birdsong",
    "calypso",
    "chime",
    "electronic",
    "glass",
    "gotosleep",
    "healthnotification",
    "horn",
    "ladder",
    "mailsent",
    "multiwayinvitation",
    "newmail",
    "newsflash",
    "noir",
    "paymentsuccess",
    "shake",
    "sherwoodforest",
    "silence",
    "spell",
    "suspense",
    "telegraph",
    "tiptoes",
    "typewriters",
    "update",
];

pub const SYNC_ERROR_COOLDOWN_SECS: u64 = 900; // 15 minutes
const BARK_HTTP_TIMEOUT_SECS: u64 = 10;

// ============================================================================
// Runtime Client State (Platform / Device Label / Foreground-Background Gate)
// ============================================================================

#[derive(Debug, Clone)]
struct ClientRuntimeInfo {
    platform: String,
    device_name: String,
}

impl Default for ClientRuntimeInfo {
    fn default() -> Self {
        Self {
            platform: normalize_platform(std::env::consts::OS),
            device_name: String::new(),
        }
    }
}

static APP_IS_FOREGROUND: AtomicBool = AtomicBool::new(true);
static CLIENT_RUNTIME: Lazy<Mutex<ClientRuntimeInfo>> =
    Lazy::new(|| Mutex::new(ClientRuntimeInfo::default()));
static SYNC_ERROR_COOLDOWN_MAP: Lazy<Mutex<HashMap<String, u64>>> =
    Lazy::new(|| Mutex::new(HashMap::new()));

pub fn normalize_platform(raw: &str) -> String {
    match raw.trim().to_ascii_lowercase().as_str() {
        "macos" | "darwin" => "macos".to_string(),
        "windows" | "win32" => "windows".to_string(),
        "ios" | "iphone" | "ipad" => "ios".to_string(),
        "android" => "android".to_string(),
        "linux" => "linux".to_string(),
        other if !other.is_empty() => other.to_string(),
        _ => "unknown".to_string(),
    }
}

pub fn is_mobile_platform(platform: &str) -> bool {
    matches!(platform.trim().to_ascii_lowercase().as_str(), "ios" | "android")
}

pub fn set_client_runtime_state(
    is_foreground: Option<bool>,
    platform: Option<&str>,
    device_name: Option<&str>,
) {
    if let Some(fg) = is_foreground {
        APP_IS_FOREGROUND.store(fg, Ordering::Relaxed);
    }
    if let Ok(mut info) = CLIENT_RUNTIME.lock() {
        if let Some(p) = platform {
            let norm = normalize_platform(p);
            if !norm.is_empty() {
                info.platform = norm;
            }
        }
        if let Some(d) = device_name {
            let trimmed = d.trim();
            if !trimmed.is_empty() {
                info.device_name = truncate_chars(trimmed, 48);
            }
        }
    }
}

pub fn current_runtime_snapshot() -> (String, String, bool) {
    let fg = APP_IS_FOREGROUND.load(Ordering::Relaxed);
    let info = CLIENT_RUNTIME
        .lock()
        .map(|g| g.clone())
        .unwrap_or_default();
    let label = format_device_label(&info.platform, &info.device_name);
    (info.platform, label, fg)
}

pub fn format_device_label(platform: &str, device_name: &str) -> String {
    let clean_name = device_name.trim();
    let (emoji, fallback) = match normalize_platform(platform).as_str() {
        "macos" => ("💻", "Mac"),
        "windows" => ("🖥️", "Windows"),
        "linux" => ("🐧", "Linux"),
        "ios" => ("📱", "iPhone"),
        "android" => ("📱", "Android"),
        _ => ("📡", "ReaderQ"),
    };
    if clean_name.is_empty() {
        format!("{emoji} {fallback}")
    } else {
        format!("{emoji} {clean_name}")
    }
}

// ============================================================================
// Configuration Snapshot & Pure Helpers
// ============================================================================

#[derive(Debug, Clone)]
pub struct BarkConfig {
    pub enabled: bool,
    pub server_url: String,
    pub device_key: String,
    pub group: String,
    pub is_archive: bool,
    pub notify_blog_complete: bool,
    pub notify_blog_error: bool,
    pub notify_sync_error: bool,
    pub notify_in_mobile_foreground: bool,
    pub complete_level: String,
    pub complete_sound: String,
    pub error_level: String,
    pub error_sound: String,
    pub icon: String,
    pub custom_url: String,
}

impl BarkConfig {
    pub fn from_settings(s: &AppSettings) -> Self {
        let group = s.bark_group.trim();
        Self {
            enabled: s.bark_enabled,
            server_url: s
                .bark_server_url
                .as_deref()
                .unwrap_or("")
                .trim()
                .to_string(),
            device_key: s
                .bark_device_key
                .as_deref()
                .unwrap_or("")
                .trim()
                .to_string(),
            group: if group.is_empty() {
                "ReaderQ".to_string()
            } else {
                group.to_string()
            },
            is_archive: s.bark_is_archive,
            notify_blog_complete: s.bark_notify_blog_complete,
            notify_blog_error: s.bark_notify_blog_error,
            notify_sync_error: s.bark_notify_sync_error,
            notify_in_mobile_foreground: s.bark_notify_in_mobile_foreground,
            complete_level: normalize_level(&s.bark_complete_level, "active"),
            complete_sound: s.bark_complete_sound.trim().to_string(),
            error_level: normalize_level(&s.bark_error_level, "timeSensitive"),
            error_sound: s.bark_error_sound.trim().to_string(),
            icon: s.bark_icon.as_deref().unwrap_or("").trim().to_string(),
            custom_url: s
                .bark_custom_url
                .as_deref()
                .unwrap_or("")
                .trim()
                .to_string(),
        }
    }
}

#[derive(Debug, Clone)]
pub struct BarkPayloadInput {
    pub title: String,
    pub body: String,
    pub subtitle: String,
    pub group: String,
    pub level: String,
    pub sound: String,
    pub is_archive: bool,
    pub icon: String,
    pub url: String,
    pub copy_text: String,
    pub device_key: String,
}

#[derive(Debug, Clone)]
pub struct BarkPushRequest {
    pub title: String,
    pub body: String,
    pub subtitle: String,
    pub level: String,
    pub sound: String,
    pub auto_url: String,
    pub copy_text: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct BarkSendResult {
    pub ok: bool,
    pub status_code: u16,
    pub message: String,
    pub via: String,
    pub endpoint_masked: String,
}

fn normalize_level(raw: &str, fallback: &str) -> String {
    let trimmed = raw.trim();
    if BARK_LEVEL_CHOICES.contains(&trimmed) {
        trimmed.to_string()
    } else {
        fallback.to_string()
    }
}

pub fn is_masked_secret(val: &str) -> bool {
    let trimmed = val.trim();
    if trimmed.is_empty() {
        return false;
    }
    trimmed.contains('•')
        || trimmed.contains('\u{2022}')
        || trimmed.chars().all(|c| c == '*' || c == '•' || c.is_whitespace())
}

/// Safely truncate by Unicode scalar count (`char`), never byte index.
pub fn truncate_chars(text: &str, max_chars: usize) -> String {
    let trimmed = text.trim();
    if max_chars == 0 {
        return String::new();
    }
    let count = trimmed.chars().count();
    if count <= max_chars {
        return trimmed.to_string();
    }
    let prefix: String = trimmed.chars().take(max_chars.saturating_sub(1)).collect();
    format!("{}…", prefix.trim_end())
}

/// Mask sensitive path segments (Worker private path prefix and/or device key) in a Bark URL.
pub fn mask_bark_url(raw: &str) -> String {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return String::new();
    }
    let parsed = match Url::parse(trimmed) {
        Ok(u) => u,
        Err(_) => return "***REDACTED***".to_string(),
    };
    let scheme = parsed.scheme();
    let host = match parsed.host_str() {
        Some(h) => h,
        None => return "***REDACTED***".to_string(),
    };
    let port_part = parsed.port().map(|p| format!(":{p}")).unwrap_or_default();

    let segments: Vec<&str> = parsed
        .path_segments()
        .map(|it| it.filter(|s| !s.is_empty()).collect())
        .unwrap_or_default();

    if segments.is_empty() {
        return format!("{scheme}://{host}{port_part}");
    }

    let reserved = ["push", "ping", "healthz", "info"];
    let mut masked_segments = Vec::with_capacity(segments.len());
    for (idx, seg) in segments.iter().enumerate() {
        let is_last = idx + 1 == segments.len();
        let lower = seg.to_ascii_lowercase();
        let char_count = seg.chars().count();
        if reserved.contains(&lower.as_str()) {
            masked_segments.push((*seg).to_string());
        } else if char_count >= 8 {
            let head: String = seg.chars().take(4).collect();
            let tail: String = seg
                .chars()
                .rev()
                .take(4)
                .collect::<Vec<_>>()
                .into_iter()
                .rev()
                .collect();
            masked_segments.push(format!("{head}***{tail}"));
        } else if is_last && char_count >= 3 {
            let first = seg.chars().next().unwrap_or('*');
            let last = seg.chars().last().unwrap_or('*');
            masked_segments.push(format!("{first}***{last}"));
        } else if is_last {
            masked_segments.push("***".to_string());
        } else {
            masked_segments.push((*seg).to_string());
        }
    }

    format!("{scheme}://{host}{port_part}/{}", masked_segments.join("/"))
}

pub fn format_duration_zh(elapsed_secs: f64) -> String {
    if !elapsed_secs.is_finite() || elapsed_secs < 0.0 {
        return String::new();
    }
    let total = elapsed_secs.round() as u64;
    let hours = total / 3600;
    let rem = total % 3600;
    let minutes = rem / 60;
    let secs = rem % 60;
    if hours > 0 {
        format!("{hours}小时{minutes:02}分")
    } else if minutes > 0 {
        format!("{minutes}分{secs:02}秒")
    } else {
        format!("{secs}秒")
    }
}

pub fn resolve_bark_endpoint(server_url: &str, device_key: &str) -> Result<String> {
    let base = server_url.trim().trim_end_matches('/');
    if base.is_empty() {
        return Err(anyhow!("未配置 Bark 服务器地址 (bark_server_url)"));
    }
    if !(base.starts_with("http://") || base.starts_with("https://")) {
        return Err(anyhow!("Bark 服务器地址必须以 http:// 或 https:// 开头"));
    }
    let key = device_key.trim();
    if !key.is_empty() && !base.to_ascii_lowercase().ends_with("/push") {
        Ok(format!("{base}/push"))
    } else {
        Ok(base.to_string())
    }
}

pub fn build_bark_payload(input: &BarkPayloadInput) -> Value {
    let clean_level = normalize_level(&input.level, "active");
    let title = if input.title.trim().is_empty() {
        "ReaderQ".to_string()
    } else {
        truncate_chars(&input.title, 120)
    };
    let body = if input.body.trim().is_empty() {
        "任务状态已更新".to_string()
    } else {
        truncate_chars(&input.body, 1000)
    };

    let mut map = serde_json::Map::new();
    map.insert("title".to_string(), json!(title));
    map.insert("body".to_string(), json!(body));
    map.insert("level".to_string(), json!(clean_level));
    map.insert(
        "isArchive".to_string(),
        json!(if input.is_archive { "1" } else { "0" }),
    );

    let subtitle = truncate_chars(&input.subtitle, 120);
    if !subtitle.is_empty() {
        map.insert("subtitle".to_string(), json!(subtitle));
    }
    let group = input.group.trim();
    if !group.is_empty() {
        map.insert("group".to_string(), json!(group));
    }
    let sound = input.sound.trim();
    if !sound.is_empty() {
        map.insert("sound".to_string(), json!(sound));
    }
    let icon = input.icon.trim();
    if !icon.is_empty() {
        map.insert("icon".to_string(), json!(icon));
    }
    let url = input.url.trim();
    if !url.is_empty() {
        map.insert("url".to_string(), json!(url));
    }
    let copy = truncate_chars(&input.copy_text, 1000);
    if !copy.is_empty() {
        map.insert("copy".to_string(), json!(copy));
    }
    let key = input.device_key.trim();
    if !key.is_empty() {
        map.insert("device_key".to_string(), json!(key));
    }
    if clean_level == "critical" {
        map.insert("volume".to_string(), json!(5));
    }

    Value::Object(map)
}

pub fn parse_bark_response(status_code: u16, body_text: &str) -> (bool, String) {
    let ok_http = (200..300).contains(&status_code);
    if let Ok(val) = serde_json::from_str::<Value>(body_text) {
        if let Some(obj) = val.as_object() {
            let api_msg = obj
                .get("message")
                .and_then(|v| v.as_str())
                .map(|s| s.trim())
                .filter(|s| !s.is_empty())
                .map(|s| s.to_string());
            if let Some(code) = obj.get("code").and_then(|v| v.as_i64()) {
                if code != 200 {
                    return (
                        false,
                        api_msg.unwrap_or_else(|| format!("Bark 返回错误 code={code}")),
                    );
                }
            }
            if let Some(m) = api_msg {
                return (ok_http, m);
            }
            if ok_http {
                return (true, "success".to_string());
            }
        }
    }
    if ok_http {
        (true, "success".to_string())
    } else {
        let snippet = truncate_chars(body_text, 160);
        if snippet.is_empty() {
            (false, format!("HTTP {status_code}"))
        } else {
            (false, format!("HTTP {status_code}: {snippet}"))
        }
    }
}

pub fn is_cancelled_error(err_msg: &str) -> bool {
    let lower = err_msg.to_ascii_lowercase();
    err_msg.contains("取消") || lower.contains("cancel") || lower.contains("aborted")
}

pub fn should_dispatch_for_runtime(cfg: &BarkConfig, is_mobile: bool, is_foreground: bool) -> bool {
    if !cfg.enabled || cfg.server_url.trim().is_empty() {
        return false;
    }
    if is_mobile && is_foreground && !cfg.notify_in_mobile_foreground {
        return false;
    }
    true
}

fn unix_now_secs() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0)
}

/// Normalize a sync error string into a stable cooldown bucket key.
/// Replaces runs of 3+ digits (timestamps, request IDs, ports/ephemeral counts) with `#`
/// while preserving 3-digit HTTP status codes when preceded by `http` or `status`.
pub fn normalize_error_signature(category: &str, err_msg: &str) -> String {
    let cat = category.trim().to_ascii_lowercase();
    let compact: String = err_msg
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
        .to_ascii_lowercase();
    let truncated = truncate_chars(&compact, 96);

    let mut normalized = String::with_capacity(truncated.len());
    let chars: Vec<char> = truncated.chars().collect();
    let mut i = 0;
    while i < chars.len() {
        if chars[i].is_ascii_digit() {
            let start = i;
            while i < chars.len() && chars[i].is_ascii_digit() {
                i += 1;
            }
            let len = i - start;
            if len >= 4 {
                normalized.push('#');
            } else {
                for ch in &chars[start..i] {
                    normalized.push(*ch);
                }
            }
        } else {
            normalized.push(chars[i]);
            i += 1;
        }
    }

    format!("{cat}::{normalized}")
}

/// Returns `true` if this sync error should be suppressed because the same
/// normalized signature was already pushed within `SYNC_ERROR_COOLDOWN_SECS`.
pub fn should_suppress_sync_error(category: &str, err_msg: &str, now_secs: u64) -> bool {
    let sig = normalize_error_signature(category, err_msg);
    let mut map = match SYNC_ERROR_COOLDOWN_MAP.lock() {
        Ok(m) => m,
        Err(_) => return false,
    };
    if let Some(&last_ts) = map.get(&sig) {
        if now_secs.saturating_sub(last_ts) < SYNC_ERROR_COOLDOWN_SECS {
            return true;
        }
    }
    map.insert(sig, now_secs);
    // Prune stale entries opportunistically
    if map.len() > 64 {
        map.retain(|_, ts| now_secs.saturating_sub(*ts) < SYNC_ERROR_COOLDOWN_SECS * 2);
    }
    false
}

/// Clears cooldown entries for the given sync category after a successful sync.
pub fn record_sync_recovery(category: &str) {
    let prefix = format!("{}::", category.trim().to_ascii_lowercase());
    if let Ok(mut map) = SYNC_ERROR_COOLDOWN_MAP.lock() {
        map.retain(|k, _| !k.starts_with(&prefix));
    }
}

fn encode_path_segment(raw: &str) -> String {
    url::form_urlencoded::byte_serialize(raw.as_bytes())
        .collect::<String>()
        .replace('+', "%20")
}

// ============================================================================
// Network Sender (Proxy-first with automatic direct fallback)
// ============================================================================

async fn post_bark_once(
    client: &Client,
    endpoint: &str,
    payload: &Value,
    via: &str,
    masked: &str,
) -> Result<BarkSendResult, (u16, String)> {
    let resp = client
        .post(endpoint)
        .header("Content-Type", "application/json; charset=utf-8")
        .json(payload)
        .send()
        .await
        .map_err(|e| (0u16, format!("{e}")))?;

    let status = resp.status().as_u16();
    let body = resp.text().await.unwrap_or_default();
    let (ok, msg) = parse_bark_response(status, &body);
    if ok {
        Ok(BarkSendResult {
            ok: true,
            status_code: status,
            message: msg,
            via: via.to_string(),
            endpoint_masked: masked.to_string(),
        })
    } else {
        Err((status, msg))
    }
}

fn has_env_proxy() -> bool {
    for k in ["https_proxy", "http_proxy", "HTTPS_PROXY", "HTTP_PROXY", "all_proxy", "ALL_PROXY"] {
        if let Ok(v) = std::env::var(k) {
            if !v.trim().is_empty() {
                return true;
            }
        }
    }
    false
}

pub async fn send_bark_notification(cfg: &BarkConfig, req: &BarkPushRequest) -> BarkSendResult {
    let endpoint = match resolve_bark_endpoint(&cfg.server_url, &cfg.device_key) {
        Ok(ep) => ep,
        Err(e) => {
            return BarkSendResult {
                ok: false,
                status_code: 0,
                message: e.to_string(),
                via: String::new(),
                endpoint_masked: mask_bark_url(&cfg.server_url),
            };
        }
    };
    let masked = mask_bark_url(&endpoint);

    let eff_url = if !cfg.custom_url.trim().is_empty() {
        cfg.custom_url.trim().to_string()
    } else {
        req.auto_url.trim().to_string()
    };

    let payload = build_bark_payload(&BarkPayloadInput {
        title: req.title.clone(),
        body: req.body.clone(),
        subtitle: req.subtitle.clone(),
        group: cfg.group.clone(),
        level: req.level.clone(),
        sound: req.sound.clone(),
        is_archive: cfg.is_archive,
        icon: cfg.icon.clone(),
        url: eff_url,
        copy_text: req.copy_text.clone(),
        device_key: cfg.device_key.clone(),
    });

    let timeout = Duration::from_secs(BARK_HTTP_TIMEOUT_SECS);
    let mut proxy_err: Option<String> = None;
    let mut last_status: u16 = 0;

    // 1. Default reqwest client (honors HTTP(S)_PROXY / ALL_PROXY / system proxy settings)
    if let Ok(proxy_client) = Client::builder()
        .timeout(timeout)
        .connect_timeout(Duration::from_secs(8))
        .user_agent("ReaderQ/2.0 (Bark Notifier)")
        .build()
    {
        let via_label = if has_env_proxy() { "proxy" } else { "direct" };
        match post_bark_once(&proxy_client, &endpoint, &payload, via_label, &masked).await {
            Ok(res) => return res,
            Err((status, err_msg)) => {
                last_status = status;
                proxy_err = Some(err_msg.clone());
                if !has_env_proxy() {
                    // Already tried direct without env proxy; still allow one explicit no_proxy fallback
                    // in case OS-level proxy rules interfered.
                    eprintln!("[Bark] 推送返回异常 ({masked}: {err_msg})，正在尝试直连回退重试...");
                } else {
                    eprintln!("[Bark] 代理推送返回异常 ({masked}: {err_msg})，正在自动回退直连重试...");
                }
            }
        }
    }

    // 2. Explicit direct (`no_proxy`) fallback
    let direct_client = match Client::builder()
        .no_proxy()
        .timeout(timeout)
        .connect_timeout(Duration::from_secs(8))
        .user_agent("ReaderQ/2.0 (Bark Notifier)")
        .build()
    {
        Ok(c) => c,
        Err(e) => {
            return BarkSendResult {
                ok: false,
                status_code: last_status,
                message: e.to_string(),
                via: "direct".to_string(),
                endpoint_masked: masked,
            };
        }
    };

    match post_bark_once(&direct_client, &endpoint, &payload, "direct", &masked).await {
        Ok(res) => res,
        Err((status, direct_err)) => {
            let final_status = if status != 0 { status } else { last_status };
            let combined = match proxy_err {
                Some(pe) if pe != direct_err => {
                    format!("代理/首次失败（{pe}）；直连回退失败（{direct_err}）")
                }
                _ => direct_err,
            };
            BarkSendResult {
                ok: false,
                status_code: final_status,
                message: combined,
                via: "direct".to_string(),
                endpoint_masked: masked,
            }
        }
    }
}

// ============================================================================
// High-Level ReaderQ Event Triggers (Fire-and-Forget Async)
// ============================================================================

fn load_bark_config(db_path: &Path) -> Option<BarkConfig> {
    let conn = open_db(db_path).ok()?;
    let settings = get_settings(&conn).ok()?;
    Some(BarkConfig::from_settings(&settings))
}

pub fn spawn_ai_blog_complete(
    db_path: PathBuf,
    doc_id: String,
    doc_title: String,
    char_count: usize,
    elapsed_secs: f64,
    oss_synced: bool,
) {
    let (platform, device_label, is_foreground) = current_runtime_snapshot();
    let is_mobile = is_mobile_platform(&platform);

    tokio::spawn(async move {
        let Some(cfg) = load_bark_config(&db_path) else {
            return;
        };
        if !cfg.notify_blog_complete || !should_dispatch_for_runtime(&cfg, is_mobile, is_foreground)
        {
            return;
        }

        let clean_title = truncate_chars(&doc_title, 120);
        let mut lines = Vec::new();
        if !clean_title.is_empty() {
            lines.push(format!("📄 文章：{clean_title}"));
        }
        lines.push(format!("📝 篇幅：{char_count} 字"));
        let dur = format_duration_zh(elapsed_secs);
        if !dur.is_empty() {
            lines.push(format!("⏱️ 耗时：{dur}"));
        }
        lines.push(if oss_synced {
            "☁️ 同步：已同步至阿里云 OSS".to_string()
        } else {
            "💾 同步：已保存至本地阅读库".to_string()
        });
        lines.push(format!("🖥️ 来源：{device_label}"));

        let auto_url = format!("readerq://read/{}?view=blog", encode_path_segment(&doc_id));
        let res = send_bark_notification(
            &cfg,
            &BarkPushRequest {
                title: "✅ AI 博客生成完成".to_string(),
                subtitle: clean_title,
                body: lines.join("\n"),
                level: cfg.complete_level.clone(),
                sound: cfg.complete_sound.clone(),
                auto_url,
                copy_text: String::new(),
            },
        )
        .await;
        if !res.ok {
            eprintln!(
                "[Bark] AI 博客完成推送未成功 ({}): {}",
                res.endpoint_masked, res.message
            );
        }
    });
}

pub fn spawn_ai_blog_error(
    db_path: PathBuf,
    doc_id: String,
    doc_title: String,
    error_msg: String,
    elapsed_secs: f64,
) {
    if is_cancelled_error(&error_msg) {
        return;
    }
    let (platform, device_label, is_foreground) = current_runtime_snapshot();
    let is_mobile = is_mobile_platform(&platform);

    tokio::spawn(async move {
        let Some(cfg) = load_bark_config(&db_path) else {
            return;
        };
        if !cfg.notify_blog_error || !should_dispatch_for_runtime(&cfg, is_mobile, is_foreground) {
            return;
        }

        let clean_title = truncate_chars(&doc_title, 120);
        let clean_err = truncate_chars(
            if error_msg.trim().is_empty() {
                "AI 博客生成异常（未捕获具体错误文本）"
            } else {
                &error_msg
            },
            450,
        );

        let mut lines = Vec::new();
        if !clean_title.is_empty() {
            lines.push(format!("📄 文章：{clean_title}"));
        }
        lines.push(format!("⚠️ 错误：{clean_err}"));
        let dur = format_duration_zh(elapsed_secs);
        if !dur.is_empty() {
            lines.push(format!("⏱️ 耗时：{dur}"));
        }
        lines.push(format!("🖥️ 来源：{device_label}"));

        let mut copy_lines = vec!["❌ AI 博客生成异常".to_string()];
        if !clean_title.is_empty() {
            copy_lines.push(format!("文章：{clean_title}"));
        }
        copy_lines.push(format!("错误详情：{clean_err}"));
        copy_lines.push(format!("来源：{device_label}"));

        let auto_url = format!("readerq://read/{}", encode_path_segment(&doc_id));
        let res = send_bark_notification(
            &cfg,
            &BarkPushRequest {
                title: "❌ AI 博客生成异常".to_string(),
                subtitle: clean_title,
                body: lines.join("\n"),
                level: cfg.error_level.clone(),
                sound: cfg.error_sound.clone(),
                auto_url,
                copy_text: copy_lines.join("\n"),
            },
        )
        .await;
        if !res.ok {
            eprintln!(
                "[Bark] AI 博客异常推送未成功 ({}): {}",
                res.endpoint_masked, res.message
            );
        }
    });
}

pub fn spawn_sync_error(
    db_path: PathBuf,
    sync_label: String,
    sync_category: String,
    error_msg: String,
    elapsed_secs: f64,
) {
    if is_cancelled_error(&error_msg) {
        return;
    }
    let (platform, device_label, is_foreground) = current_runtime_snapshot();
    let is_mobile = is_mobile_platform(&platform);

    tokio::spawn(async move {
        let Some(cfg) = load_bark_config(&db_path) else {
            return;
        };
        if !cfg.notify_sync_error || !should_dispatch_for_runtime(&cfg, is_mobile, is_foreground) {
            return;
        }
        if should_suppress_sync_error(&sync_category, &error_msg, unix_now_secs()) {
            return;
        }

        let clean_label = truncate_chars(
            if sync_label.trim().is_empty() {
                "后台同步"
            } else {
                &sync_label
            },
            60,
        );
        let clean_err = truncate_chars(
            if error_msg.trim().is_empty() {
                "同步执行异常（未捕获具体错误文本）"
            } else {
                &error_msg
            },
            450,
        );

        let mut lines = vec![
            format!("📍 任务：{clean_label}"),
            format!("⚠️ 错误：{clean_err}"),
        ];
        let dur = format_duration_zh(elapsed_secs);
        if !dur.is_empty() {
            lines.push(format!("⏱️ 耗时：{dur}"));
        }
        lines.push(format!("🖥️ 来源：{device_label}"));
        lines.push("🔕 同类错误 15 分钟内自动冷却去重".to_string());

        let copy_lines = vec![
            format!("❌ {clean_label}异常"),
            format!("错误详情：{clean_err}"),
            format!("来源：{device_label}"),
        ];

        let res = send_bark_notification(
            &cfg,
            &BarkPushRequest {
                title: format!("❌ {clean_label}异常"),
                subtitle: clean_label,
                body: lines.join("\n"),
                level: cfg.error_level.clone(),
                sound: cfg.error_sound.clone(),
                auto_url: "readerq://tab/settings".to_string(),
                copy_text: copy_lines.join("\n"),
            },
        )
        .await;
        if !res.ok {
            eprintln!(
                "[Bark] 同步异常推送未成功 ({}): {}",
                res.endpoint_masked, res.message
            );
        }
    });
}

/// Send an immediate test push merging DB settings with optional form overrides.
/// Masked secret values (containing `•`) fall back to the DB value.
pub async fn test_bark_notification(db_path: &Path, override_payload: &Value) -> Result<Value> {
    let base_settings = {
        let conn = open_db(db_path)?;
        get_settings(&conn)?
    };
    let mut cfg = BarkConfig::from_settings(&base_settings);

    if let Some(obj) = override_payload.as_object() {
        if let Some(v) = obj.get("bark_server_url").and_then(|v| v.as_str()) {
            if !is_masked_secret(v) {
                cfg.server_url = v.trim().to_string();
            }
        }
        if let Some(v) = obj.get("bark_device_key").and_then(|v| v.as_str()) {
            if !is_masked_secret(v) {
                cfg.device_key = v.trim().to_string();
            }
        }
        if let Some(v) = obj.get("bark_group").and_then(|v| v.as_str()) {
            let trimmed = v.trim();
            if !trimmed.is_empty() {
                cfg.group = trimmed.to_string();
            }
        }
        if let Some(v) = obj.get("bark_is_archive").and_then(|v| v.as_bool()) {
            cfg.is_archive = v;
        }
        if let Some(v) = obj.get("bark_complete_level").and_then(|v| v.as_str()) {
            cfg.complete_level = normalize_level(v, "active");
        }
        if let Some(v) = obj.get("bark_complete_sound").and_then(|v| v.as_str()) {
            cfg.complete_sound = v.trim().to_string();
        }
        if let Some(v) = obj.get("bark_icon").and_then(|v| v.as_str()) {
            cfg.icon = v.trim().to_string();
        }
        if let Some(v) = obj.get("bark_custom_url").and_then(|v| v.as_str()) {
            cfg.custom_url = v.trim().to_string();
        }
    }

    let (_, device_label, _) = current_runtime_snapshot();
    let res = send_bark_notification(
        &cfg,
        &BarkPushRequest {
            title: "🔔 ReaderQ 推送测试".to_string(),
            subtitle: "Bark 多端通知通道连通".to_string(),
            body: format!(
                "🎉 这是一条来自 ReaderQ 的测试通知。\n🖥️ 来源：{device_label}\n📌 点击可返回 ReaderQ 应用。"
            ),
            level: cfg.complete_level.clone(),
            sound: cfg.complete_sound.clone(),
            auto_url: "readerq://home".to_string(),
            copy_text: String::new(),
        },
    )
    .await;

    Ok(serde_json::to_value(res)?)
}

#[cfg(test)]
mod tests {
    use super::*;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;

    #[test]
    fn test_mask_bark_url() {
        assert_eq!(
            mask_bark_url("https://bark.example.workers.dev/supersecretpath123/push"),
            "https://bark.example.workers.dev/supe***h123/push"
        );
        assert_eq!(
            mask_bark_url("https://api.day.app/abcdef1234567890"),
            "https://api.day.app/abcd***7890"
        );
        assert_eq!(
            mask_bark_url("https://example.com/abc"),
            "https://example.com/a***c"
        );
        assert_eq!(mask_bark_url("https://example.com/xy"), "https://example.com/***");
        assert_eq!(mask_bark_url("https://example.com/healthz"), "https://example.com/healthz");
        assert_eq!(mask_bark_url("not-a-valid-url"), "***REDACTED***");
        assert_eq!(mask_bark_url("  "), "");
    }

    #[test]
    fn test_resolve_bark_endpoint() {
        assert_eq!(
            resolve_bark_endpoint("https://worker.example.com/priv/", "mykey123").unwrap(),
            "https://worker.example.com/priv/push"
        );
        assert_eq!(
            resolve_bark_endpoint("https://worker.example.com/priv/push", "mykey123").unwrap(),
            "https://worker.example.com/priv/push"
        );
        assert_eq!(
            resolve_bark_endpoint("https://worker.example.com/priv/mykey123/", "").unwrap(),
            "https://worker.example.com/priv/mykey123"
        );
        assert!(resolve_bark_endpoint("", "key").is_err());
        assert!(resolve_bark_endpoint("ftp://worker.example.com", "key").is_err());
    }

    #[test]
    fn test_truncate_chars_utf8_safe() {
        let zh = "深度解析人工智能与大语言模型架构演进之路";
        let t = truncate_chars(zh, 6);
        assert!(t.ends_with('…'));
        assert_eq!(t.chars().count(), 6);
        assert_eq!(truncate_chars("短文", 10), "短文");
    }

    #[test]
    fn test_format_duration_zh() {
        assert_eq!(format_duration_zh(5.2), "5秒");
        assert_eq!(format_duration_zh(125.0), "2分05秒");
        assert_eq!(format_duration_zh(3780.0), "1小时03分");
        assert_eq!(format_duration_zh(-1.0), "");
    }

    #[test]
    fn test_build_bark_payload() {
        let payload = build_bark_payload(&BarkPayloadInput {
            title: "⚠️ 告警测试".to_string(),
            body: "这是一段非常长的中文测试内容".repeat(60),
            subtitle: "副标题".to_string(),
            group: "ReaderQ".to_string(),
            level: "critical".to_string(),
            sound: "alarm".to_string(),
            is_archive: true,
            icon: "https://example.com/icon.png".to_string(),
            url: "readerq://read/abc?view=blog".to_string(),
            copy_text: "错误详情".to_string(),
            device_key: "devkey".to_string(),
        });
        assert_eq!(payload["level"], "critical");
        assert_eq!(payload["volume"], 5);
        assert_eq!(payload["isArchive"], "1");
        assert_eq!(payload["group"], "ReaderQ");
        assert_eq!(payload["sound"], "alarm");
        assert_eq!(payload["device_key"], "devkey");
        assert_eq!(payload["url"], "readerq://read/abc?view=blog");
        assert_eq!(payload["copy"], "错误详情");
        assert!(payload["body"].as_str().unwrap().chars().count() <= 1000);
    }

    #[test]
    fn test_parse_bark_response() {
        assert_eq!(
            parse_bark_response(200, r#"{"code":200,"message":"success"}"#),
            (true, "success".to_string())
        );
        assert_eq!(
            parse_bark_response(200, r#"{"code":400,"message":"device key invalid"}"#),
            (false, "device key invalid".to_string())
        );
        let (ok, msg) = parse_bark_response(502, "Bad Gateway");
        assert!(!ok);
        assert!(msg.contains("502") && msg.contains("Bad Gateway"));
    }

    #[test]
    fn test_runtime_dispatch_gate() {
        let mut cfg = BarkConfig::from_settings(&AppSettings::default());
        cfg.enabled = false;
        cfg.server_url = "https://worker.example.com/priv".to_string();
        assert!(!should_dispatch_for_runtime(&cfg, false, true));

        cfg.enabled = true;
        cfg.notify_in_mobile_foreground = false;
        // Desktop always pushes (foreground & background)
        assert!(should_dispatch_for_runtime(&cfg, false, true));
        assert!(should_dispatch_for_runtime(&cfg, false, false));
        // Mobile skips foreground by default, pushes in background
        assert!(!should_dispatch_for_runtime(&cfg, true, true));
        assert!(should_dispatch_for_runtime(&cfg, true, false));

        // Mobile foreground push opt-in
        cfg.notify_in_mobile_foreground = true;
        assert!(should_dispatch_for_runtime(&cfg, true, true));
    }

    #[test]
    fn test_is_cancelled_error() {
        assert!(is_cancelled_error("用户已取消同步"));
        assert!(is_cancelled_error("Request cancelled by user"));
        assert!(is_cancelled_error("stream aborted"));
        assert!(!is_cancelled_error("HTTP 500 Internal Server Error"));
    }

    #[test]
    fn test_sync_error_cooldown_and_recovery() {
        let cat = "unit_test_sync_cat";
        record_sync_recovery(cat);
        let base = 1_700_000_000u64;
        // First occurrence dispatches
        assert!(!should_suppress_sync_error(cat, "Readwise timeout req 123456", base));
        // Same normalized signature within 15 min is suppressed
        assert!(should_suppress_sync_error(
            cat,
            "Readwise timeout req 987654",
            base + 120
        ));
        // Different error dispatches immediately
        assert!(!should_suppress_sync_error(cat, "HTTP 401 unauthorized", base + 120));
        // After 15 min cooldown expires, dispatches again
        assert!(!should_suppress_sync_error(
            cat,
            "Readwise timeout req 555555",
            base + SYNC_ERROR_COOLDOWN_SECS + 1
        ));
        // Recovery clears cooldown immediately
        record_sync_recovery(cat);
        assert!(!should_suppress_sync_error(
            cat,
            "Readwise timeout req 111111",
            base + SYNC_ERROR_COOLDOWN_SECS + 10
        ));
        record_sync_recovery(cat);
    }

    #[tokio::test]
    async fn test_send_bark_notification_local_mock() {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();

        let server_task = tokio::spawn(async move {
            let (mut socket, _) = listener.accept().await.unwrap();
            let mut buf = vec![0u8; 8192];
            let n = socket.read(&mut buf).await.unwrap();
            let raw = String::from_utf8_lossy(&buf[..n]).to_string();
            let resp_body = r#"{"code":200,"message":"success"}"#;
            let resp = format!(
                "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                resp_body.len(),
                resp_body
            );
            socket.write_all(resp.as_bytes()).await.unwrap();
            raw
        });

        let cfg = BarkConfig {
            enabled: true,
            server_url: format!("http://{addr}/secretprefix123"),
            device_key: "mock_device_key".to_string(),
            group: "ReaderQ".to_string(),
            is_archive: true,
            notify_blog_complete: true,
            notify_blog_error: true,
            notify_sync_error: true,
            notify_in_mobile_foreground: false,
            complete_level: "active".to_string(),
            complete_sound: "minuet".to_string(),
            error_level: "timeSensitive".to_string(),
            error_sound: "alarm".to_string(),
            icon: String::new(),
            custom_url: String::new(),
        };

        let res = send_bark_notification(
            &cfg,
            &BarkPushRequest {
                title: "✅ AI 博客生成完成".to_string(),
                subtitle: "测试文章".to_string(),
                body: "测试正文".to_string(),
                level: "active".to_string(),
                sound: "minuet".to_string(),
                auto_url: "readerq://read/doc%201?view=blog".to_string(),
                copy_text: String::new(),
            },
        )
        .await;

        let req_raw = server_task.await.unwrap();
        assert!(res.ok, "unexpected failure: {}", res.message);
        assert_eq!(res.status_code, 200);
        assert!(res.endpoint_masked.contains("secr***x123/push"));
        assert!(!res.endpoint_masked.contains("secretprefix123"));
        assert!(req_raw.starts_with("POST /secretprefix123/push HTTP/1.1"));
        assert!(req_raw.contains("\"device_key\":\"mock_device_key\""));
        assert!(req_raw.contains("\"group\":\"ReaderQ\""));
        assert!(req_raw.contains("readerq://read/doc%201?view=blog"));
    }
}
