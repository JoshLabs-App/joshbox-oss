import Foundation

// MARK: - Fault-Tolerant Decoding & SemVer

/// 单条记录损坏自动隔离跳过，绝不连坐整份目录或软件列表
struct LossyDecodableArray<Element: Decodable>: Decodable {
    let elements: [Element]

    private struct DummyDecodable: Decodable {}

    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var items: [Element] = []
        if let count = container.count {
            items.reserveCapacity(count)
        }
        while !container.isAtEnd {
            if let item = try? container.decode(Element.self) {
                items.append(item)
            } else {
                _ = try? container.decode(DummyDecodable.self)
            }
        }
        self.elements = items
    }
}

/// 严格语义化版本比对（例如 1.10.0 > 1.2.0），杜绝字符串不等误报更新或降级覆盖
struct SemVer: Comparable, Equatable {
    let components: [Int]

    init(_ raw: String) {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
            .split(separator: "-", maxSplits: 1).first.map(String.init) ?? raw
        let nums = cleaned.split(separator: ".").map { Int($0) ?? 0 }
        self.components = nums.isEmpty ? [0] : nums
    }

    static func < (lhs: SemVer, rhs: SemVer) -> Bool {
        let count = max(lhs.components.count, rhs.components.count)
        for i in 0..<count {
            let l = i < lhs.components.count ? lhs.components[i] : 0
            let r = i < rhs.components.count ? rhs.components[i] : 0
            if l != r { return l < r }
        }
        return false
    }
}

/// 崩溃安全的原子文件持久化（写同目录临时文件 -> fsync -> 原子替换）
enum AtomicFileStore {
    static func write(_ data: Data, to destination: URL) throws {
        let fm = FileManager.default
        let dir = destination.deletingLastPathComponent()
        if !fm.fileExists(atPath: dir.path) {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let tmpURL = dir.appendingPathComponent(".\(destination.lastPathComponent).tmp-\(UUID().uuidString)")
        fm.createFile(atPath: tmpURL.path, contents: nil)
        do {
            let handle = try FileHandle(forWritingTo: tmpURL)
            try handle.write(contentsOf: data)
            try handle.synchronize()
            try handle.close()
            if fm.fileExists(atPath: destination.path) {
                _ = try fm.replaceItemAt(destination, withItemAt: tmpURL)
            } else {
                try fm.moveItem(at: tmpURL, to: destination)
            }
        } catch {
            try? fm.removeItem(at: tmpURL)
            throw error
        }
    }

    static func writeJSON<T: Encodable>(_ value: T, to destination: URL, pretty: Bool = true) throws {
        let encoder = JSONEncoder()
        if pretty {
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        } else {
            encoder.outputFormatting = [.sortedKeys]
        }
        let data = try encoder.encode(value)
        try write(data, to: destination)
    }
}

// MARK: - Forward-Compatible Enums

enum ToolKind: Hashable, Codable {
    case command
    case web
    case app
    case unknown(String)

    var rawValue: String {
        switch self {
        case .command: return "command"
        case .web: return "web"
        case .app: return "app"
        case .unknown(let s): return s
        }
    }

    init(rawValue: String) {
        switch rawValue {
        case "command": self = .command
        case "web": self = .web
        case "app": self = .app
        default: self = .unknown(rawValue)
        }
    }

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self.init(rawValue: raw)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    var displayName: String {
        switch self {
        case .command: return "轻命令"
        case .web: return "轻面板"
        case .app: return "独立应用"
        case .unknown: return "扩展模块"
        }
    }
}

/// 新一代零摩擦运行原语：免安装瞬时指令 / 原生微工具 / 直达卡片 / 独立子应用
enum ToolRuntime: Hashable, Codable {
    case builtin
    case command
    case native
    case link
    case app
    case unknown(String)

    var rawValue: String {
        switch self {
        case .builtin: return "builtin"
        case .command: return "command"
        case .native: return "native"
        case .link: return "link"
        case .app: return "app"
        case .unknown(let s): return s
        }
    }

    init(rawValue: String) {
        switch rawValue {
        case "builtin": self = .builtin
        case "command": self = .command
        case "native": self = .native
        case "link", "web": self = .link
        case "app": self = .app
        default: self = .unknown(rawValue)
        }
    }

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self.init(rawValue: raw)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    var badgeLabel: String {
        switch self {
        case .builtin: return "免装即用"
        case .command: return "轻命令"
        case .native: return "原生微工具"
        case .link: return "官方直达"
        case .app: return "独立应用"
        case .unknown: return "需升级主壳"
        }
    }
}

enum ToolSourceTier: Hashable, Codable {
    case official
    case curated
    case custom
    case unknown(String)

    init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self)) ?? "official"
        switch raw {
        case "official": self = .official
        case "curated": self = .curated
        case "custom": self = .custom
        default: self = .unknown(raw)
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .official: try c.encode("official")
        case .curated: try c.encode("curated")
        case .custom: try c.encode("custom")
        case .unknown(let s): try c.encode(s)
        }
    }

    var badgeText: String {
        switch self {
        case .official: return "官方模块"
        case .curated: return "精选开源"
        case .custom: return "自定义源"
        case .unknown: return "扩展源"
        }
    }
}

// MARK: - Catalog & Tool Metadata

struct LatestHostInfo: Codable, Hashable {
    let version: String
    let macDownloadURL: String?
    let macAppZipURL: String?
    let macSha256: String?
    let winDownloadURL: String?
    let winSha256: String?
}

