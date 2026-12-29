use crate::db::get_settings;
use crate::models::AppSettings;
use anyhow::{anyhow, Context, Result};
use base64::Engine;
use chrono::Utc;
use futures_util::{SinkExt, StreamExt};
use rand::RngCore;
use rusqlite::Connection;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicI64, Ordering};
use std::sync::Arc;
use std::time::{Duration, SystemTime, UNIX_EPOCH};
use tokio_tungstenite::tungstenite::client::IntoClientRequest;
use tokio_tungstenite::tungstenite::Message;

const MAX_TTS_CACHE_BYTES: u64 = 256 * 1024 * 1024; // 256 MB LRU disk cache

// ============================================================================
// 1. Microsoft Edge Read-Aloud Neural TTS (Exact V2 `Sec-MS-GEC` CS64+SHA256)
// ============================================================================

const EDGE_TRUSTED_CLIENT_TOKEN: &str = "6A5AA1D4EAFF4E9FB37E23D68491D6F4";
const EDGE_CHROMIUM_FULL_VERSION: &str = "143.0.3650.75";
const EDGE_CHROMIUM_MAJOR: &str = "143";
const EDGE_WIN_EPOCH_SECS: i64 = 11_644_473_600;
const DEFAULT_EDGE_VOICE: &str = "zh-CN-XiaoxiaoNeural";

static EDGE_CLOCK_SKEW_MILLIS: AtomicI64 = AtomicI64::new(0);

const SHA256_INITIAL: [u32; 8] = [
    0x6A09E667, 0xBB67AE85, 0x3C6EF372, 0xA54FF53A,
    0x510E527F, 0x9B05688C, 0x1F83D9AB, 0x5BE0CD19,
];

const SHA256_STATE: [u32; 8] = [
    0xFD9FBEA2, 0x91243CE7, 0xBE499094, 0xCD2E1E0A,
    0x6C006F49, 0x04BD35AB, 0xFEB0A7E4, 0x03EFFBD2,
];

const SHA256_SCHEDULE: [u32; 14] = [
    0xEB24BF9E, 0x1558691F, 0xA0C09EE2, 0x0CFA32BA,
    0xA622EE8C, 0xD1DD9491, 0xC0DD25A0, 0xF9E70AB6,
    0xF0C31573, 0x7058CE4E, 0x7188E606, 0x00E5AB33,
    0xD258B060, 0x72766564,
];

const SHA256_ROUND_CONSTANTS: [u32; 64] = [
    0x428A2F98, 0x71374491, 0xB5C0FBCF, 0xE9B5DBA5,
    0x3956C25B, 0x59F111F1, 0x923F82A4, 0xAB1C5ED5,
    0xD807AA98, 0x12835B01, 0x243185BE, 0x550C7DC3,
    0x72BE5D74, 0x80DEB1FE, 0x9BDC06A7, 0xC19BF174,
    0xE49B69C1, 0xEFBE4786, 0x0FC19DC6, 0x240CA1CC,
    0x2DE92C6F, 0x4A7484AA, 0x5CB0A9DC, 0x76F988DA,
    0x983E5152, 0xA831C66D, 0xB00327C8, 0xBF597FC7,
    0xC6E00BF3, 0xD5A79147, 0x06CA6351, 0x14292967,
    0x27B70A85, 0x2E1B2138, 0x4D2C6DFC, 0x53380D13,
    0x650A7354, 0x766A0ABB, 0x81C2C92E, 0x92722C85,
    0xA2BFE8A1, 0xA81A664B, 0xC24B8B70, 0xC76C51A3,
    0xD192E819, 0xD6990624, 0xF40E3585, 0x106AA070,
    0x19A4C116, 0x1E376C08, 0x2748774C, 0x34B0BCB5,
    0x391C0CB3, 0x4ED8AA4A, 0x5B9CCA4F, 0x682E6FF3,
    0x748F82EE, 0x78A5636F, 0x84C87814, 0x8CC70208,
    0x90BEFFFA, 0xA4506CEB, 0xBEF9A3F7, 0xC67178F2,
];

const SHA256_ADJUSTMENT: u32 = 0xC9DC06A7;
const SHA256_SIGMA0_ADJUSTMENT: u32 = 0x059C0B80;
const SHA256_SIGMA1_ADJUSTMENT: u32 = 0x000B92C0;

const CS64_COEFFICIENTS: [(u32, u32); 14] = [
    (0xE82E91B1, 0xB32700D0),
    (0x44DE24C6, 0x88DFF51D),
    (0x3BEB65BC, 0x29514038),
    (0xC89C5933, 0xB328CBDF),
    (0x8D1EC211, 0xD405B4D5),
    (0x314EF5D5, 0x26E55F3C),
    (0xE92491B1, 0x607801C6),
    (0xF0A5B9D5, 0x82B2C1FB),
    (0x06064CF3, 0xFA51A3DA),
    (0xDA79FA60, 0x207CC464),
    (0xBED20560, 0x3C3C74F3),
    (0x89F9C9F8, 0xD2D14B61),
    (0x35FA38C6, 0xBB04A2C1),
    (0xCB49E3C6, 0xC5626167),
];
const CS64_FACTOR: u32 = 0x82893933;
const CS64_ADJUSTMENT0: u32 = 0xF2F90B1A;
const CS64_ADJUSTMENT1: u32 = 0x0B1A0000;

#[inline]
fn rol16(val: u32) -> u32 {
    val.rotate_left(16)
}

#[inline]
fn sigma0(v: u32) -> u32 {
    v.rotate_right(7) ^ v.rotate_right(18) ^ (v >> 3)
}

#[inline]
fn sigma1(v: u32) -> u32 {
    v.rotate_right(17) ^ v.rotate_right(19) ^ (v >> 10)
}

