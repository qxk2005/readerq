use crate::agent_store::list_work_topics;
use crate::db::{
    get_document_full, get_settings, open_db, query_documents, query_highlights, save_settings_map,
};
use crate::html_ast::strip_llm_control_and_tool_markup;
use crate::models::{AgentToolStep, AppSettings, ArticleBlock, DocumentQuery, OssConfig};
use crate::oss_vault::{
    build_ai_http_client, build_http_client, oss_config_from_settings, oss_delete_object,
    oss_get_bytes, oss_put_bytes,
};
use crate::sync_ai::{
    fetch_and_cache_single_doc_body, resolve_chat_completions_endpoint, stream_openai_completion,
};
use aes_gcm::aead::{Aead, KeyInit};
use aes_gcm::{Aes256Gcm, Nonce};
use anyhow::{anyhow, Context, Result};
use once_cell::sync::Lazy;
use rand::RngCore;
use regex::Regex;
use reqwest::Client;
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

/// Returns a dedicated isolated directory where Codex is allowed to emit generated artifacts
/// (HTML5 sandbox games, SVG diagrams, temporary output files) while keeping the rest of the user's
/// filesystem strictly read-only.
pub fn agent_sandbox_dir(db_path: &Path) -> Result<PathBuf> {
    let base = db_path
        .parent()
        .unwrap_or_else(|| Path::new("."))
        .join("readerq_agent_sandbox");
    std::fs::create_dir_all(&base)?;
    Ok(base)
}

/// Build an augmented PATH for macOS/Linux GUI app bundles (Finder/Launchpad launches strip `/opt/homebrew/bin`).
pub fn augmented_desktop_path() -> String {
    let current = std::env::var("PATH").unwrap_or_default();
    let home = std::env::var("HOME").unwrap_or_default();
    let mut extras = vec![
        "/opt/homebrew/bin".to_string(),
        "/opt/homebrew/sbin".to_string(),
        "/usr/local/bin".to_string(),
        "/usr/bin".to_string(),
        "/bin".to_string(),
    ];
    if !home.is_empty() {
        extras.push(format!("{home}/.cargo/bin"));
        extras.push(format!("{home}/.local/bin"));
        extras.push(format!("{home}/.nvm/current/bin"));
        extras.push(format!("{home}/.volta/bin"));
        extras.push(format!("{home}/.bun/bin"));
    }
    for seg in current.split(':') {
        if !seg.is_empty() && !extras.iter().any(|e| e == seg) {
            extras.push(seg.to_string());
        }
    }
    extras.join(":")
}

pub fn auto_detect_system_codex_binary() -> Option<PathBuf> {
    #[cfg(not(any(target_os = "ios", target_os = "android")))]
    {
        let home = std::env::var("HOME")
            .or_else(|_| std::env::var("USERPROFILE"))
            .unwrap_or_default();
        let mut candidates = vec![
            PathBuf::from("/opt/homebrew/bin/codex"),
            PathBuf::from("/usr/local/bin/codex"),
            PathBuf::from("/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"),
        ];
        if !home.is_empty() {
            candidates.push(PathBuf::from(format!("{home}/.cargo/bin/codex")));
            candidates.push(PathBuf::from(format!("{home}/.local/bin/codex")));
            candidates.push(PathBuf::from(format!("{home}/.npm-global/bin/codex")));
            candidates.push(PathBuf::from(format!("{home}/.volta/bin/codex")));
            candidates.push(PathBuf::from(format!("{home}/.bun/bin/codex")));
            candidates.push(PathBuf::from(format!("{home}/.nvm/current/bin/codex")));
            #[cfg(target_os = "windows")]
            {
                if let Ok(appdata) = std::env::var("APPDATA") {
                    candidates.push(PathBuf::from(format!("{appdata}\\npm\\codex.cmd")));
                    candidates.push(PathBuf::from(format!("{appdata}\\npm\\codex.exe")));
                }
            }
        }
        for c in candidates {
            if c.exists() {
                return Some(c);
            }
        }
        let sep = if cfg!(target_os = "windows") { ';' } else { ':' };
        let aug_path = augmented_desktop_path();
        for dir in aug_path.split(sep) {
            if dir.is_empty() {
                continue;
            }
            let bin_name = if cfg!(target_os = "windows") {
                "codex.cmd"
            } else {
                "codex"
            };
            let p = Path::new(dir).join(bin_name);
            if p.exists() {
                return Some(p);
            }
        }
        #[cfg(not(target_os = "windows"))]
        if let Ok(out) = std::process::Command::new("which")
            .arg("codex")
            .env("PATH", &aug_path)
            .output()
        {
            if out.status.success() {
                let found = String::from_utf8_lossy(&out.stdout).trim().to_string();
                if !found.is_empty() {
                    let p = PathBuf::from(found);
                    if p.exists() {
                        return Some(p);
                    }
                }
            }
        }
    }
    None
}

pub fn resolve_codex_binary(settings: &AppSettings) -> Option<PathBuf> {
    if let Some(ref custom) = settings.codex_cli_path {
        let trimmed = custom.trim();
        if !trimmed.is_empty() {
            let p = PathBuf::from(trimmed);
            if p.exists() {
                return Some(p);
            }
        }
    }
    auto_detect_system_codex_binary()
}

#[cfg(not(any(target_os = "ios", target_os = "android")))]
fn is_cli_unsupported_desktop_slug(slug: &str) -> bool {
    let low = slug.trim().to_lowercase();
    low.starts_with("gpt-6.2") || low.starts_with("gpt-6.1")
}

#[cfg(not(any(target_os = "ios", target_os = "android")))]
fn list_local_codex_models_catalog() -> (Vec<Value>, Option<String>, Option<String>) {
    let mut cfg_model: Option<String> = None;
    let mut out_models: Vec<Value> = Vec::new();

    if let Some(dir) = codex_home_dir() {
        if let Ok(raw_cfg) = std::fs::read_to_string(dir.join("config.toml")) {
            for line in raw_cfg.lines() {
                let t = line.trim();
                if t.starts_with('[') {
                    break;
                }
                if let Some(rest) = t.strip_prefix("model") {
                    let rest = rest.trim_start();
                    if let Some(val) = rest.strip_prefix('=') {
                        let cleaned = val.trim().trim_matches('"').trim_matches('\'').trim();
                        if !cleaned.is_empty() {
                            cfg_model = Some(cleaned.to_string());
                        }
                    }
                }
            }
        }

        let cache_path = dir.join("models_cache.json");
        if let Ok(raw_cache) = std::fs::read_to_string(cache_path) {
            if let Ok(val) = serde_json::from_str::<Value>(&raw_cache) {
                if let Some(arr) = val.get("models").and_then(|m| m.as_array()) {
                    for m in arr {
                        let slug = m
                            .get("slug")
                            .or_else(|| m.get("id"))
                            .and_then(|v| v.as_str())
                            .map(|s| s.trim().to_string())
                            .unwrap_or_default();
                        if slug.is_empty() || is_cli_unsupported_desktop_slug(&slug) {
                            continue;
                        }
                        let display_name = m
                            .get("display_name")
                            .and_then(|v| v.as_str())
                            .map(|s| s.trim().to_string())
                            .filter(|s| !s.is_empty())
                            .unwrap_or_else(|| slug.clone());
                        let description = m
                            .get("description")
                            .and_then(|v| v.as_str())
                            .map(|s| s.trim().to_string())
                            .unwrap_or_default();
                        let visibility = m
                            .get("visibility")
                            .and_then(|v| v.as_str())
                            .unwrap_or("list")
                            .to_string();
                        let priority = m.get("priority").and_then(|v| v.as_i64()).unwrap_or(99);
                        out_models.push(json!({
                            "id": slug,
                            "display_name": display_name,
                            "description": description,
                            "visibility": visibility,
                            "priority": priority,
                        }));
                    }
                }
            }
        }
    }

    let mut effective_default: Option<String> = None;
    if !out_models.is_empty() {
        let slugs: Vec<String> = out_models
            .iter()
            .filter_map(|m| m.get("id").and_then(|v| v.as_str()).map(|s| s.to_string()))
            .collect();
        if let Some(ref cm) = cfg_model {
            if !is_cli_unsupported_desktop_slug(cm) && slugs.iter().any(|s| s == cm) {
                effective_default = Some(cm.clone());
            }
        }
        if effective_default.is_none() {
            for s in &slugs {
                let low = s.to_lowercase();
                if !low.contains("reserve")
                    && !low.contains("review")
                    && !is_cli_unsupported_desktop_slug(s)
                {
                    effective_default = Some(s.clone());
                    break;
                }
            }
        }
        if effective_default.is_none() {
            effective_default = slugs.into_iter().next();
        }
    } else {
        effective_default = Some("gpt-6-astra".to_string());
        for (id, name, desc) in [
            ("gpt-6-astra", "GPT-6-Astra", "深度复杂推理与内置 image-2 生图"),
            ("gpt-5.6-sol", "GPT-5.6-Sol", "高速主力日常与编码推理模型"),
            ("gpt-5.6-luna", "GPT-5.6-Luna", "轻量极速响应模型"),
            ("o3", "OpenAI o3", "高阶逻辑推演模型"),
        ] {
            out_models.push(json!({
                "id": id,
                "display_name": name,
                "description": desc,
                "visibility": "list",
                "priority": 50,
            }));
        }
    }

    (out_models, effective_default, cfg_model)
}

/// Inspects local Codex CLI availability, version, configured MCP servers, and Readwise MCP status.
pub async fn probe_codex_environment(db_path: &Path) -> Result<Value> {
    probe_codex_environment_ex(db_path, false).await
}

pub async fn probe_codex_environment_ex(db_path: &Path, force_auto_detect: bool) -> Result<Value> {
    let settings = {
        let conn = open_db(db_path)?;
        get_settings(&conn)?
    };

    #[cfg(any(target_os = "ios", target_os = "android"))]
    {
        let _ = force_auto_detect;
        let beacon = if settings.oss_relay_enabled {
            fetch_mac_beacon_fast(&settings).await
        } else {
            None
        };
        let now_ms = chrono::Utc::now().timestamp_millis();
        let (beacon_urls, beacon_ts_urls, beacon_token, beacon_models, beacon_def_model, oss_relay_online, mac_last_seen_secs) =
            if let Some(ref b) = beacon {
                let ts = b
                    .get("updated_at_ms")
                    .and_then(|v| v.as_i64())
                    .unwrap_or(0);
                let age_ms = (now_ms - ts).max(0);
                let codex_ok = b
                    .get("codex_ready")
                    .and_then(|v| v.as_bool())
                    .unwrap_or(true);
                let urls: Vec<String> = b
                    .get("lan_urls")
                    .and_then(|v| v.as_array())
                    .map(|arr| {
                        arr.iter()
                            .filter_map(|x| x.as_str().map(|s| s.trim().to_string()))
                            .filter(|s| !s.is_empty() && !s.contains("198.18.") && !s.contains("198.19."))
                            .collect()
                    })
                    .unwrap_or_default();
                let ts_urls: Vec<String> = b
                    .get("tailscale_urls")
                    .and_then(|v| v.as_array())
                    .map(|arr| {
                        arr.iter()
                            .filter_map(|x| x.as_str().map(|s| s.trim().to_string()))
                            .filter(|s| !s.is_empty())
                            .collect()
                    })
                    .unwrap_or_default();
                let tok = b
                    .get("token")
                    .and_then(|v| v.as_str())
                    .map(|s| s.trim().to_string())
                    .filter(|s| !s.is_empty());
                let models = b
                    .get("codex_models")
                    .and_then(|v| v.as_array())
                    .cloned()
                    .unwrap_or_default();
                let def_mod = b
                    .get("effective_default_model")
                    .and_then(|v| v.as_str())
                    .map(|s| s.to_string());
                (urls, ts_urls, tok, models, def_mod, codex_ok && age_ms <= 55_000, Some(age_ms / 1000))
            } else {
                (Vec::new(), Vec::new(), None, Vec::new(), None, false, None)
            };

        // Persist newly discovered LAN/Tailscale URL & token locally (and heal stale 198.18.x TUN URLs!)
        if !beacon_urls.is_empty() || !beacon_ts_urls.is_empty() || beacon_token.is_some() {
            let mut updates = HashMap::new();
            let cur_mob = settings.mobile_gateway_url.as_deref().unwrap_or("").trim();
            if cur_mob.is_empty() || cur_mob.contains("198.18.") || cur_mob.contains("198.19.") {
                if let Some(u) = beacon_urls.first().or_else(|| beacon_ts_urls.first()) {
                    updates.insert("mobile_gateway_url".to_string(), u.clone());
                }
            }
            if settings
                .tailscale_gateway_url
                .as_deref()
                .map(|s| s.trim().is_empty())
                .unwrap_or(true)
            {
                if let Some(tsu) = beacon_ts_urls.first() {
                    updates.insert("tailscale_gateway_url".to_string(), tsu.clone());
                }
            }
            if settings
                .desktop_gateway_token
                .as_deref()
                .map(|s| s.trim().is_empty())
                .unwrap_or(true)
            {
                if let Some(ref t) = beacon_token {
                    updates.insert("desktop_gateway_token".to_string(), t.clone());
                }
            }
            if !updates.is_empty() {
                if let Ok(conn) = open_db(db_path) {
                    let _ = save_settings_map(&conn, &updates);
                }
            }
        }

        let mut candidates = Vec::new();
        for opt_u in [&settings.tailscale_gateway_url, &settings.mobile_gateway_url] {
            if let Some(u) = opt_u
                .as_deref()
                .map(|s| s.trim().to_string())
                .filter(|s| !s.is_empty() && !s.contains("198.18.") && !s.contains("198.19."))
            {
                if !candidates.contains(&u) {
                    candidates.push(u);
                }
            }
        }
        for u in beacon_urls.iter().chain(beacon_ts_urls.iter()) {
            if !candidates.contains(u) {
                candidates.push(u.clone());
            }
        }

        let mut gw_reachable = false;
        let mut active_channel = "offline";
        let mut active_lan_url: Option<String> = candidates.first().cloned();
        let mut active_latency_ms: Option<i64> = None;
        if !candidates.is_empty() {
            if let Ok(fast_client) = Client::builder()
                .connect_timeout(Duration::from_millis(1100))
                .timeout(Duration::from_millis(1500))
                .build()
            {
                for cand in &candidates {
                    let t0 = Instant::now();
                    let probe_url = format!("{}/health", cand.trim_end_matches('/'));
                    if let Ok(resp) = fast_client.get(&probe_url).send().await {
                        if resp.status().is_success() {
                            gw_reachable = true;
                            active_latency_ms = Some(t0.elapsed().as_millis() as i64);
                            active_lan_url = Some(cand.clone());
                            active_channel = if is_tailscale_endpoint(cand) {
                                "tailscale_direct"
                            } else {
                                "lan_direct"
                            };
                            break;
                        }
                    }
                }
            }
        }
        if !gw_reachable && oss_relay_online && settings.oss_relay_enabled {
            active_channel = "oss_relay";
        }

        return Ok(json!({
            "is_desktop": false,
            "codex_available": false,
            "agent_mode": settings.agent_mode,
            "builtin_model": settings.openai_model.as_deref().unwrap_or("gpt-4o-mini"),
            "mobile_gateway_configured": !candidates.is_empty() || (settings.oss_relay_enabled && oss_config_from_settings(&settings).is_ok()),
            "mobile_gateway_reachable": gw_reachable,
            "active_channel": active_channel,
            "latency_ms": active_latency_ms,
            "oss_relay_online": oss_relay_online && settings.oss_relay_enabled,
            "oss_relay_configured": oss_config_from_settings(&settings).is_ok(),
            "discovered_lan_url": active_lan_url,
            "gateway_lan_urls": beacon_urls,
            "gateway_tailscale_urls": beacon_ts_urls,
            "mac_last_seen_secs": mac_last_seen_secs,
            "codex_models": beacon_models,
            "effective_default_model": beacon_def_model,
            "builtin_ai_ready": settings.openai_api_key.as_deref().map(|k| !k.trim().is_empty()).unwrap_or(false),
            "readwise_mcp_registered": false,
            "mcp_servers": [],
        }));
    }

    #[cfg(not(any(target_os = "ios", target_os = "android")))]
    {
        let auto_bin = auto_detect_system_codex_binary();
        let resolved_bin = if force_auto_detect {
            auto_bin.clone()
        } else {
            resolve_codex_binary(&settings)
        };
        let (codex_models, effective_default_model, config_toml_model) =
            list_local_codex_models_catalog();
        let port = settings.desktop_gateway_port.clamp(1024, 65535);
        let (lan_urls, tailscale_urls, tailscale_dns_name) = detect_network_endpoints(port);
        let external_health = if is_desktop_gateway_running() {
            None
        } else {
            probe_local_gateway_health(port).await
        };
        let gateway_running = is_desktop_gateway_running() || external_health.is_some();
        let gateway_managed_by_daemon = external_health
            .as_ref()
            .and_then(|v| v.get("standalone_daemon").and_then(|b| b.as_bool()))
            .unwrap_or(false);

        let Some(bin) = resolved_bin else {
            return Ok(json!({
                "is_desktop": true,
                "codex_available": false,
                "agent_mode": settings.agent_mode,
                "builtin_model": settings.openai_model.as_deref().unwrap_or("gpt-4o-mini"),
                "codex_path": null,
                "auto_detected_codex_path": auto_bin.map(|p| p.display().to_string()),
                "version": null,
                "codex_models": codex_models,
                "effective_default_model": effective_default_model,
                "config_toml_model": config_toml_model,
                "readwise_mcp_registered": false,
                "mcp_servers": [],
                "builtin_ai_ready": settings.openai_api_key.as_deref().map(|k| !k.trim().is_empty()).unwrap_or(false),
                "gateway_running": gateway_running,
                "gateway_managed_by_daemon": gateway_managed_by_daemon,
                "gateway_lan_urls": lan_urls,
                "gateway_tailscale_urls": tailscale_urls,
                "tailscale_dns_name": tailscale_dns_name,
                "oss_relay_configured": oss_config_from_settings(&settings).is_ok(),
                "oss_relay_enabled": settings.oss_relay_enabled,
            }));
        };

        let env_path = augmented_desktop_path();
        let ver_out = tokio::process::Command::new(&bin)
            .arg("--version")
            .env("PATH", &env_path)
            .output()
            .await
            .ok();
        let version = ver_out
            .map(|o| String::from_utf8_lossy(&o.stdout).trim().to_string())
            .filter(|s| !s.is_empty())
            .unwrap_or_else(|| "codex-cli".to_string());

        let mcp_out = tokio::process::Command::new(&bin)
            .args(["mcp", "list"])
            .env("PATH", &env_path)
            .output()
            .await
            .ok();
        let raw_mcp = mcp_out
            .map(|o| String::from_utf8_lossy(&o.stdout).to_string())
            .unwrap_or_default();

        let mut mcp_servers = Vec::new();
        let mut readwise_registered = false;
        for line in raw_mcp.lines() {
            let trimmed = line.trim();
            if trimmed.is_empty() || trimmed.starts_with("Name ") || trimmed.starts_with("---") {
                continue;
            }
            let cols: Vec<&str> = trimmed.split_whitespace().collect();
            if let Some(&first) = cols.first() {
                let lower = trimmed.to_lowercase();
                if first.eq_ignore_ascii_case("readwise") || lower.contains("mcp2.readwise.io") {
                    readwise_registered = true;
                }
                let status = if lower.contains("enabled") {
                    "enabled"
                } else if lower.contains("disabled") {
                    "disabled"
                } else {
                    "configured"
                };
                mcp_servers.push(json!({
                    "name": first,
                    "status": status,
                }));
            }
        }

        Ok(json!({
            "is_desktop": true,
            "codex_available": true,
            "agent_mode": settings.agent_mode,
            "builtin_model": settings.openai_model.as_deref().unwrap_or("gpt-4o-mini"),
            "codex_path": bin.display().to_string(),
            "auto_detected_codex_path": auto_bin.map(|p| p.display().to_string()),
            "version": version,
            "codex_models": codex_models,
            "effective_default_model": effective_default_model,
            "config_toml_model": config_toml_model,
            "readwise_mcp_registered": readwise_registered,
            "mcp_servers": mcp_servers,
            "builtin_ai_ready": settings.openai_api_key.as_deref().map(|k| !k.trim().is_empty()).unwrap_or(false),
            "gateway_running": gateway_running,
            "gateway_managed_by_daemon": gateway_managed_by_daemon,
            "gateway_lan_urls": lan_urls,
            "gateway_tailscale_urls": tailscale_urls,
            "tailscale_dns_name": tailscale_dns_name,
            "oss_relay_configured": oss_config_from_settings(&settings).is_ok(),
            "oss_relay_enabled": settings.oss_relay_enabled,
        }))
    }
}

/// One-click helper to register `https://mcp2.readwise.io/mcp` in Codex CLI and optionally trigger OAuth browser login.
pub async fn setup_readwise_mcp_in_codex(db_path: &Path, launch_oauth_login: bool) -> Result<Value> {
    #[cfg(any(target_os = "ios", target_os = "android"))]
    {
        let _ = (db_path, launch_oauth_login);
        return Err(anyhow!("移动端无需安装本机 Codex MCP，已自动使用云端/网关通道"));
    }

    #[cfg(not(any(target_os = "ios", target_os = "android")))]
    {
        let settings = {
            let conn = open_db(db_path)?;
            get_settings(&conn)?
        };
        let bin = resolve_codex_binary(&settings)
            .ok_or_else(|| anyhow!("未检测到本机 codex 命令，请先安装 Codex CLI 或在设置中指定路径"))?;
        let env_path = augmented_desktop_path();

        // Check if already registered
        let list_out = tokio::process::Command::new(&bin)
            .args(["mcp", "list"])
            .env("PATH", &env_path)
            .output()
            .await?;
        let list_txt = String::from_utf8_lossy(&list_out.stdout);
        let already = list_txt.to_lowercase().contains("mcp2.readwise.io")
            || list_txt
                .lines()
                .any(|l| l.split_whitespace().next() == Some("readwise"));

        if !already {
            let add_out = tokio::process::Command::new(&bin)
                .args([
                    "mcp",
                    "add",
                    "readwise",
                    "--url",
                    "https://mcp2.readwise.io/mcp",
                ])
                .env("PATH", &env_path)
                .output()
                .await
                .context("执行 codex mcp add 失败")?;
            if !add_out.status.success() {
                let err_txt = String::from_utf8_lossy(&add_out.stderr);
                return Err(anyhow!("注册 Readwise MCP 失败: {err_txt}"));
            }
        }

        let mut login_launched = false;
        if launch_oauth_login {
            // Spawn `codex mcp login readwise` detached so it opens the system browser OAuth consent page without hanging FFI
            let _ = tokio::process::Command::new(&bin)
                .args(["mcp", "login", "readwise"])
                .env("PATH", &env_path)
                .stdin(std::process::Stdio::null())
                .stdout(std::process::Stdio::null())
                .stderr(std::process::Stdio::null())
                .spawn();
            login_launched = true;
        }

        let updated_probe = probe_codex_environment(db_path).await?;
        Ok(json!({
            "registered": true,
            "login_launched": login_launched,
            "probe": updated_probe,
        }))
    }
}

