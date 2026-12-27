use crate::http_util::{http_agent, parse_ureq_response};
use crate::state::LocalConfig;
use serde_json::{json, Value};

pub use crate::clipboard_api::{
    clipboard_clear_all, clipboard_copy_item, clipboard_delete_item, clipboard_favorite_delete,
    clipboard_favorite_save, clipboard_list, clipboard_pick_and_upload_file,
    clipboard_poll_system_text, clipboard_save_item, clipboard_seed_initial,
    clipboard_upload_from_system, clipboard_upload_text, system_clipboard_sequence,
    upload_local_file_path,
};
pub use crate::clipboard_media::clipboard_fetch_blob;
pub use crate::http_util::sha256_hex;
pub use crate::module_installer::{
    apps_install, apps_list, open_external_url, run_windows_tool,
};

pub fn auth_request_code(cfg: &LocalConfig, email: &str) -> Result<Value, String> {
    let url = format!("{}/v1/auth/request-code", cfg.base_sync_url());
    let agent = http_agent();
    let res = agent.post(&url).send_json(json!({
        "email": email.trim(),
        "deviceName": cfg.device_name,
        "platform": "Windows"
    }));
    parse_ureq_response(res)
}

/// 邮件确认登录：原窗口轮询。未确认 → {state:"pending"}；失效 → {state:"expired"}；确认 → 存凭证并返回 {state:"ok", email…}
pub fn auth_poll_link(cfg: &mut LocalConfig, pending_id: &str) -> Result<Value, String> {
    let url = format!("{}/v1/auth/verify-code", cfg.base_sync_url());
    let agent = http_agent();
    let res = agent.post(&url).send_json(json!({
        "pendingId": pending_id,
        "deviceId": cfg.device_id,
        "deviceName": cfg.device_name,
        "platform": "Windows"
    }));
    match parse_ureq_response(res) {
        Ok(body) => {
            let mut out = save_session(cfg, &body, "")?;
            out["state"] = json!("ok");
            Ok(out)
        }
        Err(e) if e == "link_pending" => Ok(json!({ "state": "pending" })),
        Err(e) if e == "link_login_expired" => Ok(json!({ "state": "expired" })),
        Err(e) => Err(e),
    }
}

pub fn auth_verify_code(cfg: &mut LocalConfig, email: &str, code: &str) -> Result<Value, String> {
    let url = format!("{}/v1/auth/verify-code", cfg.base_sync_url());
    let agent = http_agent();
    let res = agent.post(&url).send_json(json!({
        "email": email.trim(),
        "code": code.trim(),
        "deviceId": cfg.device_id,
        "deviceName": cfg.device_name,
        "platform": "Windows"
    }));
    let body = parse_ureq_response(res)?;
    save_session(cfg, &body, email)
}

fn save_session(cfg: &mut LocalConfig, body: &Value, email: &str) -> Result<Value, String> {
    let token = body
        .get("token")
        .and_then(|v| v.as_str())
        .ok_or_else(|| "服务器未返回登录凭证".to_string())?
        .to_string();
    let resolved_email = body
        .get("email")
        .and_then(|v| v.as_str())
        .unwrap_or(email.trim())
        .to_string();

    cfg.token = Some(token);
    cfg.email = Some(resolved_email.clone());
    cfg.save()?;

    Ok(json!({
        "isOwner": crate::owner::is_owner_email(Some(&resolved_email)),
        "email": resolved_email,
        "deviceId": cfg.device_id,
        "deviceName": cfg.device_name
    }))
}

pub fn auth_me(cfg: &mut LocalConfig) -> Result<Value, String> {
    let token = cfg
        .token
        .as_deref()
        .ok_or_else(|| "尚未登录".to_string())?;
    let url = format!("{}/v1/auth/me", cfg.base_sync_url());
    let agent = http_agent();
    let res = agent
        .get(&url)
        .set("Authorization", &format!("Bearer {}", token))
        .call();

    match res {
        Ok(resp) => resp
            .into_json::<Value>()
            .map_err(|e| format!("解析设备列表失败: {}", e)),
        Err(ureq::Error::Status(401, _)) => {
            cfg.token = None;
            cfg.email = None;
            let _ = cfg.save();
            Err("登录状态已失效，请重新登录".to_string())
        }
        Err(e) => parse_ureq_response(Err(e)),
    }
}

pub fn auth_logout(cfg: &mut LocalConfig, target_device_id: Option<&str>) -> Result<Value, String> {
    let token = cfg
        .token
        .as_deref()
        .ok_or_else(|| "尚未登录".to_string())?;
    let target = target_device_id.unwrap_or(&cfg.device_id).to_string();
    let url = format!("{}/v1/auth/logout", cfg.base_sync_url());
    let agent = http_agent();
    let res = agent
        .post(&url)
        .set("Authorization", &format!("Bearer {}", token))
        .send_json(json!({ "deviceId": target }));
    let body = parse_ureq_response(res)?;
    if target == cfg.device_id {
        cfg.token = None;
        cfg.email = None;
        let _ = cfg.save();
    }
    Ok(body)
}