fn sha256_rounds(state: [u32; 8], words: &[u32; 64], first_round: usize) -> [u32; 8] {
    let mut a = state[0];
    let mut b = state[1];
    let mut c = state[2];
    let mut d = state[3];
    let mut e = state[4];
    let mut f = state[5];
    let mut g = state[6];
    let mut h = state[7];

    for idx in first_round..64 {
        let k = if first_round == 14 && idx == 14 {
            SHA256_ADJUSTMENT
        } else {
            SHA256_ROUND_CONSTANTS[idx]
        };
        let s1 = e.rotate_right(6) ^ e.rotate_right(11) ^ e.rotate_right(25);
        let ch = g ^ (e & (f ^ g));
        let t1 = h
            .wrapping_add(s1)
            .wrapping_add(ch)
            .wrapping_add(k)
            .wrapping_add(words[idx]);
        let s0 = a.rotate_right(2) ^ a.rotate_right(13) ^ a.rotate_right(22);
        let maj = (a & b) | (c & (a | b));
        let t2 = s0.wrapping_add(maj);

        h = g;
        g = f;
        f = e;
        e = d.wrapping_add(t1);
        d = c;
        c = b;
        b = a;
        a = t1.wrapping_add(t2);
    }
    [a, b, c, d, e, f, g, h]
}

fn expand_sha256_schedule(words: &mut [u32; 64], first_word: usize) {
    for idx in first_word..64 {
        let s1 = sigma1(words[idx - 2]);
        let s0 = sigma0(words[idx - 15]);
        words[idx] = s1
            .wrapping_add(words[idx - 7])
            .wrapping_add(s0)
            .wrapping_add(words[idx - 16]);
    }
}

fn edge_drm_sha256_init(salt7: &[u8]) -> [u32; 8] {
    let mut words = [0u32; 64];
    words[14] = u32::from_be_bytes([0, salt7[0], salt7[1], salt7[2]]);
    words[15] = u32::from_be_bytes([salt7[3], salt7[4], salt7[5], salt7[6]]);

    for idx in 16..30 {
        let mut val = SHA256_SCHEDULE[idx - 16];
        if idx - 2 >= 14 {
            let add = if idx == 16 {
                sigma1(words[idx - 2]) ^ SHA256_SIGMA1_ADJUSTMENT
            } else {
                sigma1(words[idx - 2])
            };
            val = val.wrapping_add(add);
        }
        if idx - 7 >= 14 {
            val = val.wrapping_add(words[idx - 7]);
        }
        if idx - 15 >= 14 {
            let add = if idx == 29 {
                sigma0(words[idx - 15]) ^ SHA256_SIGMA0_ADJUSTMENT
            } else {
                sigma0(words[idx - 15])
            };
            val = val.wrapping_add(add);
        }
        words[idx] = val;
    }

    words[30] = sigma1(words[28])
        .wrapping_add(words[23])
        .wrapping_add(sigma0(words[15]))
        .wrapping_add(words[14])
        .wrapping_add(SHA256_ADJUSTMENT)
        .wrapping_sub(SHA256_ROUND_CONSTANTS[14]);

    expand_sha256_schedule(&mut words, 31);
    let working = sha256_rounds(SHA256_STATE, &words, 14);
    let mut out = [0u32; 8];
    for i in 0..8 {
        out[i] = SHA256_INITIAL[i].wrapping_add(working[i]);
    }
    out
}

fn edge_drm_sha256_digest(data: &[u8]) -> [u8; 32] {
    let length = 57usize + data.len();
    let tail = &data[7..];
    let pad_zeros = (55isize - (length as isize)).rem_euclid(64) as usize;
    let mut padded = Vec::with_capacity(tail.len() + 1 + pad_zeros + 8);
    padded.extend_from_slice(tail);
    padded.push(0x80);
    padded.resize(padded.len() + pad_zeros, 0);
    padded.extend_from_slice(&((length as u64) * 8).to_be_bytes());

    let mut state = edge_drm_sha256_init(&data[..7]);
    for chunk in padded.chunks_exact(64) {
        let mut words = [0u32; 64];
        for (i, w_bytes) in chunk.chunks_exact(4).enumerate() {
            words[i] = u32::from_be_bytes([w_bytes[0], w_bytes[1], w_bytes[2], w_bytes[3]]);
        }
        expand_sha256_schedule(&mut words, 16);
        let working = sha256_rounds(state, &words, 0);
        for i in 0..8 {
            state[i] = state[i].wrapping_add(working[i]);
        }
    }

    let mut out = [0u8; 32];
    for (i, w) in state.iter().enumerate() {
        out[i * 4..(i + 1) * 4].copy_from_slice(&w.to_be_bytes());
    }
    out
}

fn words_le4_even(data: &[u8]) -> Vec<u32> {
    if data.is_empty() {
        return Vec::new();
    }
    let rem = data.len() % 4;
    let mut padded = data.to_vec();
    if rem != 0 {
        padded.resize(data.len() + (4 - rem), 0);
    }
    let mut words: Vec<u32> = padded
        .chunks_exact(4)
        .map(|c| u32::from_le_bytes([c[0], c[1], c[2], c[3]]))
        .collect();
    if words.len() % 2 == 1 {
        words.push(0);
    }
    words
}

