use crate::compression::{compress_text, decompress_text};
use crate::models::{
    AppSettings, ArticleQuest, CleanedBodySpec, DocWorkInsight, DocumentMeta, GeneratedAsset,
    OssConfig, SubtitleSegment, WorkTopic,
};
use aes_gcm::aead::{Aead, KeyInit};
use aes_gcm::{Aes256Gcm, Nonce};
use anyhow::{anyhow, Context, Result};
use base64::Engine;
use chrono::Utc;
use hmac::{Hmac, Mac};
use pbkdf2::pbkdf2_hmac;
use rand::RngCore;
use reqwest::Client;
use serde::{Deserialize, Serialize};
use sha1::Sha1;
use sha2::Sha256;
use std::collections::HashMap;
use std::path::Path;
use std::sync::{Mutex, OnceLock};
use std::time::{Duration, Instant, UNIX_EPOCH};
use url::Url;

type HmacSha1 = Hmac<Sha1>;

pub fn build_http_client() -> Result<Client> {
    Ok(Client::builder()
        .timeout(Duration::from_secs(35))
        .connect_timeout(Duration::from_secs(12))
        .tcp_keepalive(Duration::from_secs(30))
        .user_agent("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36")
        .build()?)
}

/// Dedicated long-lived HTTP client for LLM SSE streaming & reasoning models (`DeepSeek-R1`, `GPT-5`, `Claude` etc.).
/// Never aborts streaming bodies at 25s (`read_timeout = 90s` per chunk, total `timeout = 600s`)!
pub fn build_ai_http_client() -> Result<Client> {
    Ok(Client::builder()
        .connect_timeout(Duration::from_secs(15))
        .read_timeout(Duration::from_secs(90))
        .timeout(Duration::from_secs(600))
        .tcp_keepalive(Duration::from_secs(30))
        .user_agent("ReaderQ/2.0 (Native Rust AI Engine)")
        .build()?)
}

pub fn oss_config_from_settings(s: &AppSettings) -> Result<OssConfig> {
    let region = s
        .oss_region
        .as_deref()
        .filter(|v| !v.trim().is_empty())
        .ok_or_else(|| anyhow!("未配置阿里云 OSS Region"))?
        .trim()
        .to_string();
    let bucket = s
        .oss_bucket
        .as_deref()
        .filter(|v| !v.trim().is_empty())
        .ok_or_else(|| anyhow!("未配置阿里云 OSS Bucket"))?
        .trim()
        .to_string();
    let access_key_id = s
        .oss_access_key_id
        .as_deref()
        .filter(|v| !v.trim().is_empty() && !v.contains('•'))
        .ok_or_else(|| anyhow!("未配置有效的 OSS AccessKey ID"))?
        .trim()
        .to_string();
    let access_key_secret = s
        .oss_access_key_secret
        .as_deref()
        .filter(|v| !v.trim().is_empty() && !v.contains('•'))
        .ok_or_else(|| anyhow!("未配置有效的 OSS AccessKey Secret"))?
        .trim()
        .to_string();
    let path_prefix = s
        .oss_path_prefix
        .as_deref()
        .filter(|v| !v.trim().is_empty())
        .unwrap_or("readerq")
        .trim_matches('/')
        .to_string();
    let custom_domain = s
        .oss_custom_domain
        .as_deref()
        .map(str::trim)
        .filter(|v| {
            !v.is_empty()
                && !v.eq_ignore_ascii_case("null")
                && !v.eq_ignore_ascii_case("none")
                && !v.eq_ignore_ascii_case("undefined")
                && v.contains('.')
        })
        .map(|v| v.to_string());
    Ok(OssConfig {
        region,
        bucket,
        access_key_id,
        access_key_secret,
        custom_domain,
        path_prefix,
    })
}

fn sign_oss_v1(
    method: &str,
    content_type: &str,
    date_rfc2822: &str,
    bucket: &str,
    object_key: &str,
    ak: &str,
    sk: &str,
) -> Result<String> {
    let resource = format!("/{}/{}", bucket, object_key.trim_start_matches('/'));
    let string_to_sign = format!("{method}\n\n{content_type}\n{date_rfc2822}\n{resource}");
    let mut mac = <HmacSha1 as Mac>::new_from_slice(sk.as_bytes())
        .map_err(|_| anyhow!("Invalid OSS SecretKey"))?;
    mac.update(string_to_sign.as_bytes());
    let sig = base64::engine::general_purpose::STANDARD.encode(mac.finalize().into_bytes());
    Ok(format!("OSS {ak}:{sig}"))
}

fn oss_internal_endpoint(cfg: &OssConfig, object_key: &str) -> String {
    let clean_region = cfg.region.trim_end_matches(".aliyuncs.com");
    format!(
        "https://{}.{}.aliyuncs.com/{}",
        cfg.bucket,
        clean_region,
        object_key.trim_start_matches('/')
    )
}

pub fn oss_public_url(cfg: &OssConfig, object_key: &str) -> String {
    if let Some(ref domain) = cfg.custom_domain {
        let d = domain.trim_end_matches('/');
        if !d.is_empty() && !d.eq_ignore_ascii_case("null") && d.contains('.') {
            if d.starts_with("http://") || d.starts_with("https://") {
                return format!("{}/{}", d, object_key.trim_start_matches('/'));
            }
            return format!("https://{}/{}", d, object_key.trim_start_matches('/'));
        }
    }
    oss_internal_endpoint(cfg, object_key)
}

/// Repairs any historical `https://null/<key>` or `http://null/<key>` URL generated when
/// `oss_custom_domain` contained the literal `"null"` string.
pub fn heal_oss_url_with_settings(raw_url: &str, s: &AppSettings) -> String {
    let trimmed = raw_url.trim();
    for bad_prefix in ["https://null/", "http://null/"] {
        if let Some(rest) = trimmed.strip_prefix(bad_prefix) {
            if let Ok(cfg) = oss_config_from_settings(s) {
                return oss_public_url(&cfg, rest);
            }
            if let (Some(bucket), Some(region)) = (
                s.oss_bucket.as_deref().map(str::trim).filter(|v| !v.is_empty()),
                s.oss_region.as_deref().map(str::trim).filter(|v| !v.is_empty()),
            ) {
                let clean_reg = region.trim_end_matches(".aliyuncs.com");
                return format!("https://{bucket}.{clean_reg}.aliyuncs.com/{rest}");
            }
        }
    }
    trimmed.to_string()
}

/// Signed OSS PUT (always authenticates against standard OSS bucket endpoint so CNAME mismatch never breaks auth!).
pub async fn oss_put_bytes(
    client: &Client,
    cfg: &OssConfig,
    object_key: &str,
    content_type: &str,
    body: Vec<u8>,
) -> Result<String> {
    let date = Utc::now().format("%a, %d %b %Y %H:%M:%S GMT").to_string();
    let auth = sign_oss_v1(
        "PUT",
        content_type,
        &date,
        &cfg.bucket,
        object_key,
        &cfg.access_key_id,
        &cfg.access_key_secret,
    )?;
    let endpoint = oss_internal_endpoint(cfg, object_key);
    let resp = client
        .put(&endpoint)
        .header("Date", &date)
        .header("Content-Type", content_type)
        .header("Authorization", auth)
        .body(body)
        .send()
        .await
        .context("OSS PUT network failure")?;

    if !resp.status().is_success() {
        let status = resp.status();
        let text = resp.text().await.unwrap_or_default();
        return Err(anyhow!("OSS 上传失败 ({status}): {text}"));
    }
    Ok(oss_public_url(cfg, object_key))
}

/// Signed OSS GET (works 100% on private buckets without 403 errors! Returns None on 404).
pub async fn oss_get_bytes(
    client: &Client,
    cfg: &OssConfig,
    object_key: &str,
) -> Result<Option<Vec<u8>>> {
    let date = Utc::now().format("%a, %d %b %Y %H:%M:%S GMT").to_string();
    let auth = sign_oss_v1(
        "GET",
        "",
        &date,
        &cfg.bucket,
        object_key,
        &cfg.access_key_id,
        &cfg.access_key_secret,
    )?;
    let endpoint = oss_internal_endpoint(cfg, object_key);
    let resp = client
        .get(&endpoint)
        .header("Date", &date)
        .header("Authorization", auth)
        .send()
        .await
        .context("OSS GET network failure")?;

    if resp.status().as_u16() == 404 {
        return Ok(None);
    }
    if !resp.status().is_success() {
        let status = resp.status();
        let text = resp.text().await.unwrap_or_default();
        return Err(anyhow!("OSS 下载失败 ({status}): {text}"));
    }
    Ok(Some(resp.bytes().await?.to_vec()))
}

