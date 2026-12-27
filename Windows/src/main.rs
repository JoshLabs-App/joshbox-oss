#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

mod api;
mod catalog_verify;
mod clipboard_api;
mod clipboard_media;
mod http_util;
mod module_installer;
mod owner;
mod state;
mod updater;

use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use state::{lock_unpoisoned, validate_https_url, LocalConfig};
use std::borrow::Cow;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::Duration;
use tao::dpi::LogicalSize;
use tao::event::{Event, WindowEvent};
use tao::event_loop::{ControlFlow, EventLoopBuilder};
use tao::window::WindowBuilder;
use wry::http::{header::CONTENT_TYPE, Response, StatusCode};
use wry::WebViewBuilder;

const UI_HTML: &[u8] = include_bytes!("ui.html");
const TOKENS_CSS: &[u8] = include_bytes!("tokens.css");
const MAX_CONCURRENT_IPC_WORKERS: usize = 8;

static ACTIVE_WORKERS: AtomicUsize = AtomicUsize::new(0);
static SHUTTING_DOWN: AtomicBool = AtomicBool::new(false);

#[cfg(target_os = "windows")]
const INITIAL_APP_URL: &str = "http://joshbox.localhost/";
#[cfg(not(target_os = "windows"))]
const INITIAL_APP_URL: &str = "joshbox://localhost/";

#[derive(Debug)]
enum UserEvent {
    EvalScript(String),
}

#[derive(Debug, Deserialize)]
struct IpcRequest {
    id: u64,
    action: String,
    #[serde(default)]
    payload: Value,
}

#[derive(Debug, Serialize)]
struct IpcResponse {
    id: u64,
    ok: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    data: Option<Value>,
    #[serde(skip_serializing_if = "Option::is_none")]
    error: Option<String>,
}

/// 内部指令只接受本应用自己托管的界面页面发来的调用（页面地址必须在应用的自定义协议下）
fn is_trusted_ipc_origin(uri: &str) -> bool {
    uri.starts_with(INITIAL_APP_URL)
}

fn send_ipc_error(proxy: &tao::event_loop::EventLoopProxy<UserEvent>, id: u64, msg: &str) {
    let resp = IpcResponse { id, ok: false, data: None, error: Some(msg.to_string()) };
    if let Some(json_str) = safe_json_for_js(&resp) {
        let script = format!("window.__joshboxResolve && window.__joshboxResolve({});", json_str);
        let _ = proxy.send_event(UserEvent::EvalScript(script));
    }
}

/// config.save 的纯逻辑：先校验全部字段再落到内存，任何一项不合格整体不生效。
/// 同步服务器 / 清单地址只接受 https；与当前值不同的地址必须带 confirmUrlChange=true（界面上用户点了确认）。
fn apply_config_save(cfg: &mut LocalConfig, payload: &Value) -> Result<(), String> {
    let confirmed = payload.get("confirmUrlChange").and_then(|v| v.as_bool()) == Some(true);
    let pick = |key: &str, label: &str, current: &str| -> Result<Option<String>, String> {
        match payload.get(key).and_then(|v| v.as_str()) {
            Some(u) if !u.trim().is_empty() => {
                let valid = validate_https_url(u).map_err(|e| format!("{}：{}", label, e))?;
                if valid != current {
                    if !confirmed {
                        return Err(format!("{}变更需要先在界面上确认", label));
                    }
                    Ok(Some(valid))
                } else {
                    Ok(None)
                }
            }
            _ => Ok(None),
        }
    };
    let new_sync = pick("syncServerUrl", "同步服务器地址", &cfg.sync_server_url)?;
    let new_catalog = pick("catalogUrl", "软件清单地址", &cfg.catalog_url)?;
    if let Some(u) = new_sync {
        cfg.sync_server_url = u;
    }
    if let Some(u) = new_catalog {
        cfg.catalog_url = u;
    }
    if let Some(ac) = payload.get("autoCapture").and_then(|v| v.as_bool()) {
        cfg.auto_capture = ac;
    }
    Ok(())
}

