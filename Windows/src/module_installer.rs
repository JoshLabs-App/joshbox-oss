use crate::http_util::{http_agent, parse_ureq_response};
use crate::state::{atomic_write_bytes, LocalConfig};
use serde_json::{json, Value};
use std::fs;
use std::process::Command;

const REMOTE_WIN_APPS_URL: &str = "https://joshlabs.app/joshbox/apps-win.json";
const BUNDLED_WIN_APPS_JSON: &str = include_str!("apps-win.json");

/// Windows 专属轻量工具箱动作（强制 CREATE_NO_WINDOW 防控制台黑框闪烁，按需执行零常驻）
pub fn run_windows_tool(tool_id: &str) -> Result<Value, String> {
    match tool_id {
        "win-temp-clean" => {
            #[cfg(target_os = "windows")]
            {
                use std::os::windows::process::CommandExt;
                let output = Command::new("powershell")
                    .args([
                        "-NoProfile",
                        "-NonInteractive",
                        "-Command",
                        "$before=(Get-ChildItem $env:TEMP -Recurse -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum).Sum; \
                         Get-ChildItem $env:TEMP -Force -ErrorAction SilentlyContinue | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue; \
                         $after=(Get-ChildItem $env:TEMP -Recurse -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum).Sum; \
                         $freed=[Math]::Max(0, ([int64]$before - [int64]$after)); \
                         Write-Output (\"已清理用户临时目录 (%TEMP%)，释放约 {0:N1} MB\" -f ($freed / 1MB))"
                    ])
                    .creation_flags(crate::http_util::CREATE_NO_WINDOW)
                    .output()
                    .map_err(|e| format!("执行失败: {}", e))?;
                let text = String::from_utf8_lossy(&output.stdout).trim().to_string();
                return Ok(json!({ "output": if text.is_empty() { "已完成 %TEMP% 临时文件清理".to_string() } else { text } }));
            }
            #[cfg(not(target_os = "windows"))]
            {
                Ok(json!({ "output": "此工具需在 Windows 环境下运行" }))
            }
        }
        "win-dns-flush" => {
            #[cfg(target_os = "windows")]
            {
                use std::os::windows::process::CommandExt;
                let output = Command::new("ipconfig")
                    .arg("/flushdns")
                    .creation_flags(crate::http_util::CREATE_NO_WINDOW)
                    .output()
                    .map_err(|e| format!("执行失败: {}", e))?;
                let text = String::from_utf8_lossy(&output.stdout).trim().to_string();
                return Ok(json!({ "output": if text.is_empty() { "已刷新 Windows DNS 缓存".to_string() } else { text } }));
            }
            #[cfg(not(target_os = "windows"))]
            {
                Ok(json!({ "output": "此工具需在 Windows 环境下运行" }))
            }
        }
        "win-sys-info" => {
            #[cfg(target_os = "windows")]
            {
                use std::os::windows::process::CommandExt;
                let output = Command::new("powershell")
                    .args([
                        "-NoProfile",
                        "-NonInteractive",
                        "-Command",
                        "$os=Get-CimInstance Win32_OperatingSystem; \
                         $cpu=(Get-CimInstance Win32_Processor | Select-Object -First 1).Name; \
                         $memTotal=[Math]::Round($os.TotalVisibleMemorySize/1MB,1); \
                         $memFree=[Math]::Round($os.FreePhysicalMemory/1MB,1); \
                         Write-Output (\"系统：{0} ({1})`n处理器：{2}`n内存：可用 {3} GB / 共 {4} GB\" -f $os.Caption, $os.Version, $cpu.Trim(), $memFree, $memTotal)"
                    ])
                    .creation_flags(crate::http_util::CREATE_NO_WINDOW)
                    .output()
                    .map_err(|e| format!("执行失败: {}", e))?;
                let text = String::from_utf8_lossy(&output.stdout).trim().to_string();
                return Ok(json!({ "output": text }));
            }
            #[cfg(not(target_os = "windows"))]
            {
                Ok(json!({ "output": "此工具需在 Windows 环境下运行" }))
            }
        }
        "win-open-taskmgr" => launch_windows_cmd("taskmgr.exe", &[], "已打开任务管理器"),
        "win-open-env" => launch_windows_cmd("rundll32.exe", &["sysdm.cpl,EditEnvironmentVariables"], "已打开系统环境变量设置"),
        "win-open-hosts" => launch_windows_cmd("notepad.exe", &[r"C:\Windows\System32\drivers\etc\hosts"], "已用记事本打开 Hosts 文件"),
        "win-open-downloads" => {
            let dl = dirs::download_dir().unwrap_or_else(std::env::temp_dir);
            launch_windows_cmd("explorer.exe", &[dl.to_string_lossy().as_ref()], "已在资源管理器中打开下载目录")
        }
        _ => Err(format!("未知的 Windows 工具: {}", tool_id)),
    }
}