fn edge_drm_cs64_digest(data: &[u8], digest: &[u8; 32]) -> (u32, u32) {
    let key_a = u32::from_le_bytes([digest[0], digest[1], digest[2], digest[3]]) | 1;
    let key_b = u32::from_le_bytes([digest[4], digest[5], digest[6], digest[7]]) | 1;
    let factors = [
        key_a.wrapping_mul(CS64_FACTOR),
        key_b.wrapping_mul(CS64_FACTOR),
    ];

    let mut terms: Vec<u32> = CS64_COEFFICIENTS
        .iter()
        .enumerate()
        .map(|(i, (coef, _))| coef.wrapping_mul(factors[i % 2]))
        .collect();
    let mut offsets: Vec<u32> = CS64_COEFFICIENTS.iter().map(|(_, off)| *off).collect();

    let mut prefixed = Vec::with_capacity(1 + data.len());
    prefixed.push(0u8);
    prefixed.extend_from_slice(data);

    for (idx, word) in words_le4_even(&prefixed).into_iter().enumerate() {
        let mut term = (word as u64) * (if idx % 2 == 0 { key_a } else { key_b } as u64);
        let mut offset = (rol16(word) as u64)
            * (if idx % 2 == 0 { 0xEF0569FBu64 } else { 0xC31713DBu64 });
        if idx == 0 {
            term = term.wrapping_add((CS64_ADJUSTMENT0 as u64) * (factors[0] as u64));
            offset = offset.wrapping_add(CS64_ADJUSTMENT1 as u64);
        }
        terms.push(term as u32);
        offsets.push(offset as u32);
    }

    let mut swap_acc: u32 = 0;
    let mut swap_last: u32 = 0;
    let mut state: u32 = 0;
    let mut acc: u32 = 0;

    for idx in (0..terms.len()).step_by(2) {
        let x = terms[idx];
        let y = terms[idx + 1];

        let t = rol16(offsets[idx].wrapping_add(x));
        let q = t.wrapping_mul(0x76F50F34);
        swap_acc = swap_acc.wrapping_add(rol16(q).wrapping_mul(0xC3EFEA97).wrapping_add(q));

        let t2 = rol16(offsets[idx + 1].wrapping_add(y));
        let q2 = t2.wrapping_mul(0x1881CE3C);
        swap_last = rol16(q2).wrapping_mul(0x35BD1EC9).wrapping_add(q2);
        swap_acc = swap_acc.wrapping_add(swap_last);

        state = state.wrapping_mul(key_a).wrapping_add(x);
        state = rol16(state).wrapping_mul(0xCF98B111);
        state = rol16(state).wrapping_mul(0x87085B9F);
        state = rol16(state).wrapping_mul(0x12CEB96D);
        state = rol16(state).wrapping_mul(0x257E1D83);
        acc = acc.wrapping_add(state);

        let mut tm = state.wrapping_mul(key_b).wrapping_add(y);
        tm = rol16(tm).wrapping_mul(0xA27416F5);
        tm = rol16(tm).wrapping_mul(0xD38396FF);
        state = rol16(rol16(tm).wrapping_mul(0x7C932B89)).wrapping_mul(0xBFA49F69);
        acc = acc.wrapping_add(state);
    }

    (swap_last ^ state, swap_acc ^ acc)
}

pub fn generate_sec_ms_gec_v2(unix_timestamp_secs: Option<f64>) -> String {
    let now_secs = unix_timestamp_secs.unwrap_or_else(|| {
        let base = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default()
            .as_secs_f64();
        let skew_secs = (EDGE_CLOCK_SKEW_MILLIS.load(Ordering::Relaxed) as f64) / 1000.0;
        base + skew_secs
    });
    let mut ticks_secs = (now_secs.floor() as i64) + EDGE_WIN_EPOCH_SECS;
    ticks_secs -= ticks_secs.rem_euclid(300);
    let filetime_100ns = (ticks_secs as i128) * 10_000_000i128;
    let str_to_hash = format!("{}{}", filetime_100ns, EDGE_TRUSTED_CLIENT_TOKEN);
    let data = str_to_hash.as_bytes();
    let digest = edge_drm_sha256_digest(data);
    let (cs_a, cs_b) = edge_drm_cs64_digest(data, &digest);
    let mut cs_bytes = [0u8; 8];
    cs_bytes[..4].copy_from_slice(&cs_a.to_le_bytes());
    cs_bytes[4..].copy_from_slice(&cs_b.to_le_bytes());
    format!(
        "{}-{}",
        hex::encode_upper(cs_bytes),
        hex::encode_upper(digest)
    )
}

fn random_hex_upper(num_bytes: usize) -> String {
    let mut buf = vec![0u8; num_bytes];
    rand::thread_rng().fill_bytes(&mut buf);
    hex::encode_upper(buf)
}

fn edge_js_utc_timestamp() -> String {
    Utc::now()
        .format("%a %b %d %Y %H:%M:%S GMT+0000 (Coordinated Universal Time)")
        .to_string()
}

fn sanitize_and_escape_ssml_text(raw: &str) -> String {
    let mut out = String::with_capacity(raw.len() + 16);
    for ch in raw.chars() {
        let code = ch as u32;
        let is_bad_ctrl = (code <= 0x08) || (code == 0x0B) || (code == 0x0C) || (0x0E..=0x1F).contains(&code);
        if is_bad_ctrl {
            out.push(' ');
            continue;
        }
        match ch {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            '\'' => out.push_str("&apos;"),
            _ => out.push(ch),
        }
    }
    out
}

