use crate::clipboard_media::{
    cache_blob_to_disk, clipboard_fetch_blob, encode_rgba_image, sanitize_blob_id, short_timestamp,
    IMAGE_EXTENSIONS,
};
use crate::http_util::{
    http_agent, parse_ureq_response, percent_encode_header, sha256_hex, MAX_BLOB_BYTES,
};
use crate::state::{atomic_write_bytes, lock_unpoisoned, LocalConfig};
use arboard::{Clipboard, ImageData};
use serde_json::{json, Value};
use std::borrow::Cow;
use std::fs;
use std::path::Path;
use std::sync::Mutex;

static LAST_INTERNAL_CLIP_TEXT: Mutex<Option<String>> = Mutex::new(None);
static LAST_POLLED_CLIP_TEXT: Mutex<Option<String>> = Mutex::new(None);

/// 零锁竞争读取 Windows 内核剪贴板序列号（耗时 ~10ns，不调用 OpenClipboard 抢全局锁）
#[cfg(target_os = "windows")]
pub fn system_clipboard_sequence() -> u32 {
    #[link(name = "user32")]
    extern "system" {
        fn GetClipboardSequenceNumber() -> u32;
    }
    unsafe { GetClipboardSequenceNumber() }
}

#[cfg(not(target_os = "windows"))]
pub fn system_clipboard_sequence() -> u32 {
    0
}

pub fn clipboard_list(cfg: &LocalConfig) -> Result<Value, String> {
    let token = cfg
        .token
        .as_deref()
        .ok_or_else(|| "请先登录账号".to_string())?;
    let url = format!("{}/v1/clipboard/list?limit=20", cfg.base_sync_url());
    let agent = http_agent();
    let res = agent
        .get(&url)
        .set("Authorization", &format!("Bearer {}", token))
        .call();
    parse_ureq_response(res)
}

pub fn clipboard_favorite_save(
    cfg: &LocalConfig,
    editing_id: Option<&str>,
    title: &str,
    text_content: &str,
    is_pinned: bool,
) -> Result<Value, String> {
    if text_content.trim().is_empty() {
        return Err("常用调用句内容不能为空".to_string());
    }
    let token = cfg
        .token
        .as_deref()
        .ok_or_else(|| "请先登录账号".to_string())?;
    let agent = http_agent();

    if let Some(id) = editing_id.filter(|s| !s.trim().is_empty() && !s.starts_with("local-")) {
        let url = format!("{}/v1/clipboard/favorites/{}", cfg.base_sync_url(), id);
        let res = agent
            .put(&url)
            .set("Authorization", &format!("Bearer {}", token))
            .send_json(json!({
                "title": title,
                "textContent": text_content,
                "isPinned": is_pinned
            }));
        return parse_ureq_response(res);
    }

    let url = format!("{}/v1/clipboard/favorites", cfg.base_sync_url());
    let res = agent
        .post(&url)
        .set("Authorization", &format!("Bearer {}", token))
        .send_json(json!({
            "title": title,
            "textContent": text_content,
            "isPinned": is_pinned
        }));
    parse_ureq_response(res)
}

pub fn clipboard_favorite_delete(cfg: &LocalConfig, fav_id: &str) -> Result<Value, String> {
    let token = cfg
        .token
        .as_deref()
        .ok_or_else(|| "请先登录账号".to_string())?;
    let url = format!("{}/v1/clipboard/favorites/{}", cfg.base_sync_url(), fav_id);
    let agent = http_agent();
    let res = agent
        .delete(&url)
        .set("Authorization", &format!("Bearer {}", token))
        .call();
    parse_ureq_response(res)
}

pub fn clipboard_seed_initial() {
    if let Ok(mut cb) = Clipboard::new() {
        if let Ok(text) = cb.get_text() {
            *lock_unpoisoned(&LAST_POLLED_CLIP_TEXT) = Some(text);
        }
    }
}