#[derive(Debug, Clone)]
pub struct AgentExecutionOutput {
    pub text: String,
    pub tool_steps: Vec<AgentToolStep>,
    pub engine_used: String,
    pub generated_image_paths: Vec<PathBuf>,
    pub generated_assets: Vec<crate::models::GeneratedAsset>,
}

/// Runs a prompt through the local Codex CLI in strict sandboxed non-interactive JSONL streaming mode.
#[cfg(not(any(target_os = "ios", target_os = "android")))]
pub async fn run_codex_exec_stream<F>(
    db_path: &Path,
    settings: &AppSettings,
    prompt: &str,
    allow_sandbox_write: bool,
    output_schema_json: Option<&Value>,
    cancel: Arc<AtomicBool>,
    mut on_event: F,
) -> Result<AgentExecutionOutput>
where
    F: FnMut(Value),
{
    let primary_model = resolve_effective_codex_model(settings);
    match run_codex_exec_once(
        db_path,
        settings,
        prompt,
        allow_sandbox_write,
        false,
        primary_model.as_deref(),
        output_schema_json,
        cancel.clone(),
        &mut on_event,
    )
    .await
    {
        Ok((out, _, _)) => Ok(out),
        Err(e) => {
            let msg = e.to_string();
            if !cancel.load(Ordering::Relaxed)
                && (msg.contains("not supported when using Codex")
                    || msg.contains("model_not_in_accessible_catalog")
                    || msg.contains("model_not_found"))
            {
                for fallback_slug in ["gpt-6-astra", "gpt-5.6-sol"] {
                    if primary_model.as_deref() == Some(fallback_slug) {
                        continue;
                    }
                    if let Ok((out, _, _)) = run_codex_exec_once(
                        db_path,
                        settings,
                        prompt,
                        allow_sandbox_write,
                        false,
                        Some(fallback_slug),
                        output_schema_json,
                        cancel.clone(),
                        &mut on_event,
                    )
                    .await
                    {
                        return Ok(out);
                    }
                }
            }
            Err(e)
        }
    }
}

#[cfg(not(any(target_os = "ios", target_os = "android")))]
pub async fn run_codex_native_image_gen<F>(
    db_path: &Path,
    settings: &AppSettings,
    target_png_path: &Path,
    image_prompt: &str,
    cancel: Arc<AtomicBool>,
    mut on_event: F,
) -> Result<(PathBuf, String)>
where
    F: FnMut(Value),
{
    let started_sys = std::time::SystemTime::now();
    let composite_instruction = format!(
        "You MUST generate ONE polished raster image right now using your built-in `image_gen` (`image_gen.imagegen`) tool.\n\
         STRICT RULES:\n\
         1. Call the built-in `image_gen` tool directly (`transparent_background: false`). Do NOT output SVG/HTML/ASCII, do NOT use Python PIL/matplotlib, and do NOT ask clarifying questions.\n\
         2. Pass this structured image prompt to `image_gen`:\n\
         ---\n\
         {image_prompt}\n\
         ---\n\
         3. After `image_gen` finishes, if the generated PNG exists under `$HOME/.codex/generated_images/`, copy it to `{}` (or simply finish and reply with a short confirmation).\n",
        target_png_path.display()
    );

    let primary_model = resolve_effective_codex_model(settings);
    let mut candidate_models: Vec<Option<String>> = vec![primary_model.clone()];
    for fb in ["gpt-6-astra", "gpt-5.6-sol"] {
        if primary_model.as_deref() != Some(fb) {
            candidate_models.push(Some(fb.to_string()));
        }
    }

    let mut last_err: Option<anyhow::Error> = None;
    let mut captured_thread_id: Option<String> = None;
    let mut captured_revised: Option<String> = None;

    for (idx, m_opt) in candidate_models.iter().enumerate() {
        match run_codex_exec_once(
            db_path,
            settings,
            &composite_instruction,
            true,
            true,
            m_opt.as_deref(),
            None,
            cancel.clone(),
            &mut on_event,
        )
        .await
        {
            Ok((_, tid, rev)) => {
                captured_thread_id = tid;
                captured_revised = rev;
                last_err = None;
                break;
            }
            Err(e) => {
                let msg = e.to_string();
                let is_model_err = msg.contains("not supported when using Codex")
                    || msg.contains("model_not_in_accessible_catalog")
                    || msg.contains("model_not_found");
                last_err = Some(e);
                if cancel.load(Ordering::Relaxed) || (!is_model_err && idx == 0) {
                    // Still check if image was already written before stopping!
                    break;
                }
            }
        }
    }

    // 1. Check if Codex already copied the PNG directly to `target_png_path`
    if target_png_path.exists() {
        if let Ok(meta) = std::fs::metadata(target_png_path) {
            if meta.len() > 4096 {
                return Ok((
                    target_png_path.to_path_buf(),
                    captured_revised.unwrap_or_else(|| image_prompt.to_string()),
                ));
            }
        }
    }

    // 2. Check `$CODEX_HOME/generated_images/<thread_id>/*.png` (exact match for this thread!)
    if let Some(dir) = codex_home_dir() {
        let gen_root = dir.join("generated_images");
        if let Some(ref tid) = captured_thread_id {
            let thread_dir = gen_root.join(tid);
            if let Some(found) = find_newest_png_in_dir(&thread_dir, None) {
                std::fs::copy(&found, target_png_path)?;
                return Ok((
                    target_png_path.to_path_buf(),
                    captured_revised.unwrap_or_else(|| image_prompt.to_string()),
                ));
            }
        }
        // 3. Fallback scan: any PNG under `$CODEX_HOME/generated_images/*/*.png` modified after `started_sys`
        if let Ok(subdirs) = std::fs::read_dir(&gen_root) {
            let mut newest_any: Option<(std::time::SystemTime, PathBuf)> = None;
            for entry in subdirs.flatten() {
                let p = entry.path();
                if p.is_dir() {
                    if let Some(cand) = find_newest_png_in_dir(&p, Some(started_sys)) {
                        if let Ok(mt) = std::fs::metadata(&cand).and_then(|m| m.modified()) {
                            if newest_any.as_ref().map(|(t, _)| mt > *t).unwrap_or(true) {
                                newest_any = Some((mt, cand));
                            }
                        }
                    }
                }
            }
            if let Some((_, best_png)) = newest_any {
                std::fs::copy(&best_png, target_png_path)?;
                return Ok((
                    target_png_path.to_path_buf(),
                    captured_revised.unwrap_or_else(|| image_prompt.to_string()),
                ));
            }
        }
    }

    Err(last_err.unwrap_or_else(|| anyhow!("Codex image-2 未生成 PNG 文件，请确认本机 Codex 登录状态有效")))
}

#[cfg(not(any(target_os = "ios", target_os = "android")))]
fn find_all_pngs_in_dir(
    dir: &Path,
    min_mtime: Option<std::time::SystemTime>,
) -> Vec<PathBuf> {
    let Ok(entries) = std::fs::read_dir(dir) else {
        return Vec::new();
    };
    let mut items: Vec<(std::time::SystemTime, PathBuf)> = Vec::new();
    for entry in entries.flatten() {
        let p = entry.path();
        if p.extension()
            .and_then(|e| e.to_str())
            .map(|e| e.eq_ignore_ascii_case("png"))
            != Some(true)
        {
            continue;
        }
        let Ok(meta) = std::fs::metadata(&p) else {
            continue;
        };
        if meta.len() < 4096 {
            continue;
        }
        let Ok(mtime) = meta.modified() else {
            continue;
        };
        if let Some(min_t) = min_mtime {
            if mtime + std::time::Duration::from_secs(2) < min_t {
                continue;
            }
        }
        items.push((mtime, p));
    }
    items.sort_by_key(|(t, _)| *t);
    items.into_iter().take(4).map(|(_, p)| p).collect()
}

#[cfg(not(any(target_os = "ios", target_os = "android")))]
fn find_newest_png_in_dir(
    dir: &Path,
    min_mtime: Option<std::time::SystemTime>,
) -> Option<PathBuf> {
    find_all_pngs_in_dir(dir, min_mtime).into_iter().last()
}

#[cfg(not(any(target_os = "ios", target_os = "android")))]
async fn run_codex_exec_once<F>(
    db_path: &Path,
    settings: &AppSettings,
    prompt: &str,
    allow_sandbox_write: bool,
    standalone_image_only: bool,
    model_override: Option<&str>,
    output_schema_json: Option<&Value>,
    cancel: Arc<AtomicBool>,
    on_event: &mut F,
) -> Result<(AgentExecutionOutput, Option<String>, Option<String>)>
where
    F: FnMut(Value),
{
    use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};

    let started_sys = std::time::SystemTime::now();
    let allow_image_gen = standalone_image_only || output_schema_json.is_none();

    let bin = resolve_codex_binary(settings)
        .ok_or_else(|| anyhow!("未找到本机 Codex CLI 可执行文件"))?;
    let sandbox_dir = agent_sandbox_dir(db_path)?;
    let req_tag = chrono::Utc::now().timestamp_micros();
    let out_msg_file = sandbox_dir.join(format!("codex_last_{req_tag}.txt"));
    let schema_file = if let Some(schema) = output_schema_json {
        let p = sandbox_dir.join(format!("codex_schema_{req_tag}.json"));
        std::fs::write(&p, serde_json::to_string_pretty(schema)?)?;
        Some(p)
    } else {
        None
    };

    let mut cmd = tokio::process::Command::new(&bin);
    cmd.arg("exec")
        .arg("--skip-git-repo-check")
        .arg("--ignore-user-config")
        .arg("--json")
        .arg("-C")
        .arg(&sandbox_dir)
        .arg("-s")
        .arg(if allow_sandbox_write || standalone_image_only {
            "workspace-write"
        } else {
            "read-only"
        })
        .arg("-o")
        .arg(&out_msg_file);

    if !standalone_image_only {
        cmd.arg("--ephemeral");
    }
    if allow_image_gen {
        cmd.arg("--enable").arg("image_generation");
        if let Some(ch) = codex_home_dir() {
            cmd.arg("--add-dir").arg(ch.join("generated_images"));
        }
    }

    // Structured JSON-schema classification tasks (e.g. article noise cleaner, work radar)
    // explicitly forbid tool usage — skip spinning up Readwise MCP to save 5-15s startup latency!
    if !standalone_image_only && output_schema_json.is_none() && is_readwise_mcp_in_codex_config() {
        cmd.arg("-c")
            .arg("mcp_servers.readwise.url=\"https://mcp2.readwise.io/mcp\"");
    }

    if let Some(m) = model_override.filter(|s| !s.trim().is_empty()) {
        cmd.arg("-m").arg(m);
    }
    if let Some(ref sf) = schema_file {
        cmd.arg("--output-schema").arg(sf);
    }
    cmd.arg("-");

    cmd.env("PATH", augmented_desktop_path())
        .stdin(std::process::Stdio::piped())
        .stdout(std::process::Stdio::piped())
        .stderr(std::process::Stdio::piped());

    #[cfg(target_os = "macos")]
    for (k, v) in resolve_macos_proxy_env_if_unset() {
        cmd.env(k, v);
    }

    let mut child = cmd.spawn().context("启动 Codex 智能体进程失败")?;

    if let Some(mut stdin) = child.stdin.take() {
        let prompt_bytes = prompt.as_bytes().to_vec();
        tokio::spawn(async move {
            let _ = stdin.write_all(&prompt_bytes).await;
            let _ = stdin.shutdown().await;
        });
    }

    let stdout = child
        .stdout
        .take()
        .ok_or_else(|| anyhow!("无法读取 Codex 标准输出流"))?;
    let mut lines = BufReader::new(stdout).lines();

    let mut tool_steps: Vec<AgentToolStep> = Vec::new();
    let mut accumulated_text = String::new();
    let mut fatal_turn_error: Option<String> = None;
    let mut thread_id: Option<String> = None;
    let mut revised_image_prompt: Option<String> = None;
    let mut saw_image_gen = false;
    let mut explicit_saved_pngs: Vec<PathBuf> = Vec::new();
    let started_at = Instant::now();

    let model_tag = model_override.unwrap_or("auto");
    let init_step = AgentToolStep {
        step_id: "codex_boot".to_string(),
        tool_name: "codex_cli".to_string(),
        label: if standalone_image_only {
            format!("🤖 已唤醒本机 Codex 智能体 ({model_tag} · 原生 image-2 生图引擎)")
        } else {
            format!(
                "🤖 已唤醒本机 Codex 智能体 ({model_tag} · {}沙盒)",
                if allow_sandbox_write {
                    "专属目录可写"
                } else {
                    "严格只读"
                }
            )
        },
        status: "running".to_string(),
        detail: bin.display().to_string(),
        duration_ms: None,
    };
    tool_steps.push(init_step.clone());
    on_event(json!({ "event": "tool_step", "step": init_step }));

    loop {
        if cancel.load(Ordering::Relaxed) {
            let _ = child.kill().await;
            let _ = std::fs::remove_file(&out_msg_file);
            if let Some(sf) = schema_file {
                let _ = std::fs::remove_file(sf);
            }
            return Err(anyhow!("智能体任务已取消"));
        }

        let next_line = tokio::select! {
            res = lines.next_line() => res,
            _ = tokio::time::sleep(std::time::Duration::from_millis(180)) => {
                continue;
            }
        };

        let Some(line) = next_line? else {
            break;
        };
        let trimmed = line.trim();
        if trimmed.is_empty() {
            continue;
        }

        if let Ok(evt) = serde_json::from_str::<Value>(trimmed) {
            let evt_type = evt.get("type").and_then(|v| v.as_str()).unwrap_or("");
            let evt_type_low = evt_type.to_lowercase();
            if evt_type_low.contains("image_generation") {
                saw_image_gen = true;
                let is_done = evt_type_low.contains("end") || evt_type_low.contains("complete");
                let step = AgentToolStep {
                    step_id: "codex_image_2".to_string(),
                    tool_name: "image_gen".to_string(),
                    label: if is_done {
                        "🎨 Codex image-2 已完成全彩中文信息图生成".to_string()
                    } else {
                        "🎨 Codex image-2 正在绘制全彩中文信息图（约 25~50 秒）…".to_string()
                    },
                    status: if is_done { "done" } else { "running" }.to_string(),
                    detail: revised_image_prompt
                        .as_deref()
                        .unwrap_or("")
                        .chars()
                        .take(120)
                        .collect(),
                    duration_ms: if is_done {
                        Some(started_at.elapsed().as_millis() as i64)
                    } else {
                        None
                    },
                };
                upsert_step_in_vec(&mut tool_steps, step.clone());
                on_event(json!({ "event": "tool_step", "step": step }));
            }
            match evt_type {
                "thread.started" => {
                    if let Some(tid) = evt.get("thread_id").and_then(|v| v.as_str()) {
                        thread_id = Some(tid.to_string());
                    }
                }
                "item.started" | "item.updated" | "item.completed" => {
                    if let Some(item) = evt.get("item") {
                        let item_id = item
                            .get("id")
                            .and_then(|v| v.as_str())
                            .unwrap_or("step")
                            .to_string();
                        let item_type = item.get("type").and_then(|v| v.as_str()).unwrap_or("");
                        let item_kind = item.get("kind").and_then(|v| v.as_str()).unwrap_or("");
                        let item_name = item.get("name").and_then(|v| v.as_str()).unwrap_or("");
                        let item_type_low = item_type.to_lowercase();
                        let item_kind_low = item_kind.to_lowercase();
                        let item_name_low = item_name.to_lowercase();
                        let is_done = evt_type == "item.completed";

                        if item_type_low.contains("image_gen")
                            || item_kind_low.contains("image_gen")
                            || item_name_low.contains("image_gen")
                            || (item_type_low == "extension" && item_kind_low.contains("image"))
                        {
                            saw_image_gen = true;
                            if let Some(rp) = item
                                .get("revised_prompt")
                                .or_else(|| item.get("revisedPrompt"))
                                .and_then(|v| v.as_str())
                            {
                                if !rp.trim().is_empty() {
                                    revised_image_prompt = Some(rp.trim().to_string());
                                }
                            }
                            for key in ["saved_path", "savedPath", "output_path", "path"] {
                                if let Some(sp) = item.get(key).and_then(|v| v.as_str()) {
                                    let pb = PathBuf::from(sp.trim());
                                    if pb.exists() && !explicit_saved_pngs.contains(&pb) {
                                        explicit_saved_pngs.push(pb);
                                    }
                                }
                            }
                            let step = AgentToolStep {
                                step_id: "codex_image_2".to_string(),
                                tool_name: "image_gen".to_string(),
                                label: if is_done {
                                    "🎨 Codex image-2 已完成全彩中文信息图生成".to_string()
                                } else {
                                    "🎨 Codex image-2 正在绘制全彩中文信息图（约 25~50 秒）…".to_string()
                                },
                                status: if is_done { "done" } else { "running" }.to_string(),
                                detail: revised_image_prompt
                                    .as_deref()
                                    .unwrap_or("")
                                    .chars()
                                    .take(120)
                                    .collect(),
                                duration_ms: if is_done {
                                    Some(started_at.elapsed().as_millis() as i64)
                                } else {
                                    None
                                },
                            };
                            upsert_step_in_vec(&mut tool_steps, step.clone());
                            on_event(json!({ "event": "tool_step", "step": step }));
                        } else {
                            match item_type {
                                "mcp_tool_call" => {
                                    let server = item
                                        .get("server")
                                        .and_then(|v| v.as_str())
                                        .unwrap_or("mcp");
                                    let tool = item
                                        .get("tool")
                                        .and_then(|v| v.as_str())
                                        .unwrap_or("call");
                                    let step = AgentToolStep {
                                        step_id: item_id.clone(),
                                        tool_name: format!("{server}.{tool}"),
                                        label: format!("调用 MCP 工具：{server} · {tool}"),
                                        status: if is_done {
                                            "done".to_string()
                                        } else {
                                            "running".to_string()
                                        },
                                        detail: item
                                            .get("arguments")
                                            .map(|a| a.to_string().chars().take(160).collect())
                                            .unwrap_or_default(),
                                        duration_ms: if is_done {
                                            Some(started_at.elapsed().as_millis() as i64)
                                        } else {
                                            None
                                        },
                                    };
                                    upsert_step_in_vec(&mut tool_steps, step.clone());
                                    on_event(json!({ "event": "tool_step", "step": step }));
                                }
                                "command_execution" | "custom_tool_call" => {
                                    let cmd_str = item
                                        .get("command")
                                        .and_then(|v| v.as_str())
                                        .or_else(|| item.get("input").and_then(|v| v.as_str()))
                                        .unwrap_or("");
                                    let is_img_skill = cmd_str.contains("imagegen/SKILL.md");
                                    let is_img_script = cmd_str.contains("image_gen");
                                    if is_img_skill || is_img_script {
                                        saw_image_gen = true;
                                    }
                                    let step = AgentToolStep {
                                        step_id: if is_img_script {
                                            "codex_image_2".to_string()
                                        } else {
                                            item_id.clone()
                                        },
                                        tool_name: if is_img_script || is_img_skill {
                                            "image_gen"
                                        } else {
                                            "sandbox_cmd"
                                        }
                                        .to_string(),
                                        label: if is_img_skill {
                                            "🎨 Codex 已加载内置 image-2 视觉构图规范".to_string()
                                        } else if is_img_script {
                                            if is_done {
                                                "🎨 Codex image-2 已完成生图指令调用".to_string()
                                            } else {
                                                "🎨 Codex 正在调度内置 image-2 绘制全彩信息图…".to_string()
                                            }
                                        } else {
                                            "执行沙盒环境处理".to_string()
                                        },
                                        status: if is_done {
                                            "done".to_string()
                                        } else {
                                            "running".to_string()
                                        },
                                        detail: if is_img_script || is_img_skill {
                                            "OpenAI built-in image_gen".to_string()
                                        } else {
                                            cmd_str.chars().take(120).collect()
                                        },
                                        duration_ms: if is_done {
                                            Some(started_at.elapsed().as_millis() as i64)
                                        } else {
                                            None
                                        },
                                    };
                                    upsert_step_in_vec(&mut tool_steps, step.clone());
                                    on_event(json!({ "event": "tool_step", "step": step }));
                                }
                                "web_search" => {
                                    let q = item.get("query").and_then(|v| v.as_str()).unwrap_or("");
                                    let step = AgentToolStep {
                                        step_id: item_id.clone(),
                                        tool_name: "web_search".to_string(),
                                        label: format!("联网检索前沿资料：{q}"),
                                        status: if is_done {
                                            "done".to_string()
                                        } else {
                                            "running".to_string()
                                        },
                                        detail: q.to_string(),
                                        duration_ms: None,
                                    };
                                    upsert_step_in_vec(&mut tool_steps, step.clone());
                                    on_event(json!({ "event": "tool_step", "step": step }));
                                }
                                "reasoning" => {
                                    let summary = item
                                        .get("text")
                                        .and_then(|v| v.as_str())
                                        .unwrap_or("正在深度推理构图方案…");
                                    let step = AgentToolStep {
                                        step_id: item_id.clone(),
                                        tool_name: "reasoning".to_string(),
                                        label: if standalone_image_only {
                                            "🧠 正在提炼文章结构并设计信息图版式".to_string()
                                        } else {
                                            "智能体推理规划".to_string()
                                        },
                                        status: if is_done {
                                            "done".to_string()
                                        } else {
                                            "running".to_string()
                                        },
                                        detail: summary.chars().take(180).collect(),
                                        duration_ms: None,
                                    };
                                    upsert_step_in_vec(&mut tool_steps, step.clone());
                                    on_event(json!({ "event": "tool_step", "step": step }));
                                }
                                "agent_message" => {
                                    if let Some(txt) = item.get("text").and_then(|v| v.as_str()) {
                                        if !txt.is_empty() {
                                            accumulated_text = txt.to_string();
                                            if !standalone_image_only {
                                                on_event(json!({
                                                    "event": "chunk",
                                                    "text": accumulated_text,
                                                }));
                                            }
                                        }
                                    }
                                }
                                _ => {}
                            }
                        }
                    }
                }
                "turn.failed" | "error" => {
                    let err_msg = evt
                        .get("error")
                        .and_then(|e| e.get("message"))
                        .and_then(|v| v.as_str())
                        .or_else(|| evt.get("message").and_then(|v| v.as_str()))
                        .unwrap_or("Codex 执行返回错误")
                        .to_string();
                    fatal_turn_error = Some(err_msg);
                }
                _ => {}
            }
        }
    }

    let status = child.wait().await?;
    let ok_turn = status.success() && fatal_turn_error.is_none();
    if let Some(boot) = tool_steps.iter_mut().find(|s| s.step_id == "codex_boot") {
        boot.status = if ok_turn {
            "done".to_string()
        } else {
            "error".to_string()
        };
        boot.duration_ms = Some(started_at.elapsed().as_millis() as i64);
        on_event(json!({ "event": "tool_step", "step": boot.clone() }));
    }

    if out_msg_file.exists() {
        if let Ok(last_txt) = std::fs::read_to_string(&out_msg_file) {
            if !last_txt.trim().is_empty() {
                accumulated_text = last_txt;
                if !standalone_image_only {
                    on_event(json!({ "event": "chunk", "text": accumulated_text }));
                }
            }
        }
        let _ = std::fs::remove_file(&out_msg_file);
    }
    if let Some(sf) = schema_file {
        let _ = std::fs::remove_file(sf);
    }

    // Collect any PNGs generated by Codex `image_gen` during this exact turn!
    let mut generated_image_paths: Vec<PathBuf> = explicit_saved_pngs;
    if allow_image_gen {
        if let Some(ch) = codex_home_dir() {
            let gen_root = ch.join("generated_images");
            if let Some(ref tid) = thread_id {
                let thread_dir = gen_root.join(tid);
                for p in find_all_pngs_in_dir(&thread_dir, None) {
                    if !generated_image_paths.contains(&p) {
                        generated_image_paths.push(p);
                    }
                }
            }
            if generated_image_paths.is_empty() && saw_image_gen {
                if let Ok(subdirs) = std::fs::read_dir(&gen_root) {
                    let mut newest_any: Option<(std::time::SystemTime, PathBuf)> = None;
                    for entry in subdirs.flatten() {
                        let p = entry.path();
                        if p.is_dir() {
                            if let Some(cand) = find_newest_png_in_dir(&p, Some(started_sys)) {
                                if let Ok(mt) = std::fs::metadata(&cand).and_then(|m| m.modified())
                                {
                                    if newest_any.as_ref().map(|(t, _)| mt > *t).unwrap_or(true) {
                                        newest_any = Some((mt, cand));
                                    }
                                }
                            }
                        }
                    }
                    if let Some((_, best_png)) = newest_any {
                        generated_image_paths.push(best_png);
                    }
                }
            }
        }
    }

    if !generated_image_paths.is_empty() {
        let img_done_step = AgentToolStep {
            step_id: "codex_image_2".to_string(),
            tool_name: "image_gen".to_string(),
            label: format!(
                "🎨 Codex image-2 已生成 {} 张全彩高清中文图解",
                generated_image_paths.len()
            ),
            status: "done".to_string(),
            detail: revised_image_prompt
                .as_deref()
                .unwrap_or("")
                .chars()
                .take(120)
                .collect(),
            duration_ms: Some(started_at.elapsed().as_millis() as i64),
        };
        upsert_step_in_vec(&mut tool_steps, img_done_step.clone());
        on_event(json!({ "event": "tool_step", "step": img_done_step }));
    }

    if let Some(err) = fatal_turn_error {
        return Err(anyhow!("Codex 执行异常: {err}"));
    }
    if !standalone_image_only && accumulated_text.trim().is_empty() && generated_image_paths.is_empty() {
        return Err(anyhow!("Codex 智能体执行未产出有效结果 (exit {:?})", status.code()));
    }

    Ok((
        AgentExecutionOutput {
            text: accumulated_text,
            tool_steps,
            engine_used: "codex_cli".to_string(),
            generated_image_paths,
            generated_assets: Vec::new(),
        },
        thread_id,
        revised_image_prompt,
    ))
}