pub async fn oss_delete_object(
    client: &Client,
    cfg: &OssConfig,
    object_key: &str,
) -> Result<bool> {
    let date = Utc::now().format("%a, %d %b %Y %H:%M:%S GMT").to_string();
    let auth = sign_oss_v1(
        "DELETE",
        "",
        &date,
        &cfg.bucket,
        object_key,
        &cfg.access_key_id,
        &cfg.access_key_secret,
    )?;
    let endpoint = oss_internal_endpoint(cfg, object_key);
    let resp = client
        .delete(&endpoint)
        .header("Date", &date)
        .header("Authorization", auth)
        .send()
        .await
        .context("OSS DELETE network failure")?;
    Ok(resp.status().is_success() || resp.status().as_u16() == 404)
}

/// Full closed-loop Aliyun OSS diagnostic test (`PUT` -> `GET` verify -> `DELETE` cleanup -> optional CNAME check).
pub async fn test_oss_connection(client: &Client, cfg: &OssConfig) -> Result<serde_json::Value> {
    let started = std::time::Instant::now();
    let probe_key = format!(
        "{}/_healthcheck/probe_{}.json",
        cfg.path_prefix.trim_matches('/'),
        Utc::now().timestamp_millis()
    );
    let expected_payload = serde_json::json!({
        "probe": "readerq_oss_healthcheck",
        "bucket": cfg.bucket,
        "region": cfg.region,
        "ts": Utc::now().to_rfc3339(),
    })
    .to_string();

    let t_put = std::time::Instant::now();
    let public_url = oss_put_bytes(
        client,
        cfg,
        &probe_key,
        "application/json",
        expected_payload.as_bytes().to_vec(),
    )
    .await
    .map_err(|e| anyhow!("第 1 步【签名写入 PUT】失败：{e:#}"))?;
    let put_ms = t_put.elapsed().as_millis() as u64;

    let t_get = std::time::Instant::now();
    let fetched = oss_get_bytes(client, cfg, &probe_key)
        .await
        .map_err(|e| anyhow!("第 2 步【签名读取 GET】失败：{e:#}"))?
        .ok_or_else(|| anyhow!("第 2 步【签名读取 GET】返回 404，未读回刚写入的探针对象"))?;
    let get_ms = t_get.elapsed().as_millis() as u64;

    if fetched != expected_payload.as_bytes() {
        return Err(anyhow!("第 2 步【内容完整性校验】不一致"));
    }

    let mut custom_domain_note: Option<String> = None;
    if let Some(ref domain) = cfg.custom_domain.as_ref().filter(|d| !d.trim().is_empty()) {
        match client.head(&public_url).send().await {
            Ok(r) => {
                let code = r.status().as_u16();
                if r.status().is_success() {
                    custom_domain_note = Some(format!("自定义域名 {domain} 公网直连正常 (HTTP {code})"));
                } else if code == 403 {
                    custom_domain_note = Some(format!(
                        "自定义域名 {domain} 解析可达 (HTTP 403 私有桶保护生效)"
                    ));
                } else {
                    custom_domain_note = Some(format!("自定义域名 {domain} 返回 HTTP {code}"));
                }
            }
            Err(e) => {
                custom_domain_note = Some(format!("自定义域名 {domain} 访问异常：{e:#}"));
            }
        }
    }

    let cleaned = oss_delete_object(client, cfg, &probe_key).await.unwrap_or(false);
    let total_ms = started.elapsed().as_millis() as u64;

    Ok(serde_json::json!({
        "ok": true,
        "bucket": cfg.bucket,
        "region": cfg.region,
        "endpoint": format!("https://{}.{}.aliyuncs.com", cfg.bucket, cfg.region.trim_end_matches(".aliyuncs.com")),
        "put_ms": put_ms,
        "get_ms": get_ms,
        "total_ms": total_ms,
        "cleaned": cleaned,
        "custom_domain_note": custom_domain_note,
    }))
}

// ============================================================================
// End-to-End AES-256-GCM Encrypted Config Vault (6-Device One-Password Setup)
// ============================================================================

#[derive(Debug, Serialize, Deserialize)]
struct EncryptedVaultEnvelope {
    version: u8,
    kdf: String,
    iterations: u32,
    salt_b64: String,
    nonce_b64: String,
    ciphertext_b64: String,
    updated_at: String,
}

const PBKDF2_ITERS: u32 = 100_000;

pub fn encrypt_vault_payload(master_password: &str, plaintext_json: &str) -> Result<String> {
    if master_password.len() < 4 {
        return Err(anyhow!("主密码长度至少需要 4 个字符"));
    }
    let mut salt = [0u8; 16];
    let mut nonce_bytes = [0u8; 12];
    rand::thread_rng().fill_bytes(&mut salt);
    rand::thread_rng().fill_bytes(&mut nonce_bytes);

    let mut key = [0u8; 32];
    pbkdf2_hmac::<Sha256>(master_password.as_bytes(), &salt, PBKDF2_ITERS, &mut key);

    let cipher = Aes256Gcm::new_from_slice(&key).map_err(|_| anyhow!("Cipher init error"))?;
    let ciphertext = cipher
        .encrypt(Nonce::from_slice(&nonce_bytes), plaintext_json.as_bytes())
        .map_err(|_| anyhow!("AES-256-GCM 加密失败"))?;

    let env = EncryptedVaultEnvelope {
        version: 1,
        kdf: "PBKDF2-HMAC-SHA256".to_string(),
        iterations: PBKDF2_ITERS,
        salt_b64: base64::engine::general_purpose::STANDARD.encode(salt),
        nonce_b64: base64::engine::general_purpose::STANDARD.encode(nonce_bytes),
        ciphertext_b64: base64::engine::general_purpose::STANDARD.encode(ciphertext),
        updated_at: Utc::now().to_rfc3339(),
    };
    Ok(serde_json::to_string_pretty(&env)?)
}

pub fn decrypt_vault_payload(master_password: &str, envelope_json: &str) -> Result<String> {
    let env: EncryptedVaultEnvelope =
        serde_json::from_str(envelope_json).context("加密保险箱格式无效")?;
    let salt = base64::engine::general_purpose::STANDARD
        .decode(&env.salt_b64)
        .context("Invalid salt")?;
    let nonce_bytes = base64::engine::general_purpose::STANDARD
        .decode(&env.nonce_b64)
        .context("Invalid nonce")?;
    let ciphertext = base64::engine::general_purpose::STANDARD
        .decode(&env.ciphertext_b64)
        .context("Invalid ciphertext")?;

    let mut key = [0u8; 32];
    pbkdf2_hmac::<Sha256>(master_password.as_bytes(), &salt, env.iterations, &mut key);

    let cipher = Aes256Gcm::new_from_slice(&key).map_err(|_| anyhow!("Cipher init error"))?;
    let plain = cipher
        .decrypt(Nonce::from_slice(&nonce_bytes), ciphertext.as_ref())
        .map_err(|_| anyhow!("主密码错误或密文已损坏，解密失败"))?;
    Ok(String::from_utf8(plain)?)
}

pub async fn push_encrypted_settings_vault(
    client: &Client,
    settings: &AppSettings,
    master_password: &str,
) -> Result<String> {
    let cfg = oss_config_from_settings(settings)?;
    let json = serde_json::to_string(settings)?;
    let encrypted = encrypt_vault_payload(master_password, &json)?;
    let key = format!("{}/sync/vault.enc.json", cfg.path_prefix);
    oss_put_bytes(client, &cfg, &key, "application/json", encrypted.into_bytes()).await
}

