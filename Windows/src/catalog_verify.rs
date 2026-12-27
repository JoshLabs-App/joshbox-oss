//! 官方软件目录（catalog.json）的 Ed25519 验签。
//!
//! 签名原文的拼法与 Mac 端 `ToolModels.swift` 的 `canonicalSigningPayload`、
//! 打包脚本 `Scripts/package_modules.sh` 逐字节一致；改任何一边都要同步改另外两边，
//! 对拍测试（本文件 tests + Tests/JoshBoxCatalogTests）会在不一致时变红。

use serde_json::Value;

const PAYLOAD_VERSION_LINE: &str = "joshbox-catalog-v2";

fn str_field<'a>(obj: &'a Value, key: &str, what: &str) -> Result<&'a str, String> {
    obj.get(key)
        .and_then(|v| v.as_str())
        .ok_or_else(|| format!("目录格式不符：{what}缺少 {key}"))
}

/// 可选字符串：缺失或 null 当作空串；有值但不是字符串则拒绝
fn opt_str_field<'a>(obj: &'a Value, key: &str, what: &str) -> Result<&'a str, String> {
    match obj.get(key) {
        None | Some(Value::Null) => Ok(""),
        Some(Value::String(s)) => Ok(s.as_str()),
        Some(_) => Err(format!("目录格式不符：{what}的 {key} 类型错误")),
    }
}

/// 分隔符 `|` 和换行出现在被签名字段里会让拼出的原文有歧义，正常目录不会有，直接拒绝
fn no_separator<'a>(s: &'a str, what: &str) -> Result<&'a str, String> {
    if s.contains('|') || s.contains('\n') || s.contains('\r') {
        return Err(format!("目录格式不符：{what}含有非法分隔符"));
    }
    Ok(s)
}

/// 按 Mac 端 `canonicalSigningPayload`（ToolModels.swift）同样的顺序拼签名原文：
/// 1) `joshbox-catalog-v2|<updatedAt>`；
/// 2) 主程序自更新哈希行（Mac 或 Windows 哈希任一存在才有）：
///    `host|<version>|<macAppZipURL>|<macSha256>|<winDownloadURL>|<winSha256>`；
/// 3) 工具按 id 升序，每个工具一行：
///    `<id>|<kind>|<runtime 缺省取 kind>|<version>|<sizeBytes>|<sha256>|<downloadURL>|<homepage 缺省为空>`；
/// 每行以 `\n` 结尾（包括最后一行）。
pub fn canonical_payload(doc: &Value) -> Result<String, String> {
    let updated_at = no_separator(str_field(doc, "updatedAt", "目录")?, "updatedAt")?;
    let mut lines = vec![format!("{PAYLOAD_VERSION_LINE}|{updated_at}")];

    if let Some(host) = doc.get("latestHost").filter(|v| !v.is_null()) {
        let version = no_separator(str_field(host, "version", "latestHost")?, "latestHost.version")?;
        let mac_zip = no_separator(opt_str_field(host, "macAppZipURL", "latestHost")?, "macAppZipURL")?;
        let mac_sha_present = matches!(host.get("macSha256"), Some(Value::String(_)));
        let win_sha_present = matches!(host.get("winSha256"), Some(Value::String(_)));
        let mac_sha = no_separator(opt_str_field(host, "macSha256", "latestHost")?, "macSha256")?;
        let win_url = no_separator(opt_str_field(host, "winDownloadURL", "latestHost")?, "winDownloadURL")?;
        let win_sha = no_separator(opt_str_field(host, "winSha256", "latestHost")?, "winSha256")?;
        if mac_sha_present || win_sha_present {
            lines.push(format!("host|{version}|{mac_zip}|{mac_sha}|{win_url}|{win_sha}"));
        }
    }

    let tools = doc
        .get("tools")
        .and_then(|v| v.as_array())
        .ok_or_else(|| "目录格式不符：缺少 tools".to_string())?;
    let mut rows: Vec<(&str, String)> = Vec::with_capacity(tools.len());
    for t in tools {
        let id = no_separator(str_field(t, "id", "工具")?, "id")?;
        let kind = no_separator(str_field(t, "kind", id)?, "kind")?;
        let runtime = match opt_str_field(t, "runtime", id)? {
            "" => kind,
            r => no_separator(r, "runtime")?,
        };
        let version = no_separator(str_field(t, "version", id)?, "version")?;
        let size = t
            .get("sizeBytes")
            .and_then(|v| v.as_i64())
            .ok_or_else(|| format!("目录格式不符：{id} 的 sizeBytes 不是整数"))?;
        let sha = no_separator(str_field(t, "sha256", id)?, "sha256")?;
        let url = no_separator(str_field(t, "downloadURL", id)?, "downloadURL")?;
        let homepage = no_separator(opt_str_field(t, "homepage", id)?, "homepage")?;
        rows.push((id, format!("{id}|{kind}|{runtime}|{version}|{size}|{sha}|{url}|{homepage}")));
    }
    // Swift 的 String 排序与 Rust 的字节序在 ASCII id 上一致（目录 id 均为小写字母数字和连字符）
    rows.sort_by(|a, b| a.0.cmp(b.0));
    lines.extend(rows.into_iter().map(|(_, line)| line));

    Ok(lines.join("\n") + "\n")
}