fn upsert_step_in_vec(steps: &mut Vec<AgentToolStep>, step: AgentToolStep) {
    if let Some(existing) = steps.iter_mut().find(|s| s.step_id == step.step_id) {
        *existing = step;
    } else {
        steps.push(step);
    }
}

#[cfg(not(any(target_os = "ios", target_os = "android")))]
fn codex_home_dir() -> Option<PathBuf> {
    if let Ok(ch) = std::env::var("CODEX_HOME") {
        let p = PathBuf::from(ch.trim());
        if p.exists() {
            return Some(p);
        }
    }
    let home = std::env::var("HOME")
        .or_else(|_| std::env::var("USERPROFILE"))
        .ok()?;
    let p = PathBuf::from(home).join(".codex");
    if p.exists() {
        Some(p)
    } else {
        None
    }
}

#[cfg(not(any(target_os = "ios", target_os = "android")))]
fn is_readwise_mcp_in_codex_config() -> bool {
    let Some(dir) = codex_home_dir() else {
        return false;
    };
    let cfg = dir.join("config.toml");
    let Ok(raw) = std::fs::read_to_string(cfg) else {
        return false;
    };
    let lower = raw.to_lowercase();
    lower.contains("mcp2.readwise.io") || lower.contains("[mcp_servers.readwise]")
}

/// Automatically resolves a valid model slug from `~/.codex/models_cache.json` when the user's
/// `config.toml` references an unavailable slug (e.g. switching between corporate & personal ChatGPT accounts).
#[cfg(not(any(target_os = "ios", target_os = "android")))]
fn resolve_effective_codex_model(settings: &AppSettings) -> Option<String> {
    if let Some(ref custom) = settings.codex_model {
        let trimmed = custom.trim();
        if !trimmed.is_empty() && trimmed != "auto" && !is_cli_unsupported_desktop_slug(trimmed) {
            return Some(trimmed.to_string());
        }
    }
    let (_, effective_default, _) = list_local_codex_models_catalog();
    effective_default
}

// ============================================================================
// Built-in Cross-Platform Rust Tool-Calling Agent (Mobile & Fallback Engine)
// ============================================================================

const MAX_BUILTIN_TOOL_ROUNDS: usize = 6;
const MAX_BUILTIN_TOOL_CALLS_PER_ROUND: usize = 6;
const MAX_TOOL_EVIDENCE_CHARS: usize = 6000;

static DSML_INVOKE_RE: Lazy<Regex> = Lazy::new(|| {
    Regex::new(
        r#"(?is)<\s*[|｜]\s*DSML\s*[|｜]\s*invoke\s+name\s*=\s*"([^"]+)"\s*>([\s\S]*?)<\s*/\s*[|｜]\s*DSML\s*[|｜]\s*invoke\s*>"#,
    )
    .unwrap()
});
static DSML_PARAM_RE: Lazy<Regex> = Lazy::new(|| {
    Regex::new(
        r#"(?is)<\s*[|｜]\s*DSML\s*[|｜]\s*parameter\s+name\s*=\s*"([^"]+)"(?:\s+string\s*=\s*"(true|false)")?\s*>([\s\S]*?)<\s*/\s*[|｜]\s*DSML\s*[|｜]\s*parameter\s*>"#,
    )
    .unwrap()
});
static TOOL_CALL_TAG_EXTRACT_RE: Lazy<Regex> =
    Lazy::new(|| Regex::new(r"(?is)<tool_call>\s*([\s\S]*?)\s*</tool_call>").unwrap());
static RAW_TOOL_MARKUP_DETECT_RE: Lazy<Regex> = Lazy::new(|| {
    Regex::new(r"(?i)<\s*[|｜]\s*DSML\s*[|｜]|<tool_call>|<[|｜]tool[\u{2581}_]calls[\u{2581}_]begin[|｜]>")
        .unwrap()
});

#[derive(Debug, Clone)]
struct ParsedToolCall {
    id: String,
    name: String,
    arguments: Value,
}

fn is_builtin_tool_name(name: &str) -> bool {
    matches!(
        name,
        "search_knowledge_base" | "read_document_blocks" | "get_work_research_topics"
    )
}

fn contains_raw_tool_markup(raw: &str) -> bool {
    RAW_TOOL_MARKUP_DETECT_RE.is_match(raw)
}

fn extract_text_tool_calls(raw: &str) -> Vec<ParsedToolCall> {
    let mut parsed = Vec::new();
    let mut seq = 0usize;

    // 1. DeepSeek DSML (`<｜DSML｜invoke name="...">` with fullwidth/halfwidth bars & arbitrary spaces)
    for inv in DSML_INVOKE_RE.captures_iter(raw) {
        let name = inv.get(1).map(|m| m.as_str().trim()).unwrap_or("");
        if !is_builtin_tool_name(name) {
            continue;
        }
        let body = inv.get(2).map(|m| m.as_str()).unwrap_or("");
        let mut args_map = serde_json::Map::new();
        for p in DSML_PARAM_RE.captures_iter(body) {
            let p_name = p.get(1).map(|m| m.as_str().trim()).unwrap_or("");
            if p_name.is_empty() {
                continue;
            }
            let is_str_flag = p.get(2).map(|m| m.as_str().trim()).unwrap_or("true");
            let p_val_raw = p.get(3).map(|m| m.as_str().trim()).unwrap_or("");
            let p_val = if is_str_flag.eq_ignore_ascii_case("false") {
                serde_json::from_str::<Value>(p_val_raw)
                    .unwrap_or_else(|_| Value::String(p_val_raw.to_string()))
            } else {
                Value::String(p_val_raw.to_string())
            };
            args_map.insert(p_name.to_string(), p_val);
        }
        parsed.push(ParsedToolCall {
            id: format!("dsml_call_{seq}"),
            name: name.to_string(),
            arguments: Value::Object(args_map),
        });
        seq += 1;
    }

    // 2. XML `<tool_call>{ "name": ..., "arguments": ... }</tool_call>` (Qwen / OpenAI-proxy style)
    if parsed.is_empty() {
        for cap in TOOL_CALL_TAG_EXTRACT_RE.captures_iter(raw) {
            let inner = cap.get(1).map(|m| m.as_str().trim()).unwrap_or("");
            if let Ok(obj) = serde_json::from_str::<Value>(inner) {
                let name = obj
                    .get("name")
                    .or_else(|| obj.get("function").and_then(|f| f.get("name")))
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .trim();
                if !is_builtin_tool_name(name) {
                    continue;
                }
                let raw_args = obj
                    .get("arguments")
                    .or_else(|| obj.get("function").and_then(|f| f.get("arguments")));
                let args_val = match raw_args {
                    Some(Value::Object(m)) => Value::Object(m.clone()),
                    Some(Value::String(s)) => {
                        serde_json::from_str::<Value>(s).unwrap_or_else(|_| json!({}))
                    }
                    _ => json!({}),
                };
                parsed.push(ParsedToolCall {
                    id: format!("xml_call_{seq}"),
                    name: name.to_string(),
                    arguments: args_val,
                });
                seq += 1;
            }
        }
    }

    parsed
}

fn truncate_utf8_chars(s: &str, max_chars: usize) -> String {
    if s.chars().count() <= max_chars {
        return s.to_string();
    }
    let mut out: String = s.chars().take(max_chars).collect();
    out.push_str("…（已截断）");
    out
}

pub async fn run_builtin_tool_agent_stream<F>(
    db_path: &Path,
    settings: &AppSettings,
    system_prompt: &str,
    user_prompt: &str,
    history: Vec<Value>,
    cancel: Arc<AtomicBool>,
    mut on_event: F,
) -> Result<AgentExecutionOutput>
where
    F: FnMut(Value),
{
    let api_key = settings
        .openai_api_key
        .as_deref()
        .filter(|s| !s.trim().is_empty())
        .ok_or_else(|| anyhow!("未检测到可用的 Codex CLI 或 AI API Key，请先在「设置 → AI 与智能体」中完成配置"))?;
    let base_url = settings
        .openai_base_url
        .as_deref()
        .unwrap_or("https://api.openai.com/v1");
    let model = settings.openai_model.as_deref().unwrap_or("gpt-4o-mini");

    on_event(json!({
        "event": "engine_selected",
        "engine": "rust_builtin",
        "label": format!("内置多轮智能体 · {model}"),
        "model": model,
    }));

    let ai_client = build_ai_http_client()?;
    let http_client = build_http_client()?;
    let mut tool_steps = Vec::new();
    let mut collected_tool_evidence: Vec<String> = Vec::new();
    let mut executed_call_keys: HashSet<String> = HashSet::new();

    let tools = json!([
        {
            "type": "function",
            "function": {
                "name": "search_knowledge_base",
                "description": "在用户的本地 SQLite 全文索引、划线笔记以及 Readwise 云端知识库中检索与关键词相关的文章和原句摘录（无向量，精准词法与云端检索）。",
                "parameters": {
                    "type": "object",
                    "properties": {
                        "query": { "type": "string", "description": "搜索关键词（支持中英文词组）" },
                        "limit": { "type": "integer", "description": "返回最大条数，默认 8" }
                    },
                    "required": ["query"]
                }
            }
        },
        {
            "type": "function",
            "function": {
                "name": "read_document_blocks",
                "description": "读取指定文章 ID 的带编号段落块（block_index）与划线详情，若本地未缓存正文会自动从 Readwise 云端实时拉取，用于生成精确的段落级溯源引用。",
                "parameters": {
                    "type": "object",
                    "properties": {
                        "document_id": { "type": "string", "description": "目标文档 ID" },
                        "keyword_focus": { "type": "string", "description": "可选：聚焦匹配的关键词以优先提取相关段落" }
                    },
                    "required": ["document_id"]
                }
            }
        },
        {
            "type": "function",
            "function": {
                "name": "get_work_research_topics",
                "description": "读取用户当前活跃的研究与工作课题看板列表。",
                "parameters": {
                    "type": "object",
                    "properties": {}
                }
            }
        }
    ]);

    let mut messages = vec![json!({ "role": "system", "content": system_prompt })];
    messages.extend(history.clone());
    messages.push(json!({ "role": "user", "content": user_prompt }));

    let endpoint = resolve_chat_completions_endpoint(base_url);
    let m_low = model.trim().to_lowercase();
    let supports_temperature = !m_low.starts_with("o1")
        && !m_low.starts_with("o3")
        && !m_low.starts_with("o4")
        && !m_low.starts_with("gpt-5")
        && !m_low.contains("deepseek-reasoner");

    // Up to MAX_BUILTIN_TOOL_ROUNDS autonomous tool-calling hops before clean streaming synthesis
    for round in 0..MAX_BUILTIN_TOOL_ROUNDS {
        if cancel.load(Ordering::Relaxed) {
            return Err(anyhow!("智能体任务已取消"));
        }
        let mut body = json!({
            "model": model,
            "messages": messages,
            "tools": tools,
            "tool_choice": "auto",
        });
        if supports_temperature {
            body["temperature"] = json!(0.3);
        }

        let resp = ai_client
            .post(&endpoint)
            .bearer_auth(api_key)
            .json(&body)
            .send()
            .await;

        let Ok(r) = resp else {
            break;
        };
        if !r.status().is_success() {
            // Endpoint might not support OpenAI `tools` (e.g., certain reasoning proxies) -> fall straight through to streaming!
            break;
        }
        let Ok(val) = r.json::<Value>().await else {
            break;
        };
        let Some(choice_msg) = val
            .get("choices")
            .and_then(|c| c.get(0))
            .and_then(|c| c.get("message"))
        else {
            break;
        };

        let mut round_calls: Vec<ParsedToolCall> = Vec::new();
        let mut used_structured_calls = false;

        if let Some(tool_calls) = choice_msg
            .get("tool_calls")
            .and_then(|tc| tc.as_array())
            .filter(|arr| !arr.is_empty())
        {
            used_structured_calls = true;
            for (idx, tc) in tool_calls.iter().take(MAX_BUILTIN_TOOL_CALLS_PER_ROUND).enumerate() {
                let tc_id = tc
                    .get("id")
                    .and_then(|v| v.as_str())
                    .unwrap_or(&format!("call_{round}_{idx}"))
                    .to_string();
                let fn_name = tc
                    .get("function")
                    .and_then(|f| f.get("name"))
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .trim();
                let args_str = tc
                    .get("function")
                    .and_then(|f| f.get("arguments"))
                    .and_then(|v| v.as_str())
                    .unwrap_or("{}");
                let args_val: Value = serde_json::from_str(args_str).unwrap_or_else(|_| json!({}));
                round_calls.push(ParsedToolCall {
                    id: tc_id,
                    name: fn_name.to_string(),
                    arguments: args_val,
                });
            }
        } else if let Some(content_raw) = choice_msg.get("content").and_then(|c| c.as_str()) {
            let recovered = extract_text_tool_calls(content_raw);
            if !recovered.is_empty() {
                round_calls = recovered
                    .into_iter()
                    .take(MAX_BUILTIN_TOOL_CALLS_PER_ROUND)
                    .collect();
            } else {
                // Model chose to answer directly without further tool calls
                let has_raw_markup = contains_raw_tool_markup(content_raw);
                let clean_direct = strip_llm_control_and_tool_markup(content_raw);
                if !clean_direct.is_empty() && !has_raw_markup {
                    on_event(json!({ "event": "chunk", "text": clean_direct }));
                    return Ok(AgentExecutionOutput {
                        text: clean_direct,
                        tool_steps,
                        engine_used: "rust_builtin".to_string(),
                        generated_image_paths: Vec::new(),
                        generated_assets: Vec::new(),
                    });
                }
                break;
            }
        } else {
            break;
        }

        if round_calls.is_empty() {
            break;
        }

        if used_structured_calls {
            messages.push(choice_msg.clone());
        } else {
            let normalized_tcs: Vec<Value> = round_calls
                .iter()
                .map(|c| {
                    json!({
                        "id": c.id,
                        "type": "function",
                        "function": {
                            "name": c.name,
                            "arguments": c.arguments.to_string(),
                        }
                    })
                })
                .collect();
            messages.push(json!({
                "role": "assistant",
                "content": "",
                "tool_calls": normalized_tcs,
            }));
        }

        for (idx, call) in round_calls.iter().enumerate() {
            let fn_name = call.name.as_str();
            let args_val = &call.arguments;
            let args_str = args_val.to_string();
            let dedup_key = format!("{fn_name}::{args_str}");

            if !executed_call_keys.insert(dedup_key) {
                messages.push(json!({
                    "role": "tool",
                    "tool_call_id": call.id,
                    "content": json!({
                        "note": "该完全相同的工具调用已在前序步骤执行过，请勿重复调用，直接利用已有结果继续或完成总结。"
                    })
                    .to_string(),
                }));
                continue;
            }

            let step_id = format!("builtin_{round}_{idx}");
            let step_label = match fn_name {
                "search_knowledge_base" => format!(
                    "检索知识库与 Readwise：{}",
                    args_val.get("query").and_then(|v| v.as_str()).unwrap_or("")
                ),
                "read_document_blocks" => "深潜读取文章段落块与划线锚点".to_string(),
                "get_work_research_topics" => "读取当前研究与工作课题画像".to_string(),
                _ => format!("执行工具：{fn_name}"),
            };

            let running_step = AgentToolStep {
                step_id: step_id.clone(),
                tool_name: fn_name.to_string(),
                label: step_label.clone(),
                status: "running".to_string(),
                detail: args_str.chars().take(120).collect(),
                duration_ms: None,
            };
            upsert_step_in_vec(&mut tool_steps, running_step.clone());
            on_event(json!({ "event": "tool_step", "step": running_step }));

            let step_start = Instant::now();
            let tool_result =
                execute_builtin_tool(db_path, settings, &http_client, fn_name, args_val)
                    .await
                    .unwrap_or_else(|e| json!({ "error": e.to_string() }));
            let tool_result_str = tool_result.to_string();

            let done_step = AgentToolStep {
                step_id,
                tool_name: fn_name.to_string(),
                label: step_label,
                status: "done".to_string(),
                detail: args_str.chars().take(120).collect(),
                duration_ms: Some(step_start.elapsed().as_millis() as i64),
            };
            upsert_step_in_vec(&mut tool_steps, done_step.clone());
            on_event(json!({ "event": "tool_step", "step": done_step }));

            let evidence_snippet = truncate_utf8_chars(&tool_result_str, MAX_TOOL_EVIDENCE_CHARS);
            collected_tool_evidence.push(format!(
                "### 工具结果 [{round}.{idx}] `{fn_name}`\n参数：{}\n返回：\n{evidence_snippet}",
                truncate_utf8_chars(&args_str, 240)
            ));

            messages.push(json!({
                "role": "tool",
                "tool_call_id": call.id,
                "content": tool_result_str,
            }));
        }
    }

    // Build a clean tool-free synthesis prompt so DeepSeek / reasoning models never emit leaked DSML calls
    let mut synthesis_messages = vec![json!({ "role": "system", "content": system_prompt })];
    synthesis_messages.extend(history);
    synthesis_messages.push(json!({ "role": "user", "content": user_prompt }));
    if !collected_tool_evidence.is_empty() {
        synthesis_messages.push(json!({
            "role": "user",
            "content": format!(
                "## 已完成检索的知识库工具证据（共 {} 条）\n{}\n\n---\n【系统收尾指令】工具调用阶段已结束，当前模式已禁用所有工具。请严禁再输出任何 DSML、XML 或 JSON 工具调用代码（例如 `<｜DSML｜calls>`、`<tool_call>`），直接基于上述检索结果与前置上下文，用简体中文给出结构化、句句可溯源的最终回答。",
                collected_tool_evidence.len(),
                collected_tool_evidence.join("\n\n")
            ),
        }));
    }

    // Stream final synthesized response (auto-retry once if upstream still leaked raw tool markup and got stripped empty)
    let first_attempt = stream_openai_completion(
        &ai_client,
        base_url,
        api_key,
        model,
        synthesis_messages.clone(),
        6144,
        cancel.clone(),
        |partial| {
            let cleaned_partial = strip_llm_control_and_tool_markup(partial);
            if !cleaned_partial.is_empty() {
                on_event(json!({ "event": "chunk", "text": cleaned_partial }));
            }
        },
    )
    .await;

    let mut final_text = match first_attempt {
        Ok(raw) => strip_llm_control_and_tool_markup(&raw),
        Err(e) => {
            if cancel.load(Ordering::Relaxed) {
                return Err(e);
            }
            String::new()
        }
    };

    if (final_text.trim().is_empty() || contains_raw_tool_markup(&final_text))
        && !cancel.load(Ordering::Relaxed)
    {
        synthesis_messages.push(json!({
            "role": "user",
            "content": "你刚才的输出包含了无效的工具调用代码或为空，系统已自动拦截。当前不能再调用任何工具，请立刻只用简体中文输出最终的阅读分析与结论（可引用上述已检索到的证据并标注溯源标记），严禁出现任何 XML/DSML 标签。",
        }));
        let retry_raw = stream_openai_completion(
            &ai_client,
            base_url,
            api_key,
            model,
            synthesis_messages,
            6144,
            cancel,
            |partial| {
                let cleaned_partial = strip_llm_control_and_tool_markup(partial);
                if !cleaned_partial.is_empty() {
                    on_event(json!({ "event": "chunk", "text": cleaned_partial }));
                }
            },
        )
        .await?;
        final_text = strip_llm_control_and_tool_markup(&retry_raw);
    }

    if final_text.trim().is_empty() {
        return Err(anyhow!("智能体未能生成有效正文回答，请稍后重试或切换模型"));
    }

    Ok(AgentExecutionOutput {
        text: final_text,
        tool_steps,
        engine_used: "rust_builtin".to_string(),
        generated_image_paths: Vec::new(),
        generated_assets: Vec::new(),
    })
}