pub fn clipboard_poll_system_text(cfg: &LocalConfig) -> Result<Value, String> {
    let mut cb = Clipboard::new().map_err(|e| format!("无法访问系统剪贴板: {}", e))?;
    let Ok(text) = cb.get_text() else {
        return Ok(json!({ "changed": false }));
    };
    let trimmed = text.trim();
    if trimmed.is_empty() || text.len() > 512 * 1024 {
        return Ok(json!({ "changed": false }));
    }

    {
        let mut last_polled = lock_unpoisoned(&LAST_POLLED_CLIP_TEXT);
        if last_polled.as_deref() == Some(text.as_str()) {
            return Ok(json!({ "changed": false }));
        }
        *last_polled = Some(text.clone());
    }

    {
        let last_internal = lock_unpoisoned(&LAST_INTERNAL_CLIP_TEXT);
        if last_internal.as_deref() == Some(text.as_str()) {
            return Ok(json!({ "changed": false }));
        }
    }

    if cfg.token.is_some() {
        let uploaded = clipboard_upload_text(cfg, &text)?;
        return Ok(json!({ "changed": true, "text": text, "item": uploaded.get("item") }));
    }

    Ok(json!({ "changed": true, "text": text }))
}

pub fn clipboard_upload_text(cfg: &LocalConfig, text: &str) -> Result<Value, String> {
    let trimmed = text.trim();
    if trimmed.is_empty() {
        return Err("文本内容不能为空".to_string());
    }
    let token = cfg
        .token
        .as_deref()
        .ok_or_else(|| "请先登录账号".to_string())?;
    let first_line: String = trimmed
        .lines()
        .next()
        .unwrap_or("文本")
        .chars()
        .take(100)
        .collect();
    let sha = sha256_hex(text.as_bytes());

    let url = format!("{}/v1/clipboard/items", cfg.base_sync_url());
    let agent = http_agent();
    let res = agent
        .post(&url)
        .set("Authorization", &format!("Bearer {}", token))
        .set("X-Clipboard-SHA256", &sha)
        .send_json(json!({
            "kind": "text",
            "title": first_line,
            "textContent": text,
            "sha256": sha
        }));
    parse_ureq_response(res)
}

pub fn clipboard_upload_binary(
    cfg: &LocalConfig,
    kind: &str,
    title: &str,
    mime_type: &str,
    bytes: &[u8],
) -> Result<Value, String> {
    if bytes.is_empty() {
        return Err("上传内容为空".to_string());
    }
    if bytes.len() > MAX_BLOB_BYTES {
        return Err("文件体积超出限制（最大支持 12 MB）".to_string());
    }
    let token = cfg
        .token
        .as_deref()
        .ok_or_else(|| "请先登录账号".to_string())?;

    let sha = sha256_hex(bytes);
    let agent = http_agent();

    // 1. 先尝试 SHA-256 秒传探测（命中免传 10MB 负载，旧服务端返回 404 时平滑降级）
    let check_url = format!("{}/v1/clipboard/check", cfg.base_sync_url());
    if let Ok(resp) = agent
        .post(&check_url)
        .set("Authorization", &format!("Bearer {}", token))
        .send_json(json!({
            "sha256": sha,
            "kind": kind,
            "title": title,
            "mimeType": mime_type,
            "sizeBytes": bytes.len()
        }))
    {
        if let Ok(val) = resp.into_json::<Value>() {
            if val.get("hit").and_then(|v| v.as_bool()) == Some(true) {
                if let Some(item) = val.get("item") {
                    if let Some(id) = item.get("id").and_then(|v| v.as_str()) {
                        cache_blob_to_disk(id, mime_type, bytes);
                    }
                    return Ok(json!({ "ok": true, "item": item }));
                }
            }
        }
    }

    let url = format!("{}/v1/clipboard/items", cfg.base_sync_url());
    let res = agent
        .post(&url)
        .set("Authorization", &format!("Bearer {}", token))
        .set("Content-Type", mime_type)
        .set("X-Clipboard-Kind", kind)
        .set("X-Clipboard-Mime", mime_type)
        .set("X-Clipboard-SHA256", &sha)
        .set("X-Clipboard-Title", &percent_encode_header(title))
        .send_bytes(bytes);
    let parsed = parse_ureq_response(res)?;
    if let Some(id) = parsed.get("item").and_then(|i| i.get("id")).and_then(|v| v.as_str()) {
        cache_blob_to_disk(id, mime_type, bytes);
    }
    Ok(parsed)
}

