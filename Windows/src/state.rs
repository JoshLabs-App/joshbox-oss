use serde::{Deserialize, Serialize};
use std::fs::{self, File};
use std::io::Write;
use std::path::{Path, PathBuf};
use std::sync::{Mutex, MutexGuard};
use uuid::Uuid;

pub const DEFAULT_SYNC_URL: &str = "https://joshbox-sync.example.com";
pub const DEFAULT_WIN_CATALOG_URL: &str = "https://joshlabs.app/joshbox/catalog-win.json";

/// 免疫 Mutex Poisoning：即使某个后台任务意外错误也不会导致后续所有锁连环崩溃
pub fn lock_unpoisoned<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
}

/// 崩溃安全原子写入（同目录临时文件 -> sync_all 刷盘 -> 原子覆盖重命名）
pub fn atomic_write_bytes(path: &Path, data: &[u8]) -> Result<(), String> {
    if let Some(parent) = path.parent() {
        let _ = fs::create_dir_all(parent);
    }
    let file_name = path
        .file_name()
        .and_then(|s| s.to_str())
        .unwrap_or("config.json");
    let tmp_path = path.with_file_name(format!(".{}.tmp-{}", file_name, Uuid::new_v4()));

    let write_res = (|| -> std::io::Result<()> {
        let mut f = File::create(&tmp_path)?;
        f.write_all(data)?;
        f.sync_all()?;
        drop(f);
        fs::rename(&tmp_path, path)?;
        Ok(())
    })();

    if let Err(e) = write_res {
        let _ = fs::remove_file(&tmp_path);
        return Err(format!("原子保存文件失败: {}", e));
    }
    Ok(())
}

/// 同步服务器 / 软件清单地址只接受 https：去掉首尾空白，拒绝空白与控制字符、反斜杠、用户信息（user@host）和没有主机名的写法。
pub fn validate_https_url(raw: &str) -> Result<String, String> {
    let u = raw.trim();
    let rest = match u.get(..8) {
        Some(head) if head.eq_ignore_ascii_case("https://") => &u[8..],
        _ => return Err("地址必须以 https:// 开头".to_string()),
    };
    let authority = rest.split(['/', '?', '#']).next().unwrap_or("");
    if authority.is_empty()
        || authority.contains('@')
        || u.chars().any(|c| c.is_whitespace() || c.is_control() || c == '\\')
    {
        return Err("地址格式不正确".to_string());
    }
    Ok(u.to_string())
}

#[derive(Debug, Clone)]
pub struct LocalConfig {
    pub sync_server_url: String,
    pub catalog_url: String,
    pub device_id: String,
    pub device_name: String,
    pub email: Option<String>,
    pub token: Option<String>,
    pub auto_capture: bool,
}

#[derive(Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct DiskConfig {
    sync_server_url: String,
    catalog_url: String,
    device_id: String,
    device_name: String,
    email: Option<String>,
    /// 旧版遗留明文（读取后立即自动加密迁移为 token_dpapi 并从磁盘擦除）
    #[serde(default, skip_serializing_if = "Option::is_none")]
    token: Option<String>,
    /// Windows DPAPI 当前用户绑定加密密文（Hex）
    #[serde(default, skip_serializing_if = "Option::is_none")]
    token_dpapi: Option<String>,
    #[serde(default = "default_true")]
    auto_capture: bool,
}

fn default_true() -> bool {
    true
}

impl LocalConfig {
    pub fn config_dir() -> PathBuf {
        let base = dirs::config_dir().unwrap_or_else(|| PathBuf::from("."));
        let dir = base.join("JoshBox");
        let _ = fs::create_dir_all(&dir);
        dir
    }

    pub fn blob_cache_dir() -> PathBuf {
        let dir = std::env::temp_dir().join("joshbox-win-blobs");
        let _ = fs::create_dir_all(&dir);
        dir
    }

    pub fn config_path() -> PathBuf {
        Self::config_dir().join("config.json")
    }