fn hex_decode_exact<const N: usize>(s: &str) -> Option<[u8; N]> {
    let b = s.as_bytes();
    if b.len() != N * 2 {
        return None;
    }
    let nib = |c: u8| -> Option<u8> {
        match c {
            b'0'..=b'9' => Some(c - b'0'),
            b'a'..=b'f' => Some(c - b'a' + 10),
            b'A'..=b'F' => Some(c - b'A' + 10),
            _ => None,
        }
    };
    let mut out = [0u8; N];
    for i in 0..N {
        out[i] = (nib(b[i * 2])? << 4) | nib(b[i * 2 + 1])?;
    }
    Some(out)
}

/// 用写死在程序里的官方公钥验证目录的 Ed25519 签名。
/// 目录自带的 publicKey 只用来对照，不被信任；缺签名、格式错、公钥不符、验签不过一律返回 Err。
pub fn verify_catalog_signature(doc: &Value, official_pubkey_hex: &str) -> Result<(), String> {
    use ed25519_dalek::{Signature, VerifyingKey};

    let doc_key = doc.get("publicKey").and_then(|v| v.as_str()).unwrap_or("").trim();
    if !doc_key.eq_ignore_ascii_case(official_pubkey_hex) {
        return Err("目录公钥不是官方公钥".to_string());
    }
    let sig_hex = doc.get("signature").and_then(|v| v.as_str()).unwrap_or("").trim();
    if sig_hex.is_empty() {
        return Err("目录缺少数字签名".to_string());
    }
    let sig_bytes: [u8; 64] = hex_decode_exact(sig_hex).ok_or_else(|| "目录签名格式损坏".to_string())?;
    let key_bytes: [u8; 32] =
        hex_decode_exact(official_pubkey_hex).ok_or_else(|| "官方公钥格式损坏".to_string())?;
    let key = VerifyingKey::from_bytes(&key_bytes).map_err(|_| "官方公钥无效".to_string())?;
    let payload = canonical_payload(doc)?;
    key.verify_strict(payload.as_bytes(), &Signature::from_bytes(&sig_bytes))
        .map_err(|_| "目录数字签名校验不通过，疑似被篡改".to_string())
}

#[cfg(test)]
mod tests {
    use super::*;

    const OFFICIAL_PUBKEY: &str = "0d50029e1d2654f2fd1d254fe0369be3631a43a3ffef9550698a285e6b01d794";
    /// 2026-12-23 从 https://joshlabs.app/joshbox/catalog.json 取的快照（公开文件，原样保存）
    const SAMPLE: &str = include_str!("../test-data/catalog-sample.json");
    /// 同一官方源 2026-12-12 的旧版真实目录（同公钥、不同内容），用来造「签名取自另一份内容」
    const SAMPLE_OLDER: &str = include_str!("../test-data/catalog-sample-older.json");
    /// 签名原文黄金样本：由 Scripts/package_modules.sh 的拼法生成，Mac 端测试读同一份文件
    const SAMPLE_PAYLOAD: &str = include_str!("../test-data/catalog-sample.payload.txt");

    fn sample() -> Value {
        serde_json::from_str(SAMPLE).unwrap()
    }

    fn check(doc: &Value) -> Result<(), String> {
        verify_catalog_signature(doc, OFFICIAL_PUBKEY)
    }

    #[test]
    fn sample_passes_untouched() {
        assert_eq!(check(&sample()), Ok(()));
    }

    #[test]
    fn older_real_sample_passes_with_its_own_signature() {
        let older: Value = serde_json::from_str(SAMPLE_OLDER).unwrap();
        assert_eq!(check(&older), Ok(()));
    }