pub async fn pull_encrypted_settings_vault(
    client: &Client,
    cfg: &OssConfig,
    master_password: &str,
) -> Result<AppSettings> {
    let key = format!("{}/sync/vault.enc.json", cfg.path_prefix);
    let bytes = oss_get_bytes(client, cfg, &key)
        .await?
        .ok_or_else(|| anyhow!("OSS 云端尚未存储加密配置保险箱"))?;
    let plain = decrypt_vault_payload(master_password, &String::from_utf8_lossy(&bytes))?;
    let mut remote: AppSettings = serde_json::from_str(&plain)?;
    // Ensure OSS credentials used to pull remain intact
    remote.oss_region = Some(cfg.region.clone());
    remote.oss_bucket = Some(cfg.bucket.clone());
    remote.oss_access_key_id = Some(cfg.access_key_id.clone());
    remote.oss_access_key_secret = Some(cfg.access_key_secret.clone());
    remote.oss_custom_domain = cfg.custom_domain.clone();
    remote.oss_path_prefix = Some(cfg.path_prefix.clone());
    Ok(remote)
}

// ============================================================================
// Conflict-Free Timestamp Merge Sync for ZenRead, DailyReview & Document Assets
// ============================================================================

const OSS_SYNCED_PREF_KEYS: &[&str] = &[
    "openai_base_url",
    "openai_model",
    "oss_path_prefix",
    "theme",
    "font_size",
    "line_height",
    "content_width",
    "font_family",
    "doc_list_mode",
    "cold_cache_quota_mb",
    "desktop_mirror_all_bodies",
    "auto_add_readerq_tag",
    "daily_review_target",
    "tts_provider",
    "tts_voice",
    "tts_speed",
    "tts_openai_reuse_ai_config",
    "tts_openai_base_url",
    "tts_openai_model",
    "tts_doubao_resource_id",
    "wallpaper_mode",
    "wallpaper_id",
    "wallpaper_glass_opacity",
    "home_folded_columns",
    "home_unfolded_columns",
    "agent_mode",
    "codex_model",
    "work_refresh_interval_hours",
    "work_auto_reading_hints",
    "image_provider",
    "image_reuse_ai_config",
    "image_base_url",
    "image_model",
    "list_swipe_enabled",
    "list_swipe_actions",
];

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct CloudSyncProfile {
    pub updated_at: String,
    pub zen_ratings: HashMap<String, CloudZenRating>,
    pub reading_progress: HashMap<String, f64>,
    pub review_stats: HashMap<String, CloudReviewStat>,
    #[serde(default)]
    pub prefs_updated_ms: i64,
    #[serde(default)]
    pub ui_preferences: HashMap<String, String>,
    #[serde(default)]
    pub work_topics: HashMap<String, WorkTopic>,
    #[serde(default)]
    pub doc_work_insights: HashMap<String, DocWorkInsight>,
    #[serde(default)]
    pub article_quests: HashMap<String, ArticleQuest>,
    #[serde(default)]
    pub generated_assets: HashMap<String, GeneratedAsset>,
    #[serde(default)]
    pub custom_covers: HashMap<String, CloudCustomCover>,
    #[serde(default)]
    pub cleaned_specs: HashMap<String, CleanedBodySpec>,
    /// Union of top active-topic recommended article metadata across devices so Mac & iPhone duo
    /// always share the exact same candidate pool even when local RSS sync windows differ.
    #[serde(default)]
    pub work_rec_docs: HashMap<String, DocumentMeta>,
}