pub fn clipboard_upload_from_system(cfg: &LocalConfig) -> Result<Value, String> {
    let mut cb = Clipboard::new().map_err(|e| format!("无法访问系统剪贴板: {}", e))?;

    if let Ok(img) = cb.get_image() {
        let (encoded, mime, ext) = encode_rgba_image(img.width as u32, img.height as u32, &img.bytes)?;
        let title = format!("Windows截图-{}.{}", short_timestamp(), ext);
        return clipboard_upload_binary(cfg, "image", &title, mime, &encoded);
    }

    if let Ok(text) = cb.get_text() {
        if !text.trim().is_empty() {
            return clipboard_upload_text(cfg, &text);
        }
    }

    Err("当前系统剪贴板中没有可识别的图片或文字（若是文件请点「传文件/图」）".to_string())
}

pub fn clipboard_pick_and_upload_file(cfg: &LocalConfig) -> Result<Value, String> {
    let picked = rfd::FileDialog::new()
        .set_title("选择要同步到云剪贴板的图片或文件")
        .pick_file();

    let Some(path) = picked else {
        return Ok(json!({ "cancelled": true }));
    };

    upload_local_file_path(cfg, &path)
}

pub fn upload_local_file_path(cfg: &LocalConfig, path: &Path) -> Result<Value, String> {
    let meta = fs::metadata(path).map_err(|e| format!("读取文件失败: {}", e))?;
    if meta.is_dir() {
        return Err("暂不支持直接上传文件夹，请压缩为 zip 后上传".to_string());
    }
    if meta.len() as usize > MAX_BLOB_BYTES {
        return Err("文件体积超出限制（最大支持 12 MB）".to_string());
    }

    let raw = fs::read(path).map_err(|e| format!("读取文件内容失败: {}", e))?;
    let title = path
        .file_name()
        .and_then(|s| s.to_str())
        .unwrap_or("file.bin")
        .to_string();
    let ext = path
        .extension()
        .and_then(|s| s.to_str())
        .unwrap_or("")
        .to_lowercase();

    let is_image = IMAGE_EXTENSIONS.contains(&ext.as_str());
    let mime = match ext.as_str() {
        "png" => "image/png",
        "jpg" | "jpeg" => "image/jpeg",
        "webp" => "image/webp",
        "gif" => "image/gif",
        "bmp" => "image/bmp",
        "pdf" => "application/pdf",
        "txt" | "md" => "text/plain",
        "json" => "application/json",
        "zip" => "application/zip",
        _ => "application/octet-stream",
    };

    clipboard_upload_binary(cfg, if is_image { "image" } else { "file" }, &title, mime, &raw)
}