async fn synthesize_edge_neural_once(
    text: &str,
    voice: &str,
    cancel: &Arc<AtomicBool>,
) -> Result<Vec<u8>> {
    let conn_id = random_hex_upper(16).to_lowercase();
    let sec_gec = generate_sec_ms_gec_v2(None);
    let muid = random_hex_upper(16);
    let wss_url = format!(
        "wss://speech.platform.bing.com/consumer/speech/synthesize/readaloud/edge/v1?TrustedClientToken={}&ConnectionId={}&Sec-MS-GEC={}&Sec-MS-GEC-Version=2-{}",
        EDGE_TRUSTED_CLIENT_TOKEN, conn_id, sec_gec, EDGE_CHROMIUM_FULL_VERSION
    );

    let mut req = wss_url.into_client_request()?;
    {
        let headers = req.headers_mut();
        headers.insert(
            "User-Agent",
            format!(
                "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/{}.0.0.0 Safari/537.36 Edg/{}.0.0.0",
                EDGE_CHROMIUM_MAJOR, EDGE_CHROMIUM_MAJOR
            )
            .parse()?,
        );
        headers.insert(
            "Origin",
            "chrome-extension://jdiccldimpdaibmpdkjnbmckianbfold".parse()?,
        );
        headers.insert("Pragma", "no-cache".parse()?);
        headers.insert("Cache-Control", "no-cache".parse()?);
        headers.insert("Accept-Language", "en-US,en;q=0.9".parse()?);
        headers.insert("Cookie", format!("muid={};", muid).parse()?);
    }

    let connect_res = tokio::time::timeout(
        Duration::from_secs(12),
        tokio_tungstenite::connect_async(req),
    )
    .await
    .map_err(|_| anyhow!("Edge Neural TTS 连接超时"))?;

    let (mut ws_stream, _) = match connect_res {
        Ok(pair) => pair,
        Err(tokio_tungstenite::tungstenite::Error::Http(resp)) => {
            if let Some(date_hdr) = resp.headers().get("date").and_then(|v| v.to_str().ok()) {
                if let Ok(srv_dt) = chrono::DateTime::parse_from_rfc2822(date_hdr) {
                    let now_ms = Utc::now().timestamp_millis();
                    let srv_ms = srv_dt.timestamp_millis();
                    EDGE_CLOCK_SKEW_MILLIS.store(srv_ms - now_ms, Ordering::Relaxed);
                }
            }
            return Err(anyhow!(
                "Edge Neural TTS 握手返回 HTTP {}",
                resp.status().as_u16()
            ));
        }
        Err(e) => return Err(anyhow!("Edge Neural TTS 握手失败: {}", e)),
    };

    let ts = edge_js_utc_timestamp();
    let config_msg = format!(
        "X-Timestamp:{}\r\nContent-Type:application/json; charset=utf-8\r\nPath:speech.config\r\n\r\n{{\"context\":{{\"synthesis\":{{\"audio\":{{\"metadataoptions\":{{\"sentenceBoundaryEnabled\":\"false\",\"wordBoundaryEnabled\":\"false\"}},\"outputFormat\":\"audio-24khz-48kbitrate-mono-mp3\"}}}}}}}}\r\n",
        ts
    );
    ws_stream.send(Message::Text(config_msg)).await?;

    let escaped = sanitize_and_escape_ssml_text(text);
    let effective_voice = if voice.trim().is_empty() {
        DEFAULT_EDGE_VOICE
    } else {
        voice.trim()
    };
    let req_id = random_hex_upper(16).to_lowercase();
    let ssml = format!(
        "<speak version='1.0' xmlns='http://www.w3.org/2001/10/synthesis' xml:lang='zh-CN'><voice name='{}'><prosody pitch='+0Hz' rate='+0%' volume='+0%'>{}</prosody></voice></speak>",
        effective_voice, escaped
    );
    let ssml_msg = format!(
        "X-RequestId:{}\r\nContent-Type:application/ssml+xml\r\nX-Timestamp:{}Z\r\nPath:ssml\r\n\r\n{}",
        req_id, ts, ssml
    );
    ws_stream.send(Message::Text(ssml_msg)).await?;

    let mut audio_bytes = Vec::with_capacity(32 * 1024);
    let mut turn_ended = false;

    while let Some(frame_res) =
        tokio::time::timeout(Duration::from_secs(25), ws_stream.next())
            .await
            .map_err(|_| anyhow!("Edge Neural TTS 接收音频流超时"))?
    {
        if cancel.load(Ordering::Relaxed) {
            let _ = ws_stream.close(None).await;
            return Err(anyhow!("TTS 合成任务已取消"));
        }
        let msg = frame_res?;
        match msg {
            Message::Binary(bin) => {
                if bin.len() < 2 {
                    continue;
                }
                let header_len = u16::from_be_bytes([bin[0], bin[1]]) as usize;
                let payload_offset = 2 + header_len;
                if payload_offset > bin.len() {
                    continue;
                }
                let header_slice = &bin[2..payload_offset];
                let header_str = String::from_utf8_lossy(header_slice);
                if header_str.contains("Path:audio") && payload_offset < bin.len() {
                    audio_bytes.extend_from_slice(&bin[payload_offset..]);
                }
            }
            Message::Text(txt) => {
                if txt.contains("Path:turn.end") {
                    turn_ended = true;
                    break;
                }
            }
            Message::Close(_) => break,
            _ => {}
        }
    }

    let _ = ws_stream.close(None).await;
    if audio_bytes.is_empty() {
        return Err(anyhow!(
            "Edge Neural TTS 未返回音频数据 (turn_ended={})",
            turn_ended
        ));
    }
    Ok(audio_bytes)
}

pub async fn synthesize_edge_neural(
    text: &str,
    voice: &str,
    cancel: &Arc<AtomicBool>,
) -> Result<Vec<u8>> {
    match synthesize_edge_neural_once(text, voice, cancel).await {
        Ok(bytes) => Ok(bytes),
        Err(first_err) => {
            if cancel.load(Ordering::Relaxed) {
                return Err(first_err);
            }
            tokio::time::sleep(Duration::from_millis(220)).await;
            synthesize_edge_neural_once(text, voice, cancel).await
        }
    }
}

// ============================================================================
// 2. OpenAI `/v1/audio/speech` Compatible Neural TTS (OpenAI / SiliconFlow / NewAPI)
// ============================================================================

fn resolve_openai_speech_endpoint(base_url: &str) -> String {
    let trimmed = base_url.trim().trim_end_matches('/');
    if trimmed.is_empty() {
        return "https://api.openai.com/v1/audio/speech".to_string();
    }
    if trimmed.ends_with("/audio/speech") {
        return trimmed.to_string();
    }
    if trimmed.ends_with("/v1") {
        return format!("{}/audio/speech", trimmed);
    }
    format!("{}/v1/audio/speech", trimmed)
}

pub async fn synthesize_openai_compatible(
    base_url: &str,
    api_key: &str,
    model: &str,
    voice: &str,
    text: &str,
) -> Result<Vec<u8>> {
    if api_key.trim().is_empty() {
        return Err(anyhow!("尚未配置 OpenAI 兼容语音 API Key"));
    }
    let endpoint = resolve_openai_speech_endpoint(base_url);
    let effective_model = if model.trim().is_empty() {
        "gpt-4o-mini-tts"
    } else {
        model.trim()
    };
    let effective_voice = if voice.trim().is_empty() {
        "nova"
    } else {
        voice.trim()
    };

    let client = reqwest::Client::builder()
        .timeout(Duration::from_secs(35))
        .no_proxy()
        .build()?;

    let resp = client
        .post(&endpoint)
        .bearer_auth(api_key.trim())
        .json(&json!({
            "model": effective_model,
            "input": text,
            "voice": effective_voice,
            "response_format": "mp3",
        }))
        .send()
        .await
        .with_context(|| format!("请求语音接口失败: {}", endpoint))?;

    let status = resp.status();
    let content_type = resp
        .headers()
        .get(reqwest::header::CONTENT_TYPE)
        .and_then(|v| v.to_str().ok())
        .unwrap_or("")
        .to_lowercase();
    let body = resp.bytes().await?;

    if !status.is_success() || content_type.contains("application/json") {
        let snippet = String::from_utf8_lossy(&body[..body.len().min(360)]);
        return Err(anyhow!(
            "OpenAI 兼容语音接口返回错误 (HTTP {}): {}",
            status.as_u16(),
            snippet
        ));
    }
    if body.len() < 64 {
        return Err(anyhow!("OpenAI 兼容语音接口返回的音频为空"));
    }
    Ok(body.to_vec())
}