/// Upgrade-aware conflict resolution for purified article specs:
/// a genuine Codex/AI purification ALWAYS beats an offline `heuristic_fallback` spec;
/// within the same quality tier, Last-Write-Wins by `updated_at`.
pub fn cleaned_spec_supersedes(candidate: &CleanedBodySpec, existing: &CleanedBodySpec) -> bool {
    let cand_heur = candidate.engine_used.to_ascii_lowercase().contains("heuristic");
    let exist_heur = existing.engine_used.to_ascii_lowercase().contains("heuristic");
    if !cand_heur && exist_heur {
        return true;
    }
    if cand_heur && !exist_heur {
        return false;
    }
    candidate.updated_at > existing.updated_at
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct CloudCustomCover {
    pub image_url: Option<String>,
    pub original_image_url: Option<String>,
    pub locked: bool,
    pub updated_at: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct CloudZenRating {
    pub rating: i64,
    pub comment: String,
    pub feedback_tags_json: String,
    pub updated_at: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct CloudReviewStat {
    pub reviewed_count: i64,
    pub target_count: i64,
    pub streak_days: i64,
    pub completed_at: Option<String>,
}

#[derive(Clone, PartialEq, Eq)]
struct DbFileFingerprint {
    path: String,
    db_len: u64,
    db_mtime_nanos: u128,
    wal_len: u64,
    wal_mtime_nanos: u128,
    conn_total_changes: u64,
}

struct CachedCloudProfile {
    fingerprint: DbFileFingerprint,
    exported_at: Instant,
    profile: CloudSyncProfile,
}

static LOCAL_CLOUD_PROFILE_CACHE: OnceLock<Mutex<HashMap<String, CachedCloudProfile>>> =
    OnceLock::new();
const LOCAL_CLOUD_PROFILE_CACHE_TTL: Duration = Duration::from_secs(12);

fn file_len_and_mtime(path: &Path) -> (u64, u128) {
    match std::fs::metadata(path) {
        Ok(meta) => {
            let nanos = meta
                .modified()
                .ok()
                .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
                .map(|d| d.as_nanos())
                .unwrap_or(0);
            (meta.len(), nanos)
        }
        Err(_) => (0, 0),
    }
}

fn disk_db_fingerprint(conn: &rusqlite::Connection) -> Option<DbFileFingerprint> {
    let raw_path = conn.path()?;
    let trimmed = raw_path.trim();
    if trimmed.is_empty() || trimmed == ":memory:" {
        return None;
    }
    let db_path = Path::new(trimmed);
    let (db_len, db_mtime_nanos) = file_len_and_mtime(db_path);
    let wal_path = format!("{trimmed}-wal");
    let (wal_len, wal_mtime_nanos) = file_len_and_mtime(Path::new(&wal_path));
    // Intentionally exclude `-shm` mtime because SQLite WAL readers update `-shm` slots on pure reads.
    Some(DbFileFingerprint {
        path: trimmed.to_string(),
        db_len,
        db_mtime_nanos,
        wal_len,
        wal_mtime_nanos,
        conn_total_changes: conn.total_changes(),
    })
}

/// Invalidates the short-lived serialized `export_local_cloud_profile` cache for the given DB connection.
pub fn invalidate_local_cloud_profile_cache_for_conn(conn: &rusqlite::Connection) {
    let Some(raw_path) = conn.path() else {
        return;
    };
    let trimmed = raw_path.trim();
    if trimmed.is_empty() || trimmed == ":memory:" {
        return;
    }
    if let Some(lock) = LOCAL_CLOUD_PROFILE_CACHE.get() {
        let mut guard = lock.lock().unwrap_or_else(|e| e.into_inner());
        guard.remove(trimmed);
    }
}

/// Merge-before-write OSS profile sync (fixes both the old 404 random-path bug AND multi-device overwrite!).
/// Serializes concurrent exports across background sync workers and reuses a short-lived disk-fingerprinted
/// snapshot so cold starts never run duplicate 600-doc decompression + work-topic LIKE scans in parallel.
pub fn export_local_cloud_profile(conn: &rusqlite::Connection) -> Result<CloudSyncProfile> {
    if disk_db_fingerprint(conn).is_none() {
        return export_local_cloud_profile_uncached(conn);
    }

    let lock = LOCAL_CLOUD_PROFILE_CACHE.get_or_init(|| Mutex::new(HashMap::new()));
    let mut guard = lock.lock().unwrap_or_else(|e| e.into_inner());

    let fp = disk_db_fingerprint(conn);
    if let Some(ref fp_now) = fp {
        if let Some(cached) = guard.get(&fp_now.path) {
            if cached.fingerprint == *fp_now
                && cached.exported_at.elapsed() < LOCAL_CLOUD_PROFILE_CACHE_TTL
            {
                return Ok(cached.profile.clone());
            }
        }
    }

    let profile = export_local_cloud_profile_uncached(conn)?;
    if let Some(fp_after) = disk_db_fingerprint(conn) {
        if guard.len() >= 8 && !guard.contains_key(&fp_after.path) {
            guard.clear();
        }
        guard.insert(
            fp_after.path.clone(),
            CachedCloudProfile {
                fingerprint: fp_after,
                exported_at: Instant::now(),
                profile: profile.clone(),
            },
        );
    }
    Ok(profile)
}

fn export_local_cloud_profile_uncached(conn: &rusqlite::Connection) -> Result<CloudSyncProfile> {
    let mut profile = CloudSyncProfile {
        updated_at: Utc::now().to_rfc3339(),
        ..Default::default()
    };

    {
        let mut s = conn.prepare(
            "SELECT document_id, rating, comment, feedback_tags_json, updated_at FROM zen_ratings",
        )?;
        let rows = s.query_map([], |r| {
            Ok((
                r.get::<_, String>(0)?,
                CloudZenRating {
                    rating: r.get(1)?,
                    comment: r.get(2)?,
                    feedback_tags_json: r.get(3)?,
                    updated_at: r.get(4)?,
                },
            ))
        })?;
        for r in rows {
            let (id, val) = r?;
            profile.zen_ratings.insert(id, val);
        }
    }

    {
        let mut s = conn.prepare(
            "SELECT id, reading_progress FROM documents_meta WHERE reading_progress > 0.01",
        )?;
        let rows = s.query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, f64>(1)?)))?;
        for r in rows {
            let (id, p) = r?;
            profile.reading_progress.insert(id, p);
        }
    }

    {
        let mut s = conn.prepare(
            "SELECT review_date, reviewed_count, target_count, streak_days, completed_at FROM review_stats",
        )?;
        let rows = s.query_map([], |r| {
            Ok((
                r.get::<_, String>(0)?,
                CloudReviewStat {
                    reviewed_count: r.get(1)?,
                    target_count: r.get(2)?,
                    streak_days: r.get(3)?,
                    completed_at: r.get(4)?,
                },
            ))
        })?;
        for r in rows {
            let (d, st) = r?;
            profile.review_stats.insert(d, st);
        }
    }

    // Export strictly non-secret UI/model preferences for automatic 6-platform (Win/Android/Mac/iOS) sync
    {
        let mut settings_map = HashMap::new();
        let mut s = conn.prepare("SELECT key, value FROM settings")?;
        let rows = s.query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?)))?;
        for r in rows {
            let (k, v) = r?;
            let unquoted = serde_json::from_str::<String>(&v).unwrap_or(v);
            if unquoted.trim().eq_ignore_ascii_case("null")
                || unquoted.trim().eq_ignore_ascii_case("undefined")
            {
                continue;
            }
            settings_map.insert(k, unquoted);
        }
        profile.prefs_updated_ms = settings_map
            .get("prefs_updated_ms")
            .or_else(|| settings_map.get("icloud_applied_ms"))
            .and_then(|s| s.parse::<i64>().ok())
            .unwrap_or(0);
        for &pk in OSS_SYNCED_PREF_KEYS {
            if let Some(val) = settings_map.get(pk).filter(|s| !s.trim().is_empty()) {
                let exported = if pk == "wallpaper_mode" && val == "custom" {
                    "daily".to_string()
                } else {
                    val.clone()
                };
                profile.ui_preferences.insert(pk.to_string(), exported);
            }
        }
    }

    // Export de-identified Work/Research Topics, Reading Insights, Quests & Generated Asset URLs
    if let Ok(topics) = crate::agent_store::list_work_topics(conn, false) {
        for t in topics {
            profile.work_topics.insert(t.id.clone(), t);
        }
    }
    if let Ok(insights) = crate::agent_store::export_recent_doc_work_insights(conn, 300) {
        for ins in insights {
            profile.doc_work_insights.insert(ins.document_id.clone(), ins);
        }
    }
    if let Ok(quests) = crate::agent_store::export_all_quests_lightweight(conn) {
        for q in quests {
            profile.article_quests.insert(q.id.clone(), q);
        }
    }
    if let Ok(assets) = crate::agent_store::export_syncable_assets(conn, 250) {
        let app_s = crate::db::get_settings(conn).ok();
        for mut a in assets {
            if let (Some(ref u), Some(ref s)) = (&a.oss_url, &app_s) {
                let healed = heal_oss_url_with_settings(u, s);
                if healed != *u {
                    a.oss_url = Some(healed);
                }
            }
            profile.generated_assets.insert(a.id.clone(), a);
        }
    }
    {
        let mut s = conn.prepare(
            "SELECT id, image_url, original_image_url, custom_cover_locked, COALESCE(updated_at, '')
             FROM documents_meta
             WHERE custom_cover_locked = 1 OR original_image_url IS NOT NULL",
        )?;
        let rows = s.query_map([], |r| {
            Ok((
                r.get::<_, String>(0)?,
                CloudCustomCover {
                    image_url: r.get(1)?,
                    original_image_url: r.get(2)?,
                    locked: r.get::<_, i64>(3).unwrap_or(0) != 0,
                    updated_at: r.get(4)?,
                },
            ))
        })?;
        for r in rows.flatten() {
            profile.custom_covers.insert(r.0, r.1);
        }
    }
    // Export up to 600 recent lossless article purification specs (preferring real Codex/AI specs)
    {
        let mut s = conn.prepare(
            "SELECT document_id, cleaned_blocks_z
             FROM document_bodies
             WHERE cleaned_blocks_z IS NOT NULL AND length(cleaned_blocks_z) > 0
             ORDER BY updated_at DESC
             LIMIT 600",
        )?;
        let rows = s.query_map([], |r| {
            Ok((r.get::<_, String>(0)?, r.get::<_, Vec<u8>>(1)?))
        })?;
        for r in rows.flatten() {
            let (doc_id, blob) = r;
            if let Ok(json_str) = decompress_text(&blob) {
                if let Ok(spec) = serde_json::from_str::<CleanedBodySpec>(&json_str) {
                    if !spec.engine_used.to_ascii_lowercase().contains("heuristic")
                        || !spec.remove_indices.is_empty()
                    {
                        profile.cleaned_specs.insert(doc_id, spec);
                    }
                }
            }
        }
    }
    // Export top 24 active-topic recommended document metadata so all devices share an identical
    // topic candidate pool even if one device hasn't backfilled older RSS feed pages yet!
    if let Ok(recs) = crate::work_context::recommend_work_articles(conn, None, 24) {
        for r in recs {
            profile.work_rec_docs.insert(r.document.id.clone(), r.document);
        }
    }

    Ok(profile)
}