fn launch_windows_cmd(program: &str, args: &[&str], ok_msg: &str) -> Result<Value, String> {
    #[cfg(target_os = "windows")]
    {
        Command::new(program)
            .args(args)
            .spawn()
            .map_err(|e| format!("启动 {} 失败: {}", program, e))?;
        return Ok(json!({ "output": ok_msg }));
    }
    #[cfg(not(target_os = "windows"))]
    {
        let _ = (program, args, ok_msg);
        Ok(json!({ "output": "此工具需在 Windows 环境下运行" }))
    }
}

pub fn validate_external_url(url: &str) -> Result<&str, String> {
    let trimmed = url.trim();
    if !trimmed.starts_with("http://") && !trimmed.starts_with("https://") {
        return Err("仅支持打开 http/https 链接".to_string());
    }
    if trimmed.bytes().any(|b| b == 0 || b == b'\r' || b == b'\n') {
        return Err("链接包含非法控制字符".to_string());
    }
    Ok(trimmed)
}

#[cfg(target_os = "windows")]
fn open_url_windows(url: &str) -> Result<(), String> {
    use std::ffi::OsStr;
    use std::os::windows::ffi::OsStrExt;
    use std::ptr;

    #[link(name = "shell32")]
    extern "system" {
        fn ShellExecuteW(
            hwnd: *mut core::ffi::c_void,
            lp_operation: *const u16,
            lp_file: *const u16,
            lp_parameters: *const u16,
            lp_directory: *const u16,
            n_show_cmd: i32,
        ) -> isize;
    }

    const SW_SHOWNORMAL: i32 = 1;
    let op: Vec<u16> = OsStr::new("open").encode_wide().chain(Some(0)).collect();
    let target: Vec<u16> = OsStr::new(url).encode_wide().chain(Some(0)).collect();
    let res = unsafe {
        ShellExecuteW(
            ptr::null_mut(),
            op.as_ptr(),
            target.as_ptr(),
            ptr::null(),
            ptr::null(),
            SW_SHOWNORMAL,
        )
    };
    if res > 32 {
        Ok(())
    } else {
        Err(format!("打开链接失败 (code {})", res))
    }
}

pub fn open_external_url(url: &str) -> Result<Value, String> {
    let safe_url = validate_external_url(url)?;
    #[cfg(target_os = "windows")]
    {
        open_url_windows(safe_url)?;
    }
    #[cfg(target_os = "macos")]
    {
        let _ = Command::new("open").arg(safe_url).spawn();
    }
    Ok(json!({ "ok": true }))
}