struct ToolActionLink: Codable, Hashable, Identifiable {
    let label: String
    let url: String
    let primary: Bool?

    var id: String { label + "|" + url }
}

struct ToolHighlight: Codable, Hashable, Identifiable {
    let title: String
    let detail: String

    var id: String { title }
}

struct CatalogDocument: Codable {
    let schemaVersion: Int
    let name: String
    let updatedAt: String
    let publicKey: String?
    let signature: String?
    let latestHost: LatestHostInfo?
    let tools: [CatalogTool]

    enum CodingKeys: String, CodingKey {
        case schemaVersion, name, updatedAt, publicKey, signature, latestHost, tools
    }

    init(
        schemaVersion: Int,
        name: String,
        updatedAt: String,
        publicKey: String? = nil,
        signature: String? = nil,
        latestHost: LatestHostInfo? = nil,
        tools: [CatalogTool]
    ) {
        self.schemaVersion = schemaVersion
        self.name = name
        self.updatedAt = updatedAt
        self.publicKey = publicKey
        self.signature = signature
        self.latestHost = latestHost
        self.tools = tools
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = (try? c.decode(Int.self, forKey: .schemaVersion)) ?? 1
        self.name = (try? c.decode(String.self, forKey: .name)) ?? "JoshBox 目录"
        self.updatedAt = (try? c.decode(String.self, forKey: .updatedAt)) ?? ""
        self.publicKey = try? c.decodeIfPresent(String.self, forKey: .publicKey)
        self.signature = try? c.decodeIfPresent(String.self, forKey: .signature)
        self.latestHost = try? c.decodeIfPresent(LatestHostInfo.self, forKey: .latestHost)
        self.tools = (try? c.decode(LossyDecodableArray<CatalogTool>.self, forKey: .tools).elements) ?? []
    }

    /// 与 Scripts/package_modules.sh 严格对齐的确定性签名原文（覆盖全部模块与主壳自更新哈希）
    var canonicalSigningPayload: Data {
        var lines = ["joshbox-catalog-v2|\(updatedAt)"]
        if let h = latestHost, (h.macSha256 != nil || h.winSha256 != nil) {
            lines.append("host|\(h.version)|\(h.macAppZipURL ?? "")|\(h.macSha256 ?? "")|\(h.winDownloadURL ?? "")|\(h.winSha256 ?? "")")
        }
        for t in tools.sorted(by: { $0.id < $1.id }) {
            let rt = t.runtime?.rawValue ?? t.kind.rawValue
            let hp = t.homepage ?? ""
            lines.append("\(t.id)|\(t.kind.rawValue)|\(rt)|\(t.version)|\(t.sizeBytes)|\(t.sha256)|\(t.downloadURL)|\(hp)")
        }
        return Data((lines.joined(separator: "\n") + "\n").utf8)
    }
}

struct CatalogTool: Codable, Identifiable, Hashable {
    let id: String
    let name: String
    let summary: String
    let description: String
    let category: String
    let kind: ToolKind
    let runtime: ToolRuntime?
    let icon: String
    let version: String
    let sizeBytes: Int64
    let downloadURL: String
    let sha256: String
    let source: ToolSourceTier
    let homepage: String?
    let minMacOS: String?
    let appBundleName: String?
    let eyebrow: String?
    let links: [ToolActionLink]?
    let highlights: [ToolHighlight]?
    /// 可见范围：public（缺省）/ owner（仅主人登录可见）/ retired，见 `JoshBoxAudience.ToolAudience`
    let audience: String?

    var effectiveRuntime: ToolRuntime {
        if let runtime { return runtime }
        switch kind {
        case .command: return .command
        case .web: return .link
        case .app: return .app
        case .unknown(let s): return .unknown(s)
        }
    }

    /// 是否免下载即点即用（内置命令、原生微工具、官方直达卡片）
    var isZeroInstall: Bool {
        switch effectiveRuntime {
        case .builtin, .native, .link:
            return true
        case .command, .app, .unknown:
            return false
        }
    }

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
    }
}

struct InstalledToolRecord: Codable, Identifiable, Hashable {
    let id: String
    let version: String
    let kind: ToolKind
    let installedAt: Date
    let installPath: String
    let appBundleName: String?
}

// MARK: - Module Runtime Manifest (tool.json)

struct ModuleManifest: Codable {
    let id: String
    let name: String
    let version: String
    let kind: ToolKind
    let summary: String?
    let statusCommand: CommandSpec?
    let fields: [ModuleField]?
    let actions: [ModuleAction]?
    let webEntry: String?
    let appBundleName: String?
}

struct CommandSpec: Codable {
    let script: String
    let args: [String]?
    let requiresAdmin: Bool?
}

enum ModuleFieldType: String, Codable {
    case directory
    case number
    case text
    case toggle
}

struct ModuleField: Codable, Identifiable {
    let id: String
    let label: String
    let type: ModuleFieldType
    let defaultValue: String?
    let help: String?
}

enum ModuleActionStyle: String, Codable {
    case primary
    case secondary
    case destructive
}

struct ModuleAction: Codable, Identifiable {
    let id: String
    let label: String
    let icon: String?
    let style: ModuleActionStyle?
    let script: String
    let args: [String]?
    let requiresAdmin: Bool?
    let confirmMessage: String?
    let refreshStatusAfter: Bool?
}

struct StatusResult: Codable {
    let active: Bool
    let title: String
    let detail: String?
}