pub fn merge_cloud_profiles(local: &CloudSyncProfile, remote: &CloudSyncProfile) -> CloudSyncProfile {
    let mut merged = local.clone();
    merged.updated_at = Utc::now().to_rfc3339();

    // Last-Write-Wins per document_id for ZenRead ratings
    for (doc_id, r_val) in &remote.zen_ratings {
        match merged.zen_ratings.get(doc_id) {
            Some(l_val) if l_val.updated_at >= r_val.updated_at => {}
            _ => {
                merged.zen_ratings.insert(doc_id.clone(), r_val.clone());
            }
        }
    }

    // Monotonic MAX per document_id for reading_progress
    for (doc_id, &r_prog) in &remote.reading_progress {
        let entry = merged.reading_progress.entry(doc_id.clone()).or_insert(0.0);
        if r_prog > *entry {
            *entry = r_prog;
        }
    }

    // Monotonic MAX per review_date for review_stats
    for (date, r_stat) in &remote.review_stats {
        match merged.review_stats.get_mut(date) {
            Some(l_stat) => {
                l_stat.reviewed_count = l_stat.reviewed_count.max(r_stat.reviewed_count);
                l_stat.streak_days = l_stat.streak_days.max(r_stat.streak_days);
                if l_stat.completed_at.is_none() {
                    l_stat.completed_at = r_stat.completed_at.clone();
                }
            }
            None => {
                merged.review_stats.insert(date.clone(), r_stat.clone());
            }
        }
    }

    // LWW merge for non-secret 6-platform UI/model preferences
    if remote.prefs_updated_ms > local.prefs_updated_ms && !remote.ui_preferences.is_empty() {
        merged.prefs_updated_ms = remote.prefs_updated_ms;
        merged.ui_preferences = remote.ui_preferences.clone();
    }

    // LWW merge for Work/Research Topics
    for (tid, r_topic) in &remote.work_topics {
        match merged.work_topics.get(tid) {
            Some(l_topic) if l_topic.updated_at >= r_topic.updated_at => {}
            _ => {
                merged.work_topics.insert(tid.clone(), r_topic.clone());
            }
        }
    }

    // LWW merge for Document Work Insights
    for (did, r_ins) in &remote.doc_work_insights {
        match merged.doc_work_insights.get(did) {
            Some(l_ins) if l_ins.updated_at >= r_ins.updated_at => {}
            _ => {
                merged.doc_work_insights.insert(did.clone(), r_ins.clone());
            }
        }
    }

    // Monotonic best_score + LWW merge for Article Quests
    for (qid, r_quest) in &remote.article_quests {
        match merged.article_quests.get_mut(qid) {
            Some(l_quest) => {
                let best = l_quest.best_score.max(r_quest.best_score);
                let comp = l_quest
                    .completed_at
                    .clone()
                    .or_else(|| r_quest.completed_at.clone());
                if r_quest.updated_at > l_quest.updated_at {
                    let keep_local_html = l_quest.sandbox_html.clone();
                    *l_quest = r_quest.clone();
                    if l_quest.sandbox_html.is_none() {
                        l_quest.sandbox_html = keep_local_html;
                    }
                }
                l_quest.best_score = best;
                if l_quest.completed_at.is_none() {
                    l_quest.completed_at = comp;
                }
            }
            None => {
                merged.article_quests.insert(qid.clone(), r_quest.clone());
            }
        }
    }

    // Union merge for Generated Assets (preferring valid non-`https://null/` URLs!)
    for (aid, r_asset) in &remote.generated_assets {
        merged
            .generated_assets
            .entry(aid.clone())
            .and_modify(|l_asset| {
                let l_bad = l_asset
                    .oss_url
                    .as_deref()
                    .map(|u| u.is_empty() || u.contains("://null/"))
                    .unwrap_or(true);
                let r_good = r_asset
                    .oss_url
                    .as_deref()
                    .map(|u| !u.is_empty() && !u.contains("://null/"))
                    .unwrap_or(false);
                if l_bad && r_good {
                    l_asset.oss_url = r_asset.oss_url.clone();
                }
            })
            .or_insert_with(|| r_asset.clone());
    }

    // LWW merge for Custom Article Covers across all 6 platforms
    for (did, r_cov) in &remote.custom_covers {
        match merged.custom_covers.get(did) {
            Some(l_cov) if l_cov.updated_at >= r_cov.updated_at => {}
            _ => {
                merged.custom_covers.insert(did.clone(), r_cov.clone());
            }
        }
    }

    // Upgrade-precedence + LWW merge for Lossless Article Purification specs across all 6 platforms
    for (did, r_spec) in &remote.cleaned_specs {
        match merged.cleaned_specs.get(did) {
            Some(l_spec) if !cleaned_spec_supersedes(r_spec, l_spec) => {}
            _ => {
                merged.cleaned_specs.insert(did.clone(), r_spec.clone());
            }
        }
    }

    // Union merge for cross-device Work Topic recommendation candidate metadata (capped at 60 newest)
    for (did, r_doc) in &remote.work_rec_docs {
        match merged.work_rec_docs.get(did) {
            Some(l_doc) => {
                let l_upd = l_doc.updated_at.as_deref().unwrap_or("");
                let r_upd = r_doc.updated_at.as_deref().unwrap_or("");
                if r_upd > l_upd {
                    merged.work_rec_docs.insert(did.clone(), r_doc.clone());
                }
            }
            None => {
                merged.work_rec_docs.insert(did.clone(), r_doc.clone());
            }
        }
    }
    if merged.work_rec_docs.len() > 60 {
        let mut sorted_ids: Vec<(String, String)> = merged
            .work_rec_docs
            .iter()
            .map(|(id, d)| {
                let dt = d
                    .published_date
                    .as_deref()
                    .filter(|s| !s.trim().is_empty())
                    .or(d.created_at.as_deref())
                    .unwrap_or("")
                    .to_string();
                (id.clone(), dt)
            })
            .collect();
        sorted_ids.sort_by(|a, b| b.1.cmp(&a.1).then_with(|| b.0.cmp(&a.0)));
        let keep: std::collections::HashSet<String> =
            sorted_ids.into_iter().take(60).map(|(id, _)| id).collect();
        merged.work_rec_docs.retain(|id, _| keep.contains(id));
    }

    merged
}

pub fn apply_merged_profile_to_db(
    conn: &mut rusqlite::Connection,
    merged: &CloudSyncProfile,
) -> Result<()> {
    // Backfill any missing topic-recommended document metadata FIRST so subsequent
    // `reading_progress`, `custom_covers`, and `cleaned_specs` attach immediately in one pass!
    if !merged.work_rec_docs.is_empty() {
        let mut missing_inputs: Vec<crate::db::DocumentInput> = Vec::new();
        for (doc_id, d) in &merged.work_rec_docs {
            if d.location == "trash" {
                continue;
            }
            let exists: bool = conn
                .query_row(
                    "SELECT 1 FROM documents_meta WHERE id = ?1",
                    rusqlite::params![doc_id],
                    |_| Ok(true),
                )
                .unwrap_or(false);
            if !exists {
                missing_inputs.push(crate::db::DocumentInput {
                    id: d.id.clone(),
                    url: d.url.clone(),
                    source_url: d.source_url.clone(),
                    title: Some(d.title.clone()),
                    author: d.author.clone(),
                    source: d.source.clone(),
                    category: Some(d.category.clone()),
                    location: Some(d.location.clone()),
                    site_name: d.site_name.clone(),
                    word_count: Some(d.word_count),
                    reading_time: d.reading_time.clone(),
                    created_at: d.created_at.clone(),
                    updated_at: d.updated_at.clone(),
                    published_date: d.published_date.clone(),
                    saved_at: d.created_at.clone(),
                    parent_id: None,
                    summary: d.summary.clone(),
                    notes: d.notes.clone(),
                    image_url: d.image_url.clone(),
                    reading_progress: Some(d.reading_progress),
                    html_content: None,
                    blog_markdown: None,
                    tags: d.tags.clone(),
                });
            }
        }
        if !missing_inputs.is_empty() {
            let _ = crate::db::upsert_documents_batch(conn, &missing_inputs);
        }
    }

    let tx = conn.transaction()?;
    for (doc_id, zr) in &merged.zen_ratings {
        tx.execute(
            "INSERT INTO zen_ratings (document_id, rating, comment, feedback_tags_json, updated_at)
             VALUES (?1, ?2, ?3, ?4, ?5)
             ON CONFLICT(document_id) DO UPDATE SET
                rating = CASE WHEN excluded.updated_at >= zen_ratings.updated_at THEN excluded.rating ELSE zen_ratings.rating END,
                comment = CASE WHEN excluded.updated_at >= zen_ratings.updated_at THEN excluded.comment ELSE zen_ratings.comment END,
                feedback_tags_json = CASE WHEN excluded.updated_at >= zen_ratings.updated_at THEN excluded.feedback_tags_json ELSE zen_ratings.feedback_tags_json END,
                updated_at = MAX(zen_ratings.updated_at, excluded.updated_at)",
            rusqlite::params![doc_id, zr.rating, zr.comment, zr.feedback_tags_json, zr.updated_at],
        )?;
    }
    for (doc_id, &prog) in &merged.reading_progress {
        tx.execute(
            "UPDATE documents_meta SET reading_progress = MAX(reading_progress, ?2) WHERE id = ?1",
            rusqlite::params![doc_id, prog],
        )?;
    }
    for (date, st) in &merged.review_stats {
        tx.execute(
            "INSERT INTO review_stats (review_date, reviewed_count, target_count, streak_days, completed_at)
             VALUES (?1, ?2, ?3, ?4, ?5)
             ON CONFLICT(review_date) DO UPDATE SET
                reviewed_count = MAX(review_stats.reviewed_count, excluded.reviewed_count),
                streak_days = MAX(review_stats.streak_days, excluded.streak_days),
                completed_at = COALESCE(review_stats.completed_at, excluded.completed_at)",
            rusqlite::params![date, st.reviewed_count, st.target_count, st.streak_days, st.completed_at],
        )?;
    }

    if merged.prefs_updated_ms > 0 && !merged.ui_preferences.is_empty() {
        let local_ms: i64 = tx
            .query_row(
                "SELECT value FROM settings WHERE key = 'prefs_updated_ms'",
                [],
                |r| r.get::<_, String>(0),
            )
            .ok()
            .and_then(|s| s.trim_matches('"').parse::<i64>().ok())
            .unwrap_or(0);
        if merged.prefs_updated_ms > local_ms {
            for &pk in OSS_SYNCED_PREF_KEYS {
                if let Some(val) = merged.ui_preferences.get(pk) {
                    if !val.trim().is_empty() {
                        tx.execute(
                            "INSERT OR REPLACE INTO settings (key, value) VALUES (?1, ?2)",
                            rusqlite::params![pk, val],
                        )?;
                    }
                }
            }
            let ms_str = merged.prefs_updated_ms.to_string();
            tx.execute(
                "INSERT OR REPLACE INTO settings (key, value) VALUES ('prefs_updated_ms', ?1)",
                rusqlite::params![ms_str],
            )?;
        }
    }

    for topic in merged.work_topics.values() {
        crate::agent_store::upsert_work_topic(&tx, topic)?;
    }
    for ins in merged.doc_work_insights.values() {
        crate::agent_store::upsert_doc_work_insight(&tx, ins)?;
    }
    for quest in merged.article_quests.values() {
        crate::agent_store::merge_remote_quest(&tx, quest)?;
    }
    for asset in merged.generated_assets.values() {
        crate::agent_store::merge_remote_asset(&tx, asset)?;
    }
    for (doc_id, cov) in &merged.custom_covers {
        tx.execute(
            "UPDATE documents_meta
             SET image_url = CASE
                     WHEN COALESCE(updated_at, '') <= ?4 THEN ?2
                     ELSE image_url
                 END,
                 original_image_url = COALESCE(original_image_url, ?3),
                 custom_cover_locked = CASE
                     WHEN COALESCE(updated_at, '') <= ?4 THEN ?5
                     ELSE custom_cover_locked
                 END
             WHERE id = ?1",
            rusqlite::params![
                doc_id,
                cov.image_url,
                cov.original_image_url,
                cov.updated_at,
                if cov.locked { 1i64 } else { 0i64 },
            ],
        )?;
    }

    for (doc_id, spec) in &merged.cleaned_specs {
        let doc_exists: bool = tx
            .query_row(
                "SELECT 1 FROM documents_meta WHERE id = ?1",
                rusqlite::params![doc_id],
                |_| Ok(true),
            )
            .unwrap_or(false);
        if !doc_exists {
            continue;
        }
        let local_existing: Option<CleanedBodySpec> = tx
            .query_row(
                "SELECT cleaned_blocks_z FROM document_bodies WHERE document_id = ?1",
                rusqlite::params![doc_id],
                |r| r.get::<_, Option<Vec<u8>>>(0),
            )
            .ok()
            .flatten()
            .filter(|b| !b.is_empty())
            .and_then(|b| decompress_text(&b).ok())
            .and_then(|s| serde_json::from_str::<CleanedBodySpec>(&s).ok());

        let should_apply = match local_existing.as_ref() {
            Some(l_spec) => cleaned_spec_supersedes(spec, l_spec),
            None => true,
        };
        if should_apply {
            if let Ok(json_str) = serde_json::to_string(spec) {
                if let Ok(encoded) = compress_text(&json_str) {
                    let ts = if spec.updated_at.trim().is_empty() {
                        Utc::now().to_rfc3339()
                    } else {
                        spec.updated_at.clone()
                    };
                    tx.execute(
                        "INSERT INTO document_bodies (document_id, cleaned_blocks_z, html_bytes, last_accessed_at, pinned, updated_at)
                         VALUES (?1, ?2, 0, ?3, 0, ?3)
                         ON CONFLICT(document_id) DO UPDATE SET
                            cleaned_blocks_z = excluded.cleaned_blocks_z,
                            updated_at = MAX(document_bodies.updated_at, excluded.updated_at)",
                        rusqlite::params![doc_id, encoded, ts],
                    )?;
                }
            }
        }
    }

    tx.commit()?;
    invalidate_local_cloud_profile_cache_for_conn(conn);
    Ok(())
}

