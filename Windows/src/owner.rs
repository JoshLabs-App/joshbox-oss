//! 主人判定与工具可见范围（与 macOS `Sources/JoshBoxAudience/ToolAudience.swift` 同一规则、同一哈希，改一处两处一起改）。
//! audience：public（缺省）/ owner（仅主人登录可见）/ retired（下架）；未知取值按 owner 收紧。

use sha2::{Digest, Sha256};

const OWNER_EMAIL_SHA256: &[&str] = &["3b2e925f7315b8bf1ccdca0ffb81709f75a4224f33e5a126c1304a76d48d2b2c"];

pub fn is_owner_email(email: Option<&str>) -> bool {
    let normalized = match email {
        Some(e) => e.trim().to_lowercase(),
        None => return false,
    };
    if normalized.is_empty() {
        return false;
    }
    let digest = Sha256::digest(normalized.as_bytes());
    let hex: String = digest.iter().map(|b| format!("{:02x}", b)).collect();
    OWNER_EMAIL_SHA256.contains(&hex.as_str())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn non_owner_and_empty_are_rejected() {
        assert!(!is_owner_email(None));
        assert!(!is_owner_email(Some("")));
        assert!(!is_owner_email(Some("someone@example.com")));
    }

    /// 主人邮箱不进仓库：本机跑 `JOSHBOX_OWNER_EMAIL=<邮箱> cargo test owner` 时验正向（与 Swift 哈希一致）
    #[test]
    fn owner_email_matches_when_provided() {
        if let Ok(email) = std::env::var("JOSHBOX_OWNER_EMAIL") {
            assert!(is_owner_email(Some(&format!("  {} ", email.to_uppercase()))));
        }
    }
}
