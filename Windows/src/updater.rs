use crate::api;
use crate::catalog_verify;
use crate::state::atomic_write_bytes;
use serde_json::Value;
use std::fs;
use std::io::Read;
use std::path::Path;
use std::process::Command;
use std::time::Duration;

const OFFICIAL_CATALOG_URL: &str = "https://joshlabs.app/joshbox/catalog.json";
const OFFICIAL_PUBKEY: &str = "0d50029e1d2654f2fd1d254fe0369be3631a43a3ffef9550698a285e6b01d794";
const MAX_EXE_BYTES: u64 = 25 * 1024 * 1024;

pub fn semver_gt(candidate: &str, current: &str) -> bool {
    let parse = |s: &str| -> Vec<u32> {
        s.trim()
            .trim_start_matches(['v', 'V'])
            .split('-')
            .next()
            .unwrap_or("")
            .split('.')
            .map(|p| p.parse::<u32>().unwrap_or(0))
            .collect()
    };
    let a = parse(candidate);
    let b = parse(current);
    let len = a.len().max(b.len());
    for i in 0..len {
        let av = *a.get(i).unwrap_or(&0);
        let bv = *b.get(i).unwrap_or(&0);
        if av != bv {
            return av > bv;
        }
    }
    false
}

/// 进程启动时静默清理上一次无感自替换留下的 .exe.old 与临时文件
pub fn cleanup_stale_old_binary() {
    let Ok(cur) = std::env::current_exe() else { return };
    let old_path = cur.with_extension("exe.old");
    let _ = fs::remove_file(&old_path);
    if let Some(parent) = cur.parent() {
        let _ = fs::remove_file(parent.join(".joshbox-win-update.tmp"));
    }
}

/// 一次更新检查的结果
pub enum UpdateCheck {
    /// 没有新版本，或网络 / 目录暂时不可用（静默忽略，不打扰用户）
    NoUpdate,
    /// 已验签、验哈希并换好新版（版本号）
    Updated(String),
    /// 目录验签不通过：已拒绝更新，没有下载、没有替换（附给用户看的说明）
    Rejected(String),
}

/// 通过验签的更新计划（字段全部来自已验签的目录）
#[derive(Debug, PartialEq)]
pub struct UpdatePlan {
    pub version: String,
    pub download_url: String,
    pub sha256: String,
}

/// 先验签，再读新版本信息。验签不过返回 Err，调用方不得下载或替换任何文件。
pub fn plan_update_from_catalog(doc: &Value, current_version: &str) -> Result<Option<UpdatePlan>, String> {
    catalog_verify::verify_catalog_signature(doc, OFFICIAL_PUBKEY)?;

    let Some(host) = doc.get("latestHost") else { return Ok(None) };
    let Some(remote_ver) = host.get("version").and_then(|v| v.as_str()).map(str::trim) else {
        return Ok(None);
    };
    if !semver_gt(remote_ver, current_version) {
        return Ok(None);
    }
    let dl_url = host.get("winDownloadURL").and_then(|v| v.as_str()).unwrap_or("").trim();
    let expected_sha = host
        .get("winSha256")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .trim()
        .to_lowercase();
    if !dl_url.starts_with("https://") || expected_sha.len() != 64 {
        return Ok(None);
    }
    Ok(Some(UpdatePlan {
        version: remote_ver.to_string(),
        download_url: dl_url.to_string(),
        sha256: expected_sha,
    }))
}

/// 后台零打扰检查并执行：1) 常用软件清单静默热更；2) 官方目录 Ed25519 验签通过后，主程序 .exe 再校验 SHA-256 并原位无感替换
pub fn check_and_apply_silent_updates() -> UpdateCheck {
    // 1. 静默刷新本地软件库缓存（失败忽略，绝不打扰用户）
    let _ = api::apps_list(true);

    // 2. 拉取官方签名目录检查主程序新版本
    let agent = ureq::AgentBuilder::new()
        .timeout_connect(Duration::from_secs(10))
        .timeout_read(Duration::from_secs(45))
        .build();

    let Some(doc) = agent
        .get(OFFICIAL_CATALOG_URL)
        .call()
        .ok()
        .and_then(|r| r.into_json::<Value>().ok())
    else {
        return UpdateCheck::NoUpdate;
    };

    let plan = match plan_update_from_catalog(&doc, env!("CARGO_PKG_VERSION")) {
        Ok(Some(p)) => p,
        Ok(None) => return UpdateCheck::NoUpdate,
        Err(reason) => {
            return UpdateCheck::Rejected(format!(
                "安全告警：更新目录的数字签名校验不通过（{reason}），已拒绝本次更新，未下载、未替换，当前版本不受影响。"
            ))
        }
    };

    let Some(bytes) = agent.get(&plan.download_url).call().ok().and_then(|r| {
        let mut buf = Vec::new();
        r.into_reader().take(MAX_EXE_BYTES).read_to_end(&mut buf).ok().map(|_| buf)
    }) else {
        return UpdateCheck::NoUpdate;
    };

    let Ok(cur_exe) = std::env::current_exe() else { return UpdateCheck::NoUpdate };
    if stage_and_swap_executable(&cur_exe, &bytes, &plan.sha256).is_ok() {
        return UpdateCheck::Updated(plan.version);
    }
    UpdateCheck::NoUpdate
}