/// Non-blocking best-effort OSS profile sync helper invoked after Codex purification or clean toggle.
pub async fn sync_local_profile_with_oss_best_effort(db_path: &std::path::Path) -> Result<()> {
    let (settings, local_prof) = {
        let conn = crate::db::open_db(db_path)?;
        let s = crate::db::get_settings(&conn)?;
        let p = export_local_cloud_profile(&conn)?;
        (s, p)
    };
    let Ok(cfg) = oss_config_from_settings(&settings) else {
        return Ok(());
    };
    let client = build_http_client()?;
    if let Ok(merged) = sync_profile_with_oss(&client, &cfg, &local_prof).await {
        if let Ok(mut conn) = crate::db::open_db(db_path) {
            let _ = apply_merged_profile_to_db(&mut conn, &merged);
        }
    }
    Ok(())
}

pub async fn sync_profile_with_oss(
    client: &Client,
    cfg: &OssConfig,
    local: &CloudSyncProfile,
) -> Result<CloudSyncProfile> {
    let key = format!("{}/sync/profile_v2.json.zst", cfg.path_prefix);
    let remote = match oss_get_bytes(client, cfg, &key).await? {
        Some(bytes) => {
            let json = decompress_text(&bytes)?;
            serde_json::from_str::<CloudSyncProfile>(&json).unwrap_or_default()
        }
        None => CloudSyncProfile::default(),
    };
    let merged = merge_cloud_profiles(local, &remote);
    let compressed = compress_text(&serde_json::to_string(&merged)?)?;
    oss_put_bytes(client, cfg, &key, "application/octet-stream", compressed).await?;
    Ok(merged)
}

/// Sync per-document AI Blog & Bilingual Subtitles using canonical `.md.zst` and `.sub.json.zst` keys
/// (eliminating the legacy `.srt` JSON-vs-SRT collision bug!).
pub async fn push_doc_assets_to_oss(
    client: &Client,
    cfg: &OssConfig,
    doc_id: &str,
    blog_md: Option<&str>,
    subtitles: Option<&[SubtitleSegment]>,
) -> Result<()> {
    if let Some(md) = blog_md.filter(|s| !s.trim().is_empty()) {
        let key = format!("{}/blogs/{doc_id}.md.zst", cfg.path_prefix);
        oss_put_bytes(client, cfg, &key, "application/octet-stream", compress_text(md)?).await?;
    }
    if let Some(segs) = subtitles.filter(|s| !s.is_empty()) {
        let key = format!("{}/subtitles/{doc_id}.sub.json.zst", cfg.path_prefix);
        let compressed = compress_text(&serde_json::to_string(segs)?)?;
        oss_put_bytes(client, cfg, &key, "application/octet-stream", compressed).await?;
    }
    Ok(())
}

pub async fn pull_doc_assets_from_oss(
    client: &Client,
    cfg: &OssConfig,
    doc_id: &str,
) -> Result<(Option<String>, Option<Vec<SubtitleSegment>>)> {
    let blog_key = format!("{}/blogs/{doc_id}.md.zst", cfg.path_prefix);
    let legacy_blog_key = format!("{}/blogs/{doc_id}.md", cfg.path_prefix);
    let sub_key = format!("{}/subtitles/{doc_id}.sub.json.zst", cfg.path_prefix);
    let legacy_sub_key = format!("{}/subtitles/{doc_id}.srt", cfg.path_prefix);

    let blog = if let Some(b) = oss_get_bytes(client, cfg, &blog_key).await? {
        Some(decompress_text(&b)?)
    } else if let Some(b) = oss_get_bytes(client, cfg, &legacy_blog_key).await? {
        Some(String::from_utf8_lossy(&b).into_owned())
    } else {
        None
    };

    let subs = if let Some(s) = oss_get_bytes(client, cfg, &sub_key).await? {
        let json = decompress_text(&s)?;
        serde_json::from_str::<Vec<SubtitleSegment>>(&json).ok()
    } else if let Some(s) = oss_get_bytes(client, cfg, &legacy_sub_key).await? {
        let raw = String::from_utf8_lossy(&s);
        let parsed = crate::sync_ai::parse_srt_or_json_subtitles(&raw);
        if parsed.is_empty() {
            None
        } else {
            Some(parsed)
        }
    } else {
        None
    };

    Ok((blog, subs))
}