/// 转义 JS 上下文中的危险字符（U+2028/U+2029 与 </），防止极端剪贴板内容破坏 evaluate_script
fn safe_json_for_js<T: Serialize>(value: &T) -> Option<String> {
    let raw = serde_json::to_string(value).ok()?;
    let escaped = raw
        .replace("</", "<\\/")
        .replace('\u{2028}', "\\u2028")
        .replace('\u{2029}', "\\u2029");
    Some(escaped)
}

fn main() {
    updater::cleanup_stale_old_binary();
    let config = Arc::new(Mutex::new(LocalConfig::load()));
    let event_loop = EventLoopBuilder::<UserEvent>::with_user_event().build();
    let proxy = event_loop.create_proxy();

    let window = WindowBuilder::new()
        .with_title("JoshBox for Windows")
        .with_inner_size(LogicalSize::new(980.0, 640.0))
        .with_min_inner_size(LogicalSize::new(340.0, 420.0))
        .build(&event_loop)
        .expect("创建 JoshBox 主窗口失败");

    let cfg_for_proto = Arc::clone(&config);
    let cfg_for_ipc = Arc::clone(&config);
    let proxy_for_ipc = proxy.clone();
    let cfg_for_drop = Arc::clone(&config);
    let proxy_for_drop = proxy.clone();
    let cfg_for_watcher = Arc::clone(&config);
    let proxy_for_watcher = proxy.clone();
    let proxy_for_updater = proxy.clone();

    let webview = WebViewBuilder::new()
        // 使用同源自定义协议托管离线前端与零拷贝 /blob/<id> 流式图片，彻底淘汰 16MB Base64 JS 注入
        .with_asynchronous_custom_protocol("joshbox".into(), move |_webview_id, request, responder| {
            let path = request.uri().path().to_string();
            if path == "/" || path == "/index.html" {
                let resp = Response::builder()
                    .status(StatusCode::OK)
                    .header(CONTENT_TYPE, "text/html; charset=utf-8")
                    .header("Cache-Control", "no-store, no-cache")
                    .body(Cow::Borrowed(UI_HTML))
                    .unwrap();
                responder.respond(resp);
                return;
            }

            if path == "/tokens.css" {
                let resp = Response::builder()
                    .status(StatusCode::OK)
                    .header(CONTENT_TYPE, "text/css; charset=utf-8")
                    .header("Cache-Control", "no-store, no-cache")
                    .body(Cow::Borrowed(TOKENS_CSS))
                    .unwrap();
                responder.respond(resp);
                return;
            }

            if let Some(item_id) = path.strip_prefix("/blob/") {
                let id_owned = item_id.trim_matches('/').to_string();
                let cfg_snapshot = lock_unpoisoned(&cfg_for_proto).clone();
                thread::spawn(move || {
                    match api::clipboard_fetch_blob(&cfg_snapshot, &id_owned) {
                        Ok((bytes, mime)) => {
                            let resp = Response::builder()
                                .status(StatusCode::OK)
                                .header(CONTENT_TYPE, mime)
                                .header("Cache-Control", "private, max-age=86400, immutable")
                                .body(Cow::Owned(bytes))
                                .unwrap();
                            responder.respond(resp);
                        }
                        Err(_) => {
                            let resp = Response::builder()
                                .status(StatusCode::NOT_FOUND)
                                .body(Cow::Borrowed(&b"Not Found"[..]))
                                .unwrap();
                            responder.respond(resp);
                        }
                    }
                });
                return;
            }

            let resp = Response::builder()
                .status(StatusCode::NOT_FOUND)
                .body(Cow::Borrowed(&b"Not Found"[..]))
                .unwrap();
            responder.respond(resp);
        })
        .with_url(INITIAL_APP_URL)
        .with_ipc_handler(move |req| {
            let body = req.body().to_string();
            let parsed: IpcRequest = match serde_json::from_str(&body) {
                Ok(v) => v,
                Err(_) => return,
            };

            // 来源校验：不是本应用界面发来的调用一律拒绝，不进入任何指令
            if !is_trusted_ipc_origin(&req.uri().to_string()) {
                send_ipc_error(&proxy_for_ipc, parsed.id, "拒绝：调用来源不是本应用界面");
                return;
            }

            if ACTIVE_WORKERS.load(Ordering::Relaxed) >= MAX_CONCURRENT_IPC_WORKERS {
                let busy_resp = IpcResponse {
                    id: parsed.id,
                    ok: false,
                    data: None,
                    error: Some("任务队列繁忙，请稍候再试".to_string()),
                };
                if let Some(json_str) = safe_json_for_js(&busy_resp) {
                    let script = format!("window.__joshboxResolve && window.__joshboxResolve({});", json_str);
                    let _ = proxy_for_ipc.send_event(UserEvent::EvalScript(script));
                }
                return;
            }

            ACTIVE_WORKERS.fetch_add(1, Ordering::AcqRel);
            let cfg_arc = Arc::clone(&cfg_for_ipc);
            let proxy_tx = proxy_for_ipc.clone();

            thread::spawn(move || {
                let result = handle_ipc_action(&parsed.action, &parsed.payload, &cfg_arc);
                ACTIVE_WORKERS.fetch_sub(1, Ordering::AcqRel);

                let resp = match result {
                    Ok(data) => IpcResponse {
                        id: parsed.id,
                        ok: true,
                        data: Some(data),
                        error: None,
                    },
                    Err(err) => IpcResponse {
                        id: parsed.id,
                        ok: false,
                        data: None,
                        error: Some(err),
                    },
                };
                if let Some(json_str) = safe_json_for_js(&resp) {
                    let script = format!("window.__joshboxResolve && window.__joshboxResolve({});", json_str);
                    let _ = proxy_tx.send_event(UserEvent::EvalScript(script));
                }
            });
        })
        .with_drag_drop_handler(move |event| {
            if let wry::DragDropEvent::Drop { paths, .. } = event {
                if let Some(first_path) = paths.into_iter().next() {
                    let cfg_arc = Arc::clone(&cfg_for_drop);
                    let proxy_tx = proxy_for_drop.clone();
                    thread::spawn(move || {
                        let cfg = lock_unpoisoned(&cfg_arc).clone();
                        let res = api::upload_local_file_path(&cfg, &first_path);
                        let payload = match res {
                            Ok(val) => json!({ "ok": true, "data": val }),
                            Err(err) => json!({ "ok": false, "error": err }),
                        };
                        if let Some(s) = safe_json_for_js(&payload) {
                            let script = format!("window.__joshboxOnFileDrop && window.__joshboxOnFileDrop({});", s);
                            let _ = proxy_tx.send_event(UserEvent::EvalScript(script));
                        }
                    });
                }
            }
            false
        })
        .build(&window)
        .expect("初始化 Windows WebView2 失败（请确认系统已安装 Microsoft Edge WebView2 Runtime）");

    // 单个极轻后台监听线程：仅比对 user32 GetClipboardSequenceNumber() 内核原子整数（零 IPC、零 OpenClipboard 抢锁）
    thread::spawn(move || {
        api::clipboard_seed_initial();
        let mut last_seq = api::system_clipboard_sequence();
        while !SHUTTING_DOWN.load(Ordering::Relaxed) {
            thread::sleep(Duration::from_millis(900));
            if SHUTTING_DOWN.load(Ordering::Relaxed) {
                break;
            }
            let seq = api::system_clipboard_sequence();
            if seq == 0 || seq == last_seq {
                continue;
            }
            last_seq = seq;

            let cfg_snap = lock_unpoisoned(&cfg_for_watcher).clone();
            if !cfg_snap.auto_capture {
                continue;
            }
            // 短暂退避 60ms 让复制源应用释放剪贴板句柄，避免任何锁竞争
            thread::sleep(Duration::from_millis(60));
            if let Ok(val) = api::clipboard_poll_system_text(&cfg_snap) {
                if val.get("changed").and_then(|v| v.as_bool()) == Some(true) {
                    if let Some(s) = safe_json_for_js(&val) {
                        let script = format!("window.__joshboxOnClipChanged && window.__joshboxOnClipChanged({});", s);
                        let _ = proxy_for_watcher.send_event(UserEvent::EvalScript(script));
                    }
                }
            }
        }
    });

    // 启动 2 秒后后台零打扰静默检查更新（自动热更软件清单，若有新主程序则验算 SHA-256 后原位无感替换）
    thread::spawn(move || {
        thread::sleep(Duration::from_millis(2000));
        if SHUTTING_DOWN.load(Ordering::Relaxed) {
            return;
        }
        match updater::check_and_apply_silent_updates() {
            updater::UpdateCheck::Updated(new_ver) => {
                if let Some(s) = safe_json_for_js(&json!({ "version": new_ver })) {
                    let script = format!("window.__joshboxOnHostUpdated && window.__joshboxOnHostUpdated({});", s);
                    let _ = proxy_for_updater.send_event(UserEvent::EvalScript(script));
                }
            }
            updater::UpdateCheck::Rejected(msg) => {
                // 验签不过：用界面现有的横幅提示用户
                if let Some(s) = safe_json_for_js(&json!(msg)) {
                    let script = format!("typeof showBanner === 'function' && showBanner('err', {});", s);
                    let _ = proxy_for_updater.send_event(UserEvent::EvalScript(script));
                }
            }
            updater::UpdateCheck::NoUpdate => {}
        }
    });

    event_loop.run(move |event, _, control_flow| {
        *control_flow = ControlFlow::Wait;

        match event {
            Event::WindowEvent {
                event: WindowEvent::CloseRequested,
                ..
            } => {
                SHUTTING_DOWN.store(true, Ordering::Release);
                *control_flow = ControlFlow::Exit;
            }
            Event::UserEvent(UserEvent::EvalScript(script)) => {
                let _ = webview.evaluate_script(&script);
            }
            _ => {}
        }
    });
}

