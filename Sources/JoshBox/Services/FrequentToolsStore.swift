import Foundation

@MainActor
final class FrequentToolsStore: ObservableObject {
    struct UsageRecord: Codable, Hashable {
        var count: Int
        var lastUsedAt: Date
        var hidden: Bool?
    }

    @Published private(set) var usage: [String: UsageRecord] = [:]

    let usageURL: URL
    private var lastRecorded: (toolID: String, time: Date)?

    init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("JoshBox", isDirectory: true)
        self.usageURL = dir.appendingPathComponent("tool_usage.json")
        load()
    }

    init(usageURL: URL) {
        self.usageURL = usageURL
        load()
    }

    var hasAnyRecords: Bool {
        !usage.isEmpty
    }

    func count(for toolID: String) -> Int {
        usage[toolID]?.count ?? 0
    }

    func recordUsage(toolID: String) {
        let now = Date()
        if let last = lastRecorded, last.toolID == toolID, now.timeIntervalSince(last.time) < 1.5 {
            return
        }
        lastRecorded = (toolID, now)
        var rec = usage[toolID] ?? UsageRecord(count: 0, lastUsedAt: now, hidden: false)
        rec.count += 1
        rec.lastUsedAt = now
        rec.hidden = false
        usage[toolID] = rec
        save()
    }

    func removeFromFrequent(toolID: String) {
        usage[toolID] = UsageRecord(count: 0, lastUsedAt: Date(), hidden: true)
        save()
    }

    func clearTool(toolID: String) {
        if usage.removeValue(forKey: toolID) != nil {
            save()
        }
    }

    func resetAll() {
        usage.removeAll()
        try? FileManager.default.removeItem(at: usageURL)
    }

    /// 按用户实际调用频率自动降序排列（同次数按最近调用时间降序），已安装但尚未点击的工具作为初始兜底追加在末尾
    func sortedFrequentTools(allTools: [CatalogTool], installed: [String: InstalledToolRecord]) -> [CatalogTool] {
        let byID = InputGuards.indexKeepingFirst(allTools, source: "常用工具排序") { $0.id }

        let usedTools: [CatalogTool] = usage
            .compactMap { (id, rec) -> (CatalogTool, UsageRecord)? in
                guard rec.count > 0, rec.hidden != true, let tool = byID[id] else { return nil }
                return (tool, rec)
            }
            .sorted { lhs, rhs in
                if lhs.1.count != rhs.1.count {
                    return lhs.1.count > rhs.1.count
                }
                if lhs.1.lastUsedAt != rhs.1.lastUsedAt {
                    return lhs.1.lastUsedAt > rhs.1.lastUsedAt
                }
                return lhs.0.name < rhs.0.name
            }
            .map { $0.0 }

        let usedIDs = Set(usedTools.map(\.id))

        let fallbackInstalled: [CatalogTool] = installed.values
            .filter { record in
                !usedIDs.contains(record.id) && usage[record.id]?.hidden != true
            }
            .sorted { $0.installedAt > $1.installedAt }
            .compactMap { byID[$0.id] }

        let combined = usedTools + fallbackInstalled
        if !combined.isEmpty {
            return combined
        }

        // 首次安装尚未点击任何工具时，默认展示核心内置工具作为初始常用项
        let seedIDs: Set<String> = ["keep-awake", "build-cleaner", "disk-cleaner"]
        return allTools.filter { tool in
            seedIDs.contains(tool.id) && usage[tool.id]?.hidden != true
        }
    }

    private func load() {
        guard let data = try? Data(contentsOf: usageURL),
              let decoded = try? JSONDecoder().decode([String: UsageRecord].self, from: data) else {
            return
        }
        self.usage = decoded
    }

    private func save() {
        let dir = usageURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(usage) {
            try? data.write(to: usageURL, options: .atomic)
        }
    }
}
