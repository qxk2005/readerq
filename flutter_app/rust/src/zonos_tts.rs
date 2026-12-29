use anyhow::{anyhow, Context, Result};
use futures_util::StreamExt;
use once_cell::sync::Lazy;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::ffi::{CStr, CString};
use std::io::{Read, Write};
use std::os::raw::{c_char, c_int, c_void};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

pub const ZONOS_SPEAKER_DIM: usize = 192;
pub const ZONOS_BACKBONE_FILE: &str = "backbone-ptq.gguf";
pub const ZONOS_ZAC_FILE: &str = "zac-keep2.gguf";
pub const ZONOS_DEFAULT_ZH_VOICE: &str = "Meilin_zh-energetic_F_1";
pub const ZONOS_DEFAULT_EN_VOICE: &str = "Savannah_en-American_F_1";
pub const ZONOS_MODEL_TAG: &str = "zonos3-mini-ptq-v1";
const ZONOS_IDLE_UNLOAD_MS: u64 = 90_000;
const ZONOS_LOW_MEM_THRESHOLD_MB: u64 = 6_500;
const ZONOS_MAX_SUBSENTENCE_CHARS: usize = 110;
const ZONOS_INTER_CHUNK_SILENCE_MS: usize = 120;

#[derive(Debug, Clone, Copy)]
pub struct ZonosModelFileSpec {
    pub file_name: &'static str,
    pub expected_bytes: u64,
    pub sha256_hex: &'static str,
    pub label: &'static str,
}

pub const ZONOS_MODEL_FILES: [ZonosModelFileSpec; 2] = [
    ZonosModelFileSpec {
        file_name: ZONOS_BACKBONE_FILE,
        expected_bytes: 663_150_624,
        sha256_hex: "66fceb6d73a8c30bde80249e4112bb308380ab7f3384fa11c8e4048115e4ceec",
        label: "主干语言模型 (backbone-ptq.gguf)",
    },
    ZonosModelFileSpec {
        file_name: ZONOS_ZAC_FILE,
        expected_bytes: 452_325_440,
        sha256_hex: "834e5b70b88294afc3c702a478487e0664dcc6b574c16fc6167d72444aabeafd",
        label: "音频解码器 (zac-keep2.gguf)",
    },
];

pub fn zonos_total_expected_bytes() -> u64 {
    ZONOS_MODEL_FILES.iter().map(|f| f.expected_bytes).sum()
}

pub struct BuiltinZonosVoice {
    pub id: &'static str,
    pub name: &'static str,
    pub subtitle: &'static str,
    pub language: &'static str,
    pub badge: &'static str,
    pub npy_bytes: &'static [u8],
}