    pub fn load() -> Self {
        let path = Self::config_path();
        if let Ok(raw) = fs::read_to_string(&path) {
            if let Ok(disk) = serde_json::from_str::<DiskConfig>(&raw) {
                let had_legacy_plaintext = disk.token.is_some();
                let had_empty_device_id = disk.device_id.trim().is_empty();
                let resolved_token = disk
                    .token_dpapi
                    .as_deref()
                    .and_then(dpapi_decrypt_hex)
                    .or(disk.token);

                let mut cfg = LocalConfig {
                    sync_server_url: if disk.sync_server_url.trim().is_empty() {
                        DEFAULT_SYNC_URL.to_string()
                    } else {
                        disk.sync_server_url
                    },
                    catalog_url: if disk.catalog_url.trim().is_empty() {
                        DEFAULT_WIN_CATALOG_URL.to_string()
                    } else {
                        disk.catalog_url
                    },
                    device_id: if had_empty_device_id {
                        Uuid::new_v4().to_string()
                    } else {
                        disk.device_id
                    },
                    device_name: if disk.device_name.trim().is_empty() {
                        default_host_name()
                    } else {
                        disk.device_name
                    },
                    email: disk.email,
                    token: resolved_token,
                    auto_capture: disk.auto_capture,
                };

                if had_legacy_plaintext || had_empty_device_id {
                    let _ = cfg.save();
                } else if cfg.token.is_none() && cfg.email.is_some() {
                    // DPAPI 无法解密（例如配置文件被拷到了另一台机器），安全清空失效邮箱态
                    cfg.email = None;
                }
                return cfg;
            }
        }

        let cfg = LocalConfig {
            sync_server_url: DEFAULT_SYNC_URL.to_string(),
            catalog_url: DEFAULT_WIN_CATALOG_URL.to_string(),
            device_id: Uuid::new_v4().to_string(),
            device_name: default_host_name(),
            email: None,
            token: None,
            auto_capture: true,
        };
        let _ = cfg.save();
        cfg
    }

    pub fn save(&self) -> Result<(), String> {
        let encrypted = self.token.as_deref().and_then(dpapi_encrypt_hex);
        let disk = DiskConfig {
            sync_server_url: self.sync_server_url.clone(),
            catalog_url: self.catalog_url.clone(),
            device_id: self.device_id.clone(),
            device_name: self.device_name.clone(),
            email: self.email.clone(),
            token: None, // 绝不向磁盘写入明文 Bearer Token
            token_dpapi: encrypted,
            auto_capture: self.auto_capture,
        };
        let data = serde_json::to_vec_pretty(&disk).map_err(|e| e.to_string())?;
        atomic_write_bytes(&Self::config_path(), &data)
    }

    pub fn base_sync_url(&self) -> String {
        self.sync_server_url.trim().trim_end_matches('/').to_string()
    }
}

fn default_host_name() -> String {
    std::env::var("COMPUTERNAME")
        .or_else(|_| std::env::var("HOSTNAME"))
        .unwrap_or_else(|_| "Windows PC".to_string())
}

// MARK: - Zero-Dependency Windows DPAPI Hardware/User-Bound Token Protection

fn bytes_to_hex(bytes: &[u8]) -> String {
    let mut out = String::with_capacity(bytes.len() * 2);
    for b in bytes {
        out.push_str(&format!("{:02x}", b));
    }
    out
}

fn hex_to_bytes(hex: &str) -> Option<Vec<u8>> {
    let s = hex.trim();
    if s.len() % 2 != 0 {
        return None;
    }
    let mut out = Vec::with_capacity(s.len() / 2);
    let bytes = s.as_bytes();
    for i in (0..bytes.len()).step_by(2) {
        let hi = (bytes[i] as char).to_digit(16)?;
        let lo = (bytes[i + 1] as char).to_digit(16)?;
        out.push(((hi << 4) | lo) as u8);
    }
    Some(out)
}

#[cfg(target_os = "windows")]
mod win_dpapi {
    use std::ptr;

    #[repr(C)]
    struct CryptoApiBlob {
        cb_data: u32,
        pb_data: *mut u8,
    }

    const CRYPTPROTECT_UI_FORBIDDEN: u32 = 0x1;
    static ENTROPY: &[u8] = b"com.joshlabs.joshbox.dpapi.v1";

    #[link(name = "crypt32")]
    extern "system" {
        fn CryptProtectData(
            p_data_in: *const CryptoApiBlob,
            sz_data_descr: *const u16,
            p_optional_entropy: *const CryptoApiBlob,
            pv_reserved: *mut core::ffi::c_void,
            p_prompt_struct: *mut core::ffi::c_void,
            dw_flags: u32,
            p_data_out: *mut CryptoApiBlob,
        ) -> i32;

        fn CryptUnprotectData(
            p_data_in: *const CryptoApiBlob,
            ppsz_data_descr: *mut *mut u16,
            p_optional_entropy: *const CryptoApiBlob,
            pv_reserved: *mut core::ffi::c_void,
            p_prompt_struct: *mut core::ffi::c_void,
            dw_flags: u32,
            p_data_out: *mut CryptoApiBlob,
        ) -> i32;
    }