/// Anti-hotlink image downloader (bypasses WeChat `mmbiz.qpic.cn`, Zhihu `zhimg.com`, Medium Referer checks)
/// with strict SSRF private-IP protection!
pub async fn fetch_anti_hotlink_image(
    client: &Client,
    image_url: &str,
    referer_url: Option<&str>,
) -> Result<(Vec<u8>, String)> {
    if let Some(rest) = image_url.strip_prefix("data:") {
        if let Some((meta, b64)) = rest.split_once(";base64,") {
            let bytes = base64::engine::general_purpose::STANDARD.decode(b64.trim())?;
            return Ok((bytes, meta.to_string()));
        }
        return Err(anyhow!("Invalid data URL"));
    }

    let resolved = crate::html_ast::resolve_image_url(image_url, referer_url);
    let parsed = Url::parse(&resolved).context("Invalid image URL")?;
    if parsed.scheme() != "http" && parsed.scheme() != "https" {
        return Err(anyhow!("Unsupported image URL scheme"));
    }
    if let Some(host) = parsed.host_str() {
        let h = host.to_lowercase();
        if h == "localhost"
            || h.starts_with("127.")
            || h.starts_with("10.")
            || h.starts_with("192.168.")
            || h.starts_with("169.254.")
            || h == "::1"
        {
            return Err(anyhow!("Blocked private/loopback image address"));
        }
    }

    let referer = if resolved.contains("qpic.cn") || resolved.contains("qq.com") {
        "https://mp.weixin.qq.com/".to_string()
    } else if resolved.contains("zhimg.com") {
        "https://zhuanlan.zhihu.com/".to_string()
    } else {
        referer_url
            .and_then(|u| Url::parse(u).ok())
            .map(|u| format!("{}://{}/", u.scheme(), u.host_str().unwrap_or("")))
            .unwrap_or_else(|| format!("{}://{}/", parsed.scheme(), parsed.host_str().unwrap_or("")))
    };

    let ua = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36";
    let resp = client
        .get(&resolved)
        .header("User-Agent", ua)
        .header("Referer", &referer)
        .send()
        .await?;
    let resp = if resp.status().as_u16() == 403 || resp.status().as_u16() == 401 {
        // Signed S3 / Cloudflare assets sometimes reject foreign Referer; retry cleanly without Referer!
        client.get(&resolved).header("User-Agent", ua).send().await?
    } else {
        resp
    };
    if !resp.status().is_success() {
        return Err(anyhow!("图片拉取失败: HTTP {}", resp.status()));
    }
    let ct = resp
        .headers()
        .get("content-type")
        .and_then(|v| v.to_str().ok())
        .unwrap_or("image/jpeg")
        .to_string();
    Ok((resp.bytes().await?.to_vec(), ct))
}

fn fnv1a_32_hex(s: &str) -> String {
    let mut h: u32 = 0x811c9dc5;
    for &b in s.trim().as_bytes() {
        h ^= b as u32;
        h = h.wrapping_mul(0x01000193);
    }
    format!("{h:08x}")
}