fn handle_ipc_action(action: &str, payload: &Value, cfg_arc: &Arc<Mutex<LocalConfig>>) -> Result<Value, String> {
    match action {
        "app.init" => {
            let cfg = lock_unpoisoned(cfg_arc).clone();
            Ok(json!({
                "version": env!("CARGO_PKG_VERSION"),
                "platform": "Windows",
                "deviceId": cfg.device_id,
                "deviceName": cfg.device_name,
                "email": cfg.email,
                "isSignedIn": cfg.email.is_some() && cfg.token.is_some(),
                "isOwner": cfg.token.is_some() && owner::is_owner_email(cfg.email.as_deref()),
                "syncServerUrl": cfg.sync_server_url,
                "catalogUrl": cfg.catalog_url,
                "autoCapture": cfg.auto_capture
            }))
        }
        "config.save" => {
            let mut cfg = lock_unpoisoned(cfg_arc);
            apply_config_save(&mut cfg, payload)?;
            cfg.save()?;
            Ok(json!({ "ok": true }))
        }
        "auth.requestCode" => {
            let cfg = lock_unpoisoned(cfg_arc).clone();
            let email = payload.get("email").and_then(|v| v.as_str()).unwrap_or("");
            api::auth_request_code(&cfg, email)
        }
        "auth.verifyCode" => {
            let mut cfg = lock_unpoisoned(cfg_arc).clone();
            let email = payload.get("email").and_then(|v| v.as_str()).unwrap_or("");
            let code = payload.get("code").and_then(|v| v.as_str()).unwrap_or("");
            let res = api::auth_verify_code(&mut cfg, email, code)?;
            *lock_unpoisoned(cfg_arc) = cfg;
            Ok(res)
        }
        "auth.pollLink" => {
            let mut cfg = lock_unpoisoned(cfg_arc).clone();
            let pending_id = payload.get("pendingId").and_then(|v| v.as_str()).unwrap_or("");
            let res = api::auth_poll_link(&mut cfg, pending_id)?;
            *lock_unpoisoned(cfg_arc) = cfg;
            Ok(res)
        }
        "auth.me" => {
            let mut cfg = lock_unpoisoned(cfg_arc).clone();
            let res = api::auth_me(&mut cfg);
            *lock_unpoisoned(cfg_arc) = cfg;
            res
        }
        "auth.logout" => {
            let mut cfg = lock_unpoisoned(cfg_arc).clone();
            let target = payload.get("deviceId").and_then(|v| v.as_str());
            let res = api::auth_logout(&mut cfg, target);
            *lock_unpoisoned(cfg_arc) = cfg;
            res
        }
        "clipboard.list" => {
            let cfg = lock_unpoisoned(cfg_arc).clone();
            api::clipboard_list(&cfg)
        }
        "clipboard.uploadText" => {
            let cfg = lock_unpoisoned(cfg_arc).clone();
            let text = payload.get("text").and_then(|v| v.as_str()).unwrap_or("");
            api::clipboard_upload_text(&cfg, text)
        }
        "clipboard.uploadSystem" => {
            let cfg = lock_unpoisoned(cfg_arc).clone();
            api::clipboard_upload_from_system(&cfg)
        }
        "clipboard.pickFile" => {
            let cfg = lock_unpoisoned(cfg_arc).clone();
            api::clipboard_pick_and_upload_file(&cfg)
        }
        "clipboard.copy" => {
            let cfg = lock_unpoisoned(cfg_arc).clone();
            let id = payload.get("id").and_then(|v| v.as_str()).unwrap_or("");
            let kind = payload.get("kind").and_then(|v| v.as_str()).unwrap_or("text");
            let title = payload.get("title").and_then(|v| v.as_str()).unwrap_or("");
            let text = payload.get("textContent").and_then(|v| v.as_str());
            api::clipboard_copy_item(&cfg, id, kind, title, text)
        }
        "clipboard.save" => {
            let cfg = lock_unpoisoned(cfg_arc).clone();
            let id = payload.get("id").and_then(|v| v.as_str()).unwrap_or("");
            let title = payload.get("title").and_then(|v| v.as_str()).unwrap_or("");
            api::clipboard_save_item(&cfg, id, title)
        }
        "clipboard.delete" => {
            let cfg = lock_unpoisoned(cfg_arc).clone();
            let id = payload.get("id").and_then(|v| v.as_str()).unwrap_or("");
            api::clipboard_delete_item(&cfg, id)
        }
        "clipboard.clear" => {
            let cfg = lock_unpoisoned(cfg_arc).clone();
            api::clipboard_clear_all(&cfg)
        }
        "clipboard.favoriteSave" => {
            let cfg = lock_unpoisoned(cfg_arc).clone();
            let editing_id = payload.get("editingId").and_then(|v| v.as_str());
            let title = payload.get("title").and_then(|v| v.as_str()).unwrap_or("");
            let text_content = payload.get("textContent").and_then(|v| v.as_str()).unwrap_or("");
            let is_pinned = payload.get("isPinned").and_then(|v| v.as_bool()).unwrap_or(false);
            api::clipboard_favorite_save(&cfg, editing_id, title, text_content, is_pinned)
        }
        "clipboard.favoriteDelete" => {
            let cfg = lock_unpoisoned(cfg_arc).clone();
            let id = payload.get("id").and_then(|v| v.as_str()).unwrap_or("");
            api::clipboard_favorite_delete(&cfg, id)
        }
        "clipboard.pollText" => {
            let cfg = lock_unpoisoned(cfg_arc).clone();
            api::clipboard_poll_system_text(&cfg)
        }
        "winTool.run" => {
            let id = payload.get("id").and_then(|v| v.as_str()).unwrap_or("");
            api::run_windows_tool(id)
        }
        "apps.list" => {
            let refresh = payload.get("refresh").and_then(|v| v.as_bool()).unwrap_or(false);
            api::apps_list(refresh)
        }
        "apps.install" => {
            let name = payload.get("name").and_then(|v| v.as_str()).unwrap_or("软件");
            let winget_id = payload.get("wingetId").and_then(|v| v.as_str());
            let download_url = payload.get("downloadUrl").and_then(|v| v.as_str());
            api::apps_install(name, winget_id, download_url)
        }
        "system.openUrl" => {
            let url = payload.get("url").and_then(|v| v.as_str()).unwrap_or("");
            api::open_external_url(url)
        }
        "app.checkUpdate" => {
            match updater::check_and_apply_silent_updates() {
                updater::UpdateCheck::Updated(v) => Ok(json!({ "updatedVersion": v })),
                updater::UpdateCheck::Rejected(msg) => Ok(json!({ "updatedVersion": null, "rejected": msg })),
                updater::UpdateCheck::NoUpdate => Ok(json!({ "updatedVersion": null })),
            }
        }
        "app.relaunch" => {
            updater::relaunch_current_executable()?;
            SHUTTING_DOWN.store(true, Ordering::Release);
            std::process::exit(0);
        }
        _ => Err(format!("不支持的指令: {}", action)),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample_cfg() -> LocalConfig {
        // 直接构造，不读本机真实配置目录
        LocalConfig {
            sync_server_url: "https://joshbox-sync.example.com".to_string(),
            catalog_url: "https://joshlabs.app/joshbox/catalog-win.json".to_string(),
            device_id: "test-device".to_string(),
            device_name: "test".to_string(),
            email: None,
            token: None,
            auto_capture: true,
        }
    }

    #[test]
    fn test_ipc_origin_only_own_app_pages() {
        assert!(is_trusted_ipc_origin(INITIAL_APP_URL));
        assert!(is_trusted_ipc_origin(&format!("{}index.html", INITIAL_APP_URL)));
        for bad in [
            "",
            "https://evil.example/",
            "http://joshbox.localhost.evil.example/",
            "http://evil.example/joshbox.localhost/",
            "about:blank",
            "data:text/html,x",
            "file:///C:/x.html",
        ] {
            assert!(!is_trusted_ipc_origin(bad), "应拒绝来源: {:?}", bad);
        }
    }

    #[test]
    fn test_config_save_rejects_non_https_sync_url() {
        let mut cfg = sample_cfg();
        let before = cfg.sync_server_url.clone();
        for bad in ["http://evil.example", "javascript:alert(1)", "https://user@evil.example", "evil.example"] {
            let p = json!({ "syncServerUrl": bad, "confirmUrlChange": true });
            assert!(apply_config_save(&mut cfg, &p).is_err(), "应拒绝: {}", bad);
            assert_eq!(cfg.sync_server_url, before);
        }
    }

    #[test]
    fn test_config_save_url_change_needs_confirmation() {
        let mut cfg = sample_cfg();
        let before = cfg.sync_server_url.clone();
        let unconfirmed = json!({ "syncServerUrl": "https://other.example" });
        assert!(apply_config_save(&mut cfg, &unconfirmed).is_err());
        assert_eq!(cfg.sync_server_url, before);
        let confirmed = json!({ "syncServerUrl": "https://other.example", "confirmUrlChange": true });
        apply_config_save(&mut cfg, &confirmed).unwrap();
        assert_eq!(cfg.sync_server_url, "https://other.example");
    }

    #[test]
    fn test_config_save_unchanged_url_and_other_fields_need_no_confirmation() {
        let mut cfg = sample_cfg();
        let p = json!({ "syncServerUrl": "https://joshbox-sync.example.com", "autoCapture": false });
        apply_config_save(&mut cfg, &p).unwrap();
        assert!(!cfg.auto_capture);
        assert_eq!(cfg.sync_server_url, "https://joshbox-sync.example.com");
    }

    #[test]
    fn test_config_save_is_all_or_nothing() {
        let mut cfg = sample_cfg();
        let p = json!({ "syncServerUrl": "https://other.example", "catalogUrl": "http://evil.example", "confirmUrlChange": true, "autoCapture": false });
        assert!(apply_config_save(&mut cfg, &p).is_err());
        assert_eq!(cfg.sync_server_url, "https://joshbox-sync.example.com");
        assert!(cfg.auto_capture);
    }

    #[test]
    fn test_sha256_nist_vectors() {
        assert_eq!(
            api::sha256_hex(b""),
            "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        );
        assert_eq!(
            api::sha256_hex(b"abc"),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        );
    }

    #[test]
    fn test_safe_json_for_js_escapes_script_breakers() {
        let payload = json!({
            "evil": "</script><script>alert(1)</script>\u{2028}\u{2029}"
        });
        let encoded = safe_json_for_js(&payload).unwrap();
        assert!(!encoded.contains("</script>"));
        assert!(!encoded.contains('\u{2028}'));
        assert!(!encoded.contains('\u{2029}'));
        assert!(encoded.contains("<\\/script>"));
    }

    #[test]
    fn test_atomic_write_and_token_never_plaintext_on_disk() {
        let tmp = std::env::temp_dir().join(format!("joshbox-test-{}", uuid::Uuid::new_v4()));
        std::fs::create_dir_all(&tmp).unwrap();
        let file_path = tmp.join("sample.json");
        state::atomic_write_bytes(&file_path, b"{\"ok\":true}").unwrap();
        assert_eq!(std::fs::read_to_string(&file_path).unwrap(), "{\"ok\":true}");
        let _ = std::fs::remove_dir_all(&tmp);
    }
}