    #[test]
    fn every_signed_field_tamper_is_rejected() {
        // 被签名覆盖的字段：updatedAt、host 行（版本/下载地址/两个哈希）、每个工具的 8 个字段
        let top_and_host = [
            "/updatedAt",
            "/latestHost/version",
            "/latestHost/macAppZipURL",
            "/latestHost/macSha256",
            "/latestHost/winDownloadURL",
            "/latestHost/winSha256",
        ];
        for ptr in top_and_host {
            let mut d = sample();
            let old = d.pointer(ptr).and_then(|v| v.as_str()).unwrap().to_string();
            *d.pointer_mut(ptr).unwrap() = Value::String(format!("{old}x"));
            assert!(check(&d).is_err(), "改 {ptr} 应被拒绝");
        }
        let tool_str_fields = ["id", "kind", "runtime", "version", "sha256", "downloadURL", "homepage"];
        let n = sample()["tools"].as_array().unwrap().len();
        for i in 0..n {
            for f in tool_str_fields {
                let mut d = sample();
                let slot = d["tools"][i].get_mut(f);
                // 没有该字段（如 homepage 为 null）的工具，改成有值同样必须被拒绝
                match slot {
                    Some(v) if v.is_string() => {
                        let old = v.as_str().unwrap().to_string();
                        *v = Value::String(format!("{old}x"));
                    }
                    _ => {
                        d["tools"][i][f] = Value::String("x".to_string());
                    }
                }
                assert!(check(&d).is_err(), "改工具 #{i} 的 {f} 应被拒绝");
            }
            let mut d = sample();
            let sz = d["tools"][i]["sizeBytes"].as_i64().unwrap();
            d["tools"][i]["sizeBytes"] = Value::from(sz + 1);
            assert!(check(&d).is_err(), "改工具 #{i} 的 sizeBytes 应被拒绝");
        }
    }

    #[test]
    fn adding_or_removing_a_tool_is_rejected() {
        let mut d = sample();
        d["tools"].as_array_mut().unwrap().pop();
        assert!(check(&d).is_err());
        let mut d = sample();
        let extra = d["tools"][0].clone();
        d["tools"].as_array_mut().unwrap().push(extra);
        assert!(check(&d).is_err());
    }

    #[test]
    fn replacing_the_exe_download_or_hash_is_rejected() {
        // 攻击者想让 Windows 用户下载自己的 exe：换地址、换哈希都必须不过
        let mut d = sample();
        d["latestHost"]["winDownloadURL"] = Value::String("https://evil.example/JoshBox-Windows.exe".into());
        assert!(check(&d).is_err());
        let mut d = sample();
        d["latestHost"]["winSha256"] = Value::String("0".repeat(64));
        assert!(check(&d).is_err());
    }

    #[test]
    fn random_128_hex_signature_is_rejected() {
        let mut d = sample();
        d["signature"] = Value::String("ab".repeat(64));
        assert_eq!(d["signature"].as_str().unwrap().len(), 128);
        assert!(check(&d).is_err());
        let mut d = sample();
        d["signature"] = Value::String("0".repeat(128));
        assert!(check(&d).is_err());
    }

    #[test]
    fn signature_taken_from_another_content_is_rejected() {
        // 公钥是对的，签名也是官方私钥真实签出来的，但签的是另一份（旧）内容
        let older: Value = serde_json::from_str(SAMPLE_OLDER).unwrap();
        assert_eq!(older["publicKey"], sample()["publicKey"]);
        assert_ne!(older["signature"], sample()["signature"]);
        let mut d = sample();
        d["signature"] = older["signature"].clone();
        assert!(check(&d).is_err());
    }

    #[test]
    fn missing_malformed_or_foreign_key_is_rejected() {
        let mut d = sample();
        d.as_object_mut().unwrap().remove("signature");
        assert!(check(&d).is_err());
        let mut d = sample();
        d["signature"] = Value::String("zz".repeat(64));
        assert!(check(&d).is_err());
        let mut d = sample();
        d["signature"] = Value::String("ab".repeat(10));
        assert!(check(&d).is_err());
        // 目录自带别的公钥：只认写死在程序里的官方公钥
        let mut d = sample();
        d["publicKey"] = Value::String("11".repeat(32));
        assert!(check(&d).is_err());
        let mut d = sample();
        d.as_object_mut().unwrap().remove("publicKey");
        assert!(check(&d).is_err());
        // 工具列表缺失或字段缺失：拒绝而不是当作空
        let mut d = sample();
        d.as_object_mut().unwrap().remove("tools");
        assert!(check(&d).is_err());
    }

    #[test]
    fn unsigned_fields_do_not_affect_verification() {
        // 记录已知边界：名称、简介等未进签名原文的展示字段，改了不影响验签（与 Mac 端一致）
        let mut d = sample();
        d["tools"][0]["summary"] = Value::String("改了简介".into());
        assert_eq!(check(&d), Ok(()));
    }

    #[test]
    fn canonical_payload_matches_golden_file_byte_for_byte() {
        let payload = canonical_payload(&sample()).unwrap();
        assert_eq!(payload.as_bytes(), SAMPLE_PAYLOAD.as_bytes());
    }

    #[test]
    fn separator_in_signed_field_is_rejected() {
        // 字段里夹 `|` 或换行会让签名原文产生歧义，必须拒绝
        let mut d = sample();
        d["latestHost"]["winDownloadURL"] = Value::String("https://a.example/x|y".into());
        assert!(check(&d).is_err());
        let mut d = sample();
        d["tools"][0]["downloadURL"] = Value::String("https://a.example/x\ny".into());
        assert!(check(&d).is_err());
    }
}