pub fn apps_list(refresh: bool) -> Result<Value, String> {
    let cache_path = LocalConfig::config_dir().join("apps_win_cache.json");

    if refresh {
        let agent = http_agent();
        let res = agent.get(REMOTE_WIN_APPS_URL).call();
        let body = parse_ureq_response(res)?;
        if body.get("apps").and_then(|v| v.as_array()).is_some() {
            if let Ok(pretty) = serde_json::to_vec_pretty(&body) {
                let _ = atomic_write_bytes(&cache_path, &pretty);
            }
            return Ok(body);
        }
        return Err("在线软件清单格式无效".to_string());
    }

    if let Ok(raw) = fs::read_to_string(&cache_path) {
        if let Ok(val) = serde_json::from_str::<Value>(&raw) {
            if val.get("apps").and_then(|v| v.as_array()).map(|a| !a.is_empty()).unwrap_or(false) {
                return Ok(val);
            }
        }
    }

    serde_json::from_str::<Value>(BUNDLED_WIN_APPS_JSON)
        .map_err(|e| format!("解析内置常用软件清单失败: {}", e))
}

pub fn apps_install(name: &str, winget_id: Option<&str>, download_url: Option<&str>) -> Result<Value, String> {
    #[cfg(target_os = "windows")]
    {
        use std::os::windows::process::CommandExt;

        if let Some(id) = winget_id.filter(|s| !s.trim().is_empty()) {
            let output = Command::new("winget")
                .args([
                    "install",
                    "--id",
                    id.trim(),
                    "--exact",
                    "--silent",
                    "--accept-package-agreements",
                    "--accept-source-agreements",
                ])
                .creation_flags(crate::http_util::CREATE_NO_WINDOW)
                .output();

            match output {
                Ok(out) => {
                    let stdout = String::from_utf8_lossy(&out.stdout).trim().to_string();
                    let stderr = String::from_utf8_lossy(&out.stderr).trim().to_string();
                    let combined = [stdout, stderr]
                        .into_iter()
                        .filter(|s| !s.is_empty())
                        .collect::<Vec<_>>()
                        .join("\n");

                    if out.status.success() {
                        return Ok(json!({
                            "mode": "winget",
                            "ok": true,
                            "output": if combined.is_empty() { format!("「{}」安装完成", name) } else { combined }
                        }));
                    } else {
                        return Ok(json!({
                            "mode": "winget",
                            "ok": false,
                            "output": format!("winget 退出码 {:?}\n{}", out.status.code(), combined)
                        }));
                    }
                }
                Err(_) => {
                    if let Some(url) = download_url.filter(|s| !s.trim().is_empty()) {
                        let _ = open_external_url(url);
                        return Ok(json!({
                            "mode": "web",
                            "ok": true,
                            "output": format!("未检测到 winget，已为你打开「{}」官方正版下载页：{}", name, url)
                        }));
                    }
                    return Err("系统未检测到 winget，且未配置官网下载链接".to_string());
                }
            }
        }

        if let Some(url) = download_url.filter(|s| !s.trim().is_empty()) {
            let _ = open_external_url(url);
            return Ok(json!({
                "mode": "web",
                "ok": true,
                "output": format!("已为你打开「{}」官方正版下载页：{}", name, url)
            }));
        }
        return Err(format!("「{}」未配置安装来源", name));
    }

    #[cfg(not(target_os = "windows"))]
    {
        let _ = (name, winget_id, download_url);
        Ok(json!({ "mode": "noop", "ok": true, "output": "需在 Windows 环境执行 winget 安装" }))
    }
}

#[cfg(test)]
mod tests {
    use super::validate_external_url;

    #[test]
    fn accepts_feedback_url_with_query_ampersands() {
        let url = "https://feedback.joshlabs.app/?app=joshbox&v=0.3.3&p=windows&r=settings";
        assert_eq!(validate_external_url(url).unwrap(), url);
    }

    #[test]
    fn rejects_non_http_and_control_chars() {
        assert!(validate_external_url("javascript:alert(1)").is_err());
        assert!(validate_external_url("file:///C:/Windows/win.ini").is_err());
        assert!(validate_external_url("https://feedback.joshlabs.app/\r\nfoo").is_err());
    }
}