pub static BUILTIN_ZONOS_VOICES: &[BuiltinZonosVoice] = &[
    BuiltinZonosVoice {
        id: "Meilin_zh-energetic_F_1",
        name: "美琳 · 中文自然女声",
        subtitle: "明朗自然普通话女声，中英文混读推荐",
        language: "zh",
        badge: "中文推荐",
        npy_bytes: include_bytes!("../assets/zonos_voices/Meilin_zh-energetic_F_1.embedding.npy"),
    },
    BuiltinZonosVoice {
        id: "Haoran_zh-energetic_M_1",
        name: "浩然 · 中文清朗男声",
        subtitle: "清亮叙事男声，适合科技与商业精读",
        language: "zh",
        badge: "中文男声",
        npy_bytes: include_bytes!("../assets/zonos_voices/Haoran_zh-energetic_M_1.embedding.npy"),
    },
    BuiltinZonosVoice {
        id: "Savannah_en-American_F_1",
        name: "Savannah · 美式自然女声",
        subtitle: "标准美式新闻播客质感，英文原刊首选",
        language: "en",
        badge: "英文推荐",
        npy_bytes: include_bytes!("../assets/zonos_voices/Savannah_en-American_F_1.embedding.npy"),
    },
    BuiltinZonosVoice {
        id: "Wyatt_en-American_M_1",
        name: "Wyatt · 美式醇厚男声",
        subtitle: "沉稳松弛美式男声，久听不累",
        language: "en",
        badge: "英文男声",
        npy_bytes: include_bytes!("../assets/zonos_voices/Wyatt_en-American_M_1.embedding.npy"),
    },
    BuiltinZonosVoice {
        id: "Imogen_en-British_F_1",
        name: "Imogen · 英伦知性女声",
        subtitle: "温雅英式发音，适合随笔与文化评论",
        language: "en",
        badge: "英伦女声",
        npy_bytes: include_bytes!("../assets/zonos_voices/Imogen_en-British_F_1.embedding.npy"),
    },
    BuiltinZonosVoice {
        id: "Rupert_en-British_M_1",
        name: "Rupert · 英伦绅士男声",
        subtitle: "醇正英音叙事，富有书评层次感",
        language: "en",
        badge: "英伦男声",
        npy_bytes: include_bytes!("../assets/zonos_voices/Rupert_en-British_M_1.embedding.npy"),
    },
    BuiltinZonosVoice {
        id: "Thaddeus_en-announcervoice_M_1",
        name: "Thaddeus · 磁性播音男声",
        subtitle: "浑厚电台旁白声线，适合深度长文",
        language: "en",
        badge: "播音",
        npy_bytes: include_bytes!("../assets/zonos_voices/Thaddeus_en-announcervoice_M_1.embedding.npy"),
    },
    BuiltinZonosVoice {
        id: "Willow_en-asrm_F_1",
        name: "Willow · 轻柔叙事女声",
        subtitle: "安静舒缓声线，适合夜间沉浸伴读",
        language: "en",
        badge: "轻柔",
        npy_bytes: include_bytes!("../assets/zonos_voices/Willow_en-asrm_F_1.embedding.npy"),
    },
];

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ZonosVoiceInfo {
    pub id: String,
    pub name: String,
    pub subtitle: String,
    pub language: String,
    pub badge: String,
    pub is_custom: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ZonosFileStatus {
    pub file_name: String,
    pub label: String,
    pub expected_bytes: u64,
    pub downloaded_bytes: u64,
    pub partial_bytes: u64,
    pub ready: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ZonosStatus {
    pub runtime_available: bool,
    pub ready: bool,
    pub loaded: bool,
    pub using_gpu: bool,
    pub low_memory_mode: bool,
    pub total_bytes: u64,
    pub downloaded_bytes: u64,
    pub model_dir: String,
    pub files: Vec<ZonosFileStatus>,
    pub voices: Vec<ZonosVoiceInfo>,
}

pub fn zonos_models_dir(db_path: &Path) -> PathBuf {
    db_path
        .parent()
        .unwrap_or_else(|| Path::new("."))
        .join("zonos3_models")
}

pub fn zonos_custom_voices_dir(db_path: &Path) -> PathBuf {
    zonos_models_dir(db_path).join("voices")
}

/// Strictly parse a NumPy v1/v2 `.npy` file containing a 1D float32 array of length 192.
pub fn parse_npy_f32_embedding(bytes: &[u8]) -> Result<Vec<f32>> {
    if bytes.len() < 10 || &bytes[..6] != b"\x93NUMPY" {
        return Err(anyhow!("无效的 .npy 魔数头"));
    }
    let major = bytes[6];
    let (header_len, data_offset) = match major {
        1 => {
            let h = u16::from_le_bytes([bytes[8], bytes[9]]) as usize;
            (h, 10 + h)
        }
        2 | 3 => {
            if bytes.len() < 12 {
                return Err(anyhow!("无效的 .npy v2/v3 头部长度"));
            }
            let h = u32::from_le_bytes([bytes[8], bytes[9], bytes[10], bytes[11]]) as usize;
            (h, 12 + h)
        }
        _ => return Err(anyhow!("不支持的 .npy 版本: {}", major)),
    };
    if bytes.len() < data_offset {
        return Err(anyhow!(".npy 头部截断"));
    }
    let header_bytes = &bytes[data_offset - header_len..data_offset];
    let header = std::str::from_utf8(header_bytes).context(".npy 头部不是合法 UTF-8/ASCII")?;
    if !header.contains("'<f4'") && !header.contains("\"<f4\"") {
        return Err(anyhow!(".npy dtype 不是 little-endian float32 (<f4): {}", header.trim()));
    }
    if !(header.contains("(192,)") || header.contains("(192, )") || header.contains("(1, 192)")) {
        return Err(anyhow!(".npy shape 不是 (192,): {}", header.trim()));
    }
    let payload = &bytes[data_offset..];
    let expected = ZONOS_SPEAKER_DIM * 4;
    if payload.len() != expected {
        return Err(anyhow!(
            ".npy 向量字节长度不匹配: 期望 {}，实际 {}",
            expected,
            payload.len()
        ));
    }
    let mut out = Vec::with_capacity(ZONOS_SPEAKER_DIM);
    for chunk in payload.chunks_exact(4) {
        let v = f32::from_le_bytes([chunk[0], chunk[1], chunk[2], chunk[3]]);
        if !v.is_finite() {
            return Err(anyhow!(".npy 嵌入向量包含非有限浮点数 (NaN/Inf)"));
        }
        out.push(v);
    }
    Ok(out)
}

pub fn list_available_voices(db_path: &Path) -> Vec<ZonosVoiceInfo> {
    let mut out: Vec<ZonosVoiceInfo> = BUILTIN_ZONOS_VOICES
        .iter()
        .map(|v| ZonosVoiceInfo {
            id: v.id.to_string(),
            name: v.name.to_string(),
            subtitle: v.subtitle.to_string(),
            language: v.language.to_string(),
            badge: v.badge.to_string(),
            is_custom: false,
        })
        .collect();

    let custom_dir = zonos_custom_voices_dir(db_path);
    if let Ok(entries) = std::fs::read_dir(&custom_dir) {
        let mut custom_entries: Vec<(String, PathBuf)> = entries
            .flatten()
            .filter_map(|e| {
                let p = e.path();
                let name = p.file_name()?.to_str()?.to_string();
                let stem = name.strip_suffix(".embedding.npy")?;
                if stem.is_empty() {
                    return None;
                }
                Some((stem.to_string(), p))
            })
            .collect();
        custom_entries.sort_by(|a, b| a.0.cmp(&b.0));
        for (stem, path) in custom_entries {
            if out.iter().any(|v| v.id == stem) {
                continue;
            }
            if let Ok(bytes) = std::fs::read(&path) {
                if parse_npy_f32_embedding(&bytes).is_ok() {
                    out.push(ZonosVoiceInfo {
                        id: stem.clone(),
                        name: format!("{} · 自定义音色", stem),
                        subtitle: "本地导入或克隆的 192 维声纹嵌入".to_string(),
                        language: "zh".to_string(),
                        badge: "自定义".to_string(),
                        is_custom: true,
                    });
                }
            }
        }
    }
    out
}

pub fn has_cjk(text: &str) -> bool {
    text.chars().any(|c| {
        let u = c as u32;
        (0x4E00..=0x9FFF).contains(&u) || (0x3400..=0x4DBF).contains(&u)
    })
}

pub fn resolve_voice_id_for_text(preferred: Option<&str>, text: &str) -> String {
    if let Some(p) = preferred {
        let t = p.trim();
        if !t.is_empty()
            && !t.contains("Neural")
            && t != "system_enhanced"
            && t != "nova"
            && !t.starts_with("zh_female_")
            && !t.starts_with("zh_male_")
            && !t.starts_with("BV")
        {
            return t.to_string();
        }
    }
    if has_cjk(text) {
        ZONOS_DEFAULT_ZH_VOICE.to_string()
    } else {
        ZONOS_DEFAULT_EN_VOICE.to_string()
    }
}

pub fn resolve_voice_embedding(db_path: &Path, voice_id: &str) -> Result<(String, Vec<f32>)> {
    let trimmed = voice_id.trim();
    if let Some(b) = BUILTIN_ZONOS_VOICES.iter().find(|v| v.id == trimmed) {
        return Ok((b.id.to_string(), parse_npy_f32_embedding(b.npy_bytes)?));
    }
    if !trimmed.is_empty()
        && !trimmed.contains('/')
        && !trimmed.contains('\\')
        && !trimmed.contains("..")
    {
        let custom_path = zonos_custom_voices_dir(db_path).join(format!("{}.embedding.npy", trimmed));
        if custom_path.exists() {
            let bytes = std::fs::read(&custom_path)?;
            return Ok((trimmed.to_string(), parse_npy_f32_embedding(&bytes)?));
        }
    }
    let fallback = &BUILTIN_ZONOS_VOICES[0];
    Ok((fallback.id.to_string(), parse_npy_f32_embedding(fallback.npy_bytes)?))
}

pub fn is_model_ready(db_path: &Path) -> bool {
    let dir = zonos_models_dir(db_path);
    ZONOS_MODEL_FILES.iter().all(|spec| {
        let p = dir.join(spec.file_name);
        std::fs::metadata(&p)
            .map(|m| m.is_file() && m.len() == spec.expected_bytes)
            .unwrap_or(false)
    })
}

pub fn get_zonos_status(db_path: &Path) -> ZonosStatus {
    let dir = zonos_models_dir(db_path);
    let mut downloaded = 0u64;
    let mut ready_all = true;
    let mut files = Vec::with_capacity(ZONOS_MODEL_FILES.len());

    for spec in &ZONOS_MODEL_FILES {
        let final_path = dir.join(spec.file_name);
        let part_path = dir.join(format!("{}.part", spec.file_name));
        let final_len = std::fs::metadata(&final_path)
            .ok()
            .filter(|m| m.is_file())
            .map(|m| m.len())
            .unwrap_or(0);
        let is_ready = final_len == spec.expected_bytes;
        let part_len = if is_ready {
            0
        } else {
            std::fs::metadata(&part_path)
                .ok()
                .filter(|m| m.is_file())
                .map(|m| m.len().min(spec.expected_bytes))
                .unwrap_or(0)
        };
        if !is_ready {
            ready_all = false;
        }
        downloaded += if is_ready { spec.expected_bytes } else { part_len };
        files.push(ZonosFileStatus {
            file_name: spec.file_name.to_string(),
            label: spec.label.to_string(),
            expected_bytes: spec.expected_bytes,
            downloaded_bytes: if is_ready { spec.expected_bytes } else { 0 },
            partial_bytes: part_len,
            ready: is_ready,
        });
    }

    let (loaded, using_gpu, low_memory_mode) = {
        let guard = ENGINE_STATE.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(eng) = guard.as_ref() {
            (true, eng.using_gpu, eng.low_memory_mode)
        } else {
            (false, false, false)
        }
    };

    ZonosStatus {
        runtime_available: is_runtime_available(),
        ready: ready_all,
        loaded,
        using_gpu,
        low_memory_mode,
        total_bytes: zonos_total_expected_bytes(),
        downloaded_bytes: downloaded,
        model_dir: dir.to_string_lossy().to_string(),
        files,
        voices: list_available_voices(db_path),
    }
}

fn sha256_file_hex(path: &Path) -> Result<String> {
    let mut file = std::fs::File::open(path)?;
    let mut hasher = Sha256::new();
    let mut buf = vec![0u8; 256 * 1024];
    loop {
        let n = file.read(&mut buf)?;
        if n == 0 {
            break;
        }
        hasher.update(&buf[..n]);
    }
    Ok(hex::encode(hasher.finalize()))
}

fn build_download_sources(file_name: &str, custom_mirror: Option<&str>) -> Vec<(String, String)> {
    let mut sources = Vec::new();
    if let Some(m) = custom_mirror {
        let trimmed = m.trim().trim_end_matches('/');
        if !trimmed.is_empty() && (trimmed.starts_with("http://") || trimmed.starts_with("https://")) {
            let url = if trimmed.ends_with(".gguf") {
                trimmed.to_string()
            } else if trimmed.contains("/gguf") {
                format!("{}/{}", trimmed, file_name)
            } else {
                format!("{}/Zyphra/ZONOS3-Mini/resolve/main/gguf/{}", trimmed, file_name)
            };
            let host = url::Url::parse(&url)
                .ok()
                .and_then(|u| u.host_str().map(|s| s.to_string()))
                .unwrap_or_else(|| "自定义源".to_string());
            sources.push((url, host));
        }
    }
    sources.push((
        format!(
            "https://hf-mirror.com/Zyphra/ZONOS3-Mini/resolve/main/gguf/{}",
            file_name
        ),
        "hf-mirror.com".to_string(),
    ));
    sources.push((
        format!(
            "https://huggingface.co/Zyphra/ZONOS3-Mini/resolve/main/gguf/{}",
            file_name
        ),
        "huggingface.co".to_string(),
    ));
    sources
}

pub async fn download_zonos_models(
    db_path: &Path,
    custom_mirror: Option<String>,
    cancel: Arc<AtomicBool>,
    on_progress: impl Fn(Value) + Send + Sync,
) -> Result<ZonosStatus> {
    let dir = zonos_models_dir(db_path);
    std::fs::create_dir_all(&dir)?;
    std::fs::create_dir_all(zonos_custom_voices_dir(db_path))?;

    let client = reqwest::Client::builder()
        .connect_timeout(Duration::from_secs(18))
        .read_timeout(Duration::from_secs(45))
        .user_agent("ReaderQ/2.0 (ZONOS3-Mini Downloader)")
        .build()?;

    let overall_total = zonos_total_expected_bytes();
    let total_files = ZONOS_MODEL_FILES.len();
    let mut completed_bytes_before = 0u64;

    for (idx, spec) in ZONOS_MODEL_FILES.iter().enumerate() {
        if cancel.load(Ordering::Relaxed) {
            return Err(anyhow!("模型下载已暂停，已保留断点进度"));
        }

        let final_path = dir.join(spec.file_name);
        let part_path = dir.join(format!("{}.part", spec.file_name));

        if let Ok(meta) = std::fs::metadata(&final_path) {
            if meta.len() == spec.expected_bytes {
                on_progress(json!({
                    "stage": "verifying",
                    "file": spec.file_name,
                    "label": spec.label,
                    "file_index": idx + 1,
                    "total_files": total_files,
                    "downloaded_bytes": spec.expected_bytes,
                    "total_bytes": spec.expected_bytes,
                    "overall_downloaded": completed_bytes_before + spec.expected_bytes,
                    "overall_total": overall_total,
                    "speed_bps": 0,
                    "source_host": "本地已就绪",
                }));
                let hash = tokio::task::spawn_blocking({
                    let p = final_path.clone();
                    move || sha256_file_hex(&p)
                })
                .await??;
                if hash.eq_ignore_ascii_case(spec.sha256_hex) {
                    completed_bytes_before += spec.expected_bytes;
                    continue;
                } else {
                    let _ = std::fs::remove_file(&final_path);
                }
            }
        }

        let sources = build_download_sources(spec.file_name, custom_mirror.as_deref());
        let mut last_err: Option<anyhow::Error> = None;
        let mut file_ok = false;

        for (url, host) in sources {
            if cancel.load(Ordering::Relaxed) {
                return Err(anyhow!("模型下载已暂停，已保留断点进度"));
            }

            let mut existing_len = std::fs::metadata(&part_path)
                .ok()
                .filter(|m| m.is_file())
                .map(|m| m.len())
                .unwrap_or(0);
            if existing_len > spec.expected_bytes {
                let _ = std::fs::remove_file(&part_path);
                existing_len = 0;
            }

            let mut req = client.get(&url);
            if existing_len > 0 {
                req = req.header(reqwest::header::RANGE, format!("bytes={}-", existing_len));
            }

            let resp = match req.send().await {
                Ok(r) => r,
                Err(e) => {
                    last_err = Some(anyhow!("连接 {} 失败: {}", host, e));
                    continue;
                }
            };

            let status = resp.status();
            let mut file = if existing_len > 0 && status == reqwest::StatusCode::PARTIAL_CONTENT {
                std::fs::OpenOptions::new()
                    .create(true)
                    .append(true)
                    .open(&part_path)?
            } else if status.is_success() || (existing_len > 0 && status == reqwest::StatusCode::RANGE_NOT_SATISFIABLE) {
                if status == reqwest::StatusCode::RANGE_NOT_SATISFIABLE {
                    existing_len = std::fs::metadata(&part_path).map(|m| m.len()).unwrap_or(0);
                    if existing_len == spec.expected_bytes {
                        // Already downloaded, jump to hash verification
                        let hash = tokio::task::spawn_blocking({
                            let p = part_path.clone();
                            move || sha256_file_hex(&p)
                        })
                        .await??;
                        if hash.eq_ignore_ascii_case(spec.sha256_hex) {
                            std::fs::rename(&part_path, &final_path)?;
                            file_ok = true;
                            break;
                        }
                        let _ = std::fs::remove_file(&part_path);
                        continue;
                    }
                    let _ = std::fs::remove_file(&part_path);
                    continue;
                }
                existing_len = 0;
                std::fs::File::create(&part_path)?
            } else {
                last_err = Some(anyhow!("{} 返回 HTTP {}", host, status.as_u16()));
                continue;
            };

            let mut downloaded = existing_len;
            let mut bytes_since_tick = 0u64;
            let mut last_tick = Instant::now();

            on_progress(json!({
                "stage": "downloading",
                "file": spec.file_name,
                "label": spec.label,
                "file_index": idx + 1,
                "total_files": total_files,
                "downloaded_bytes": downloaded,
                "total_bytes": spec.expected_bytes,
                "overall_downloaded": completed_bytes_before + downloaded,
                "overall_total": overall_total,
                "speed_bps": 0,
                "source_host": host,
            }));

            let mut stream = resp.bytes_stream();
            let mut stream_err: Option<anyhow::Error> = None;
            while let Some(chunk_res) = stream.next().await {
                if cancel.load(Ordering::Relaxed) {
                    let _ = file.flush();
                    return Err(anyhow!("模型下载已暂停，已保留断点进度"));
                }
                let chunk = match chunk_res {
                    Ok(c) => c,
                    Err(e) => {
                        stream_err = Some(anyhow!("从 {} 接收数据中断: {}", host, e));
                        break;
                    }
                };
                file.write_all(&chunk)?;
                downloaded += chunk.len() as u64;
                bytes_since_tick += chunk.len() as u64;

                let elapsed = last_tick.elapsed();
                if elapsed >= Duration::from_millis(250) {
                    let speed_bps = (bytes_since_tick as f64 / elapsed.as_secs_f64()) as u64;
                    bytes_since_tick = 0;
                    last_tick = Instant::now();
                    on_progress(json!({
                        "stage": "downloading",
                        "file": spec.file_name,
                        "label": spec.label,
                        "file_index": idx + 1,
                        "total_files": total_files,
                        "downloaded_bytes": downloaded.min(spec.expected_bytes),
                        "total_bytes": spec.expected_bytes,
                        "overall_downloaded": (completed_bytes_before + downloaded.min(spec.expected_bytes)),
                        "overall_total": overall_total,
                        "speed_bps": speed_bps,
                        "source_host": host,
                    }));
                }
            }
            file.flush()?;
            drop(file);

            if let Some(e) = stream_err {
                last_err = Some(e);
                continue;
            }

            if downloaded != spec.expected_bytes {
                last_err = Some(anyhow!(
                    "{} 文件大小不符: 期望 {}，实收 {}",
                    spec.file_name,
                    spec.expected_bytes,
                    downloaded
                ));
                if downloaded > spec.expected_bytes {
                    let _ = std::fs::remove_file(&part_path);
                }
                continue;
            }

            on_progress(json!({
                "stage": "verifying",
                "file": spec.file_name,
                "label": spec.label,
                "file_index": idx + 1,
                "total_files": total_files,
                "downloaded_bytes": downloaded,
                "total_bytes": spec.expected_bytes,
                "overall_downloaded": completed_bytes_before + spec.expected_bytes,
                "overall_total": overall_total,
                "speed_bps": 0,
                "source_host": host,
            }));

            let actual_hash = tokio::task::spawn_blocking({
                let p = part_path.clone();
                move || sha256_file_hex(&p)
            })
            .await??;

            if !actual_hash.eq_ignore_ascii_case(spec.sha256_hex) {
                let _ = std::fs::remove_file(&part_path);
                last_err = Some(anyhow!(
                    "{} SHA-256 校验未通过，已清理损坏缓存并切换源",
                    spec.file_name
                ));
                continue;
            }

            std::fs::rename(&part_path, &final_path)?;
            file_ok = true;
            break;
        }

        if !file_ok {
            return Err(last_err.unwrap_or_else(|| anyhow!("{} 下载失败", spec.file_name)));
        }
        completed_bytes_before += spec.expected_bytes;
    }

    Ok(get_zonos_status(db_path))
}

pub fn import_zonos_model_file(db_path: &Path, source_path: &str) -> Result<ZonosStatus> {
    let src = Path::new(source_path);
    if !src.is_file() {
        return Err(anyhow!("找不到选定的模型文件: {}", source_path));
    }
    let meta = std::fs::metadata(src)?;
    let spec = ZONOS_MODEL_FILES
        .iter()
        .find(|f| f.expected_bytes == meta.len())
        .or_else(|| {
            let name = src.file_name()?.to_str()?;
            ZONOS_MODEL_FILES.iter().find(|f| f.file_name == name)
        })
        .ok_or_else(|| {
            anyhow!(
                "无法识别该模型文件（需为官方 backbone-ptq.gguf 或 zac-keep2.gguf，当前大小 {} bytes）",
                meta.len()
            )
        })?;

    if meta.len() != spec.expected_bytes {
        return Err(anyhow!(
            "{} 文件大小不匹配：期望 {} bytes，实际 {} bytes",
            spec.file_name,
            spec.expected_bytes,
            meta.len()
        ));
    }
    let actual_hash = sha256_file_hex(src)?;
    if !actual_hash.eq_ignore_ascii_case(spec.sha256_hex) {
        return Err(anyhow!(
            "{} SHA-256 校验失败，请确认文件完整且来自官方 Zyphra/ZONOS3-Mini",
            spec.file_name
        ));
    }

    let dir = zonos_models_dir(db_path);
    std::fs::create_dir_all(&dir)?;
    let dst = dir.join(spec.file_name);
    let tmp = dir.join(format!("{}.importing", spec.file_name));
    std::fs::copy(src, &tmp)?;
    std::fs::rename(&tmp, &dst)?;
    let _ = std::fs::remove_file(dir.join(format!("{}.part", spec.file_name)));

    Ok(get_zonos_status(db_path))
}

pub fn delete_zonos_models(db_path: &Path) -> Result<ZonosStatus> {
    unload_zonos_runtime();
    let dir = zonos_models_dir(db_path);
    for spec in &ZONOS_MODEL_FILES {
        let _ = std::fs::remove_file(dir.join(spec.file_name));
        let _ = std::fs::remove_file(dir.join(format!("{}.part", spec.file_name)));
        let _ = std::fs::remove_file(dir.join(format!("{}.importing", spec.file_name)));
    }
    Ok(get_zonos_status(db_path))
}

// ============================================================================
// Short-sentence splitting + zyphra-textnorm + PCM -> 16-bit mono WAV encoding
// ============================================================================

pub fn split_zonos_subsentences(text: &str, max_chars: usize) -> Vec<String> {
    let trimmed = text.trim();
    if trimmed.is_empty() {
        return Vec::new();
    }
    let limit = max_chars.max(24);
    if trimmed.chars().count() <= limit {
        return vec![trimmed.to_string()];
    }

    let split_by = |input: &str, delims: &[char]| -> Vec<String> {
        let mut parts = Vec::new();
        let mut cur = String::new();
        for ch in input.chars() {
            cur.push(ch);
            if delims.contains(&ch) {
                let s = cur.trim();
                if !s.is_empty() {
                    parts.push(s.to_string());
                }
                cur.clear();
            }
        }
        let tail = cur.trim();
        if !tail.is_empty() {
            parts.push(tail.to_string());
        }
        parts
    };

    let primary_delims = ['。', '！', '？', '!', '?', '；', ';', '\n'];
    let secondary_delims = ['，', ',', '：', ':'];

    let mut pieces = Vec::new();
    for seg in split_by(trimmed, &primary_delims) {
        if seg.chars().count() <= limit {
            pieces.push(seg);
        } else {
            for sub in split_by(&seg, &secondary_delims) {
                if sub.chars().count() <= limit {
                    pieces.push(sub);
                } else {
                    let chars: Vec<char> = sub.chars().collect();
                    for chunk in chars.chunks(limit) {
                        let s: String = chunk.iter().collect();
                        let s = s.trim();
                        if !s.is_empty() {
                            pieces.push(s.to_string());
                        }
                    }
                }
            }
        }
    }

    // Greedily merge short adjacent pieces up to `limit` chars so prosody remains natural.
    let mut merged: Vec<String> = Vec::new();
    let mut buf = String::new();
    for p in pieces {
        let p_len = p.chars().count();
        let b_len = buf.chars().count();
        if !buf.is_empty() && b_len + p_len + 1 > limit {
            merged.push(buf.trim().to_string());
            buf.clear();
        }
        if !buf.is_empty() && !has_cjk(&buf) && !has_cjk(&p) {
            buf.push(' ');
        }
        buf.push_str(&p);
    }
    if !buf.trim().is_empty() {
        merged.push(buf.trim().to_string());
    }
    merged
}

pub fn normalize_for_zonos(text: &str) -> String {
    let lang = if has_cjk(text) { "zh" } else { "en" };
    let normalized = zyphra_textnorm::normalize(text, lang);
    let cleaned = normalized.trim();
    if cleaned.is_empty() {
        text.trim().to_string()
    } else {
        cleaned.to_string()
    }
}

pub fn encode_pcm_f32_to_wav_i16(samples: &[f32], sample_rate: u32) -> Vec<u8> {
    let data_len = (samples.len() as u32).saturating_mul(2);
    let riff_len = 36u32.saturating_add(data_len);
    let byte_rate = sample_rate.saturating_mul(2);
    let mut out = Vec::with_capacity(44 + data_len as usize);
    out.extend_from_slice(b"RIFF");
    out.extend_from_slice(&riff_len.to_le_bytes());
    out.extend_from_slice(b"WAVE");
    out.extend_from_slice(b"fmt ");
    out.extend_from_slice(&16u32.to_le_bytes()); // PCM chunk size
    out.extend_from_slice(&1u16.to_le_bytes()); // PCM format
    out.extend_from_slice(&1u16.to_le_bytes()); // mono
    out.extend_from_slice(&sample_rate.to_le_bytes());
    out.extend_from_slice(&byte_rate.to_le_bytes());
    out.extend_from_slice(&2u16.to_le_bytes()); // block align
    out.extend_from_slice(&16u16.to_le_bytes()); // bits per sample
    out.extend_from_slice(b"data");
    out.extend_from_slice(&data_len.to_le_bytes());
    for &s in samples {
        let clamped = if s.is_finite() { s.clamp(-1.0, 1.0) } else { 0.0 };
        let q = (clamped * 32767.0).round() as i16;
        out.extend_from_slice(&q.to_le_bytes());
    }
    out
}

// ============================================================================
// Native Bridge Dynamic / Static FFI Loading
// ============================================================================

#[repr(C)]
struct ZonosBridgeCtxOpaque {
    _private: [u8; 0],
}

type CancelCb = extern "C" fn(user_data: *mut c_void) -> c_int;

type FnCreate = unsafe extern "C" fn(
    backbone_path: *const c_char,
    zac_path: *const c_char,
    use_gpu: c_int,
    low_memory_mode: c_int,
    n_threads: c_int,
    err_buf: *mut c_char,
    err_buf_len: usize,
) -> *mut ZonosBridgeCtxOpaque;

type FnSynthesize = unsafe extern "C" fn(
    ctx: *mut ZonosBridgeCtxOpaque,
    normalized_text: *const c_char,
    speaker_embedding: *const f32,
    speaker_dim: c_int,
    max_frames: c_int,
    seed: u32,
    cancel_cb: Option<CancelCb>,
    cancel_user_data: *mut c_void,
    out_pcm: *mut *mut f32,
    out_num_samples: *mut usize,
    out_sample_rate: *mut c_int,
    err_buf: *mut c_char,
    err_buf_len: usize,
) -> c_int;

type FnFreePcm = unsafe extern "C" fn(pcm: *mut f32);
type FnDestroy = unsafe extern "C" fn(ctx: *mut ZonosBridgeCtxOpaque);
type FnIsGpu = unsafe extern "C" fn(ctx: *const ZonosBridgeCtxOpaque) -> c_int;

#[derive(Clone, Copy)]
struct ZonosBridgeVTable {
    create: FnCreate,
    synthesize_pcm: FnSynthesize,
    free_pcm: FnFreePcm,
    destroy: FnDestroy,
    is_gpu: FnIsGpu,
}

unsafe impl Send for ZonosBridgeVTable {}
unsafe impl Sync for ZonosBridgeVTable {}

#[cfg(all(target_os = "ios", feature = "zonos_ios_static"))]
extern "C" {
    fn zonos3_bridge_create(
        backbone_path: *const c_char,
        zac_path: *const c_char,
        use_gpu: c_int,
        low_memory_mode: c_int,
        n_threads: c_int,
        err_buf: *mut c_char,
        err_buf_len: usize,
    ) -> *mut ZonosBridgeCtxOpaque;
    fn zonos3_bridge_synthesize_pcm(
        ctx: *mut ZonosBridgeCtxOpaque,
        normalized_text: *const c_char,
        speaker_embedding: *const f32,
        speaker_dim: c_int,
        max_frames: c_int,
        seed: u32,
        cancel_cb: Option<CancelCb>,
        cancel_user_data: *mut c_void,
        out_pcm: *mut *mut f32,
        out_num_samples: *mut usize,
        out_sample_rate: *mut c_int,
        err_buf: *mut c_char,
        err_buf_len: usize,
    ) -> c_int;
    fn zonos3_bridge_free_pcm(pcm: *mut f32);
    fn zonos3_bridge_destroy(ctx: *mut ZonosBridgeCtxOpaque);
    fn zonos3_bridge_is_gpu(ctx: *const ZonosBridgeCtxOpaque) -> c_int;
}

#[cfg(all(target_os = "ios", feature = "zonos_ios_static"))]
fn resolve_bridge_vtable() -> Option<ZonosBridgeVTable> {
    Some(ZonosBridgeVTable {
        create: zonos3_bridge_create,
        synthesize_pcm: zonos3_bridge_synthesize_pcm,
        free_pcm: zonos3_bridge_free_pcm,
        destroy: zonos3_bridge_destroy,
        is_gpu: zonos3_bridge_is_gpu,
    })
}

#[cfg(not(all(target_os = "ios", feature = "zonos_ios_static")))]
fn resolve_bridge_vtable() -> Option<ZonosBridgeVTable> {
    static VTABLE: Lazy<Option<ZonosBridgeVTable>> = Lazy::new(|| {
        #[cfg(unix)]
        unsafe {
            let candidate_paths: Vec<CString> = {
                let mut v = Vec::new();
                if let Ok(env_p) = std::env::var("READERQ_ZONOS3_LIB") {
                    if !env_p.trim().is_empty() {
                        if let Ok(cs) = CString::new(env_p.trim()) {
                            v.push(cs);
                        }
                    }
                }
                #[cfg(target_os = "android")]
                {
                    v.push(CString::new("libzonos3_bridge.so").unwrap());
                }
                v
            };

            for path in candidate_paths {
                let handle = libc::dlopen(path.as_ptr(), libc::RTLD_NOW | libc::RTLD_LOCAL);
                if handle.is_null() {
                    continue;
                }
                let sym = |name: &str| -> *mut c_void {
                    let cs = CString::new(name).unwrap();
                    libc::dlsym(handle, cs.as_ptr())
                };
                let p_create = sym("zonos3_bridge_create");
                let p_synth = sym("zonos3_bridge_synthesize_pcm");
                let p_free = sym("zonos3_bridge_free_pcm");
                let p_destroy = sym("zonos3_bridge_destroy");
                let p_is_gpu = sym("zonos3_bridge_is_gpu");
                if !p_create.is_null()
                    && !p_synth.is_null()
                    && !p_free.is_null()
                    && !p_destroy.is_null()
                    && !p_is_gpu.is_null()
                {
                    return Some(ZonosBridgeVTable {
                        create: std::mem::transmute::<*mut c_void, FnCreate>(p_create),
                        synthesize_pcm: std::mem::transmute::<*mut c_void, FnSynthesize>(p_synth),
                        free_pcm: std::mem::transmute::<*mut c_void, FnFreePcm>(p_free),
                        destroy: std::mem::transmute::<*mut c_void, FnDestroy>(p_destroy),
                        is_gpu: std::mem::transmute::<*mut c_void, FnIsGpu>(p_is_gpu),
                    });
                }
            }
            None
        }
        #[cfg(not(unix))]
        {
            None
        }
    });
    *VTABLE
}

pub fn is_runtime_available() -> bool {
    resolve_bridge_vtable().is_some()
}

struct LoadedZonosEngine {
    ptr: *mut ZonosBridgeCtxOpaque,
    vt: ZonosBridgeVTable,
    using_gpu: bool,
    low_memory_mode: bool,
}

unsafe impl Send for LoadedZonosEngine {}

impl Drop for LoadedZonosEngine {
    fn drop(&mut self) {
        if !self.ptr.is_null() {
            unsafe { (self.vt.destroy)(self.ptr) };
            self.ptr = std::ptr::null_mut();
        }
    }
}

static ENGINE_STATE: Lazy<Mutex<Option<LoadedZonosEngine>>> = Lazy::new(|| Mutex::new(None));
static LAST_USED_EPOCH_MS: AtomicU64 = AtomicU64::new(0);
static WATCHDOG_STARTED: AtomicBool = AtomicBool::new(false);

fn now_epoch_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_millis() as u64
}

fn ensure_idle_watchdog() {
    if WATCHDOG_STARTED
        .compare_exchange(false, true, Ordering::SeqCst, Ordering::SeqCst)
        .is_err()
    {
        return;
    }
    std::thread::Builder::new()
        .name("zonos-idle-watchdog".to_string())
        .spawn(|| loop {
            std::thread::sleep(Duration::from_secs(15));
            let last = LAST_USED_EPOCH_MS.load(Ordering::Relaxed);
            if last == 0 {
                continue;
            }
            if now_epoch_ms().saturating_sub(last) >= ZONOS_IDLE_UNLOAD_MS {
                if let Ok(mut guard) = ENGINE_STATE.try_lock() {
                    if guard.is_some() {
                        *guard = None;
                        LAST_USED_EPOCH_MS.store(0, Ordering::Relaxed);
                    }
                }
            }
        })
        .ok();
}

pub fn unload_zonos_runtime() {
    let mut guard = ENGINE_STATE.lock().unwrap_or_else(|e| e.into_inner());
    *guard = None;
    LAST_USED_EPOCH_MS.store(0, Ordering::Relaxed);
}

extern "C" fn bridge_cancel_trampoline(user_data: *mut c_void) -> c_int {
    if user_data.is_null() {
        return 0;
    }
    let flag = unsafe { &*(user_data as *const AtomicBool) };
    if flag.load(Ordering::Relaxed) {
        1
    } else {
        0
    }
}

fn err_buf_to_string(buf: &[c_char]) -> String {
    let cstr = unsafe { CStr::from_ptr(buf.as_ptr()) };
    cstr.to_string_lossy().trim().to_string()
}

pub async fn synthesize_zonos_wav(
    db_path: &Path,
    text: &str,
    voice_id: Option<&str>,
    device_memory_mb: Option<u64>,
    cancel: Arc<AtomicBool>,
) -> Result<(Vec<u8>, String)> {
    if !is_runtime_available() {
        return Err(anyhow!("当前平台尚未内置 ZONOS3-Mini 原生推理运行时"));
    }
    if !is_model_ready(db_path) {
        return Err(anyhow!("尚未下载 ZONOS3-Mini 离线模型（约 1.04 GB），请前往设置下载"));
    }

    let resolved_voice_hint = resolve_voice_id_for_text(voice_id, text);
    let (actual_voice_id, embedding) = resolve_voice_embedding(db_path, &resolved_voice_hint)?;
    let segments = split_zonos_subsentences(text, ZONOS_MAX_SUBSENTENCE_CHARS);
    if segments.is_empty() {
        return Err(anyhow!("朗读文本为空"));
    }

    let model_dir = zonos_models_dir(db_path);
    let backbone_path = model_dir.join(ZONOS_BACKBONE_FILE);
    let zac_path = model_dir.join(ZONOS_ZAC_FILE);

    let low_mem = if cfg!(target_os = "ios") {
        device_memory_mb
            .map(|mb| mb > 0 && mb < ZONOS_LOW_MEM_THRESHOLD_MB)
            .unwrap_or(false)
    } else {
        device_memory_mb
            .map(|mb| mb > 0 && mb < 5_500)
            .unwrap_or(false)
    };
    let prefer_gpu = cfg!(target_os = "ios") && !cfg!(target_abi = "sim");

    ensure_idle_watchdog();

    let wav_bytes = tokio::task::spawn_blocking(move || -> Result<Vec<u8>> {
        let vt = resolve_bridge_vtable().ok_or_else(|| anyhow!("ZONOS3-Mini 运行时不可用"))?;
        let mut guard = ENGINE_STATE.lock().unwrap_or_else(|e| e.into_inner());
        LAST_USED_EPOCH_MS.store(now_epoch_ms(), Ordering::Relaxed);

        if guard.is_none() {
            let b_cstr = CString::new(backbone_path.to_string_lossy().as_ref())?;
            let z_cstr = CString::new(zac_path.to_string_lossy().as_ref())?;
            let mut err_buf = vec![0 as c_char; 512];
            let ptr = unsafe {
                (vt.create)(
                    b_cstr.as_ptr(),
                    z_cstr.as_ptr(),
                    if prefer_gpu { 1 } else { 0 },
                    if low_mem { 1 } else { 0 },
                    4,
                    err_buf.as_mut_ptr(),
                    err_buf.len(),
                )
            };
            if ptr.is_null() {
                let msg = err_buf_to_string(&err_buf);
                return Err(anyhow!(
                    "加载 ZONOS3-Mini 本地模型失败: {}",
                    if msg.is_empty() { "未知原生错误" } else { &msg }
                ));
            }
            let using_gpu = unsafe { (vt.is_gpu)(ptr) != 0 };
            *guard = Some(LoadedZonosEngine {
                ptr,
                vt,
                using_gpu,
                low_memory_mode: low_mem,
            });
        }

        let engine = guard.as_mut().unwrap();
        let mut combined_pcm: Vec<f32> = Vec::new();
        let mut sample_rate: u32 = 44_100;

        for (seg_idx, seg) in segments.iter().enumerate() {
            if cancel.load(Ordering::Relaxed) {
                return Err(anyhow!("本地语音合成已取消"));
            }
            let normalized = normalize_for_zonos(seg);
            let txt_cstr = CString::new(normalized.replace('\0', " "))?;
            // Cap max generated frames proportionally to text length to curb hallucinations.
            let char_count = seg.chars().count();
            let max_frames = (char_count * 6 + 60).clamp(120, 600) as c_int;
            let seed = 42u32.wrapping_add(seg_idx as u32);

            let mut out_pcm: *mut f32 = std::ptr::null_mut();
            let mut out_samples: usize = 0;
            let mut out_sr: c_int = 44_100;
            let mut err_buf = vec![0 as c_char; 512];
            let cancel_ptr = Arc::as_ptr(&cancel) as *mut c_void;

            let rc = unsafe {
                (engine.vt.synthesize_pcm)(
                    engine.ptr,
                    txt_cstr.as_ptr(),
                    embedding.as_ptr(),
                    embedding.len() as c_int,
                    max_frames,
                    seed,
                    Some(bridge_cancel_trampoline),
                    cancel_ptr,
                    &mut out_pcm,
                    &mut out_samples,
                    &mut out_sr,
                    err_buf.as_mut_ptr(),
                    err_buf.len(),
                )
            };

            if rc != 0 {
                if !out_pcm.is_null() {
                    unsafe { (engine.vt.free_pcm)(out_pcm) };
                }
                let msg = err_buf_to_string(&err_buf);
                return Err(anyhow!(
                    "ZONOS3-Mini 合成失败: {}",
                    if msg.is_empty() { format!("错误码 {}", rc) } else { msg }
                ));
            }

            if !out_pcm.is_null() && out_samples > 0 {
                let slice = unsafe { std::slice::from_raw_parts(out_pcm, out_samples) };
                if out_sr > 0 {
                    sample_rate = out_sr as u32;
                }
                if seg_idx > 0 && !combined_pcm.is_empty() {
                    let silence_samples =
                        (sample_rate as usize * ZONOS_INTER_CHUNK_SILENCE_MS) / 1000;
                    combined_pcm.resize(combined_pcm.len() + silence_samples, 0.0);
                }
                combined_pcm.extend_from_slice(slice);
                unsafe { (engine.vt.free_pcm)(out_pcm) };
            }
            LAST_USED_EPOCH_MS.store(now_epoch_ms(), Ordering::Relaxed);
        }

        if combined_pcm.is_empty() {
            return Err(anyhow!("ZONOS3-Mini 未生成有效音频采样"));
        }
        Ok(encode_pcm_f32_to_wav_i16(&combined_pcm, sample_rate))
    })
    .await??;

    Ok((wav_bytes, actual_voice_id))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_all_builtin_zonos_voice_embeddings_are_valid() {
        assert_eq!(BUILTIN_ZONOS_VOICES.len(), 8);
        for v in BUILTIN_ZONOS_VOICES {
            assert_eq!(v.npy_bytes.len(), 896, "voice {} size mismatch", v.id);
            let vec = parse_npy_f32_embedding(v.npy_bytes)
                .unwrap_or_else(|e| panic!("voice {} parse failed: {}", v.id, e));
            assert_eq!(vec.len(), 192);
            let norm: f32 = vec.iter().map(|x| x * x).sum::<f32>().sqrt();
            assert!(norm > 1.0 && norm < 20.0, "voice {} unexpected norm {}", v.id, norm);
        }
    }

    #[test]
    fn test_parse_npy_rejects_invalid_payload() {
        assert!(parse_npy_f32_embedding(b"not a npy").is_err());
        let mut bad = BUILTIN_ZONOS_VOICES[0].npy_bytes.to_vec();
        bad.truncate(200);
        assert!(parse_npy_f32_embedding(&bad).is_err());
    }

    #[test]
    fn test_split_zonos_subsentences_chinese_and_english() {
        let zh = "第一句话很清晰。第二句话也非常自然！第三句话包含，一些逗号停顿，以及较长的阐述内容，用来测试短句切分逻辑是否能够保持自然呼吸感，并且不超越长度上限？收尾一句。";
        let parts = split_zonos_subsentences(zh, 60);
        assert!(parts.len() >= 2);
        for p in &parts {
            assert!(p.chars().count() <= 60, "piece too long: {}", p);
        }
        let en = "Hello world. This is a concise sentence.";
        let en_parts = split_zonos_subsentences(en, 110);
        assert_eq!(en_parts.len(), 1);
    }

    #[test]
    fn test_zyphra_textnorm_zh_and_en() {
        let en_norm = normalize_for_zonos("It costs $5.32.");
        assert!(en_norm.to_lowercase().contains("five"), "got: {}", en_norm);
        let zh_norm = normalize_for_zonos("今天是2026年12月29日，气温5度。");
        assert!(!zh_norm.is_empty());
    }

    #[test]
    fn test_encode_pcm_f32_to_wav_i16_header() {
        let pcm = vec![0.0f32, 0.5, -0.5, 1.5, -1.5, f32::NAN];
        let wav = encode_pcm_f32_to_wav_i16(&pcm, 44_100);
        assert_eq!(&wav[0..4], b"RIFF");
        assert_eq!(&wav[8..12], b"WAVE");
        assert_eq!(&wav[12..16], b"fmt ");
        assert_eq!(&wav[36..40], b"data");
        assert_eq!(wav.len(), 44 + pcm.len() * 2);
        let s_pos = i16::from_le_bytes([wav[50], wav[51]]);
        let s_neg = i16::from_le_bytes([wav[52], wav[53]]);
        let s_nan = i16::from_le_bytes([wav[54], wav[55]]);
        assert_eq!(s_pos, 32767);
        assert_eq!(s_neg, -32767);
        assert_eq!(s_nan, 0);
    }

    #[test]
    fn test_download_sources_order() {
        let s = build_download_sources("backbone-ptq.gguf", Some("https://cdn.example.com/models"));
        assert_eq!(s.len(), 3);
        assert!(s[0].0.starts_with("https://cdn.example.com/models/"));
        assert!(s[1].0.starts_with("https://hf-mirror.com/"));
        assert!(s[2].0.starts_with("https://huggingface.co/"));
    }
}