// ============================================================================
// 3. Volcengine Doubao Ultra-Realistic Speech (`seed-tts` V3 + `volcano_tts` V1)
// ============================================================================

async fn synthesize_doubao_v3(
    app_id: &str,
    access_token: &str,
    resource_id: &str,
    voice: &str,
    text: &str,
) -> Result<Vec<u8>> {
    let client = reqwest::Client::builder()
        .timeout(Duration::from_secs(35))
        .no_proxy()
        .build()?;

    let mut req = client
        .post("https://openspeech.bytedance.com/api/v3/tts/unidirectional")
        .header("Content-Type", "application/json")
        .header("X-Api-Resource-Id", resource_id.trim())
        .header("X-Api-Request-Id", random_hex_upper(16).to_lowercase());

    if app_id.trim().is_empty() {
        req = req.header("X-Api-Key", access_token.trim());
    } else {
        req = req
            .header("X-Api-App-Id", app_id.trim())
            .header("X-Api-Access-Key", access_token.trim());
    }

    let resp = req
        .json(&json!({
            "user": { "uid": "readerq_audiobook" },
            "req_params": {
                "text": text,
                "speaker": voice,
                "audio_params": {
                    "format": "mp3",
                    "sample_rate": 24000
                }
            }
        }))
        .send()
        .await?;

    let status = resp.status();
    let raw_bytes = resp.bytes().await?;
    if !status.is_success() {
        let err_txt = String::from_utf8_lossy(&raw_bytes[..raw_bytes.len().min(360)]);
        return Err(anyhow!(
            "火山引擎 V3 语音接口返回 HTTP {}: {}",
            status.as_u16(),
            err_txt
        ));
    }

    let text_stream = String::from_utf8_lossy(&raw_bytes);
    let mut mp3_out = Vec::with_capacity(48 * 1024);
    let b64 = base64::engine::general_purpose::STANDARD;

    for line in text_stream.lines() {
        let trimmed = line.trim();
        if trimmed.is_empty() {
            continue;
        }
        let clean_json = trimmed.strip_prefix("data:").map(|s| s.trim()).unwrap_or(trimmed);
        if let Ok(val) = serde_json::from_str::<Value>(clean_json) {
            let code = val.get("code").and_then(|v| v.as_i64()).unwrap_or(0);
            if code != 0 && code != 20000000 {
                let msg = val
                    .get("message")
                    .and_then(|v| v.as_str())
                    .unwrap_or("未知错误");
                return Err(anyhow!("豆包语音 V3 错误 ({}): {}", code, msg));
            }
            if let Some(d_b64) = val.get("data").and_then(|v| v.as_str()) {
                if !d_b64.is_empty() {
                    if let Ok(decoded) = b64.decode(d_b64) {
                        mp3_out.extend_from_slice(&decoded);
                    }
                }
            }
        }
    }

    if mp3_out.is_empty() {
        return Err(anyhow!("豆包语音 V3 未返回有效音频流"));
    }
    Ok(mp3_out)
}

async fn synthesize_doubao_v1(
    app_id: &str,
    access_token: &str,
    cluster: &str,
    voice: &str,
    text: &str,
) -> Result<Vec<u8>> {
    if app_id.trim().is_empty() {
        return Err(anyhow!("火山引擎 V1 接口需要填写 App ID"));
    }
    let effective_cluster = if cluster.trim().is_empty()
        || cluster.starts_with("seed-tts")
        || cluster.starts_with("volc.")
    {
        "volcano_tts"
    } else {
        cluster.trim()
    };

    let client = reqwest::Client::builder()
        .timeout(Duration::from_secs(35))
        .no_proxy()
        .build()?;

    let resp = client
        .post("https://openspeech.bytedance.com/api/v1/tts")
        .header("Content-Type", "application/json")
        .header("Authorization", format!("Bearer;{}", access_token.trim()))
        .json(&json!({
            "app": {
                "appid": app_id.trim(),
                "token": access_token.trim(),
                "cluster": effective_cluster,
            },
            "user": { "uid": "readerq_audiobook" },
            "audio": {
                "voice_type": voice,
                "encoding": "mp3",
                "speed_ratio": 1.0,
                "volume_ratio": 1.0,
                "pitch_ratio": 1.0,
            },
            "request": {
                "reqid": random_hex_upper(16).to_lowercase(),
                "text": text,
                "text_type": "plain",
                "operation": "query",
            }
        }))
        .send()
        .await?;

    let status = resp.status();
    let val: Value = resp.json().await?;
    let code = val.get("code").and_then(|v| v.as_i64()).unwrap_or(-1);
    if !status.is_success() || code != 3000 {
        let msg = val
            .get("message")
            .and_then(|v| v.as_str())
            .unwrap_or("请求失败");
        return Err(anyhow!(
            "火山引擎豆包语音 V1 错误 (HTTP {}, code {}): {}",
            status.as_u16(),
            code,
            msg
        ));
    }

    let data_b64 = val
        .get("data")
        .and_then(|v| v.as_str())
        .ok_or_else(|| anyhow!("豆包语音 V1 响应缺少 data 字段"))?;
    let bytes = base64::engine::general_purpose::STANDARD.decode(data_b64)?;
    if bytes.is_empty() {
        return Err(anyhow!("豆包语音 V1 解码后音频为空"));
    }
    Ok(bytes)
}