async fn execute_builtin_tool(
    db_path: &Path,
    settings: &AppSettings,
    http_client: &Client,
    fn_name: &str,
    args: &Value,
) -> Result<Value> {
    match fn_name {
        "search_knowledge_base" => {
            let query = args.get("query").and_then(|v| v.as_str()).unwrap_or("").trim();
            let limit = args.get("limit").and_then(|v| v.as_i64()).unwrap_or(8).clamp(1, 20);
            let (docs, hls) = {
                let conn = open_db(db_path)?;
                let d = query_documents(
                    &conn,
                    &DocumentQuery {
                        search: Some(query.to_string()),
                        limit: Some(limit),
                        ..Default::default()
                    },
                )?;
                let h = query_highlights(&conn, Some(query), None, limit, 0)?;
                (d, h)
            };

            let doc_items: Vec<Value> = docs
                .into_iter()
                .map(|d| {
                    json!({
                        "document_id": d.id,
                        "title": d.title,
                        "author": d.author,
                        "summary": d.summary,
                        "location": d.location,
                        "has_local_body": d.has_body,
                        "tags": d.tags,
                    })
                })
                .collect();

            let hl_items: Vec<Value> = hls
                .into_iter()
                .map(|h| {
                    json!({
                        "highlight_id": h.id,
                        "document_id": h.document_id,
                        "document_title": h.document_title,
                        "quote": h.text,
                        "note": h.note,
                    })
                })
                .collect();

            Ok(json!({
                "matched_documents": doc_items,
                "matched_highlights": hl_items,
            }))
        }
        "read_document_blocks" => {
            let doc_id = args
                .get("document_id")
                .and_then(|v| v.as_str())
                .unwrap_or("")
                .trim();
            let focus = args
                .get("keyword_focus")
                .and_then(|v| v.as_str())
                .unwrap_or("")
                .trim()
                .to_lowercase();
            if doc_id.is_empty() {
                return Err(anyhow!("缺少 document_id"));
            }

            let needs_remote = {
                let conn = open_db(db_path)?;
                get_document_full(&conn, doc_id)?
                    .map(|f| f.blocks.is_empty())
                    .unwrap_or(true)
            };
            if needs_remote {
                if let Some(ref token) = settings.readwise_token {
                    let _ = fetch_and_cache_single_doc_body(db_path, http_client, token, doc_id).await;
                }
            }

            let conn = open_db(db_path)?;
            let Some(full) = get_document_full(&conn, doc_id)? else {
                return Ok(json!({ "error": "未找到该文档" }));
            };

            let mut selected_blocks = Vec::new();
            for (idx, blk) in full.blocks.iter().enumerate() {
                let txt = extract_block_text(blk);
                if txt.trim().is_empty() {
                    continue;
                }
                if !focus.is_empty() && selected_blocks.len() >= 12 {
                    if !txt.to_lowercase().contains(&focus) {
                        continue;
                    }
                }
                if selected_blocks.len() < 32 {
                    selected_blocks.push(json!({
                        "block_index": idx,
                        "text": txt.chars().take(420).collect::<String>(),
                    }));
                }
            }

            let hls: Vec<Value> = full
                .highlights
                .iter()
                .take(15)
                .map(|h| {
                    json!({
                        "highlight_id": h.id,
                        "quote": h.text,
                        "note": h.note,
                    })
                })
                .collect();

            Ok(json!({
                "document_id": full.meta.id,
                "title": full.meta.title,
                "author": full.meta.author,
                "blocks": selected_blocks,
                "highlights": hls,
            }))
        }
        "get_work_research_topics" => {
            let conn = open_db(db_path)?;
            let topics = list_work_topics(&conn, true)?;
            Ok(serde_json::to_value(topics)?)
        }
        _ => Ok(json!({ "error": "未知工具" })),
    }
}

pub fn extract_block_text(blk: &ArticleBlock) -> &str {
    match blk {
        ArticleBlock::Heading { text, .. } => text,
        ArticleBlock::Paragraph { text, .. } => text,
        ArticleBlock::Blockquote { text, .. } => text,
        ArticleBlock::ListItem { text, .. } => text,
        ArticleBlock::CodeBlock { code, .. } => code,
        ArticleBlock::MathBlock { latex, .. } => latex,
        ArticleBlock::Image { alt, .. } => alt,
        ArticleBlock::Table { .. } | ArticleBlock::Divider => "",
    }
}

// ============================================================================
// Unified Dual-Mode Orchestrator + Desktop LAN/Tailscale Gateway + Aliyun OSS Encrypted Relay
// ============================================================================

fn derive_relay_cipher(oss_cfg: &OssConfig) -> Result<Aes256Gcm> {
    let mut hasher = Sha256::new();
    hasher.update(b"readerq_agent_relay_v1:");
    hasher.update(oss_cfg.access_key_secret.as_bytes());
    let key_bytes = hasher.finalize();
    Aes256Gcm::new_from_slice(&key_bytes).map_err(|_| anyhow!("Relay cipher key init failed"))
}

fn relay_encrypt_json(oss_cfg: &OssConfig, payload: &Value) -> Result<Vec<u8>> {
    let cipher = derive_relay_cipher(oss_cfg)?;
    let mut nonce_bytes = [0u8; 12];
    rand::thread_rng().fill_bytes(&mut nonce_bytes);
    let plain = serde_json::to_vec(payload)?;
    let ct = cipher
        .encrypt(Nonce::from_slice(&nonce_bytes), plain.as_ref())
        .map_err(|_| anyhow!("Relay AES-256-GCM encryption failed"))?;
    let mut out = Vec::with_capacity(12 + ct.len());
    out.extend_from_slice(&nonce_bytes);
    out.extend_from_slice(&ct);
    Ok(out)
}

fn relay_decrypt_json(oss_cfg: &OssConfig, blob: &[u8]) -> Result<Value> {
    if blob.len() < 28 {
        return Err(anyhow!("Relay ciphertext too short"));
    }
    let cipher = derive_relay_cipher(oss_cfg)?;
    let (nonce_bytes, ct) = blob.split_at(12);
    let plain = cipher
        .decrypt(Nonce::from_slice(nonce_bytes), ct)
        .map_err(|_| anyhow!("Relay AES-256-GCM decryption failed"))?;
    Ok(serde_json::from_slice(&plain)?)
}

fn relay_key(oss_cfg: &OssConfig, leaf: &str) -> String {
    format!(
        "{}/agent_relay/{}",
        oss_cfg.path_prefix.trim_matches('/'),
        leaf.trim_start_matches('/')
    )
}

fn is_tailscale_ipv4(ip: &str) -> bool {
    let parts: Vec<u8> = ip.split('.').filter_map(|p| p.parse::<u8>().ok()).collect();
    parts.len() == 4 && parts[0] == 100 && (64..=127).contains(&parts[1])
}

fn is_rfc1918_lan_ipv4(ip: &str) -> bool {
    let parts: Vec<u8> = ip.split('.').filter_map(|p| p.parse::<u8>().ok()).collect();
    if parts.len() != 4 {
        return false;
    }
    // Strictly exclude Clash/Surge/Shadowrocket Fake-IP TUN CIDR (`198.18.0.0/15`), loopback & link-local!
    if parts[0] == 198 && (parts[1] == 18 || parts[1] == 19) {
        return false;
    }
    parts[0] == 10
        || (parts[0] == 192 && parts[1] == 168)
        || (parts[0] == 172 && (16..=31).contains(&parts[1]))
}

fn is_tailscale_endpoint(url: &str) -> bool {
    let low = url.to_lowercase();
    if low.contains(".ts.net") {
        return true;
    }
    let stripped = low
        .trim_start_matches("http://")
        .trim_start_matches("https://");
    let host = stripped.split(':').next().unwrap_or("").split('/').next().unwrap_or("");
    is_tailscale_ipv4(host)
}