pub fn clipboard_copy_item(
    cfg: &LocalConfig,
    item_id: &str,
    kind: &str,
    title: &str,
    text_content: Option<&str>,
) -> Result<Value, String> {
    let mut cb = Clipboard::new().map_err(|e| format!("无法访问系统剪贴板: {}", e))?;

    match kind {
        "text" => {
            let text = text_content.unwrap_or("");
            *lock_unpoisoned(&LAST_INTERNAL_CLIP_TEXT) = Some(text.to_string());
            *lock_unpoisoned(&LAST_POLLED_CLIP_TEXT) = Some(text.to_string());
            cb.set_text(text.to_string())
                .map_err(|e| format!("写入剪贴板失败: {}", e))?;
            Ok(json!({ "message": "已复制文字到本机剪贴板" }))
        }
        "image" => {
            let (bytes, _) = clipboard_fetch_blob(cfg, item_id)?;
            let dyn_img = image::load_from_memory(&bytes)
                .map_err(|e| format!("图片解码失败: {}", e))?;
            let rgba = dyn_img.to_rgba8();
            let (w, h) = rgba.dimensions();
            let img_data = ImageData {
                width: w as usize,
                height: h as usize,
                bytes: Cow::Owned(rgba.into_raw()),
            };
            cb.set_image(img_data)
                .map_err(|e| format!("写入图片到剪贴板失败: {}", e))?;
            Ok(json!({ "message": "已复制图片到本机剪贴板，可直接 Ctrl+V 粘贴" }))
        }
        _ => {
            let (bytes, _) = clipboard_fetch_blob(cfg, item_id)?;
            let dl_dir = dirs::download_dir().unwrap_or_else(std::env::temp_dir);
            let safe_name = title.replace(['/', '\\', ':', '*', '?', '"', '<', '>', '|'], "_");
            let dest = dl_dir.join(if safe_name.is_empty() { "joshbox-file.bin" } else { &safe_name });
            atomic_write_bytes(&dest, &bytes)?;
            let path_str = dest.to_string_lossy().to_string();
            *lock_unpoisoned(&LAST_INTERNAL_CLIP_TEXT) = Some(path_str.clone());
            *lock_unpoisoned(&LAST_POLLED_CLIP_TEXT) = Some(path_str.clone());
            let _ = cb.set_text(path_str);
            Ok(json!({ "message": format!("已下载到「下载」目录并复制路径：{}", dest.file_name().and_then(|s| s.to_str()).unwrap_or("")) }))
        }
    }
}

pub fn clipboard_save_item(cfg: &LocalConfig, item_id: &str, title: &str) -> Result<Value, String> {
    let (bytes, _) = clipboard_fetch_blob(cfg, item_id)?;
    let default_name = if title.trim().is_empty() { "clipboard-item" } else { title };
    let dest = rfd::FileDialog::new()
        .set_title("保存到本地")
        .set_file_name(default_name)
        .save_file();

    let Some(path) = dest else {
        return Ok(json!({ "cancelled": true }));
    };

    atomic_write_bytes(&path, &bytes)?;
    Ok(json!({
        "message": format!("已保存到 {}", path.file_name().and_then(|s| s.to_str()).unwrap_or("指定位置"))
    }))
}

pub fn clipboard_delete_item(cfg: &LocalConfig, item_id: &str) -> Result<Value, String> {
    let safe_id = sanitize_blob_id(item_id);
    let _ = fs::remove_file(LocalConfig::blob_cache_dir().join(&safe_id));
    let _ = fs::remove_file(LocalConfig::blob_cache_dir().join(format!("{}.mime", safe_id)));

    let token = cfg
        .token
        .as_deref()
        .ok_or_else(|| "请先登录账号".to_string())?;
    let url = format!("{}/v1/clipboard/items/{}", cfg.base_sync_url(), safe_id);
    let agent = http_agent();
    let res = agent
        .delete(&url)
        .set("Authorization", &format!("Bearer {}", token))
        .call();
    parse_ureq_response(res)
}

pub fn clipboard_clear_all(cfg: &LocalConfig) -> Result<Value, String> {
    let _ = fs::remove_dir_all(LocalConfig::blob_cache_dir());
    let token = cfg
        .token
        .as_deref()
        .ok_or_else(|| "请先登录账号".to_string())?;
    let url = format!("{}/v1/clipboard/items", cfg.base_sync_url());
    let agent = http_agent();
    let res = agent
        .delete(&url)
        .set("Authorization", &format!("Bearer {}", token))
        .call();
    parse_ureq_response(res)
}
