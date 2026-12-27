import CryptoKit
import Foundation

/// 工具可见范围（目录 `tool.json` / `catalog.json` / `apps-*.json` 的 `audience` 字段）。
/// - `public`：所有人可见（缺省值：旧目录没有这个字段时一律按 public，保持旧行为）。
/// - `owner`：只在 JOSHUA 本人登录时出现（写死他本机路径 / 脚本 / 工作流的工具）。
/// - `retired`：已下架，打包脚本不再写进目录；客户端拿到也一律隐藏。
/// 未知取值按 `owner` 处理（宁可少显示，不把专用工具漏给陌生用户）。
public enum ToolAudience: String, Sendable {
    case `public`
    case owner
    case retired

    public init(raw: String?) {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !raw.isEmpty else {
            self = .public
            return
        }
        self = ToolAudience(rawValue: raw) ?? .owner
    }

    public func isVisible(isOwner: Bool) -> Bool {
        switch self {
        case .public: return true
        case .owner: return isOwner
        case .retired: return false
        }
    }
}

/// 主人判定：已登录账号的邮箱（由同步 Worker 邮件确认后下发）与主人邮箱的 SHA-256 一致。
/// 只存哈希，不把邮箱明文写进代码或公开目录；Windows 端 `Windows/src/owner.rs` 用同一个哈希，改这里要两处一起改。
public enum OwnerGate {
    static let ownerEmailSHA256: Set<String> = [
        "3b2e925f7315b8bf1ccdca0ffb81709f75a4224f33e5a126c1304a76d48d2b2c"
    ]

    public static func isOwner(email: String?) -> Bool {
        guard let normalized = email?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !normalized.isEmpty else { return false }
        let digest = SHA256.hash(data: Data(normalized.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return ownerEmailSHA256.contains(hex)
    }

    public static func isVisible(audience raw: String?, isOwner: Bool) -> Bool {
        ToolAudience(raw: raw).isVisible(isOwner: isOwner)
    }
}