pub async fn synthesize_doubao(
    app_id: &str,
    access_token: &str,
    resource_id: &str,
    voice: &str,
    text: &str,
) -> Result<Vec<u8>> {
    if access_token.trim().is_empty() {
        return Err(anyhow!("尚未填写火山引擎豆包语音 Access Token / API Key"));
    }
    let effective_voice = if voice.trim().is_empty() {
        "zh_female_vv_uranus_bigtts"
    } else {
        voice.trim()
    };
    let res_trimmed = resource_id.trim();
    let prefer_v3 = res_trimmed.is_empty()
        || res_trimmed.starts_with("seed-tts")
        || res_trimmed.starts_with("volc.");

    if prefer_v3 {
        let v3_res_id = if res_trimmed.is_empty() {
            "seed-tts-2.0"
        } else {
            res_trimmed
        };
        match synthesize_doubao_v3(app_id, access_token, v3_res_id, effective_voice, text).await {
            Ok(bytes) => return Ok(bytes),
            Err(v3_err) => {
                if !app_id.trim().is_empty() {
                    if let Ok(v1_bytes) =
                        synthesize_doubao_v1(app_id, access_token, "volcano_tts", effective_voice, text).await
                    {
                        return Ok(v1_bytes);
                    }
                }
                return Err(v3_err);
            }
        }
    }

    synthesize_doubao_v1(app_id, access_token, res_trimmed, effective_voice, text).await
}