    #[link(name = "kernel32")]
    extern "system" {
        fn LocalFree(h_mem: *mut core::ffi::c_void) -> *mut core::ffi::c_void;
    }

    pub fn protect(plain: &[u8]) -> Option<Vec<u8>> {
        if plain.is_empty() {
            return None;
        }
        unsafe {
            let in_blob = CryptoApiBlob {
                cb_data: plain.len() as u32,
                pb_data: plain.as_ptr() as *mut u8,
            };
            let entropy_blob = CryptoApiBlob {
                cb_data: ENTROPY.len() as u32,
                pb_data: ENTROPY.as_ptr() as *mut u8,
            };
            let mut out_blob = CryptoApiBlob {
                cb_data: 0,
                pb_data: ptr::null_mut(),
            };
            let ok = CryptProtectData(
                &in_blob,
                ptr::null(),
                &entropy_blob,
                ptr::null_mut(),
                ptr::null_mut(),
                CRYPTPROTECT_UI_FORBIDDEN,
                &mut out_blob,
            );
            if ok == 0 || out_blob.pb_data.is_null() {
                return None;
            }
            let slice = std::slice::from_raw_parts(out_blob.pb_data, out_blob.cb_data as usize);
            let vec = slice.to_vec();
            let _ = LocalFree(out_blob.pb_data as *mut core::ffi::c_void);
            Some(vec)
        }
    }

    pub fn unprotect(cipher: &[u8]) -> Option<Vec<u8>> {
        if cipher.is_empty() {
            return None;
        }
        unsafe {
            let in_blob = CryptoApiBlob {
                cb_data: cipher.len() as u32,
                pb_data: cipher.as_ptr() as *mut u8,
            };
            let entropy_blob = CryptoApiBlob {
                cb_data: ENTROPY.len() as u32,
                pb_data: ENTROPY.as_ptr() as *mut u8,
            };
            let mut out_blob = CryptoApiBlob {
                cb_data: 0,
                pb_data: ptr::null_mut(),
            };
            let ok = CryptUnprotectData(
                &in_blob,
                ptr::null_mut(),
                &entropy_blob,
                ptr::null_mut(),
                ptr::null_mut(),
                CRYPTPROTECT_UI_FORBIDDEN,
                &mut out_blob,
            );
            if ok == 0 || out_blob.pb_data.is_null() {
                return None;
            }
            let slice = std::slice::from_raw_parts(out_blob.pb_data, out_blob.cb_data as usize);
            let vec = slice.to_vec();
            let _ = LocalFree(out_blob.pb_data as *mut core::ffi::c_void);
            Some(vec)
        }
    }
}

fn dpapi_encrypt_hex(plain_token: &str) -> Option<String> {
    if plain_token.trim().is_empty() {
        return None;
    }
    #[cfg(target_os = "windows")]
    {
        win_dpapi::protect(plain_token.as_bytes()).map(|b| bytes_to_hex(&b))
    }
    #[cfg(not(target_os = "windows"))]
    {
        Some(bytes_to_hex(plain_token.as_bytes()))
    }
}

fn dpapi_decrypt_hex(cipher_hex: &str) -> Option<String> {
    let bytes = hex_to_bytes(cipher_hex)?;
    #[cfg(target_os = "windows")]
    {
        let plain = win_dpapi::unprotect(&bytes)?;
        String::from_utf8(plain).ok()
    }
    #[cfg(not(target_os = "windows"))]
    {
        String::from_utf8(bytes).ok()
    }
}

#[cfg(test)]
mod https_url_tests {
    use super::validate_https_url;

    #[test]
    fn accepts_plain_https() {
        assert_eq!(validate_https_url("  https://joshbox-sync.example.com/ ").unwrap(), "https://joshbox-sync.example.com/");
        assert!(validate_https_url("HTTPS://a.example:8443/x?y=1").is_ok());
    }

    #[test]
    fn rejects_non_https_and_malformed() {
        for bad in [
            "", "http://evil.example", "ftp://a.b", "javascript:alert(1)", "file:///C:/x",
            "https://", "https:///x", "https://user@evil.example", "https://a.b/ c",
            "https://a.b\\evil", "//evil.example", "evil.example", "https://a.b/\nx",
        ] {
            assert!(validate_https_url(bad).is_err(), "应拒绝: {:?}", bad);
        }
    }
}