/// 校验 PE 魔数与 SHA-256 后，利用 NTFS 允许重命名运行中二进制的特性原位无感换新（失败 100% 自动回滚）
pub fn stage_and_swap_executable(target_exe: &Path, new_bytes: &[u8], expected_sha256: &str) -> Result<(), String> {
    if new_bytes.len() < 64 * 1024 || &new_bytes[0..2] != b"MZ" {
        return Err("更新包非有效 Windows PE 程序".to_string());
    }
    let actual_sha = api::sha256_hex(new_bytes);
    if actual_sha != expected_sha256.trim().to_lowercase() {
        return Err("更新包 SHA-256 校验不匹配，已拒绝替换".to_string());
    }

    let parent = target_exe.parent().ok_or_else(|| "无法解析程序目录".to_string())?;
    let tmp_path = parent.join(".joshbox-win-update.tmp");
    let old_path = target_exe.with_extension("exe.old");

    atomic_write_bytes(&tmp_path, new_bytes)?;
    let _ = fs::remove_file(&old_path);

    if target_exe.exists() {
        fs::rename(target_exe, &old_path).map_err(|e| {
            let _ = fs::remove_file(&tmp_path);
            format!("重命名当前程序失败: {}", e)
        })?;
    }

    if let Err(e) = fs::rename(&tmp_path, target_exe) {
        // 原子回滚：确保原程序绝不丢失
        let _ = fs::rename(&old_path, target_exe);
        let _ = fs::remove_file(&tmp_path);
        return Err(format!("替换新版本失败，已安全回滚: {}", e));
    }

    Ok(())
}

pub fn relaunch_current_executable() -> Result<(), String> {
    let cur = std::env::current_exe().map_err(|e| e.to_string())?;
    Command::new(&cur)
        .spawn()
        .map_err(|e| format!("重启新版失败: {}", e))?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_semver_comparison() {
        assert!(semver_gt("0.3.1", "0.3.0"));
        assert!(semver_gt("0.10.0", "0.3.9"));
        assert!(!semver_gt("0.3.0", "0.3.0"));
        assert!(!semver_gt("0.2.9", "0.3.0"));
    }

    #[test]
    fn test_stage_and_swap_with_tamper_protection() {
        let dir = std::env::temp_dir().join(format!("joshbox-upd-test-{}", uuid::Uuid::new_v4()));
        fs::create_dir_all(&dir).unwrap();
        let target = dir.join("JoshBox-Windows.exe");
        fs::write(&target, b"MZ-old-binary").unwrap();

        let mut valid_pe = vec![b'M', b'Z'];
        valid_pe.resize(70 * 1024, 0xAB);
        let sha = api::sha256_hex(&valid_pe);

        // 1. 哈希篡改必须拒绝且保留原文件完好无损
        let bad_res = stage_and_swap_executable(&target, &valid_pe, &"0".repeat(64));
        assert!(bad_res.is_err());
        assert_eq!(fs::read(&target).unwrap(), b"MZ-old-binary");

        // 2. 正确哈希原位原子替换，旧文件变为 .exe.old
        stage_and_swap_executable(&target, &valid_pe, &sha).unwrap();
        assert_eq!(fs::read(&target).unwrap().len(), valid_pe.len());
        assert_eq!(fs::read(dir.join("JoshBox-Windows.exe.old")).unwrap(), b"MZ-old-binary");

        let _ = fs::remove_dir_all(&dir);
    }

    const SAMPLE: &str = include_str!("../test-data/catalog-sample.json");

    /// 线上现行目录过新验签：只在设了环境变量 JOSHBOX_LIVE_CATALOG（指向已下载的 catalog.json）时才跑，默认跳过。
    /// 走的是生产路径 plan_update_from_catalog（官方公钥写死在本文件 OFFICIAL_PUBKEY）。
    #[test]
    fn live_catalog_passes_verification_when_provided() {
        let Ok(path) = std::env::var("JOSHBOX_LIVE_CATALOG") else { return };
        let text = fs::read_to_string(&path).expect("读不到 JOSHBOX_LIVE_CATALOG 指向的文件");
        let doc: Value = serde_json::from_str(&text).expect("目录不是合法 JSON");
        // 当前版本给 0.0.1：验签通过后必然会给出更新计划，证明签名、版本、下载地址、哈希都被接受
        let plan = plan_update_from_catalog(&doc, "0.0.1")
            .expect("线上现行目录验签失败")
            .expect("验签通过但没有更新计划");
        println!("LIVE_OK version={} sha256={}", plan.version, plan.sha256);
    }

    #[test]
    fn plan_update_accepts_genuine_catalog() {
        let doc: Value = serde_json::from_str(SAMPLE).unwrap();
        let plan = plan_update_from_catalog(&doc, "0.3.2").unwrap().unwrap();
        assert_eq!(plan.version, "0.3.3");
        assert_eq!(plan.download_url, "https://joshlabs.app/joshbox/download/JoshBox-Windows.exe");
        assert_eq!(plan.sha256.len(), 64);
        // 已是最新：验签通过但无更新
        assert_eq!(plan_update_from_catalog(&doc, "0.3.3").unwrap(), None);
    }

    #[test]
    fn plan_update_refuses_tampered_catalog_before_any_download() {
        // 攻击者把下载地址和哈希换成自己的 exe、版本号调高：必须在拿到更新计划之前就被拒绝
        let mut doc: Value = serde_json::from_str(SAMPLE).unwrap();
        doc["latestHost"]["version"] = Value::String("9.9.9".into());
        doc["latestHost"]["winDownloadURL"] = Value::String("https://evil.example/x.exe".into());
        doc["latestHost"]["winSha256"] = Value::String("a".repeat(64));
        assert!(plan_update_from_catalog(&doc, "0.3.2").is_err());
        // 只「长得对」的公钥 + 128 位签名（修复前会放行）
        doc["signature"] = Value::String("ab".repeat(64));
        assert!(plan_update_from_catalog(&doc, "0.3.2").is_err());
    }
}
