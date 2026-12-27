import Foundation

public enum UsageWindow: String, CaseIterable, Sendable, Identifiable {
    case today, month, all

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .today: return "今日"
        case .month: return "本月"
        case .all: return "全部"
        }
    }
}

public enum UsageSort: String, CaseIterable, Sendable, Identifiable {
    case tokens, cost

    public var id: String { rawValue }

    public var title: String {
        self == .tokens ? "按用量" : "按费用"
    }
}

/// 单个聚合桶的累计量（同一线程 + 本地日 + 机器人 + 模型）。
public struct Totals: Equatable, Sendable {
    public var newInput = 0
    public var cachedRead = 0
    public var output = 0
    public var turns = 0
    public var failedAttempts = 0
    public var pricedTurns = 0
    public var unpricedTurns = 0
    public var costUsd = 0.0

    public init(
        newInput: Int = 0,
        cachedRead: Int = 0,
        output: Int = 0,
        turns: Int = 0,
        failedAttempts: Int = 0,
        pricedTurns: Int = 0,
        unpricedTurns: Int = 0,
        costUsd: Double = 0.0
    ) {
        self.newInput = newInput
        self.cachedRead = cachedRead
        self.output = output
        self.turns = turns
        self.failedAttempts = failedAttempts
        self.pricedTurns = pricedTurns
        self.unpricedTurns = unpricedTurns
        self.costUsd = costUsd
    }

    public var realTokens: Int { newInput + output }
    public var totalTokens: Int { newInput + cachedRead + output }

    public mutating func add(_ o: Totals) {
        newInput += o.newInput
        cachedRead += o.cachedRead
        output += o.output
        turns += o.turns
        failedAttempts += o.failedAttempts
        pricedTurns += o.pricedTurns
        unpricedTurns += o.unpricedTurns
        costUsd += o.costUsd
    }
}

public enum CostBadge: Equatable, Sendable {
    case none
    case subscription
    case priced(Double)
    case mixed(Double, unpricedTurns: Int)

    public init(_ t: Totals) {
        if t.turns == 0 {
            self = .none
        } else if t.pricedTurns > 0 && t.unpricedTurns > 0 {
            self = .mixed(t.costUsd, unpricedTurns: t.unpricedTurns)
        } else if t.pricedTurns > 0 {
            self = .priced(t.costUsd)
        } else {
            self = .subscription
        }
    }

    public var text: String {
        switch self {
        case .none: return "—"
        case .subscription: return "订阅额度"
        case .priced(let c): return UsageFormat.dollars(c)
        case .mixed(let c, _): return UsageFormat.dollars(c) + " + 订阅"
        }
    }

    public var note: String? {
        if case .mixed(_, let n) = self {
            return "含 \(n) 轮订阅免计价模型"
        }
        return nil
    }
}

public enum UsageFormat {
    public static func dollars(_ v: Double) -> String {
        if v > 0 && v < 0.01 { return "< $0.01" }
        return String(format: "$%.2f", v)
    }

    public static func compact(_ n: Int) -> String {
        let clamped = max(0, n)
        let d = Double(clamped)
        switch clamped {
        case ..<1_000: return "\(clamped)"
        case ..<1_000_000: return String(format: "%.1fK", d / 1_000)
        case ..<1_000_000_000: return String(format: "%.1fM", d / 1_000_000)
        default: return String(format: "%.1fB", d / 1_000_000_000)
        }
    }

    /// 群聊行副文案：拆开实耗与总用量防缓存虚高；零消耗显 "0 Token · 0 轮 · —"。
    public static func summary(_ t: Totals) -> String {
        if t.turns == 0 { return "0 Token · 0 轮 · —" }
        if t.cachedRead > 0 {
            return "实耗 \(compact(t.realTokens)) / 总 \(compact(t.totalTokens)) · \(t.turns) 轮"
        }
        return "实耗 \(compact(t.realTokens)) · \(t.turns) 轮"
    }

    /// 菜单栏「图标 + 今日简报」短文本。
    public static func brief(_ t: Totals) -> String {
        if t.turns == 0 { return "0" }
        let tok = compact(t.realTokens)
        if t.pricedTurns > 0 && t.unpricedTurns == 0 {
            return "\(tok) \(dollars(t.costUsd))"
        }
        if t.pricedTurns > 0 {
            return "\(tok) \(dollars(t.costUsd))+"
        }
        return tok
    }
}

public struct ModelUsage: Equatable, Sendable, Identifiable {
    public var id: String { bot + "|" + model }
    public let bot: String
    public let model: String
    public var totals: Totals

    public var badge: CostBadge { CostBadge(totals) }

    public init(bot: String, model: String, totals: Totals) {
        self.bot = bot
        self.model = model
        self.totals = totals
    }
}

public struct GroupUsage: Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public var totals: Totals
    public var models: [ModelUsage]

    public var badge: CostBadge { CostBadge(totals) }

    public init(id: String, name: String, totals: Totals, models: [ModelUsage]) {
        self.id = id
        self.name = name
        self.totals = totals
        self.models = models
    }
}

public struct UsageSnapshot: Equatable, Sendable {
    public var window: UsageWindow
    public var groups: [GroupUsage]
    public var system: GroupUsage
    public var privateChats: GroupUsage
    public var groupTotal: Totals
    public var total: Totals

    public init(
        window: UsageWindow,
        groups: [GroupUsage],
        system: GroupUsage,
        privateChats: GroupUsage,
        groupTotal: Totals,
        total: Totals
    ) {
        self.window = window
        self.groups = groups
        self.system = system
        self.privateChats = privateChats
        self.groupTotal = groupTotal
        self.total = total
    }
}

// MARK: - 磁盘 JSON 形状（纯只读，仅解码需要的字段，绝不触碰 config.json）

struct GroupEntry: Decodable {
    let id: String?
    let name: String?
    let threadId: String?
    let tasks: [TaskEntry]?

    struct TaskEntry: Decodable {
        let threadId: String?
    }
}

struct UsageRow: Decodable {
    let botName: String?
    let threadId: String?
    let model: String?
    let input: Int?
    let output: Int?
    let cachedInput: Int?
    let costUsd: Double?
    let usageStatus: String?
    let at: String?
    let parent: Parent?
    let outcome: Outcome?

    struct Parent: Decodable {
        let threadId: String?
    }

    struct Outcome: Decodable {
        let status: String?
    }
}