// ============================================================================
// 4. 256 MB Local Disk LRU Audio Cache & Unified Dispatcher
// ============================================================================

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TtsSynthesisResult {
    pub audio_path: String,
    pub provider: String,
    pub voice: String,
    pub cached: bool,
    pub byte_len: usize,
    pub fallback_used: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TtsCacheStats {
    pub file_count: usize,
    pub total_bytes: u64,
}

pub fn tts_cache_dir(db_path: &Path) -> PathBuf {
    db_path
        .parent()
        .unwrap_or_else(|| Path::new("."))
        .join("tts_audio_cache")
}

pub fn get_tts_cache_stats(db_path: &Path) -> TtsCacheStats {
    let dir = tts_cache_dir(db_path);
    let Ok(entries) = std::fs::read_dir(&dir) else {
        return TtsCacheStats {
            file_count: 0,
            total_bytes: 0,
        };
    };
    let mut file_count = 0usize;
    let mut total_bytes = 0u64;
    for entry in entries.flatten() {
        let p = entry.path();
        if matches!(p.extension().and_then(|e| e.to_str()), Some("mp3") | Some("wav")) {
            if let Ok(meta) = entry.metadata() {
                file_count += 1;
                total_bytes += meta.len();
            }
        }
    }
    TtsCacheStats {
        file_count,
        total_bytes,
    }
}

pub fn clear_tts_cache(db_path: &Path) -> Result<TtsCacheStats> {
    let dir = tts_cache_dir(db_path);
    if dir.exists() {
        if let Ok(entries) = std::fs::read_dir(&dir) {
            for entry in entries.flatten() {
                let _ = std::fs::remove_file(entry.path());
            }
        }
    }
    Ok(get_tts_cache_stats(db_path))
}

fn enforce_lru_cache_budget(dir: &Path, max_bytes: u64) {
    let Ok(entries) = std::fs::read_dir(dir) else {
        return;
    };
    let mut files: Vec<(PathBuf, u64, SystemTime)> = Vec::new();
    let mut total: u64 = 0;
    for entry in entries.flatten() {
        let p = entry.path();
        if !matches!(p.extension().and_then(|e| e.to_str()), Some("mp3") | Some("wav")) {
            continue;
        }
        if let Ok(meta) = entry.metadata() {
            let len = meta.len();
            let mtime = meta.modified().unwrap_or(UNIX_EPOCH);
            total += len;
            files.push((p, len, mtime));
        }
    }
    if total <= max_bytes {
        return;
    }
    // Sort oldest modified first
    files.sort_by_key(|(_, _, mtime)| *mtime);
    let target = (max_bytes * 85) / 100;
    for (path, len, _) in files {
        if total <= target {
            break;
        }
        if std::fs::remove_file(&path).is_ok() {
            total = total.saturating_sub(len);
        }
    }
}

fn build_cache_key_hex(provider: &str, model_tag: &str, voice: &str, text: &str) -> String {
    let mut hasher = Sha256::new();
    hasher.update(b"rq_tts_v2|");
    hasher.update(provider.as_bytes());
    hasher.update(b"|");
    hasher.update(model_tag.as_bytes());
    hasher.update(b"|");
    hasher.update(voice.as_bytes());
    hasher.update(b"|");
    hasher.update(text.as_bytes());
    hex::encode(hasher.finalize())
}

fn load_settings_snapshot(db_path: &Path) -> Result<AppSettings> {
    let conn = Connection::open_with_flags(
        db_path,
        rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY | rusqlite::OpenFlags::SQLITE_OPEN_NO_MUTEX,
    )?;
    conn.busy_timeout(Duration::from_millis(2000))?;
    get_settings(&conn)
}

pub async fn synthesize_tts_chunk_with_cache(
    db_path: &Path,
    payload: &Value,
    cancel: Arc<AtomicBool>,
) -> Result<TtsSynthesisResult> {
    let text = payload
        .get("text")
        .and_then(|v| v.as_str())
        .map(|s| s.trim())
        .unwrap_or("");
    if text.is_empty() {
        return Err(anyhow!("朗读文本为空"));
    }

    let settings = load_settings_snapshot(db_path)?;

    // Optional per-call overrides (used by Settings "试听当前音色" before saving, or quick voice switcher!)
    let requested_provider = payload
        .get("provider")
        .and_then(|v| v.as_str())
        .map(|s| s.trim())
        .filter(|s| !s.is_empty())
        .unwrap_or(settings.tts_provider.as_str())
        .to_string();

    let requested_voice = payload
        .get("voice")
        .and_then(|v| v.as_str())
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
        .or_else(|| {
            if requested_provider == "zonos_local" {
                Some(settings.tts_zonos_voice.clone())
            } else {
                settings.tts_voice.clone()
            }
        })
        .unwrap_or_else(|| match requested_provider.as_str() {
            "openai_tts" | "openai" => "nova".to_string(),
            "doubao_tts" => "zh_female_vv_uranus_bigtts".to_string(),
            "zonos_local" => crate::zonos_tts::resolve_voice_id_for_text(
                Some(settings.tts_zonos_voice.as_str()),
                text,
            ),
            _ => DEFAULT_EDGE_VOICE.to_string(),
        });

    let device_memory_mb = payload
        .get("device_memory_mb")
        .and_then(|v| v.as_u64());

    let bypass_cache = payload
        .get("bypass_cache")
        .and_then(|v| v.as_bool())
        .unwrap_or(false);
    let allow_edge_fallback = payload
        .get("allow_edge_fallback")
        .and_then(|v| v.as_bool())
        .unwrap_or(true);

    let cache_dir = tts_cache_dir(db_path);
    std::fs::create_dir_all(&cache_dir)?;

    let model_tag = match requested_provider.as_str() {
        "openai_tts" | "openai" => payload
            .get("openai_model")
            .and_then(|v| v.as_str())
            .filter(|s| !s.trim().is_empty())
            .unwrap_or(settings.tts_openai_model.as_str())
            .to_string(),
        "doubao_tts" => payload
            .get("doubao_resource_id")
            .and_then(|v| v.as_str())
            .filter(|s| !s.trim().is_empty())
            .unwrap_or(settings.tts_doubao_resource_id.as_str())
            .to_string(),
        "zonos_local" => crate::zonos_tts::ZONOS_MODEL_TAG.to_string(),
        _ => "edge-24khz-48k".to_string(),
    };

    let primary_ext = if requested_provider == "zonos_local" {
        "wav"
    } else {
        "mp3"
    };
    let primary_hash = build_cache_key_hex(&requested_provider, &model_tag, &requested_voice, text);
    let primary_path = cache_dir.join(format!("{}.{}", primary_hash, primary_ext));

    if !bypass_cache {
        if let Ok(meta) = std::fs::metadata(&primary_path) {
            if meta.len() > 128 {
                return Ok(TtsSynthesisResult {
                    audio_path: primary_path.to_string_lossy().to_string(),
                    provider: requested_provider,
                    voice: requested_voice,
                    cached: true,
                    byte_len: meta.len() as usize,
                    fallback_used: false,
                });
            }
        }
    }

    // Perform synthesis using primary provider
    if requested_provider == "zonos_local" {
        let (wav_bytes, actual_voice) = crate::zonos_tts::synthesize_zonos_wav(
            db_path,
            text,
            Some(requested_voice.as_str()),
            device_memory_mb,
            cancel,
        )
        .await?;
        let final_hash = build_cache_key_hex(
            "zonos_local",
            crate::zonos_tts::ZONOS_MODEL_TAG,
            &actual_voice,
            text,
        );
        let final_path = cache_dir.join(format!("{}.wav", final_hash));
        let tmp_path = cache_dir.join(format!("{}.tmp_{}", final_hash, random_hex_upper(4)));
        std::fs::write(&tmp_path, &wav_bytes)?;
        std::fs::rename(&tmp_path, &final_path)?;
        enforce_lru_cache_budget(&cache_dir, MAX_TTS_CACHE_BYTES);
        return Ok(TtsSynthesisResult {
            audio_path: final_path.to_string_lossy().to_string(),
            provider: "zonos_local".to_string(),
            voice: actual_voice,
            cached: false,
            byte_len: wav_bytes.len(),
            fallback_used: false,
        });
    }

    let primary_attempt: Result<Vec<u8>> = match requested_provider.as_str() {
        "openai_tts" | "openai" => {
            let reuse_ai = payload
                .get("openai_reuse_ai_config")
                .and_then(|v| v.as_bool())
                .unwrap_or(settings.tts_openai_reuse_ai_config);
            let base_url = payload
                .get("openai_base_url")
                .and_then(|v| v.as_str())
                .filter(|s| !s.trim().is_empty())
                .map(|s| s.to_string())
                .unwrap_or_else(|| {
                    if reuse_ai {
                        settings
                            .openai_base_url
                            .clone()
                            .unwrap_or_else(|| "https://api.openai.com/v1".to_string())
                    } else {
                        settings
                            .tts_openai_base_url
                            .clone()
                            .or_else(|| settings.openai_base_url.clone())
                            .unwrap_or_else(|| "https://api.openai.com/v1".to_string())
                    }
                });
            let api_key = payload
                .get("openai_api_key")
                .and_then(|v| v.as_str())
                .filter(|s| !s.trim().is_empty())
                .map(|s| s.to_string())
                .unwrap_or_else(|| {
                    if reuse_ai {
                        settings.openai_api_key.clone().unwrap_or_default()
                    } else {
                        settings
                            .tts_openai_api_key
                            .clone()
                            .or_else(|| settings.openai_api_key.clone())
                            .unwrap_or_default()
                    }
                });
            synthesize_openai_compatible(&base_url, &api_key, &model_tag, &requested_voice, text)
                .await
        }
        "doubao_tts" => {
            let app_id = payload
                .get("doubao_app_id")
                .and_then(|v| v.as_str())
                .filter(|s| !s.trim().is_empty())
                .map(|s| s.to_string())
                .or_else(|| settings.tts_doubao_app_id.clone())
                .unwrap_or_default();
            let token = payload
                .get("doubao_access_token")
                .and_then(|v| v.as_str())
                .filter(|s| !s.trim().is_empty())
                .map(|s| s.to_string())
                .or_else(|| settings.tts_doubao_access_token.clone())
                .unwrap_or_default();
            synthesize_doubao(&app_id, &token, &model_tag, &requested_voice, text).await
        }
        "edge" => {
            let edge_voice = if requested_voice.contains("Neural") {
                requested_voice.as_str()
            } else {
                DEFAULT_EDGE_VOICE
            };
            synthesize_edge_neural(text, edge_voice, &cancel).await
        }
        other => Err(anyhow!("系统离线语音引擎无需云端合成 ({})", other)),
    };

    let (audio_bytes, final_provider, final_voice, final_path, fallback_used) =
        match primary_attempt {
            Ok(bytes) => (bytes, requested_provider, requested_voice, primary_path, false),
            Err(primary_err) => {
                let mut edge_err: Option<anyhow::Error> = None;
                let mut resolved: Option<(Vec<u8>, String, String, PathBuf, bool)> = None;

                if allow_edge_fallback
                    && requested_provider != "edge"
                    && requested_provider != "system"
                    && requested_provider != "system_offline"
                    && !cancel.load(Ordering::Relaxed)
                {
                    let fb_voice = DEFAULT_EDGE_VOICE.to_string();
                    let fb_hash =
                        build_cache_key_hex("edge", "edge-24khz-48k", &fb_voice, text);
                    let fb_path = cache_dir.join(format!("{}.mp3", fb_hash));
                    if let Ok(meta) = std::fs::metadata(&fb_path) {
                        if meta.len() > 128 {
                            return Ok(TtsSynthesisResult {
                                audio_path: fb_path.to_string_lossy().to_string(),
                                provider: "edge".to_string(),
                                voice: fb_voice,
                                cached: true,
                                byte_len: meta.len() as usize,
                                fallback_used: true,
                            });
                        }
                    }
                    match synthesize_edge_neural(text, &fb_voice, &cancel).await {
                        Ok(fb_bytes) => {
                            resolved = Some((fb_bytes, "edge".to_string(), fb_voice, fb_path, true));
                        }
                        Err(e) => {
                            edge_err = Some(e);
                        }
                    }
                }

                // Automatic offline ZONOS3-Mini takeover when cloud TTS fails & local model is ready!
                if resolved.is_none()
                    && !cancel.load(Ordering::Relaxed)
                    && crate::zonos_tts::is_runtime_available()
                    && crate::zonos_tts::is_model_ready(db_path)
                {
                    let z_voice = crate::zonos_tts::resolve_voice_id_for_text(
                        Some(settings.tts_zonos_voice.as_str()),
                        text,
                    );
                    let z_hash = build_cache_key_hex(
                        "zonos_local",
                        crate::zonos_tts::ZONOS_MODEL_TAG,
                        &z_voice,
                        text,
                    );
                    let z_path = cache_dir.join(format!("{}.wav", z_hash));
                    if let Ok(meta) = std::fs::metadata(&z_path) {
                        if meta.len() > 128 {
                            return Ok(TtsSynthesisResult {
                                audio_path: z_path.to_string_lossy().to_string(),
                                provider: "zonos_local".to_string(),
                                voice: z_voice,
                                cached: true,
                                byte_len: meta.len() as usize,
                                fallback_used: true,
                            });
                        }
                    }
                    if let Ok((wav_bytes, actual_voice)) = crate::zonos_tts::synthesize_zonos_wav(
                        db_path,
                        text,
                        Some(settings.tts_zonos_voice.as_str()),
                        device_memory_mb,
                        cancel.clone(),
                    )
                    .await
                    {
                        let actual_hash = build_cache_key_hex(
                            "zonos_local",
                            crate::zonos_tts::ZONOS_MODEL_TAG,
                            &actual_voice,
                            text,
                        );
                        let actual_path = cache_dir.join(format!("{}.wav", actual_hash));
                        resolved = Some((
                            wav_bytes,
                            "zonos_local".to_string(),
                            actual_voice,
                            actual_path,
                            true,
                        ));
                    }
                }

                match resolved {
                    Some(tuple) => tuple,
                    None => {
                        let _ = edge_err;
                        return Err(primary_err);
                    }
                }
            }
        };

    // Atomic temp-file write -> rename
    let tmp_path = cache_dir.join(format!(
        "{}.tmp_{}",
        final_path
            .file_name()
            .and_then(|n| n.to_str())
            .unwrap_or("audio.mp3"),
        random_hex_upper(4)
    ));
    std::fs::write(&tmp_path, &audio_bytes)?;
    std::fs::rename(&tmp_path, &final_path)?;

    enforce_lru_cache_budget(&cache_dir, MAX_TTS_CACHE_BYTES);

    Ok(TtsSynthesisResult {
        audio_path: final_path.to_string_lossy().to_string(),
        provider: final_provider,
        voice: final_voice,
        cached: false,
        byte_len: audio_bytes.len(),
        fallback_used,
    })
}

pub fn serialize_tts_stats_map(stats: &TtsCacheStats) -> HashMap<&'static str, u64> {
    let mut m = HashMap::new();
    m.insert("file_count", stats.file_count as u64);
    m.insert("total_bytes", stats.total_bytes);
    m
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_edge_sec_ms_gec_v2_matches_python_reference_vectors() {
        assert_eq!(
            generate_sec_ms_gec_v2(Some(1_700_000_000.0)),
            "2CD23A2CA0B2595A-F3C846C370E05F9CC83ACC5F995C5F5D87A4D0F14CE8936A0F902E64099E38A2"
        );
        assert_eq!(
            generate_sec_ms_gec_v2(Some(1_800_000_123.0)),
            "99E54519B490BE5C-E162DB0977FBDCB9B86DD8148BF1BCDC3C0303176CE39852A42B415935C20654"
        );
    }

    #[test]
    fn test_openai_speech_endpoint_normalization() {
        assert_eq!(
            resolve_openai_speech_endpoint("https://api.openai.com/v1"),
            "https://api.openai.com/v1/audio/speech"
        );
        assert_eq!(
            resolve_openai_speech_endpoint("https://api.siliconflow.cn/v1/"),
            "https://api.siliconflow.cn/v1/audio/speech"
        );
        assert_eq!(
            resolve_openai_speech_endpoint("https://gateway.example.com"),
            "https://gateway.example.com/v1/audio/speech"
        );
        assert_eq!(
            resolve_openai_speech_endpoint("https://gateway.example.com/v1/audio/speech"),
            "https://gateway.example.com/v1/audio/speech"
        );
    }

    #[tokio::test]
    #[ignore]
    async fn test_live_edge_neural_xiaoxiao_synthesis() {
        let cancel = Arc::new(AtomicBool::new(false));
        let mp3 = synthesize_edge_neural(
            "真正的深度阅读不是收集信息的仓鼠囤积，而是在静谧专注中让思想产生跨时空的化学反应。Mixed English AI Agent workflow.",
            "zh-CN-XiaoxiaoNeural",
            &cancel,
        )
        .await
        .expect("Live Edge Neural TTS must succeed");
        println!("Synthesized Edge Neural MP3 bytes = {}", mp3.len());
        assert!(mp3.len() > 8_000);
    }
}
