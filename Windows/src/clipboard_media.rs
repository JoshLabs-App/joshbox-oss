use crate::http_util::{http_agent, MAX_BLOB_BYTES};
use crate::state::{atomic_write_bytes, LocalConfig};
use image::codecs::jpeg::JpegEncoder;
use image::codecs::png::PngEncoder;
use image::{ColorType, ImageEncoder};
use std::fs;
use std::io::Read;

pub const IMAGE_EXTENSIONS: &[&str] = &["png", "jpg", "jpeg", "webp", "gif", "bmp"];

pub fn sanitize_blob_id(raw: &str) -> String {
    raw.chars()
        .filter(|c| c.is_ascii_alphanumeric() || *c == '-' || *c == '_')
        .take(64)
        .collect()
}

pub fn cache_blob_to_disk(item_id: &str, mime_type: &str, bytes: &[u8]) {
    let safe_id = sanitize_blob_id(item_id);
    if safe_id.is_empty() {
        return;
    }
    let dir = LocalConfig::blob_cache_dir();
    let _ = atomic_write_bytes(&dir.join(&safe_id), bytes);
    let _ = atomic_write_bytes(&dir.join(format!("{}.mime", safe_id)), mime_type.as_bytes());
}

pub fn clipboard_fetch_blob(cfg: &LocalConfig, item_id: &str) -> Result<(Vec<u8>, String), String> {
    let safe_id = sanitize_blob_id(item_id);
    if !safe_id.is_empty() {
        let dir = LocalConfig::blob_cache_dir();
        let data_path = dir.join(&safe_id);
        if let Ok(cached) = fs::read(&data_path) {
            if !cached.is_empty() {
                let mime = fs::read_to_string(dir.join(format!("{}.mime", safe_id)))
                    .unwrap_or_else(|_| "application/octet-stream".to_string());
                return Ok((cached, mime));
            }
        }
    }

    let token = cfg
        .token
        .as_deref()
        .ok_or_else(|| "请先登录账号".to_string())?;
    let url = format!("{}/v1/clipboard/items/{}/blob", cfg.base_sync_url(), safe_id);
    let agent = http_agent();
    let resp = agent
        .get(&url)
        .set("Authorization", &format!("Bearer {}", token))
        .call()
        .map_err(|e| match e {
            ureq::Error::Status(code, _) => format!("下载内容失败 (HTTP {})", code),
            ureq::Error::Transport(t) => format!("网络连接失败: {}", t),
        })?;

    let mime = resp
        .header("Content-Type")
        .unwrap_or("application/octet-stream")
        .to_string();
    let mut bytes = Vec::new();
    resp.into_reader()
        .take((MAX_BLOB_BYTES + 1024) as u64)
        .read_to_end(&mut bytes)
        .map_err(|e| format!("读取下载流失败: {}", e))?;

    cache_blob_to_disk(&safe_id, &mime, &bytes);
    Ok((bytes, mime))
}

pub fn encode_rgba_image(width: u32, height: u32, rgba: &[u8]) -> Result<(Vec<u8>, &'static str, &'static str), String> {
    let mut png_buf = Vec::new();
    let encoder = PngEncoder::new(&mut png_buf);
    encoder
        .write_image(rgba, width, height, ColorType::Rgba8.into())
        .map_err(|e| format!("PNG 编码失败: {}", e))?;

    if png_buf.len() > 1_800_000 {
        let mut rgb = Vec::with_capacity((width * height * 3) as usize);
        for chunk in rgba.chunks_exact(4) {
            rgb.push(chunk[0]);
            rgb.push(chunk[1]);
            rgb.push(chunk[2]);
        }
        let mut jpg_buf = Vec::new();
        let mut jpg = JpegEncoder::new_with_quality(&mut jpg_buf, 86);
        if jpg.encode(&rgb, width, height, ColorType::Rgb8.into()).is_ok() && jpg_buf.len() < png_buf.len() {
            return Ok((jpg_buf, "image/jpeg", "jpg"));
        }
    }

    Ok((png_buf, "image/png", "png"))
}

pub fn short_timestamp() -> String {
    use std::time::{SystemTime, UNIX_EPOCH};
    let secs = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0);
    format!("{}", secs % 1_000_000)
}