#[cfg(not(any(target_os = "ios", target_os = "android")))]
pub fn detect_network_endpoints(port: i64) -> (Vec<String>, Vec<String>, Option<String>) {
    let mut lan_urls = Vec::new();
    let mut tailscale_urls = Vec::new();
    let mut tailscale_dns: Option<String> = None;

    // 1. Probe Tailscale CLI (IPv4 + MagicDNS) if installed
    for ts_bin in [
        "tailscale",
        "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
        "/opt/homebrew/bin/tailscale",
        "/usr/local/bin/tailscale",
    ] {
        if let Ok(out) = std::process::Command::new(ts_bin).args(["ip", "-4"]).output() {
            if out.status.success() {
                for line in String::from_utf8_lossy(&out.stdout).lines() {
                    let ip = line.trim();
                    if is_tailscale_ipv4(ip) {
                        let u = format!("http://{ip}:{port}");
                        if !tailscale_urls.contains(&u) {
                            tailscale_urls.push(u);
                        }
                    }
                }
            }
        }
        if tailscale_dns.is_none() {
            if let Ok(st_out) = std::process::Command::new(ts_bin)
                .args(["status", "--json"])
                .output()
            {
                if st_out.status.success() {
                    if let Ok(val) = serde_json::from_slice::<Value>(&st_out.stdout) {
                        if let Some(dns) = val
                            .get("Self")
                            .and_then(|s| s.get("DNSName"))
                            .and_then(|d| d.as_str())
                        {
                            let cleaned = dns.trim().trim_end_matches('.');
                            if !cleaned.is_empty() {
                                tailscale_dns = Some(cleaned.to_string());
                                let dns_url = format!("http://{cleaned}:{port}");
                                if !tailscale_urls.contains(&dns_url) {
                                    tailscale_urls.push(dns_url);
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // 2. Zero-packet RFC1918 route probe (bypasses Clash/Surge TUN `198.18.0.1` fake-IP route!)
    for probe_target in ["192.168.1.1:80", "10.0.0.1:80", "172.16.0.1:80"] {
        if let Ok(sock) = std::net::UdpSocket::bind("0.0.0.0:0") {
            if sock.connect(probe_target).is_ok() {
                if let Ok(addr) = sock.local_addr() {
                    let ip = addr.ip().to_string();
                    if is_rfc1918_lan_ipv4(&ip) {
                        let u = format!("http://{ip}:{port}");
                        if !lan_urls.contains(&u) {
                            lan_urls.push(u);
                        }
                    }
                }
            }
        }
    }

    // 3. Parse OS network interfaces (`ifconfig` on macOS/BSD, `ip` on Linux) for all active LAN & Tailscale NICs
    #[cfg(not(target_os = "windows"))]
    {
        for (cmd, args) in [("ifconfig", vec![]), ("ip", vec!["-4", "addr"])] {
            if let Ok(out) = std::process::Command::new(cmd).args(&args).output() {
                if out.status.success() {
                    let text = String::from_utf8_lossy(&out.stdout);
                    for tok in text.split_whitespace() {
                        let clean = tok.split('/').next().unwrap_or(tok).trim();
                        if is_rfc1918_lan_ipv4(clean) {
                            let u = format!("http://{clean}:{port}");
                            if !lan_urls.contains(&u) {
                                lan_urls.push(u);
                            }
                        } else if is_tailscale_ipv4(clean) {
                            let u = format!("http://{clean}:{port}");
                            if !tailscale_urls.contains(&u) {
                                tailscale_urls.push(u);
                            }
                        }
                    }
                }
            }
        }
    }

    (lan_urls, tailscale_urls, tailscale_dns)
}

#[cfg(not(any(target_os = "ios", target_os = "android")))]
pub fn detect_local_ipv4_urls(port: i64) -> Vec<String> {
    let (mut lan, ts, _) = detect_network_endpoints(port);
    for u in ts {
        if !lan.contains(&u) {
            lan.push(u);
        }
    }
    lan
}

async fn fetch_mac_beacon_fast(settings: &AppSettings) -> Option<Value> {
    let cfg = oss_config_from_settings(settings).ok()?;
    let fast_client = Client::builder()
        .connect_timeout(Duration::from_millis(1600))
        .timeout(Duration::from_millis(2400))
        .build()
        .ok()?;
    let raw = oss_get_bytes(&fast_client, &cfg, &relay_key(&cfg, "mac_beacon.enc"))
        .await
        .ok()??;
    relay_decrypt_json(&cfg, &raw).ok()
}

pub async fn test_mac_codex_bridge(db_path: &Path) -> Result<Value> {
    let settings = {
        let conn = open_db(db_path)?;
        get_settings(&conn)?
    };
    let beacon = fetch_mac_beacon_fast(&settings).await;
    let now_ms = chrono::Utc::now().timestamp_millis();

    let mut candidates = Vec::new();
    for opt_u in [&settings.tailscale_gateway_url, &settings.mobile_gateway_url] {
        if let Some(u) = opt_u
            .as_deref()
            .map(|s| s.trim().to_string())
            .filter(|s| !s.is_empty() && !s.contains("198.18.") && !s.contains("198.19."))
        {
            if !candidates.contains(&u) {
                candidates.push(u);
            }
        }
    }
    let mut oss_online = false;
    let mut beacon_age_secs = None;
    if settings.oss_relay_enabled {
        if let Some(ref b) = beacon {
            let ts = b.get("updated_at_ms").and_then(|v| v.as_i64()).unwrap_or(0);
            let age_ms = (now_ms - ts).max(0);
            beacon_age_secs = Some(age_ms / 1000);
            oss_online = b.get("codex_ready").and_then(|v| v.as_bool()).unwrap_or(true) && age_ms <= 55_000;
            for key in ["lan_urls", "tailscale_urls"] {
                if let Some(arr) = b.get(key).and_then(|v| v.as_array()) {
                    for x in arr {
                        if let Some(s) = x.as_str() {
                            let st = s.trim().to_string();
                            if !st.is_empty()
                                && !st.contains("198.18.")
                                && !st.contains("198.19.")
                                && !candidates.contains(&st)
                            {
                                candidates.push(st);
                            }
                        }
                    }
                }
            }
        }
    }

    if let Ok(fast_client) = Client::builder()
        .connect_timeout(Duration::from_millis(1200))
        .timeout(Duration::from_millis(1800))
        .build()
    {
        for cand in &candidates {
            let t0 = Instant::now();
            let probe_url = format!("{}/health", cand.trim_end_matches('/'));
            if let Ok(resp) = fast_client.get(&probe_url).send().await {
                if resp.status().is_success() {
                    let channel = if is_tailscale_endpoint(cand) {
                        "tailscale_direct"
                    } else {
                        "lan_direct"
                    };
                    return Ok(json!({
                        "ok": true,
                        "channel": channel,
                        "latency_ms": t0.elapsed().as_millis() as i64,
                        "url": cand,
                        "oss_relay_online": oss_online,
                    }));
                }
            }
        }
    }

    if oss_online && settings.oss_relay_enabled {
        return Ok(json!({
            "ok": true,
            "channel": "oss_relay",
            "beacon_age_secs": beacon_age_secs,
            "oss_relay_online": true,
        }));
    }

    Ok(json!({
        "ok": false,
        "channel": "offline_fallback",
        "beacon_age_secs": beacon_age_secs,
        "oss_relay_online": false,
    }))
}

static GATEWAY_SHUTDOWN: Lazy<Mutex<Option<(i64, Arc<AtomicBool>)>>> =
    Lazy::new(|| Mutex::new(None));

#[cfg(not(any(target_os = "ios", target_os = "android")))]
static STANDALONE_DAEMON_MODE: AtomicBool = AtomicBool::new(false);

#[cfg(not(any(target_os = "ios", target_os = "android")))]
struct GatewayRuntimeTelemetry {
    started_at_ms: i64,
    last_oss_beacon_ok_ms: i64,
    last_oss_beacon_error: Option<String>,
    active_jobs: usize,
    completed_jobs: u64,
    failed_jobs: u64,
    last_job_at_ms: i64,
    last_job_channel: Option<String>,
    cached_codex_version: Option<(Instant, String, Option<String>)>,
    cached_endpoints: Option<(Instant, i64, Vec<String>, Vec<String>, Option<String>)>,
}

#[cfg(not(any(target_os = "ios", target_os = "android")))]
impl Default for GatewayRuntimeTelemetry {
    fn default() -> Self {
        Self {
            started_at_ms: chrono::Utc::now().timestamp_millis(),
            last_oss_beacon_ok_ms: 0,
            last_oss_beacon_error: None,
            active_jobs: 0,
            completed_jobs: 0,
            failed_jobs: 0,
            last_job_at_ms: 0,
            last_job_channel: None,
            cached_codex_version: None,
            cached_endpoints: None,
        }
    }
}

#[cfg(not(any(target_os = "ios", target_os = "android")))]
static GATEWAY_TELEMETRY: Lazy<Mutex<GatewayRuntimeTelemetry>> =
    Lazy::new(|| Mutex::new(GatewayRuntimeTelemetry::default()));

#[cfg(not(any(target_os = "ios", target_os = "android")))]
pub fn set_standalone_daemon_mode(enabled: bool) {
    STANDALONE_DAEMON_MODE.store(enabled, Ordering::Relaxed);
}

#[cfg(not(any(target_os = "ios", target_os = "android")))]
pub fn is_standalone_daemon_mode() -> bool {
    STANDALONE_DAEMON_MODE.load(Ordering::Relaxed)
}

#[cfg(not(any(target_os = "ios", target_os = "android")))]
struct ActiveJobGuard {
    channel: &'static str,
    succeeded: bool,
}

#[cfg(not(any(target_os = "ios", target_os = "android")))]
impl ActiveJobGuard {
    fn start(channel: &'static str) -> Self {
        if let Ok(mut t) = GATEWAY_TELEMETRY.lock() {
            t.active_jobs += 1;
            t.last_job_at_ms = chrono::Utc::now().timestamp_millis();
            t.last_job_channel = Some(channel.to_string());
        }
        Self {
            channel,
            succeeded: false,
        }
    }

    fn mark_success(&mut self) {
        self.succeeded = true;
    }
}

#[cfg(not(any(target_os = "ios", target_os = "android")))]
impl Drop for ActiveJobGuard {
    fn drop(&mut self) {
        if let Ok(mut t) = GATEWAY_TELEMETRY.lock() {
            t.active_jobs = t.active_jobs.saturating_sub(1);
            if self.succeeded {
                t.completed_jobs += 1;
            } else {
                t.failed_jobs += 1;
            }
            t.last_job_at_ms = chrono::Utc::now().timestamp_millis();
            t.last_job_channel = Some(self.channel.to_string());
        }
    }
}

#[cfg(not(any(target_os = "ios", target_os = "android")))]
fn is_loopback_ip(ip: std::net::IpAddr) -> bool {
    match ip {
        std::net::IpAddr::V4(v4) => v4.is_loopback(),
        std::net::IpAddr::V6(v6) => {
            v6.is_loopback() || v6.to_ipv4_mapped().map(|v4| v4.is_loopback()).unwrap_or(false)
        }
    }
}

#[cfg(not(any(target_os = "ios", target_os = "android")))]
pub(crate) fn parse_scutil_proxy_output(
    raw: &str,
) -> (Option<String>, Option<String>, Option<String>) {
    let mut kv: HashMap<String, String> = HashMap::new();
    for line in raw.lines() {
        let trimmed = line.trim();
        if let Some((k, v)) = trimmed.split_once(':') {
            kv.insert(k.trim().to_string(), v.trim().to_string());
        }
    }
    let build_url = |enable_key: &str, host_key: &str, port_key: &str, scheme: &str| {
        let enabled = kv.get(enable_key).map(|v| v == "1").unwrap_or(false);
        if !enabled {
            return None;
        }
        let host = kv
            .get(host_key)
            .map(|s| s.trim())
            .filter(|s| !s.is_empty())?;
        let port = kv
            .get(port_key)
            .and_then(|s| s.trim().parse::<u16>().ok())
            .filter(|&p| p > 0)?;
        Some(format!("{scheme}://{host}:{port}"))
    };

    let http_proxy = build_url("HTTPEnable", "HTTPProxy", "HTTPPort", "http");
    let https_proxy = build_url("HTTPSEnable", "HTTPSProxy", "HTTPSPort", "http");
    let socks_proxy = build_url("SOCKSEnable", "SOCKSProxy", "SOCKSPort", "socks5h");
    (http_proxy, https_proxy, socks_proxy)
}

#[cfg(target_os = "macos")]
fn resolve_macos_proxy_env_if_unset() -> Vec<(String, String)> {
    const EXISTING_KEYS: [&str; 6] = [
        "HTTPS_PROXY",
        "https_proxy",
        "HTTP_PROXY",
        "http_proxy",
        "ALL_PROXY",
        "all_proxy",
    ];
    if EXISTING_KEYS
        .iter()
        .any(|k| std::env::var(k).map(|v| !v.trim().is_empty()).unwrap_or(false))
    {
        return Vec::new();
    }
    let Ok(out) = std::process::Command::new("/usr/sbin/scutil")
        .arg("--proxy")
        .output()
    else {
        return Vec::new();
    };
    if !out.status.success() {
        return Vec::new();
    }
    let raw = String::from_utf8_lossy(&out.stdout);
    let (http_p, https_p, socks_p) = parse_scutil_proxy_output(&raw);
    let mut envs = Vec::new();
    if let Some(ref h) = http_p {
        envs.push(("HTTP_PROXY".to_string(), h.clone()));
        envs.push(("http_proxy".to_string(), h.clone()));
    }
    if let Some(ref hs) = https_p {
        envs.push(("HTTPS_PROXY".to_string(), hs.clone()));
        envs.push(("https_proxy".to_string(), hs.clone()));
    }
    if http_p.is_none() && https_p.is_none() {
        if let Some(ref s) = socks_p {
            envs.push(("ALL_PROXY".to_string(), s.clone()));
            envs.push(("all_proxy".to_string(), s.clone()));
        }
    }
    if !envs.is_empty() {
        let no_proxy = "127.0.0.1,localhost,*.local,10.0.0.0/8,172.16.0.0/12,192.168.0.0/16,100.64.0.0/10";
        envs.push(("NO_PROXY".to_string(), no_proxy.to_string()));
        envs.push(("no_proxy".to_string(), no_proxy.to_string()));
    }
    envs
}

#[cfg(not(any(target_os = "ios", target_os = "android")))]
async fn probe_local_gateway_health(port: i64) -> Option<Value> {
    let client = Client::builder()
        .no_proxy()
        .connect_timeout(Duration::from_millis(300))
        .timeout(Duration::from_millis(450))
        .build()
        .ok()?;
    let url = format!("http://127.0.0.1:{port}/health");
    let resp = client.get(&url).send().await.ok()?;
    if !resp.status().is_success() {
        return None;
    }
    let val = resp.json::<Value>().await.ok()?;
    if val.get("ok").and_then(|v| v.as_bool()) == Some(true)
        && val.get("service").and_then(|v| v.as_str()) == Some("readerq_codex_gateway")
    {
        Some(val)
    } else {
        None
    }
}

#[cfg(not(any(target_os = "ios", target_os = "android")))]
async fn get_cached_codex_version(bin: &Path) -> Option<String> {
    let bin_str = bin.display().to_string();
    if let Ok(t) = GATEWAY_TELEMETRY.lock() {
        if let Some((fetched_at, ref cached_bin, ref cached_ver)) = t.cached_codex_version {
            if cached_bin == &bin_str && fetched_at.elapsed() < Duration::from_secs(120) {
                return cached_ver.clone();
            }
        }
    }
    let env_path = augmented_desktop_path();
    let ver = tokio::process::Command::new(bin)
        .arg("--version")
        .env("PATH", &env_path)
        .output()
        .await
        .ok()
        .map(|o| String::from_utf8_lossy(&o.stdout).trim().to_string())
        .filter(|s| !s.is_empty());
    if let Ok(mut t) = GATEWAY_TELEMETRY.lock() {
        t.cached_codex_version = Some((Instant::now(), bin_str, ver.clone()));
    }
    ver
}

#[cfg(not(any(target_os = "ios", target_os = "android")))]
fn get_cached_network_endpoints(port: i64) -> (Vec<String>, Vec<String>, Option<String>) {
    if let Ok(t) = GATEWAY_TELEMETRY.lock() {
        if let Some((fetched_at, cached_port, ref lan, ref ts, ref dns)) = t.cached_endpoints {
            if cached_port == port && fetched_at.elapsed() < Duration::from_secs(15) {
                return (lan.clone(), ts.clone(), dns.clone());
            }
        }
    }
    let (lan, ts, dns) = detect_network_endpoints(port);
    if let Ok(mut t) = GATEWAY_TELEMETRY.lock() {
        t.cached_endpoints = Some((Instant::now(), port, lan.clone(), ts.clone(), dns.clone()));
    }
    (lan, ts, dns)
}

#[cfg(not(any(target_os = "ios", target_os = "android")))]
fn record_oss_beacon_result(res: &Result<()>) {
    if let Ok(mut t) = GATEWAY_TELEMETRY.lock() {
        match res {
            Ok(()) => {
                t.last_oss_beacon_ok_ms = chrono::Utc::now().timestamp_millis();
                t.last_oss_beacon_error = None;
            }
            Err(e) => {
                t.last_oss_beacon_error = Some(e.to_string());
            }
        }
    }
}

#[cfg(not(any(target_os = "ios", target_os = "android")))]
pub async fn run_standalone_codex_daemon(db_path: PathBuf) -> Result<()> {
    set_standalone_daemon_mode(true);
    {
        let conn = open_db(&db_path)?;
        let settings = get_settings(&conn)?;
        if !settings.desktop_gateway_enabled {
            return Err(anyhow!(
                "桌面智能体网关已在设置中关闭 (desktop_gateway_enabled=false)，守护进程退出"
            ));
        }
    }

    let state = ensure_desktop_gateway_state(&db_path).await?;
    if state
        .get("delegated_to_external_daemon")
        .and_then(|v| v.as_bool())
        == Some(true)
    {
        let ext_pid = state
            .get("external_pid")
            .and_then(|v| v.as_u64())
            .unwrap_or(0);
        return Err(anyhow!(
            "端口已被另一个 ReaderQ Codex 网关实例占用 (pid={ext_pid})，放弃重复启动"
        ));
    }

    let port = state
        .get("port")
        .and_then(|v| v.as_i64())
        .unwrap_or(17890);
    let settings = open_db(&db_path).and_then(|c| get_settings(&c))?;
    let codex_ready = resolve_codex_binary(&settings).is_some();
    let oss_ok = settings.oss_relay_enabled && oss_config_from_settings(&settings).is_ok();

    println!("READERQ_DAEMON_READY port={port}");
    let _ = std::io::Write::flush(&mut std::io::stdout());
    eprintln!(
        "[readerq-codex-daemon] started pid={} port={} codex_ready={} oss_relay_ready={} db={}",
        std::process::id(),
        port,
        codex_ready,
        oss_ok,
        db_path.display()
    );

    #[cfg(unix)]
    {
        let mut sigterm =
            tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate())
                .context("注册 SIGTERM 信号监听失败")?;
        tokio::select! {
            _ = tokio::signal::ctrl_c() => {
                eprintln!("[readerq-codex-daemon] received SIGINT, shutting down...");
            }
            _ = sigterm.recv() => {
                eprintln!("[readerq-codex-daemon] received SIGTERM, shutting down...");
            }
        }
    }
    #[cfg(not(unix))]
    {
        let _ = tokio::signal::ctrl_c().await;
        eprintln!("[readerq-codex-daemon] received shutdown signal");
    }

    if let Ok(mut guard) = GATEWAY_SHUTDOWN.lock() {
        if let Some((_, stop_flag)) = guard.take() {
            stop_flag.store(true, Ordering::Relaxed);
        }
    }
    tokio::time::sleep(Duration::from_millis(120)).await;
    Ok(())
}

pub fn is_desktop_gateway_running() -> bool {
    GATEWAY_SHUTDOWN
        .lock()
        .ok()
        .and_then(|g| g.as_ref().map(|(_, flag)| !flag.load(Ordering::Relaxed)))
        .unwrap_or(false)
}

pub async fn ensure_desktop_gateway_state(db_path: &Path) -> Result<Value> {
    #[cfg(any(target_os = "ios", target_os = "android"))]
    {
        let _ = db_path;
        return Ok(json!({ "running": false }));
    }

    #[cfg(not(any(target_os = "ios", target_os = "android")))]
    {
        let mut settings = {
            let conn = open_db(db_path)?;
            get_settings(&conn)?
        };

        if !settings.desktop_gateway_enabled {
            if let Ok(mut guard) = GATEWAY_SHUTDOWN.lock() {
                if let Some((_, stop_flag)) = guard.take() {
                    stop_flag.store(true, Ordering::Relaxed);
                }
            }
            return Ok(json!({ "running": false }));
        }

        let port = settings.desktop_gateway_port.clamp(1024, 65535);
        let lan_urls = detect_local_ipv4_urls(port);

        // If another ReaderQ Codex gateway (e.g. standalone menu-bar daemon) already owns this port,
        // politely yield instead of competing for the port or duplicating OSS relay polling.
        if !is_desktop_gateway_running() {
            if let Some(ext_health) = probe_local_gateway_health(port).await {
                let ext_pid = ext_health.get("pid").and_then(|v| v.as_u64()).unwrap_or(0);
                if ext_pid != std::process::id() as u64 {
                    let is_daemon = ext_health
                        .get("standalone_daemon")
                        .and_then(|v| v.as_bool())
                        .unwrap_or(false);
                    return Ok(json!({
                        "running": true,
                        "port": port,
                        "lan_urls": lan_urls,
                        "delegated_to_external_daemon": true,
                        "external_pid": ext_pid,
                        "standalone_daemon": is_daemon,
                    }));
                }
            }
        }

        // Zero-typing auto-provisioning: auto-generate random token & populate primary LAN URL if missing!
        let mut auto_updates = HashMap::new();
        let token = match settings
            .desktop_gateway_token
            .as_deref()
            .map(|s| s.trim().to_string())
            .filter(|s| !s.is_empty())
        {
            Some(t) => t,
            None => {
                let mut rnd = [0u8; 12];
                rand::thread_rng().fill_bytes(&mut rnd);
                let gen_tok = format!("rqgw_{}", hex::encode(rnd));
                auto_updates.insert("desktop_gateway_token".to_string(), gen_tok.clone());
                settings.desktop_gateway_token = Some(gen_tok.clone());
                gen_tok
            }
        };
        if let Some(first_lan) = lan_urls.first() {
            let cur_mobile = settings.mobile_gateway_url.as_deref().unwrap_or("").trim();
            if cur_mobile.is_empty() || cur_mobile.contains("198.18.") || cur_mobile.contains("198.19.") {
                auto_updates.insert("mobile_gateway_url".to_string(), first_lan.clone());
                settings.mobile_gateway_url = Some(first_lan.clone());
            }
        }
        if !auto_updates.is_empty() {
            if let Ok(conn) = open_db(db_path) {
                let _ = save_settings_map(&conn, &auto_updates);
            }
        }

        // Refresh encrypted OSS beacon immediately when OSS relay is enabled!
    if settings.oss_relay_enabled {
        if let Err(e) = publish_desktop_oss_beacon(&settings, port, &token).await {
            record_oss_beacon_result(&Err(e));
        }
    }

        if let Ok(guard) = GATEWAY_SHUTDOWN.lock() {
            if let Some((cur_port, ref flag)) = *guard {
                if cur_port == port && !flag.load(Ordering::Relaxed) {
                    return Ok(json!({ "running": true, "port": port, "lan_urls": lan_urls }));
                }
            }
        }

        // Stop previous listener & relay worker if port changed
        if let Ok(mut guard) = GATEWAY_SHUTDOWN.lock() {
            if let Some((_, old_flag)) = guard.take() {
                old_flag.store(true, Ordering::Relaxed);
            }
        }

        let listener = tokio::net::TcpListener::bind(format!("0.0.0.0:{port}"))
            .await
            .with_context(|| format!("无法监听桌面智能体网关端口 {port}"))?;
        let stop_flag = Arc::new(AtomicBool::new(false));
        if let Ok(mut guard) = GATEWAY_SHUTDOWN.lock() {
            *guard = Some((port, stop_flag.clone()));
        }

        // 1. Spawn LAN/Tailscale TCP HTTP Server
        let db_tcp = db_path.to_path_buf();
        let stop_tcp = stop_flag.clone();
        tokio::spawn(async move {
            loop {
                if stop_tcp.load(Ordering::Relaxed) {
                    break;
                }
                let accept_res = tokio::select! {
                    r = listener.accept() => r,
                    _ = tokio::time::sleep(Duration::from_millis(400)) => continue,
                };
                let Ok((mut socket, peer_addr)) = accept_res else {
                    continue;
                };
                let db_req = db_tcp.clone();
                let peer_ip = peer_addr.ip();
                tokio::spawn(async move {
                    let _ = handle_gateway_http_conn(&mut socket, &db_req, peer_ip).await;
                });
            }
        });

        // 2. Spawn Aliyun OSS Encrypted Beacon & 5G Outdoor Relay Worker
        let db_relay = db_path.to_path_buf();
        let stop_relay = stop_flag.clone();
        tokio::spawn(async move {
            run_desktop_oss_relay_loop(db_relay, port, stop_relay).await;
        });

        Ok(json!({ "running": true, "port": port, "lan_urls": lan_urls }))
    }
}

#[cfg(not(any(target_os = "ios", target_os = "android")))]
async fn publish_desktop_oss_beacon(settings: &AppSettings, port: i64, token: &str) -> Result<()> {
    if !settings.oss_relay_enabled {
        return Ok(());
    }
    let cfg = oss_config_from_settings(settings)?;
    let client = build_http_client()?;
    let (lan_urls, mut tailscale_urls, _) = detect_network_endpoints(port);
    if let Some(custom_ts) = settings
        .tailscale_gateway_url
        .as_deref()
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
    {
        if !tailscale_urls.contains(&custom_ts) {
            tailscale_urls.insert(0, custom_ts);
        }
    }
    let (codex_models, effective_default_model, _) = list_local_codex_models_catalog();
    let beacon = json!({
        "updated_at_ms": chrono::Utc::now().timestamp_millis(),
        "lan_urls": lan_urls,
        "tailscale_urls": tailscale_urls,
        "token": token,
        "codex_ready": resolve_codex_binary(settings).is_some(),
        "codex_models": codex_models,
        "effective_default_model": effective_default_model,
    });
    let enc = relay_encrypt_json(&cfg, &beacon)?;
    let put_res = oss_put_bytes(
        &client,
        &cfg,
        &relay_key(&cfg, "mac_beacon.enc"),
        "application/octet-stream",
        enc,
    )
    .await;
    let unit_res = put_res.map(|_| ());
    record_oss_beacon_result(&unit_res);
    unit_res?;
    Ok(())
}

#[cfg(not(any(target_os = "ios", target_os = "android")))]
async fn run_desktop_oss_relay_loop(db_path: PathBuf, port: i64, stop_flag: Arc<AtomicBool>) {
    let mut last_beacon = Instant::now() - Duration::from_secs(60);
    let Ok(client) = build_http_client() else {
        return;
    };

    loop {
        if stop_flag.load(Ordering::Relaxed) {
            break;
        }

        let settings_opt = open_db(&db_path).and_then(|c| get_settings(&c)).ok();
        if let Some(settings) = settings_opt {
            if !settings.desktop_gateway_enabled {
                break;
            }
            if !settings.oss_relay_enabled {
                tokio::time::sleep(Duration::from_millis(2500)).await;
                continue;
            }
            if let Ok(cfg) = oss_config_from_settings(&settings) {
                let tok = settings
                    .desktop_gateway_token
                    .clone()
                    .unwrap_or_default();
                if last_beacon.elapsed() >= Duration::from_secs(24) {
                    if let Err(e) = publish_desktop_oss_beacon(&settings, port, &tok).await {
                        record_oss_beacon_result(&Err(e));
                    }
                    last_beacon = Instant::now();
                }

                // Check encrypted pending_queue.enc for 5G mobile relay tasks
                if resolve_codex_binary(&settings).is_some() {
                    let q_key = relay_key(&cfg, "pending_queue.enc");
                    if let Ok(Some(q_blob)) = oss_get_bytes(&client, &cfg, &q_key).await {
                        if let Ok(q_val) = relay_decrypt_json(&cfg, &q_blob) {
                            if let Some(arr) = q_val.as_array() {
                                let now_ms = chrono::Utc::now().timestamp_millis();
                                let mut fresh_ids: Vec<Value> = arr
                                    .iter()
                                    .filter(|item| {
                                        let ts = item
                                            .get("created_at_ms")
                                            .and_then(|v| v.as_i64())
                                            .unwrap_or(0);
                                        now_ms - ts < 90_000
                                    })
                                    .cloned()
                                    .collect();

                                if !fresh_ids.is_empty() {
                                    let claimed = fresh_ids.remove(0);
                                    if let Ok(rem_enc) =
                                        relay_encrypt_json(&cfg, &Value::Array(fresh_ids))
                                    {
                                        let _ = oss_put_bytes(
                                            &client,
                                            &cfg,
                                            &q_key,
                                            "application/octet-stream",
                                            rem_enc,
                                        )
                                        .await;
                                    }
                                    if let Some(req_id) =
                                        claimed.get("req_id").and_then(|v| v.as_str())
                                    {
                                        let db_job = db_path.clone();
                                        let cfg_job = cfg.clone();
                                        let settings_job = settings.clone();
                                        let req_id_owned = req_id.to_string();
                                        tokio::spawn(async move {
                                            let _ = execute_claimed_oss_relay_job(
                                                &db_job,
                                                &settings_job,
                                                &cfg_job,
                                                &req_id_owned,
                                            )
                                            .await;
                                        });
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        tokio::time::sleep(Duration::from_millis(1600)).await;
    }
}

#[cfg(not(any(target_os = "ios", target_os = "android")))]
async fn execute_claimed_oss_relay_job(
    db_path: &Path,
    settings: &AppSettings,
    cfg: &OssConfig,
    req_id: &str,
) -> Result<()> {
    let mut job_guard = ActiveJobGuard::start("oss_relay");
    let client = build_http_client()?;
    let req_key = relay_key(cfg, &format!("req_{req_id}.enc"));
    let resp_key = relay_key(cfg, &format!("resp_{req_id}.enc"));

    let Some(req_blob) = oss_get_bytes(&client, cfg, &req_key).await? else {
        return Ok(());
    };
    let req_json = relay_decrypt_json(cfg, &req_blob)?;
    let job_kind = req_json
        .get("kind")
        .and_then(|v| v.as_str())
        .unwrap_or("run");

    if job_kind == "generate_image" {
        let ack = relay_encrypt_json(
            cfg,
            &json!({
                "status": "running",
                "tool_steps": [{
                    "step_id": "oss_relay_ack",
                    "tool_name": "oss_relay",
                    "label": "☁️ 家中 Mac Codex image-2 已接单，正在绘制全彩中文信息图…",
                    "status": "running",
                    "detail": "",
                }],
            }),
        )?;
        let _ = oss_put_bytes(&client, cfg, &resp_key, "application/octet-stream", ack).await;

        let mut img_payload = req_json.get("payload").cloned().unwrap_or_else(|| json!({}));
        if let Some(obj) = img_payload.as_object_mut() {
            obj.remove("session_id");
        }
        let cancel = Arc::new(AtomicBool::new(false));
        let gen_res =
            crate::agent_image::generate_visual_asset(db_path, &img_payload, cancel, |_| {}).await;
        let final_payload = match gen_res {
            Ok(asset) => {
                job_guard.mark_success();
                use base64::Engine;
                let png_b64 = asset
                    .local_path
                    .as_deref()
                    .and_then(|p| std::fs::read(p).ok())
                    .filter(|b| b.len() <= 4_200_000)
                    .map(|b| base64::engine::general_purpose::STANDARD.encode(b));
                json!({
                    "status": "done",
                    "ok": true,
                    "oss_url": asset.oss_url,
                    "png_base64": png_b64,
                    "prompt": asset.prompt,
                    "title": asset.title,
                })
            }
            Err(e) => json!({
                "status": "error",
                "ok": false,
                "error": e.to_string(),
            }),
        };
        let final_enc = relay_encrypt_json(cfg, &final_payload)?;
        let _ = oss_put_bytes(&client, cfg, &resp_key, "application/octet-stream", final_enc).await;
        let _ = oss_delete_object(&client, cfg, &req_key).await;
        return Ok(());
    }

    let prompt = req_json
        .get("prompt")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .to_string();
    let allow_write = req_json
        .get("allow_sandbox_write")
        .and_then(|v| v.as_bool())
        .unwrap_or(false);

    // Acknowledge pickup immediately so mobile knows Mac is awake and actively executing!
    let ack = relay_encrypt_json(
        cfg,
        &json!({
            "status": "running",
            "tool_steps": [{
                "step_id": "oss_relay_ack",
                "tool_name": "oss_relay",
                "label": "☁️ 家中 Mac Codex 已接单，正在深度推理…",
                "status": "running",
                "detail": "",
            }],
        }),
    )?;
    let _ = oss_put_bytes(&client, cfg, &resp_key, "application/octet-stream", ack).await;

    let cancel = Arc::new(AtomicBool::new(false));
    let exec_res = run_codex_exec_stream(db_path, settings, &prompt, allow_write, None, cancel, |_| {}).await;
    let final_payload = match exec_res {
        Ok(mut out) => {
            job_guard.mark_success();
            let mut remote_assets = Vec::new();
            if !out.generated_image_paths.is_empty() {
                let assets = crate::agent_image::materialize_exec_images_to_assets(
                    db_path,
                    settings,
                    None,
                    "Codex 智能体对话配图",
                    &prompt,
                    &out.generated_image_paths,
                    &mut |evt| {
                        if let Some(step) = evt
                            .get("step")
                            .and_then(|v| serde_json::from_value::<AgentToolStep>(v.clone()).ok())
                        {
                            upsert_step_in_vec(&mut out.tool_steps, step);
                        }
                    },
                )
                .await;
                for mut a in assets {
                    a.local_path = None;
                    remote_assets.push(a);
                }
            }
            json!({
                "status": "done",
                "ok": true,
                "text": out.text,
                "tool_steps": out.tool_steps,
                "generated_assets": remote_assets,
            })
        }
        Err(e) => json!({
            "status": "error",
            "ok": false,
            "error": e.to_string(),
        }),
    };
    let final_enc = relay_encrypt_json(cfg, &final_payload)?;
    let _ = oss_put_bytes(&client, cfg, &resp_key, "application/octet-stream", final_enc).await;
    let _ = oss_delete_object(&client, cfg, &req_key).await;
    Ok(())
}

#[cfg(not(any(target_os = "ios", target_os = "android")))]
async fn handle_gateway_http_conn(
    socket: &mut tokio::net::TcpStream,
    db_path: &Path,
    peer_ip: std::net::IpAddr,
) -> Result<()> {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};

    let mut raw_bytes: Vec<u8> = Vec::with_capacity(16384);
    let mut chunk = [0u8; 16384];
    let mut header_end_opt: Option<usize> = None;
    let mut expected_total_len: Option<usize> = None;

    loop {
        let n = socket.read(&mut chunk).await?;
        if n == 0 {
            break;
        }
        raw_bytes.extend_from_slice(&chunk[..n]);

        if header_end_opt.is_none() {
            if let Some(pos) = raw_bytes.windows(4).position(|w| w == b"\r\n\r\n") {
                header_end_opt = Some(pos);
                let head_str = String::from_utf8_lossy(&raw_bytes[..pos]);
                let mut content_len = 0usize;
                for line in head_str.lines() {
                    if let Some((k, v)) = line.split_once(':') {
                        if k.trim().eq_ignore_ascii_case("content-length") {
                            content_len = v.trim().parse::<usize>().unwrap_or(0);
                        }
                    }
                }
                expected_total_len = Some(pos + 4 + content_len);
            }
        }

        if let Some(total) = expected_total_len {
            if raw_bytes.len() >= total || raw_bytes.len() > 2 * 1024 * 1024 {
                break;
            }
        } else if raw_bytes.len() > 65536 {
            break;
        }
    }

    if raw_bytes.is_empty() {
        return Ok(());
    }
    let header_end = header_end_opt.unwrap_or(raw_bytes.len());
    let head = String::from_utf8_lossy(&raw_bytes[..header_end]);
    let mut lines = head.lines();
    let req_line = lines.next().unwrap_or("");

    if req_line.starts_with("GET /health") {
        let resp_body = json!({
            "ok": true,
            "service": "readerq_codex_gateway",
            "pid": std::process::id(),
            "standalone_daemon": is_standalone_daemon_mode(),
        })
        .to_string();
        let resp = format!(
            "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
            resp_body.len(),
            resp_body
        );
        socket.write_all(resp.as_bytes()).await?;
        return Ok(());
    }

    // Loopback-only management endpoints for the macOS menu-bar companion app (never expose secrets).
    if req_line.starts_with("GET /v1/daemon/status")
        || req_line.starts_with("POST /v1/daemon/heartbeat")
    {
        if !is_loopback_ip(peer_ip) {
            let body = json!({ "ok": false, "error": "Loopback access only" }).to_string();
            let resp = format!(
                "HTTP/1.1 403 Forbidden\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                body.len(),
                body
            );
            socket.write_all(resp.as_bytes()).await?;
            return Ok(());
        }

        let settings = open_db(db_path).and_then(|conn| get_settings(&conn))?;
        let port = settings.desktop_gateway_port.clamp(1024, 65535);

        if req_line.starts_with("POST /v1/daemon/heartbeat") {
            let tok = settings
                .desktop_gateway_token
                .clone()
                .unwrap_or_default();
            let beacon_res = publish_desktop_oss_beacon(&settings, port, &tok).await;
            if let Err(ref e) = beacon_res {
                record_oss_beacon_result(&Err(anyhow!("{e}")));
            }
            let (last_ok_ms, last_err) = GATEWAY_TELEMETRY
                .lock()
                .map(|t| (t.last_oss_beacon_ok_ms, t.last_oss_beacon_error.clone()))
                .unwrap_or((0, None));
            let body = match beacon_res {
                Ok(()) => json!({
                    "ok": true,
                    "last_oss_beacon_ok_ms": last_ok_ms,
                    "error": Value::Null,
                }),
                Err(e) => json!({
                    "ok": false,
                    "last_oss_beacon_ok_ms": last_ok_ms,
                    "error": last_err.unwrap_or_else(|| e.to_string()),
                }),
            }
            .to_string();
            let resp = format!(
                "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                body.len(),
                body
            );
            socket.write_all(resp.as_bytes()).await?;
            return Ok(());
        }

        let codex_bin = resolve_codex_binary(&settings);
        let codex_ready = codex_bin.is_some();
        let codex_path = codex_bin.as_ref().map(|p| p.display().to_string());
        let codex_version = match codex_bin.as_deref() {
            Some(bin) => get_cached_codex_version(bin).await,
            None => None,
        };
        let (_, effective_default_model, _) = list_local_codex_models_catalog();
        let (lan_urls, tailscale_urls, tailscale_dns_name) = get_cached_network_endpoints(port);
        let oss_configured = oss_config_from_settings(&settings).is_ok();
        let now_ms = chrono::Utc::now().timestamp_millis();
        let body = {
            let t = GATEWAY_TELEMETRY
                .lock()
                .map(|g| {
                    (
                        g.started_at_ms,
                        g.last_oss_beacon_ok_ms,
                        g.last_oss_beacon_error.clone(),
                        g.active_jobs,
                        g.completed_jobs,
                        g.failed_jobs,
                        g.last_job_at_ms,
                        g.last_job_channel.clone(),
                    )
                })
                .unwrap_or((now_ms, 0, None, 0, 0, 0, 0, None));
            let uptime_secs = ((now_ms - t.0) / 1000).max(0);
            let last_oss_beacon_age_secs = if t.1 > 0 {
                Value::from(((now_ms - t.1) / 1000).max(0))
            } else {
                Value::Null
            };
            json!({
                "ok": true,
                "pid": std::process::id(),
                "standalone_daemon": is_standalone_daemon_mode(),
                "port": port,
                "uptime_secs": uptime_secs,
                "codex_ready": codex_ready,
                "codex_path": codex_path,
                "codex_version": codex_version,
                "effective_default_model": effective_default_model,
                "lan_urls": lan_urls,
                "tailscale_urls": tailscale_urls,
                "tailscale_dns_name": tailscale_dns_name,
                "oss_relay_enabled": settings.oss_relay_enabled,
                "oss_relay_configured": oss_configured,
                "last_oss_beacon_ok_ms": t.1,
                "last_oss_beacon_age_secs": last_oss_beacon_age_secs,
                "last_oss_beacon_error": t.2,
                "active_jobs": t.3,
                "completed_jobs": t.4,
                "failed_jobs": t.5,
                "last_job_at_ms": t.6,
                "last_job_channel": t.7,
                "db_path": db_path.display().to_string(),
            })
            .to_string()
        };
        let resp = format!(
            "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
            body.len(),
            body
        );
        socket.write_all(resp.as_bytes()).await?;
        return Ok(());
    }

    let settings = {
        let conn = open_db(db_path)?;
        get_settings(&conn)?
    };
    if let Some(ref expected_tok) = settings
        .desktop_gateway_token
        .as_ref()
        .filter(|s| !s.trim().is_empty())
    {
        let expected_hdr = format!("Bearer {}", expected_tok.trim());
        let authorized = lines.any(|l| {
            let lower = l.to_lowercase();
            lower.starts_with("authorization:")
                && l.splitn(2, ':')
                    .nth(1)
                    .map(|v| v.trim() == expected_hdr)
                    .unwrap_or(false)
        });
        if !authorized {
            let body = json!({ "ok": false, "error": "Unauthorized gateway token" }).to_string();
            let resp = format!(
                "HTTP/1.1 401 Unauthorized\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                body.len(),
                body
            );
            socket.write_all(resp.as_bytes()).await?;
            return Ok(());
        }
    }

    if req_line.starts_with("POST /v1/agent/run") {
        let mut job_guard = ActiveJobGuard::start("http_gateway");
        let body_start = (header_end + 4).min(raw_bytes.len());
        let body_json: Value =
            serde_json::from_slice(&raw_bytes[body_start..]).unwrap_or_else(|_| json!({}));
        let prompt = body_json
            .get("prompt")
            .and_then(|v| v.as_str())
            .unwrap_or("");
        let allow_write = body_json
            .get("allow_sandbox_write")
            .and_then(|v| v.as_bool())
            .unwrap_or(false);

        let cancel = Arc::new(AtomicBool::new(false));
        let exec_res =
            run_codex_exec_stream(db_path, &settings, prompt, allow_write, None, cancel, |_| {})
                .await;
        let out_body = match exec_res {
            Ok(mut out) => {
                job_guard.mark_success();
                use base64::Engine;
                let mut remote_assets = Vec::new();
                let mut png_b64_by_id = serde_json::Map::new();
                if !out.generated_image_paths.is_empty() {
                    let assets = crate::agent_image::materialize_exec_images_to_assets(
                        db_path,
                        &settings,
                        None,
                        "Codex 智能体对话配图",
                        prompt,
                        &out.generated_image_paths,
                        &mut |evt| {
                            if let Some(step) = evt
                                .get("step")
                                .and_then(|v| serde_json::from_value::<AgentToolStep>(v.clone()).ok())
                            {
                                upsert_step_in_vec(&mut out.tool_steps, step);
                            }
                        },
                    )
                    .await;
                    for mut a in assets {
                        if a.oss_url.is_none() {
                            if let Some(ref lp) = a.local_path {
                                if let Ok(bytes) = std::fs::read(lp) {
                                    if bytes.len() <= 4_200_000 {
                                        png_b64_by_id.insert(
                                            a.id.clone(),
                                            Value::String(
                                                base64::engine::general_purpose::STANDARD
                                                    .encode(bytes),
                                            ),
                                        );
                                    }
                                }
                            }
                        }
                        a.local_path = None;
                        remote_assets.push(a);
                    }
                }
                json!({
                    "ok": true,
                    "text": out.text,
                    "tool_steps": out.tool_steps,
                    "generated_assets": remote_assets,
                    "png_base64_by_id": png_b64_by_id,
                    "engine_used": "desktop_gateway",
                })
                .to_string()
            }
            Err(e) => json!({ "ok": false, "error": e.to_string() }).to_string(),
        };
        let resp = format!(
            "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
            out_body.len(),
            out_body
        );
        socket.write_all(resp.as_bytes()).await?;
    } else if req_line.starts_with("POST /v1/agent/generate_image") {
        let mut job_guard = ActiveJobGuard::start("http_gateway");
        let body_start = (header_end + 4).min(raw_bytes.len());
        let mut body_json: Value =
            serde_json::from_slice(&raw_bytes[body_start..]).unwrap_or_else(|_| json!({}));
        if let Some(obj) = body_json.as_object_mut() {
            obj.remove("session_id");
        }
        let cancel = Arc::new(AtomicBool::new(false));
        let gen_res =
            crate::agent_image::generate_visual_asset(db_path, &body_json, cancel, |_| {}).await;
        let out_body = match gen_res {
            Ok(asset) => {
                job_guard.mark_success();
                use base64::Engine;
                let png_b64 = asset
                    .local_path
                    .as_deref()
                    .and_then(|p| std::fs::read(p).ok())
                    .map(|bytes| base64::engine::general_purpose::STANDARD.encode(bytes));
                json!({
                    "ok": true,
                    "oss_url": asset.oss_url,
                    "png_base64": png_b64,
                    "prompt": asset.prompt,
                    "title": asset.title,
                })
                .to_string()
            }
            Err(e) => json!({ "ok": false, "error": e.to_string() }).to_string(),
        };
        let resp = format!(
            "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
            out_body.len(),
            out_body
        );
        socket.write_all(resp.as_bytes()).await?;
    }

    Ok(())
}

#[cfg(any(target_os = "ios", target_os = "android"))]
async fn call_lan_gateway_url(
    db_path: &Path,
    gw_url: &str,
    token: Option<&str>,
    prompt: &str,
    allow_sandbox_write: bool,
) -> Result<AgentExecutionOutput> {
    use base64::Engine;
    // Fast 1.4s TCP connect timeout so 5G cellular never hangs waiting for a home LAN IP!
    let client = Client::builder()
        .connect_timeout(Duration::from_millis(1400))
        .read_timeout(Duration::from_secs(180))
        .timeout(Duration::from_secs(300))
        .build()?;
    let endpoint = format!("{}/v1/agent/run", gw_url.trim_end_matches('/'));
    let mut req = client.post(&endpoint).json(&json!({
        "prompt": prompt,
        "allow_sandbox_write": allow_sandbox_write,
    }));
    if let Some(tok) = token.filter(|s| !s.trim().is_empty()) {
        req = req.bearer_auth(tok.trim());
    }
    let resp = req.send().await.context("局域网直连未响应")?;
    if !resp.status().is_success() {
        return Err(anyhow!("桌面端网关响应异常: HTTP {}", resp.status()));
    }
    let val: Value = resp.json().await?;
    if val.get("ok").and_then(|v| v.as_bool()) != Some(true) {
        let err = val
            .get("error")
            .and_then(|v| v.as_str())
            .unwrap_or("网关执行失败");
        return Err(anyhow!("{err}"));
    }
    let text = val
        .get("text")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .to_string();
    let steps: Vec<AgentToolStep> = val
        .get("tool_steps")
        .and_then(|v| serde_json::from_value(v.clone()).ok())
        .unwrap_or_default();
    let mut generated_assets: Vec<crate::models::GeneratedAsset> = val
        .get("generated_assets")
        .and_then(|v| serde_json::from_value(v.clone()).ok())
        .unwrap_or_default();
    if let Some(b64_map) = val.get("png_base64_by_id").and_then(|v| v.as_object()) {
        if let Ok(sandbox_dir) = agent_sandbox_dir(db_path) {
            let assets_dir = sandbox_dir.join("assets");
            let _ = std::fs::create_dir_all(&assets_dir);
            for a in &mut generated_assets {
                if let Some(b64_str) = b64_map.get(&a.id).and_then(|v| v.as_str()) {
                    if let Ok(bytes) = base64::engine::general_purpose::STANDARD.decode(b64_str) {
                        let dst = assets_dir.join(format!("{}.png", a.id));
                        if std::fs::write(&dst, bytes).is_ok() {
                            a.local_path = Some(dst.display().to_string());
                        }
                    }
                }
            }
        }
    }
    if !generated_assets.is_empty() {
        if let Ok(conn) = open_db(db_path) {
            for a in &generated_assets {
                let _ = crate::agent_store::merge_remote_asset(&conn, a);
            }
        }
    }
    Ok(AgentExecutionOutput {
        text,
        tool_steps: steps,
        engine_used: "desktop_gateway".to_string(),
        generated_image_paths: Vec::new(),
        generated_assets,
    })
}

#[cfg(any(target_os = "ios", target_os = "android"))]
async fn call_oss_encrypted_relay<F>(
    db_path: &Path,
    settings: &AppSettings,
    prompt: &str,
    allow_sandbox_write: bool,
    cancel: Arc<AtomicBool>,
    mut on_event: F,
) -> Result<AgentExecutionOutput>
where
    F: FnMut(Value),
{
    let cfg = oss_config_from_settings(settings)?;
    let client = build_http_client()?;
    let mut rnd = [0u8; 6];
    rand::thread_rng().fill_bytes(&mut rnd);
    let req_id = format!("{}_{}", chrono::Utc::now().timestamp_millis(), hex::encode(rnd));
    let req_key = relay_key(&cfg, &format!("req_{req_id}.enc"));
    let resp_key = relay_key(&cfg, &format!("resp_{req_id}.enc"));
    let q_key = relay_key(&cfg, "pending_queue.enc");

    let req_enc = relay_encrypt_json(
        &cfg,
        &json!({
            "req_id": req_id,
            "prompt": prompt,
            "allow_sandbox_write": allow_sandbox_write,
            "created_at_ms": chrono::Utc::now().timestamp_millis(),
        }),
    )?;
    oss_put_bytes(&client, &cfg, &req_key, "application/octet-stream", req_enc).await?;

    // Append to encrypted pending_queue.enc
    let mut queue_arr: Vec<Value> = match oss_get_bytes(&client, &cfg, &q_key).await? {
        Some(blob) => relay_decrypt_json(&cfg, &blob)
            .ok()
            .and_then(|v| v.as_array().cloned())
            .unwrap_or_default(),
        None => Vec::new(),
    };
    let now_ms = chrono::Utc::now().timestamp_millis();
    queue_arr.retain(|item| {
        now_ms - item.get("created_at_ms").and_then(|v| v.as_i64()).unwrap_or(0) < 90_000
    });
    queue_arr.push(json!({
        "req_id": req_id,
        "created_at_ms": now_ms,
    }));
    let q_enc = relay_encrypt_json(&cfg, &Value::Array(queue_arr))?;
    oss_put_bytes(&client, &cfg, &q_key, "application/octet-stream", q_enc).await?;

    on_event(json!({
        "event": "tool_step",
        "step": AgentToolStep {
            step_id: "oss_relay_send".to_string(),
            tool_name: "oss_relay".to_string(),
            label: "☁️ 5G 异地加密中继：已派发至家中 Mac Codex…".to_string(),
            status: "running".to_string(),
            detail: "".to_string(),
            duration_ms: None,
        }
    }));

    let started = Instant::now();
    let mut mac_acknowledged = false;

    loop {
        if cancel.load(Ordering::Relaxed) {
            let _ = oss_delete_object(&client, &cfg, &req_key).await;
            let _ = oss_delete_object(&client, &cfg, &resp_key).await;
            return Err(anyhow!("智能体任务已取消"));
        }

        // Fast 7.5s pickup watchdog if Mac just went to sleep after its last heartbeat!
        if !mac_acknowledged && started.elapsed() > Duration::from_millis(7500) {
            let _ = oss_delete_object(&client, &cfg, &req_key).await;
            return Err(anyhow!("家中 Mac 刚进入休眠未响应中继，已切换内置引擎"));
        }
        if started.elapsed() > Duration::from_secs(240) {
            let _ = oss_delete_object(&client, &cfg, &resp_key).await;
            return Err(anyhow!("异地 Codex 中继执行超时"));
        }

        tokio::time::sleep(Duration::from_millis(900)).await;

        if let Ok(Some(resp_blob)) = oss_get_bytes(&client, &cfg, &resp_key).await {
            if let Ok(resp_json) = relay_decrypt_json(&cfg, &resp_blob) {
                let status = resp_json
                    .get("status")
                    .and_then(|v| v.as_str())
                    .unwrap_or("");
                if status == "running" {
                    mac_acknowledged = true;
                    on_event(json!({
                        "event": "tool_step",
                        "step": AgentToolStep {
                            step_id: "oss_relay_send".to_string(),
                            tool_name: "oss_relay".to_string(),
                            label: "☁️ 家中 Mac Codex 正在深度推理与检索…".to_string(),
                            status: "running".to_string(),
                            detail: "".to_string(),
                            duration_ms: None,
                        }
                    }));
                } else if status == "done" {
                    let _ = oss_delete_object(&client, &cfg, &resp_key).await;
                    let text = resp_json
                        .get("text")
                        .and_then(|v| v.as_str())
                        .unwrap_or("")
                        .to_string();
                    let steps: Vec<AgentToolStep> = resp_json
                        .get("tool_steps")
                        .and_then(|v| serde_json::from_value(v.clone()).ok())
                        .unwrap_or_default();
                    let generated_assets: Vec<crate::models::GeneratedAsset> = resp_json
                        .get("generated_assets")
                        .and_then(|v| serde_json::from_value(v.clone()).ok())
                        .unwrap_or_default();
                    if !generated_assets.is_empty() {
                        if let Ok(conn) = open_db(db_path) {
                            for a in &generated_assets {
                                let _ = crate::agent_store::merge_remote_asset(&conn, a);
                            }
                        }
                    }
                    on_event(json!({
                        "event": "tool_step",
                        "step": AgentToolStep {
                            step_id: "oss_relay_send".to_string(),
                            tool_name: "oss_relay".to_string(),
                            label: "☁️ 已由家中 Mac Codex 完成推理并加密回传".to_string(),
                            status: "done".to_string(),
                            detail: "".to_string(),
                            duration_ms: Some(started.elapsed().as_millis() as i64),
                        }
                    }));
                    for s in &steps {
                        on_event(json!({ "event": "tool_step", "step": s }));
                    }
                    on_event(json!({ "event": "chunk", "text": text }));
                    return Ok(AgentExecutionOutput {
                        text,
                        tool_steps: steps,
                        engine_used: "oss_relay_codex".to_string(),
                        generated_image_paths: Vec::new(),
                        generated_assets,
                    });
                } else if status == "error" {
                    let _ = oss_delete_object(&client, &cfg, &resp_key).await;
                    let err_msg = resp_json
                        .get("error")
                        .and_then(|v| v.as_str())
                        .unwrap_or("Mac Codex 中继执行失败");
                    return Err(anyhow!("{err_msg}"));
                }
            }
        }
    }
}

/// Primary entry point for all ReaderQ Agent tasks:
/// Automatically dispatches to Desktop Codex CLI -> Mobile LAN Direct -> 5G Aliyun OSS Encrypted Relay -> Built-in Rust Tool Agent!
pub async fn run_smart_agent<F>(
    db_path: &Path,
    settings: &AppSettings,
    system_prompt: &str,
    user_prompt: &str,
    codex_composite_prompt: &str,
    history: Vec<Value>,
    allow_sandbox_write: bool,
    output_schema_json: Option<&Value>,
    cancel: Arc<AtomicBool>,
    mut on_event: F,
) -> Result<AgentExecutionOutput>
where
    F: FnMut(Value),
{
    let mode = settings.agent_mode.as_str();

    // 1. Desktop: Try local Codex CLI first unless `builtin_only`
    #[cfg(not(any(target_os = "ios", target_os = "android")))]
    if mode != "builtin_only" {
        if resolve_codex_binary(settings).is_some() {
            on_event(json!({
                "event": "engine_selected",
                "engine": "codex_cli",
                "label": "本机 Codex + MCP",
            }));
            match run_codex_exec_stream(
                db_path,
                settings,
                codex_composite_prompt,
                allow_sandbox_write,
                output_schema_json,
                cancel.clone(),
                &mut on_event,
            )
            .await
            {
                Ok(out) => return Ok(out),
                Err(e) => {
                    if mode == "codex_only" || cancel.load(Ordering::Relaxed) {
                        return Err(e);
                    }
                    on_event(json!({
                        "event": "tool_step",
                        "step": AgentToolStep {
                            step_id: "codex_fallback".to_string(),
                            tool_name: "fallback".to_string(),
                            label: "本机 Codex 暂不可用，已平滑切换至内置智能体引擎".to_string(),
                            status: "done".to_string(),
                            detail: e.to_string(),
                            duration_ms: None,
                        }
                    }));
                }
            }
        } else if mode == "codex_only" {
            return Err(anyhow!("当前设置为「仅使用本机 Codex」，但未检测到 codex 可执行文件"));
        }
    }

    // 2. Mobile (`iOS` / `Android`): Auto-discover Mac LAN Direct (<5ms) -> Tailscale Direct -> 5G Aliyun OSS Encrypted Relay!
    #[cfg(any(target_os = "ios", target_os = "android"))]
    if mode != "builtin_only" {
        let beacon = if settings.oss_relay_enabled {
            fetch_mac_beacon_fast(settings).await
        } else {
            None
        };
        let now_ms = chrono::Utc::now().timestamp_millis();

        let mut lan_candidates: Vec<String> = Vec::new();
        for opt_u in [&settings.mobile_gateway_url, &settings.tailscale_gateway_url] {
            if let Some(u) = opt_u
                .as_deref()
                .map(|s| s.trim().to_string())
                .filter(|s| !s.is_empty() && !s.contains("198.18.") && !s.contains("198.19."))
            {
                if !lan_candidates.contains(&u) {
                    lan_candidates.push(u);
                }
            }
        }
        let mut eff_token = settings
            .desktop_gateway_token
            .as_deref()
            .map(|s| s.trim().to_string())
            .filter(|s| !s.is_empty());
        let mut mac_oss_online = false;

        if let Some(ref b) = beacon {
            let ts = b.get("updated_at_ms").and_then(|v| v.as_i64()).unwrap_or(0);
            let codex_ok = b.get("codex_ready").and_then(|v| v.as_bool()).unwrap_or(true);
            mac_oss_online = codex_ok && (now_ms - ts) <= 55_000;
            if let Some(tok) = b
                .get("token")
                .and_then(|v| v.as_str())
                .map(|s| s.trim().to_string())
                .filter(|s| !s.is_empty())
            {
                eff_token = Some(tok);
            }
            for key in ["lan_urls", "tailscale_urls"] {
                if let Some(arr) = b.get(key).and_then(|v| v.as_array()) {
                    for x in arr {
                        if let Some(s) = x.as_str() {
                            let st = s.trim().to_string();
                            if !st.is_empty()
                                && !st.contains("198.18.")
                                && !st.contains("198.19.")
                                && !lan_candidates.contains(&st)
                            {
                                lan_candidates.push(st);
                            }
                        }
                    }
                }
            }
        }

        // 2a. Try sub-5ms LAN / Tailscale Direct first (1.4s fast connect timeout)
        let mut last_bridge_err: Option<anyhow::Error> = None;
        for cand in &lan_candidates {
            match call_lan_gateway_url(
                db_path,
                cand,
                eff_token.as_deref(),
                codex_composite_prompt,
                allow_sandbox_write,
            )
            .await
            {
                Ok(mut out) => {
                    let is_ts = is_tailscale_endpoint(cand);
                    let refined_engine = if is_ts {
                        "tailscale_gateway"
                    } else {
                        "lan_gateway"
                    };
                    out.engine_used = refined_engine.to_string();
                    on_event(json!({
                        "event": "engine_selected",
                        "engine": refined_engine,
                        "label": if is_ts {
                            "Mac Codex · Tailscale 直连"
                        } else {
                            "Mac Codex · 局域网直连"
                        },
                    }));
                    on_event(json!({
                        "event": "tool_step",
                        "step": AgentToolStep {
                            step_id: "lan_direct".to_string(),
                            tool_name: refined_engine.to_string(),
                            label: if is_ts {
                                "🌐 已通过 Tailscale 专网直连 Mac Codex 完成推理"
                            } else {
                                "⚡ 已通过同网直连由 Mac Codex 完成推理"
                            }.to_string(),
                            status: "done".to_string(),
                            detail: cand.clone(),
                            duration_ms: None,
                        }
                    }));
                    for s in &out.tool_steps {
                        on_event(json!({ "event": "tool_step", "step": s }));
                    }
                    on_event(json!({ "event": "chunk", "text": out.text }));
                    return Ok(out);
                }
                Err(e) => {
                    last_bridge_err = Some(e);
                }
            }
        }

        // 2b. If LAN/Tailscale not reachable (e.g. outdoor 5G without Tailscale!) AND OSS relay enabled & fresh (<55s)
        if mac_oss_online && settings.oss_relay_enabled {
            on_event(json!({
                "event": "engine_selected",
                "engine": "oss_relay_codex",
                "label": "Mac Codex · OSS 加密中继",
            }));
            match call_oss_encrypted_relay(
                db_path,
                settings,
                codex_composite_prompt,
                allow_sandbox_write,
                cancel.clone(),
                &mut on_event,
            )
            .await
            {
                Ok(out) => return Ok(out),
                Err(e) => {
                    last_bridge_err = Some(e);
                }
            }
        }

        if mode == "codex_only" {
            return Err(last_bridge_err.unwrap_or_else(|| {
                anyhow!("家中 Mac 当前处于合盖休眠或离线状态，无法调用远程 Codex（建议切换为「双模自适应」以在 Mac 离线时自动启用内置引擎）")
            }));
        }
    }

    // 3. Universal Fallback: Built-in Rust Multi-Step Tool-Calling Agent
    let _ = output_schema_json;
    run_builtin_tool_agent_stream(
        db_path,
        settings,
        system_prompt,
        user_prompt,
        history,
        cancel,
        on_event,
    )
    .await
}

/// Mobile-to-Mac Bridge for Codex Native `image-2` (`image_gen`) Image Generation:
/// Tries LAN/Tailscale HTTP Gateway (`POST /v1/agent/generate_image`) first, then Aliyun OSS 5G Encrypted Relay (`kind: "generate_image"`).
#[cfg(any(target_os = "ios", target_os = "android"))]
pub async fn try_remote_mac_codex_image_gen<F>(
    settings: &AppSettings,
    payload: &Value,
    cancel: Arc<AtomicBool>,
    on_event: &mut F,
) -> Result<(Option<Vec<u8>>, Option<String>, String)>
where
    F: FnMut(Value),
{
    use base64::Engine;

    let beacon = if settings.oss_relay_enabled {
        fetch_mac_beacon_fast(settings).await
    } else {
        None
    };
    let now_ms = chrono::Utc::now().timestamp_millis();

    let mut lan_candidates: Vec<String> = Vec::new();
    for opt_u in [&settings.mobile_gateway_url, &settings.tailscale_gateway_url] {
        if let Some(u) = opt_u
            .as_deref()
            .map(|s| s.trim().to_string())
            .filter(|s| !s.is_empty() && !s.contains("198.18.") && !s.contains("198.19."))
        {
            if !lan_candidates.contains(&u) {
                lan_candidates.push(u);
            }
        }
    }
    let mut eff_token = settings
        .desktop_gateway_token
        .as_deref()
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty());
    let mut mac_oss_online = false;

    if let Some(ref b) = beacon {
        let ts = b.get("updated_at_ms").and_then(|v| v.as_i64()).unwrap_or(0);
        let codex_ok = b.get("codex_ready").and_then(|v| v.as_bool()).unwrap_or(true);
        mac_oss_online = codex_ok && (now_ms - ts) <= 55_000;
        if let Some(tok) = b
            .get("token")
            .and_then(|v| v.as_str())
            .map(|s| s.trim().to_string())
            .filter(|s| !s.is_empty())
        {
            eff_token = Some(tok);
        }
        for key in ["lan_urls", "tailscale_urls"] {
            if let Some(arr) = b.get(key).and_then(|v| v.as_array()) {
                for x in arr {
                    if let Some(s) = x.as_str() {
                        let st = s.trim().to_string();
                        if !st.is_empty()
                            && !st.contains("198.18.")
                            && !st.contains("198.19.")
                            && !lan_candidates.contains(&st)
                        {
                            lan_candidates.push(st);
                        }
                    }
                }
            }
        }
    }

    let mut clean_payload = payload.clone();
    if let Some(obj) = clean_payload.as_object_mut() {
        obj.remove("session_id");
    }

    // 1. Try LAN / Tailscale Direct (`POST /v1/agent/generate_image`)
    if !lan_candidates.is_empty() {
        let client = Client::builder()
            .connect_timeout(Duration::from_millis(1500))
            .read_timeout(Duration::from_secs(240))
            .timeout(Duration::from_secs(300))
            .build()?;

        for cand in &lan_candidates {
            let probe = format!("{}/health", cand.trim_end_matches('/'));
            let reachable = client
                .get(&probe)
                .timeout(Duration::from_millis(1400))
                .send()
                .await
                .map(|r| r.status().is_success())
                .unwrap_or(false);
            if !reachable {
                continue;
            }

            let is_ts = is_tailscale_endpoint(cand);
            on_event(json!({
                "event": "tool_step",
                "step": AgentToolStep {
                    step_id: "mac_img_bridge".to_string(),
                    tool_name: "codex_image_gen".to_string(),
                    label: if is_ts {
                        "🌐 已通过 Tailscale 专网唤醒远程 Mac Codex image-2 绘制全彩信息图…"
                    } else {
                        "⚡ 已通过局域网直连唤醒 Mac Codex image-2 绘制全彩信息图…"
                    }.to_string(),
                    status: "running".to_string(),
                    detail: cand.clone(),
                    duration_ms: None,
                }
            }));

            let endpoint = format!("{}/v1/agent/generate_image", cand.trim_end_matches('/'));
            let mut req = client.post(&endpoint).json(&clean_payload);
            if let Some(ref tok) = eff_token {
                req = req.bearer_auth(tok);
            }
            if let Ok(resp) = req.send().await {
                if resp.status().is_success() {
                    if let Ok(val) = resp.json::<Value>().await {
                        if val.get("ok").and_then(|v| v.as_bool()) == Some(true) {
                            let png_bytes = val
                                .get("png_base64")
                                .and_then(|v| v.as_str())
                                .and_then(|b64| {
                                    base64::engine::general_purpose::STANDARD.decode(b64).ok()
                                });
                            let oss_url = val
                                .get("oss_url")
                                .and_then(|v| v.as_str())
                                .map(|s| s.to_string())
                                .filter(|s| !s.is_empty());
                            let prompt_used = val
                                .get("prompt")
                                .and_then(|v| v.as_str())
                                .unwrap_or("")
                                .to_string();
                            on_event(json!({
                                "event": "tool_step",
                                "step": AgentToolStep {
                                    step_id: "mac_img_bridge".to_string(),
                                    tool_name: "codex_image_gen".to_string(),
                                    label: "🎨 Mac Codex image-2 已完成全彩信息图生成并回传".to_string(),
                                    status: "done".to_string(),
                                    detail: cand.clone(),
                                    duration_ms: None,
                                }
                            }));
                            return Ok((png_bytes, oss_url, prompt_used));
                        }
                    }
                }
            }
        }
    }

    // 2. Try Aliyun OSS 5G Encrypted Relay (`kind: "generate_image"`)
    if mac_oss_online && settings.oss_relay_enabled {
        let cfg = oss_config_from_settings(settings)?;
        let client = build_http_client()?;
        let mut rnd = [0u8; 6];
        rand::thread_rng().fill_bytes(&mut rnd);
        let req_id = format!("img_{}_{}", chrono::Utc::now().timestamp_millis(), hex::encode(rnd));
        let req_key = relay_key(&cfg, &format!("req_{req_id}.enc"));
        let resp_key = relay_key(&cfg, &format!("resp_{req_id}.enc"));
        let q_key = relay_key(&cfg, "pending_queue.enc");

        let req_enc = relay_encrypt_json(
            &cfg,
            &json!({
                "req_id": req_id,
                "kind": "generate_image",
                "payload": clean_payload,
                "created_at_ms": chrono::Utc::now().timestamp_millis(),
            }),
        )?;
        oss_put_bytes(&client, &cfg, &req_key, "application/octet-stream", req_enc).await?;

        let mut queue_arr: Vec<Value> = match oss_get_bytes(&client, &cfg, &q_key).await? {
            Some(blob) => relay_decrypt_json(&cfg, &blob)
                .ok()
                .and_then(|v| v.as_array().cloned())
                .unwrap_or_default(),
            None => Vec::new(),
        };
        let cur_ms = chrono::Utc::now().timestamp_millis();
        queue_arr.retain(|item| {
            cur_ms - item.get("created_at_ms").and_then(|v| v.as_i64()).unwrap_or(0) < 90_000
        });
        queue_arr.push(json!({ "req_id": req_id, "created_at_ms": cur_ms }));
        let q_enc = relay_encrypt_json(&cfg, &Value::Array(queue_arr))?;
        oss_put_bytes(&client, &cfg, &q_key, "application/octet-stream", q_enc).await?;

        on_event(json!({
            "event": "tool_step",
            "step": AgentToolStep {
                step_id: "mac_img_bridge".to_string(),
                tool_name: "oss_relay".to_string(),
                label: "☁️ 5G 异地加密中继：已派发至家中 Mac Codex image-2 绘图…".to_string(),
                status: "running".to_string(),
                detail: "".to_string(),
                duration_ms: None,
            }
        }));

        let started = Instant::now();
        let mut acked = false;
        loop {
            if cancel.load(Ordering::Relaxed) {
                let _ = oss_delete_object(&client, &cfg, &req_key).await;
                let _ = oss_delete_object(&client, &cfg, &resp_key).await;
                return Err(anyhow!("生图任务已取消"));
            }
            if !acked && started.elapsed() > Duration::from_millis(8500) {
                let _ = oss_delete_object(&client, &cfg, &req_key).await;
                return Err(anyhow!("远程 Mac 未响应生图中继"));
            }
            if started.elapsed() > Duration::from_secs(260) {
                let _ = oss_delete_object(&client, &cfg, &resp_key).await;
                return Err(anyhow!("远程 Mac Codex image-2 生图超时"));
            }
            tokio::time::sleep(Duration::from_millis(1100)).await;
            if let Ok(Some(resp_blob)) = oss_get_bytes(&client, &cfg, &resp_key).await {
                if let Ok(resp_json) = relay_decrypt_json(&cfg, &resp_blob) {
                    let st = resp_json.get("status").and_then(|v| v.as_str()).unwrap_or("");
                    if st == "running" {
                        acked = true;
                        on_event(json!({
                            "event": "tool_step",
                            "step": AgentToolStep {
                                step_id: "mac_img_bridge".to_string(),
                                tool_name: "oss_relay".to_string(),
                                label: "☁️ 家中 Mac Codex image-2 正在绘制全彩中文信息图（约 25~50s）…".to_string(),
                                status: "running".to_string(),
                                detail: "".to_string(),
                                duration_ms: None,
                            }
                        }));
                    } else if st == "done" {
                        let _ = oss_delete_object(&client, &cfg, &resp_key).await;
                        let oss_url = resp_json
                            .get("oss_url")
                            .and_then(|v| v.as_str())
                            .map(|s| s.to_string())
                            .filter(|s| !s.is_empty());
                        let prompt_used = resp_json
                            .get("prompt")
                            .and_then(|v| v.as_str())
                            .unwrap_or("")
                            .to_string();
                        let mut dl_bytes = None;
                        if let Some(ref u) = oss_url {
                            if let Ok(r) = client.get(u).send().await {
                                if let Ok(b) = r.bytes().await {
                                    dl_bytes = Some(b.to_vec());
                                }
                            }
                        }
                        on_event(json!({
                            "event": "tool_step",
                            "step": AgentToolStep {
                                step_id: "mac_img_bridge".to_string(),
                                tool_name: "oss_relay".to_string(),
                                label: "🎨 家中 Mac Codex image-2 已完成全彩信息图绘制并同步回手机".to_string(),
                                status: "done".to_string(),
                                detail: "".to_string(),
                                duration_ms: Some(started.elapsed().as_millis() as i64),
                            }
                        }));
                        return Ok((dl_bytes, oss_url, prompt_used));
                    } else if st == "error" {
                        let _ = oss_delete_object(&client, &cfg, &resp_key).await;
                        let em = resp_json
                            .get("error")
                            .and_then(|v| v.as_str())
                            .unwrap_or("Mac Codex image-2 生图失败");
                        return Err(anyhow!("{em}"));
                    }
                }
            }
        }
    }

    Err(anyhow!("未连接到在线的远程 Mac Codex image-2 网关"))
}

fn extract_first_json_object(raw: &str) -> Option<Value> {
    let trimmed = crate::html_ast::strip_llm_think_blocks(raw);
    if let Ok(v) = serde_json::from_str::<Value>(&trimmed) {
        if v.is_object() {
            return Some(v);
        }
    }
    let start = trimmed.find('{')?;
    let end = trimmed.rfind('}')?;
    if end <= start {
        return None;
    }
    serde_json::from_str::<Value>(&trimmed[start..=end])
        .ok()
        .filter(|v| v.is_object())
}

/// Surgical Codex Agent article noise cleaner:
/// Removes scraped website nav menus, logo banners, view/bookmark counters, embedded course/sponsor ads,
/// and footer QR/friend-link/ICP clutter strictly by block index (100% verbatim original prose & highlights preserved).
pub async fn clean_document_noise_with_agent<F>(
    db_path: &Path,
    payload: &Value,
    cancel: Arc<AtomicBool>,
    mut on_event: F,
) -> Result<crate::models::DocumentFull>
where
    F: FnMut(Value),
{
    use crate::db::{
        get_highlights_for_document, load_cleaned_body_spec, save_cleaned_body_spec,
        set_cleaned_body_active,
    };
    use crate::html_ast::{
        format_blocks_outline_for_cleaner, heuristic_clean_noise_indices, parse_html_to_blocks,
        parse_markdown_to_blocks, protected_highlight_block_indices,
        rebuild_blocks_excluding_indices,
    };
    use crate::models::CleanedBodySpec;
    use std::collections::HashSet;

    let doc_id = payload
        .get("document_id")
        .or_else(|| payload.get("id"))
        .and_then(|v| v.as_str())
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .ok_or_else(|| anyhow!("缺少 document_id"))?;
    let force = payload
        .get("force")
        .and_then(|v| v.as_bool())
        .unwrap_or(false);

    let (settings, full_doc, existing_spec, raw_plain, raw_blocks, highlights) = {
        let conn = open_db(db_path)?;
        let settings = get_settings(&conn)?;
        let full = get_document_full(&conn, doc_id)?
            .ok_or_else(|| anyhow!("未找到文档: {doc_id}"))?;
        let base_url = full.meta.source_url.as_deref().or(full.meta.url.as_deref());
        let (raw_plain, raw_blocks) = match full.html_content.as_deref() {
            Some(html) if !html.trim().is_empty() => parse_html_to_blocks(html, base_url),
            _ => parse_markdown_to_blocks(full.meta.summary.as_deref().unwrap_or(""), base_url),
        };
        let existing_spec = load_cleaned_body_spec(&conn, doc_id);
        let highlights = get_highlights_for_document(&conn, doc_id)?;
        (
            settings,
            full,
            existing_spec,
            raw_plain,
            raw_blocks,
            highlights,
        )
    };

    if raw_blocks.len() < 3 {
        return Ok(full_doc);
    }

    // Fast path: if already purified by a real Codex/AI agent (NOT heuristic_fallback) and `!force`,
    // just ensure active=true and return in 0ms! Old `heuristic_fallback` specs automatically upgrade!
    if !force {
        if let Some(ref spec) = existing_spec {
            let count_ok = spec.raw_block_count == 0 || spec.raw_block_count == raw_blocks.len();
            let is_heuristic = spec.engine_used.to_ascii_lowercase().contains("heuristic");
            if count_ok && !is_heuristic && !spec.remove_indices.is_empty() {
                let conn = open_db(db_path)?;
                if let Some(updated) = set_cleaned_body_active(&conn, doc_id, true)? {
                    return Ok(updated);
                }
            }
        }
    }

    let protected = protected_highlight_block_indices(&raw_plain, &raw_blocks, &highlights);
    let full_outline = format_blocks_outline_for_cleaner(&raw_blocks, &protected);
    let outline_for_prompt = if raw_blocks.len() <= 380 {
        full_outline
    } else {
        // For huge 380+ block documents, preserve first 180 + last 180 blocks where 99% of site chrome lives,
        // plus any mid-article short link/ad candidate blocks!
        let lines: Vec<&str> = full_outline.lines().collect();
        let mut picked = Vec::with_capacity(380);
        for (i, line) in lines.iter().enumerate() {
            if i < 180
                || i + 180 >= lines.len()
                || line.contains("links=")
                || line.contains("image")
                || line.contains("二维码")
                || line.contains("训练营")
                || line.contains("私教课")
            {
                picked.push(*line);
            }
        }
        picked.join("\n")
    };

    on_event(json!({
        "event": "status",
        "label": "✨ Codex 智能体正在定位正文起止边界并清理噪音…"
    }));

    // 100% OpenAI Strict JSON Schema compliant (NO `minItems`/`maxItems` which cause HTTP 400!)
    let schema = json!({
        "type": "object",
        "additionalProperties": false,
        "required": [
            "body_start_index",
            "body_end_index",
            "inline_remove_ranges",
            "summary_reason"
        ],
        "properties": {
            "body_start_index": { "type": "integer" },
            "body_end_index": { "type": "integer" },
            "inline_remove_ranges": {
                "type": "array",
                "items": {
                    "type": "object",
                    "additionalProperties": false,
                    "required": ["start", "end"],
                    "properties": {
                        "start": { "type": "integer" },
                        "end": { "type": "integer" }
                    }
                }
            },
            "summary_reason": { "type": "string" }
        }
    });

    let last_idx = raw_blocks.len().saturating_sub(1);
    let system_prompt = "你是 ReaderQ 精读排版「边界手术刀」净化智能体。\
你的唯一任务是：根据带编号的文章 AST 区块大纲，精准定位【真正文章正文的起止边界】以及【文中穿插广告区间】，输出严格符合 Schema 的纯 JSON。\n\n\
核心定位法则：\n\
1. `body_start_index`（整数，0 到 总区块数-1）：\n\
   - 填写【第一块真正属于文章正文的内容】的编号（例如文章题图/封面大图、编者按/导语、正文第一段，或正文第一章标题）。\n\
   - 所有编号 `< body_start_index` 的区块都会被一次性整体切掉！因此请果断跳过前面所有的：网站 Logo、顶部全局导航栏（首页/培训课程/分类浏览/活动讲座/问答/企业培训/AI社区/摸鱼等）、搜索/APP/下载二维码、VIP会员权益弹窗（如起点课堂会员权益/课程特权/直播特权/开通会员）、登录/注册引导弹窗、与文章标题重复的网页 title 行或二级标题行、作者小头像/认证角标、以及孤立的 `2026-09-07` / `1 评论` / `872 浏览` / `2 收藏` / `36 分钟` 等网页计数器碎屑！\n\
   - 如果文章开头本身就很干净，直接填 `0`。\n\
2. `body_end_index`（整数，body_start_index 到 总区块数-1）：\n\
   - 填写【最后一块真正属于文章正文的内容】的编号（通常是结论段或作者正文收尾句）。\n\
   - 所有编号 `> body_end_index` 的区块都会被一次性整体切掉！因此请果断切掉文末所有的：相关文章/推荐阅读列表、点赞收藏打赏/评论区引导、关于本站自我介绍、合作伙伴 Logo 墙、隐私政策/投稿须知/意见反馈/帮助中心、公众号/视频号二维码、友情链接、旗下品牌与 ICP 备案版权栏。\n\
   - 如果文章末尾本身就很干净，直接填最后一个区块编号。\n\
3. `inline_remove_ranges`（数组，元素为 `{\"start\": 起始编号, \"end\": 结束编号}`）：\n\
   - 仅用于剔除正文中途（`body_start_index` 与 `body_end_index` 之间）硬插进来的训练营卖课广告、扫码引流图、公众号关注引导。\n\
   - 如果正文中途没有穿插广告，返回 `[]`。\n\n\
铁律（违反即失败）：\n\
- 100% 保留文章自身的题图/正文插图、编者按/导语、所有正文段落、小标题、问答对话、引用、代码与表格，绝不误切任何一句作者正文！\n\
- 绝对不得切掉任何带有 `[PROTECTED_HIGHLIGHT]` 标记的区块！\n\
- `summary_reason` 用一句简短中文概括剔除了什么（如「已切除顶部站点导航/VIP登录弹窗与文末推荐/友情链接」；无噪音则填「正文已十分清爽，无需剔除」）。\n\
- 严禁调用任何命令行工具、文件工具或 MCP 工具，立即返回纯 JSON 对象！";

    let user_prompt = format!(
        "文章标题：{}\n来源站点：{}\n总区块数：{}（编号 0..={}）\n\n区块编号大纲：\n{}\n\n请立即输出纯 JSON（body_start_index, body_end_index, inline_remove_ranges, summary_reason）：",
        full_doc.meta.title,
        full_doc
            .meta
            .site_name
            .as_deref()
            .or(full_doc.meta.source.as_deref())
            .unwrap_or("未知来源"),
        raw_blocks.len(),
        last_idx,
        outline_for_prompt
    );
    let composite_prompt = format!("{system_prompt}\n\n---\n\n{user_prompt}");

    let agent_res = run_smart_agent(
        db_path,
        &settings,
        system_prompt,
        &user_prompt,
        &composite_prompt,
        Vec::new(),
        false,
        Some(&schema),
        cancel.clone(),
        |evt| on_event(evt),
    )
    .await;

    let mut chosen_set: HashSet<usize> = HashSet::new();
    let mut engine_used = String::new();
    let mut summary_reason = String::new();
    let mut parsed_from_agent = false;

    match agent_res {
        Ok(out) => {
            if let Some(val) = extract_first_json_object(&out.text) {
                let has_boundary =
                    val.get("body_start_index").is_some() || val.get("body_end_index").is_some();
                let has_legacy =
                    val.get("remove_ranges").is_some() || val.get("remove_indices").is_some();
                if has_boundary || has_legacy {
                    parsed_from_agent = true;
                    engine_used = out.engine_used;
                    summary_reason = val
                        .get("summary_reason")
                        .and_then(|v| v.as_str())
                        .unwrap_or("")
                        .trim()
                        .to_string();

                    if has_boundary {
                        let start_idx = val
                            .get("body_start_index")
                            .and_then(|v| v.as_i64())
                            .unwrap_or(0)
                            .clamp(0, last_idx as i64)
                            as usize;
                        let end_idx = val
                            .get("body_end_index")
                            .and_then(|v| v.as_i64())
                            .unwrap_or(last_idx as i64)
                            .clamp(start_idx as i64, last_idx as i64)
                            as usize;
                        for idx in 0..start_idx {
                            if !protected.contains(&idx) {
                                chosen_set.insert(idx);
                            }
                        }
                        if end_idx < last_idx {
                            for idx in (end_idx + 1)..=last_idx {
                                if !protected.contains(&idx) {
                                    chosen_set.insert(idx);
                                }
                            }
                        }
                    }

                    if let Some(ranges) = val
                        .get("inline_remove_ranges")
                        .and_then(|v| v.as_array())
                    {
                        for r in ranges {
                            let (a, b) = if let Some(obj) = r.as_object() {
                                (
                                    obj.get("start").and_then(|v| v.as_i64()).unwrap_or(-1),
                                    obj.get("end").and_then(|v| v.as_i64()).unwrap_or(-1),
                                )
                            } else if let Some(pair) = r.as_array() {
                                if pair.len() >= 2 {
                                    (
                                        pair[0].as_i64().unwrap_or(-1),
                                        pair[1].as_i64().unwrap_or(-1),
                                    )
                                } else {
                                    (-1, -1)
                                }
                            } else {
                                (-1, -1)
                            };
                            if a >= 0 && b >= a {
                                let st = a as usize;
                                let en = (b as usize).min(last_idx);
                                for idx in st..=en {
                                    if idx < raw_blocks.len() && !protected.contains(&idx) {
                                        chosen_set.insert(idx);
                                    }
                                }
                            }
                        }
                    }

                    // Backward-compatible support if a non-schema model returns legacy fields
                    if let Some(ranges) = val.get("remove_ranges").and_then(|v| v.as_array()) {
                        for r in ranges {
                            if let Some(pair) = r.as_array() {
                                if pair.len() >= 2 {
                                    let a = pair[0].as_i64().unwrap_or(-1);
                                    let b = pair[1].as_i64().unwrap_or(-1);
                                    if a >= 0 && b >= a {
                                        let st = a as usize;
                                        let en = (b as usize).min(last_idx);
                                        for idx in st..=en {
                                            if idx < raw_blocks.len() && !protected.contains(&idx) {
                                                chosen_set.insert(idx);
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                    if let Some(indices) = val.get("remove_indices").and_then(|v| v.as_array()) {
                        for item in indices {
                            if let Some(i) = item.as_i64() {
                                if i >= 0 {
                                    let idx = i as usize;
                                    if idx < raw_blocks.len() && !protected.contains(&idx) {
                                        chosen_set.insert(idx);
                                    }
                                }
                            }
                        }
                    }
                }
            } else {
                eprintln!("[ReaderQ] clean_article_noise: invalid JSON from agent: {}", &out.text.chars().take(240).collect::<String>());
            }
        }
        Err(e) => {
            eprintln!("[ReaderQ] clean_article_noise: agent error ({e}), falling back to boundary heuristic");
        }
    }

    // Fallback to upgraded boundary-aware structural cleaner ONLY if Codex & LLM were unreachable
    if !parsed_from_agent {
        let heur = heuristic_clean_noise_indices(&raw_blocks, &full_doc.meta.title, &protected);
        chosen_set = heur.into_iter().collect();
        engine_used = "heuristic_fallback".to_string();
        summary_reason = if chosen_set.is_empty() {
            "正文结构清爽，未发现站点导航或广告噪音".to_string()
        } else {
            format!("离线规则已临时切除 {} 处站点导航与页脚噪音", chosen_set.len())
        };
    }

    // Safety guardrail: never let an over-aggressive response wipe out actual article prose!
    if !chosen_set.is_empty() {
        let (rebuilt_plain, rebuilt_blocks) =
            rebuild_blocks_excluding_indices(&raw_blocks, &chosen_set);
        let raw_chars = raw_plain.chars().count();
        let kept_chars = rebuilt_plain.chars().count();
        if rebuilt_blocks.is_empty() || (raw_chars >= 160 && kept_chars < 80) {
            let heur =
                heuristic_clean_noise_indices(&raw_blocks, &full_doc.meta.title, &protected);
            chosen_set = heur.into_iter().collect();
            engine_used = "heuristic_fallback".to_string();
            summary_reason = format!("安全护栏已回退并切除 {} 处站点外围噪音", chosen_set.len());
        }
    }

    let mut sorted_indices: Vec<usize> = chosen_set.into_iter().collect();
    sorted_indices.sort_unstable();

    if summary_reason.is_empty() {
        summary_reason = if sorted_indices.is_empty() {
            "正文已十分清爽，无需剔除".to_string()
        } else {
            format!("已清理 {} 处无关栏目与推广噪音", sorted_indices.len())
        };
    }

    let is_real_agent = !engine_used.to_ascii_lowercase().contains("heuristic");
    let spec = CleanedBodySpec {
        active: !sorted_indices.is_empty(),
        remove_indices: sorted_indices,
        engine_used,
        summary_reason,
        raw_block_count: raw_blocks.len(),
        updated_at: chrono::Utc::now().to_rfc3339(),
    };

    let conn = open_db(db_path)?;
    save_cleaned_body_spec(&conn, doc_id, &spec)?;
    let result_doc =
        get_document_full(&conn, doc_id)?.ok_or_else(|| anyhow!("未找到净化后的文档"))?;

    // Background multi-device OSS sync when real Codex/AI purified the article!
    if is_real_agent {
        let bg_db = db_path.to_path_buf();
        tokio::spawn(async move {
            let _ = crate::oss_vault::sync_local_profile_with_oss_best_effort(&bg_db).await;
        });
    }

    Ok(result_doc)
}

#[cfg(test)]
mod tests {
    use super::*;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;

    #[test]
    fn test_extract_text_tool_calls_dsml_and_qwen() {
        let dsml_sample = r#"< | DSML | calls>
< | DSML | invoke
name="read_document_blocks">
< | DSML | parameter name="document_id"
string="true">01m541jveh7wk06tg38zf37e01<
/ | DSML | parameter>
< | DSML | parameter name="keyword_focus"
string="true">软件护城河 复制边界 兼容性 权限
</ | DSML | parameter>
</ | DSML | invoke>
< | DSML | invoke name="evil_shell_exec">
< | DSML | parameter name="cmd" string="true">rm -rf /</ | DSML | parameter>
</ | DSML | invoke>
</ | DSML | calls>"#;

        let calls = extract_text_tool_calls(dsml_sample);
        assert_eq!(calls.len(), 1);
        assert_eq!(calls[0].name, "read_document_blocks");
        assert_eq!(
            calls[0].arguments.get("document_id").and_then(|v| v.as_str()),
            Some("01m541jveh7wk06tg38zf37e01")
        );
        assert_eq!(
            calls[0].arguments.get("keyword_focus").and_then(|v| v.as_str()),
            Some("软件护城河 复制边界 兼容性 权限")
        );
        assert!(contains_raw_tool_markup(dsml_sample));

        let qwen_sample = r#"<tool_call>{"name":"search_knowledge_base","arguments":{"query":"护城河","limit":5}}</tool_call>"#;
        let q_calls = extract_text_tool_calls(qwen_sample);
        assert_eq!(q_calls.len(), 1);
        assert_eq!(q_calls[0].name, "search_knowledge_base");
        assert_eq!(q_calls[0].arguments.get("limit").and_then(|v| v.as_i64()), Some(5));
        assert!(contains_raw_tool_markup(qwen_sample));
    }

    #[tokio::test]
    async fn test_builtin_tool_agent_dsml_leak_recovery_with_mock_server() {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let req_count = Arc::new(std::sync::atomic::AtomicUsize::new(0));
        let seen_bodies: Arc<Mutex<Vec<Value>>> = Arc::new(Mutex::new(Vec::new()));

        let req_count_srv = req_count.clone();
        let seen_bodies_srv = seen_bodies.clone();
        let server = tokio::spawn(async move {
            loop {
                let Ok((mut sock, _)) = listener.accept().await else {
                    break;
                };
                let mut buf = Vec::new();
                let mut tmp = [0u8; 4096];
                let mut header_end = None;
                let mut content_len = 0usize;
                loop {
                    let n = match sock.read(&mut tmp).await {
                        Ok(n) if n > 0 => n,
                        _ => break,
                    };
                    buf.extend_from_slice(&tmp[..n]);
                    if header_end.is_none() {
                        if let Some(pos) = buf.windows(4).position(|w| w == b"\r\n\r\n") {
                            header_end = Some(pos + 4);
                            let hdr = String::from_utf8_lossy(&buf[..pos]);
                            for line in hdr.lines() {
                                if let Some((k, v)) = line.split_once(':') {
                                    if k.trim().eq_ignore_ascii_case("content-length") {
                                        content_len = v.trim().parse::<usize>().unwrap_or(0);
                                    }
                                }
                            }
                        }
                    }
                    if let Some(he) = header_end {
                        if buf.len() >= he + content_len {
                            break;
                        }
                    }
                }
                let body_json: Value = if let Some(he) = header_end {
                    serde_json::from_slice(&buf[he..]).unwrap_or_else(|_| json!({}))
                } else {
                    json!({})
                };
                seen_bodies_srv.lock().unwrap().push(body_json);
                let idx = req_count_srv.fetch_add(1, Ordering::SeqCst);

                let (content_type, body) = match idx {
                    // Round 0 (tools enabled): model leaks DSML into `content` instead of `tool_calls`
                    0 => {
                        let resp = json!({
                            "choices": [{
                                "message": {
                                    "role": "assistant",
                                    "content": "<｜DSML｜calls><｜DSML｜invoke name=\"get_work_research_topics\"></｜DSML｜invoke></｜DSML｜calls>"
                                }
                            }]
                        });
                        ("application/json", resp.to_string())
                    }
                    // Round 1 (tools enabled): return empty tool-call stop to transition to synthesis
                    1 => {
                        let resp = json!({
                            "choices": [{
                                "message": {
                                    "role": "assistant",
                                    "content": "<｜DSML｜calls><｜DSML｜invoke name=\"unknown_tool\"></｜DSML｜invoke></｜DSML｜calls>"
                                }
                            }]
                        });
                        ("application/json", resp.to_string())
                    }
                    // Synthesis attempt 1 (stream): model STILL leaks only DSML -> stripped empty -> must trigger retry!
                    2 => {
                        let sse = "data: {\"choices\":[{\"delta\":{\"content\":\"<｜DSML｜calls><｜DSML｜invoke name=\\\"read_document_blocks\\\"></｜DSML｜invoke></｜DSML｜calls>\"},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n";
                        ("text/event-stream", sse.to_string())
                    }
                    // Synthesis retry (stream): clean Chinese final answer
                    _ => {
                        let sse = "data: {\"choices\":[{\"delta\":{\"content\":\"核心结论：已成功完成跨库检索与自动收尾。\"},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n";
                        ("text/event-stream", sse.to_string())
                    }
                };
                let http_resp = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: {content_type}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
                let _ = sock.write_all(http_resp.as_bytes()).await;
            }
        });

        let tmp_db = std::env::temp_dir().join(format!(
            "rq_dsml_recovery_{}.db",
            chrono::Utc::now().timestamp_micros()
        ));
        {
            let _conn = open_db(&tmp_db).unwrap();
        }
        let mut settings = AppSettings::default();
        settings.openai_api_key = Some("sk-test-mock".to_string());
        settings.openai_base_url = Some(format!("http://{addr}/v1"));
        settings.openai_model = Some("deepseek-chat".to_string());

        let mut events = Vec::new();
        let out = run_builtin_tool_agent_stream(
            &tmp_db,
            &settings,
            "你是 ReaderQ 智能体。",
            "检索我的研究课题",
            Vec::new(),
            Arc::new(AtomicBool::new(false)),
            |evt| events.push(evt),
        )
        .await
        .unwrap();

        server.abort();
        let _ = std::fs::remove_file(&tmp_db);

        assert_eq!(out.engine_used, "rust_builtin");
        assert!(out.text.contains("核心结论：已成功完成跨库检索与自动收尾。"));
        assert!(!out.text.contains("DSML"));
        assert!(events.iter().any(|e| e.get("event").and_then(|v| v.as_str()) == Some("engine_selected")));
        assert!(events.iter().any(|e| {
            e.get("event").and_then(|v| v.as_str()) == Some("tool_step")
                && e.get("step").and_then(|s| s.get("tool_name")).and_then(|v| v.as_str()) == Some("get_work_research_topics")
        }));

        // Verify synthesis requests contain NO raw `role: "tool"` messages or `tool_calls`
        let bodies = seen_bodies.lock().unwrap();
        assert!(bodies.len() >= 4);
        let synth_msgs = bodies[2].get("messages").and_then(|v| v.as_array()).unwrap();
        assert!(synth_msgs.iter().all(|m| m.get("role").and_then(|v| v.as_str()) != Some("tool")));
        assert!(synth_msgs.iter().all(|m| m.get("tool_calls").is_none()));
    }

    #[cfg(not(any(target_os = "ios", target_os = "android")))]
    #[test]
    fn test_parse_scutil_proxy_output() {
        let sample = r#"
<dictionary> {
  HTTPEnable : 1
  HTTPPort : 7890
  HTTPProxy : 127.0.0.1
  HTTPSEnable : 1
  HTTPSPort : 7890
  HTTPSProxy : 127.0.0.1
  SOCKSEnable : 0
}
"#;
        let (http_p, https_p, socks_p) = parse_scutil_proxy_output(sample);
        assert_eq!(http_p.as_deref(), Some("http://127.0.0.1:7890"));
        assert_eq!(https_p.as_deref(), Some("http://127.0.0.1:7890"));
        assert_eq!(socks_p, None);

        let socks_only = r#"
<dictionary> {
  HTTPEnable : 0
  HTTPSEnable : 0
  SOCKSEnable : 1
  SOCKSProxy : 127.0.0.1
  SOCKSPort : 1080
}
"#;
        let (h2, hs2, s2) = parse_scutil_proxy_output(socks_only);
        assert_eq!(h2, None);
        assert_eq!(hs2, None);
        assert_eq!(s2.as_deref(), Some("socks5h://127.0.0.1:1080"));
    }

    #[cfg(not(any(target_os = "ios", target_os = "android")))]
    #[tokio::test]
    async fn test_daemon_status_loopback_enforcement_and_health() {
        let tmp_db = std::env::temp_dir().join(format!(
            "rq_daemon_status_{}.db",
            chrono::Utc::now().timestamp_micros()
        ));
        {
            let conn = open_db(&tmp_db).unwrap();
            let mut m = HashMap::new();
            m.insert("desktop_gateway_token".to_string(), "rqgw_secret_never_leak".to_string());
            m.insert("oss_relay_enabled".to_string(), "false".to_string());
            save_settings_map(&conn, &m).unwrap();
        }

        async fn send_raw(
            db_path: &Path,
            req: &str,
            peer_ip: std::net::IpAddr,
        ) -> String {
            use tokio::io::{AsyncReadExt, AsyncWriteExt};
            let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
            let addr = listener.local_addr().unwrap();
            let db_c = db_path.to_path_buf();
            let srv = tokio::spawn(async move {
                let (mut sock, _) = listener.accept().await.unwrap();
                let _ = handle_gateway_http_conn(&mut sock, &db_c, peer_ip).await;
            });
            let mut cli = tokio::net::TcpStream::connect(addr).await.unwrap();
            cli.write_all(req.as_bytes()).await.unwrap();
            let mut buf = String::new();
            cli.read_to_string(&mut buf).await.unwrap();
            let _ = srv.await;
            buf
        }

        let health_resp = send_raw(
            &tmp_db,
            "GET /health HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n",
            "192.168.1.5".parse().unwrap(),
        )
        .await;
        assert!(health_resp.starts_with("HTTP/1.1 200 OK"));
        assert!(health_resp.contains("\"service\":\"readerq_codex_gateway\""));

        let forbidden_resp = send_raw(
            &tmp_db,
            "GET /v1/daemon/status HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n",
            "192.168.1.5".parse().unwrap(),
        )
        .await;
        assert!(forbidden_resp.starts_with("HTTP/1.1 403 Forbidden"));

        let forbidden_hb = send_raw(
            &tmp_db,
            "POST /v1/daemon/heartbeat HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: 0\r\n\r\n",
            "10.0.0.2".parse().unwrap(),
        )
        .await;
        assert!(forbidden_hb.starts_with("HTTP/1.1 403 Forbidden"));

        let status_resp = send_raw(
            &tmp_db,
            "GET /v1/daemon/status HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n",
            "127.0.0.1".parse().unwrap(),
        )
        .await;
        assert!(status_resp.starts_with("HTTP/1.1 200 OK"));
        assert!(status_resp.contains("\"ok\":true"));
        assert!(!status_resp.contains("rqgw_secret_never_leak"));

        let _ = std::fs::remove_file(&tmp_db);
    }
}