pub async fn upload_highlight_image_to_oss(
    client: &Client,
    cfg: &OssConfig,
    doc_id: &str,
    image_url: &str,
    source_url: Option<&str>,
    preloaded_bytes_b64: Option<&str>,
) -> Result<String> {
    let (bytes, ct) = if let Some(b64) = preloaded_bytes_b64.filter(|s| !s.trim().is_empty()) {
        let decoded = base64::engine::general_purpose::STANDARD
            .decode(b64.trim())
            .context("解码本地缓存图片失败")?;
        let lower = image_url.to_lowercase();
        let guessed_ct = if lower.contains(".png") {
            "image/png"
        } else if lower.contains(".webp") {
            "image/webp"
        } else if lower.contains(".gif") {
            "image/gif"
        } else if lower.contains(".svg") {
            "image/svg+xml"
        } else {
            "image/jpeg"
        };
        (decoded, guessed_ct.to_string())
    } else {
        fetch_anti_hotlink_image(client, image_url, source_url).await?
    };
    let ext = if ct.contains("png") {
        "png"
    } else if ct.contains("webp") {
        "webp"
    } else if ct.contains("gif") {
        "gif"
    } else if ct.contains("svg") {
        "svg"
    } else {
        "jpg"
    };
    let src_fp = fnv1a_32_hex(image_url);
    let rand_hex = hex::encode(rand::random::<[u8; 4]>());
    let key = format!(
        "{}/images/{}/{}-src{}-{}.{}",
        cfg.path_prefix,
        doc_id,
        Utc::now().timestamp_millis(),
        src_fp,
        rand_hex,
        ext
    );
    oss_put_bytes(client, cfg, &key, &ct, bytes).await
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_oss_profile_lww_preferences_without_secrets() {
        let tmp_path = std::env::temp_dir().join(format!(
            "readerq_oss_pref_test_{}.db",
            rand::random::<u64>()
        ));
        let mut conn = crate::db::open_db(&tmp_path).unwrap();

        let mut map = HashMap::new();
        map.insert("readwise_token".to_string(), "rw_secret_123".to_string());
        map.insert("openai_api_key".to_string(), "sk_secret_456".to_string());
        map.insert("theme".to_string(), "sepia".to_string());
        map.insert("home_unfolded_columns".to_string(), "5".to_string());
        crate::db::save_settings_map(&conn, &map).unwrap();

        let exported = export_local_cloud_profile(&conn).unwrap();
        assert_eq!(exported.ui_preferences.get("theme").map(String::as_str), Some("sepia"));
        assert_eq!(
            exported.ui_preferences.get("home_unfolded_columns").map(String::as_str),
            Some("5")
        );
        // Secrets MUST NEVER enter unencrypted OSS profile!
        assert!(!exported.ui_preferences.contains_key("readwise_token"));
        assert!(!exported.ui_preferences.contains_key("openai_api_key"));

        let mut newer_remote = CloudSyncProfile {
            prefs_updated_ms: exported.prefs_updated_ms + 5_000,
            ..Default::default()
        };
        newer_remote
            .ui_preferences
            .insert("theme".to_string(), "zen".to_string());
        newer_remote
            .ui_preferences
            .insert("home_unfolded_columns".to_string(), "6".to_string());
        newer_remote
            .ui_preferences
            .insert("openai_api_key".to_string(), "injected_bad".to_string());

        let merged = merge_cloud_profiles(&exported, &newer_remote);
        apply_merged_profile_to_db(&mut conn, &merged).unwrap();

        let loaded = crate::db::get_settings(&conn).unwrap();
        assert_eq!(loaded.theme, "zen");
        assert_eq!(loaded.home_unfolded_columns, 6);
        assert_eq!(loaded.openai_api_key.as_deref(), Some("sk_secret_456"));
    }

    #[test]
    fn test_oss_profile_cleaned_specs_sync_and_codex_upgrade_precedence() {
        let tmp_path = std::env::temp_dir().join(format!(
            "readerq_oss_clean_test_{}.db",
            rand::random::<u64>()
        ));
        let mut conn = crate::db::open_db(&tmp_path).unwrap();
        crate::db::upsert_documents_batch(
            &mut conn,
            &[crate::db::DocumentInput {
                id: "doc_woshipm".to_string(),
                url: Some("https://www.woshipm.com/ai/612345.html".to_string()),
                source_url: Some("https://www.woshipm.com/ai/612345.html".to_string()),
                title: Some("对话OpenRouter CEO".to_string()),
                author: Some("Z Finance".to_string()),
                source: Some("woshipm.com".to_string()),
                category: Some("article".to_string()),
                location: Some("new".to_string()),
                site_name: Some("woshipm.com".to_string()),
                word_count: Some(987),
                reading_time: Some("4 mins".to_string()),
                created_at: None,
                updated_at: None,
                published_date: None,
                saved_at: None,
                parent_id: None,
                summary: None,
                notes: None,
                image_url: None,
                reading_progress: Some(0.1),
                html_content: None,
                blog_markdown: None,
                tags: vec![],
            }],
        )
        .unwrap();

        let heur_spec = CleanedBodySpec {
            remove_indices: vec![0, 1, 2],
            active: true,
            engine_used: "heuristic_fallback".to_string(),
            summary_reason: "离线临时兜底".to_string(),
            raw_block_count: 100,
            updated_at: "2026-12-07T12:00:00Z".to_string(),
        };
        crate::db::save_cleaned_body_spec(&conn, "doc_woshipm", &heur_spec).unwrap();

        let exported = export_local_cloud_profile(&conn).unwrap();
        assert!(exported.cleaned_specs.contains_key("doc_woshipm"));

        // Remote Codex spec MUST supersede local heuristic_fallback even with an earlier timestamp!
        let codex_spec = CleanedBodySpec {
            remove_indices: (0..48).collect(),
            active: true,
            engine_used: "codex_cli".to_string(),
            summary_reason: "Codex 已切除顶部整站导航与底部友情链接".to_string(),
            raw_block_count: 100,
            updated_at: "2026-12-07T11:55:00Z".to_string(),
        };
        let mut remote = CloudSyncProfile::default();
        remote
            .cleaned_specs
            .insert("doc_woshipm".to_string(), codex_spec.clone());
        // Unknown remote doc not yet in local `documents_meta` MUST NOT cause a FK error!
        remote
            .cleaned_specs
            .insert("doc_not_synced_yet".to_string(), codex_spec.clone());

        let merged = merge_cloud_profiles(&exported, &remote);
        assert_eq!(
            merged.cleaned_specs.get("doc_woshipm").unwrap().engine_used,
            "codex_cli"
        );
        assert_eq!(
            merged
                .cleaned_specs
                .get("doc_woshipm")
                .unwrap()
                .remove_indices
                .len(),
            48
        );

        apply_merged_profile_to_db(&mut conn, &merged).unwrap();
        let reloaded = crate::db::load_cleaned_body_spec(&conn, "doc_woshipm").unwrap();
        assert_eq!(reloaded.engine_used, "codex_cli");
        assert_eq!(reloaded.remove_indices.len(), 48);

        // Conversely, a newer heuristic_fallback from another offline device MUST NOT downgrade Codex!
        let mut newer_heur_remote = CloudSyncProfile::default();
        newer_heur_remote.cleaned_specs.insert(
            "doc_woshipm".to_string(),
            CleanedBodySpec {
                updated_at: "2026-12-07T15:00:00Z".to_string(),
                ..heur_spec
            },
        );
        let merged2 = merge_cloud_profiles(&merged, &newer_heur_remote);
        assert_eq!(
            merged2.cleaned_specs.get("doc_woshipm").unwrap().engine_used,
            "codex_cli"
        );
    }

    #[test]
    fn test_cross_device_work_topic_order_is_100_percent_identical_after_oss_sync() {
        let mac_path = std::env::temp_dir().join(format!(
            "readerq_mac_topic_sync_{}.db",
            rand::random::<u64>()
        ));
        let ios_path = std::env::temp_dir().join(format!(
            "readerq_ios_topic_sync_{}.db",
            rand::random::<u64>()
        ));
        let mut mac_conn = crate::db::open_db(&mac_path).unwrap();
        let mut ios_conn = crate::db::open_db(&ios_path).unwrap();

        let topic = WorkTopic {
            id: "topic_router".to_string(),
            title: "智能路由".to_string(),
            description: "多模型路由与成本控制".to_string(),
            keywords: vec![
                "智能路由".to_string(),
                "openrouter".to_string(),
                "router".to_string(),
            ],
            source_type: "manual".to_string(),
            priority: 5,
            status: "active".to_string(),
            updated_at: "2026-12-07T06:00:00Z".to_string(),
        };
        crate::agent_store::upsert_work_topic(&mac_conn, &topic).unwrap();
        crate::agent_store::upsert_work_topic(&ios_conn, &topic).unwrap();

        let mk_doc = |id: &str, title: &str, pub_dt: &str, prog: f64, updated: &str| {
            crate::db::DocumentInput {
                id: id.to_string(),
                url: Some(format!("https://example.com/{id}")),
                source_url: Some(format!("https://example.com/{id}")),
                title: Some(title.to_string()),
                author: Some("Author".to_string()),
                source: Some("example.com".to_string()),
                category: Some("article".to_string()),
                location: Some("feed".to_string()),
                site_name: Some("example.com".to_string()),
                word_count: Some(1200),
                reading_time: Some("4 mins".to_string()),
                created_at: Some(format!("{pub_dt}T08:00:00Z")),
                updated_at: Some(updated.to_string()),
                published_date: Some(pub_dt.to_string()),
                saved_at: Some(format!("{pub_dt}T08:00:00Z")),
                parent_id: None,
                summary: Some("深入拆解智能路由与 OpenRouter 实践。".to_string()),
                notes: None,
                image_url: None,
                reading_progress: Some(prog),
                html_content: None,
                blog_markdown: None,
                tags: vec!["AI".to_string()],
            }
        };

        // Mac has doc_a (read 95%, recently tapped!) + doc_b (older), missing doc_c (Nov 24 RSS)
        crate::db::upsert_documents_batch(
            &mut mac_conn,
            &[
                mk_doc("doc_a", "对话 OpenRouter CEO：智能路由实践", "2026-09-07", 0.95, "2026-12-07T13:00:00Z"),
                mk_doc("doc_b", "谷歌押注 OpenRouter 与智能路由", "2026-07-22", 0.0, "2026-07-22T12:00:00Z"),
            ],
        )
        .unwrap();

        // iPhone duo has doc_b (read 0%) + doc_c (Nov 24 OpenRouter RSS), missing doc_a
        crate::db::upsert_documents_batch(
            &mut ios_conn,
            &[
                mk_doc("doc_b", "谷歌押注 OpenRouter 与智能路由", "2026-07-22", 0.0, "2026-12-07T10:00:00Z"),
                mk_doc("doc_c", "OpenRouter 2026年11月智能路由报告", "2026-11-24", 0.0, "2026-11-24T10:00:00Z"),
            ],
        )
        .unwrap();

        // Both devices sync through OSS CloudSyncProfile!
        let mac_prof = export_local_cloud_profile(&mac_conn).unwrap();
        let ios_prof = export_local_cloud_profile(&ios_conn).unwrap();
        let merged = merge_cloud_profiles(&mac_prof, &ios_prof);
        apply_merged_profile_to_db(&mut mac_conn, &merged).unwrap();
        apply_merged_profile_to_db(&mut ios_conn, &merged).unwrap();

        let mac_recs =
            crate::work_context::recommend_work_articles(&mac_conn, None, 12).unwrap();
        let ios_recs =
            crate::work_context::recommend_work_articles(&ios_conn, None, 12).unwrap();

        let mac_order: Vec<(String, i64)> = mac_recs
            .iter()
            .map(|r| (r.document.id.clone(), r.score))
            .collect();
        let ios_order: Vec<(String, i64)> = ios_recs
            .iter()
            .map(|r| (r.document.id.clone(), r.score))
            .collect();

        // 100% IDENTICAL article set, scores, and deterministic order (Nov 24 -> Sep 07 -> Jul 22)!
        assert_eq!(mac_order, ios_order);
        assert_eq!(
            mac_order.iter().map(|x| x.0.as_str()).collect::<Vec<_>>(),
            vec!["doc_c", "doc_a", "doc_b"]
        );
    }

    #[test]
    fn export_local_cloud_profile_cache_reuses_and_invalidates_on_write() {
        let unique = format!(
            "readerq_oss_cache_test_{}_{}.db",
            std::process::id(),
            Utc::now().timestamp_nanos_opt().unwrap_or(0)
        );
        let db_path = std::env::temp_dir().join(unique);
        let wal_path = db_path.with_extension("db-wal");
        let shm_path = db_path.with_extension("db-shm");

        {
            let conn = crate::db::open_db(&db_path).unwrap();
            invalidate_local_cloud_profile_cache_for_conn(&conn);

            let first = export_local_cloud_profile(&conn).unwrap();
            let second = export_local_cloud_profile(&conn).unwrap();
            assert_eq!(first.updated_at, second.updated_at);
            assert!(!first.zen_ratings.contains_key("doc_cache_1"));

            conn.execute(
                "INSERT INTO zen_ratings (document_id, rating, comment, feedback_tags_json, updated_at)
                 VALUES (?1, ?2, ?3, ?4, ?5)",
                rusqlite::params![
                    "doc_cache_1",
                    5i64,
                    "great",
                    "[]",
                    "2026-12-30T12:00:00Z"
                ],
            )
            .unwrap();

            let third = export_local_cloud_profile(&conn).unwrap();
            assert!(third.zen_ratings.contains_key("doc_cache_1"));

            invalidate_local_cloud_profile_cache_for_conn(&conn);
        }

        let _ = std::fs::remove_file(&db_path);
        let _ = std::fs::remove_file(&wal_path);
        let _ = std::fs::remove_file(&shm_path);
    }
}
