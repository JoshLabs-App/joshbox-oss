import Foundation

struct BucketKey: Hashable {
    let threadId: String
    let day: Int // 本地日 yyyymmdd
    let bot: String
    let model: String
}

struct FileCursor {
    var inode: UInt64
    var offset: UInt64
}

public enum UsageAttribution: Equatable, Sendable {
    case group(String)
    case system
    case privateChat
}

/// 只读增量用量库：按 (inode, 偏移) 追读月度 jsonl，按三级线程归属聚合。线程安全。
public final class UsageStore: @unchecked Sendable {
    public static let maxParentDepth = 8
    public static let systemName = "系统后台（记忆/技能维护）"
    public static let privateName = "私聊与独立会话（1:1）"

    private static let dateLock = NSLock()
    private static let fractionalISOFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let plainISOFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    public let dataDir: URL
    private let calendar: Calendar
    private let now: () -> Date
    private let lock = NSLock()

    private var cursors: [String: FileCursor] = [:]
    private var buckets: [String: [BucketKey: Totals]] = [:] // 文件名 -> 桶
    private var crossParentByFile: [String: [String: String]] = [:]
    private var crossParent: [String: String] = [:]
    private var groups: [GroupEntry] = []
    private var groupsStamp: (UInt64, Int64, Int64)?

    public init(dataDir: URL, calendar: Calendar = .current, now: @escaping () -> Date = Date.init) {
        self.dataDir = dataDir
        self.calendar = calendar
        self.now = now
    }

    /// 优先 OMB_DATA_DIR（展开 ~），否则 ~/.openmausbot。
    public static func resolveRoot(
        env: [String: String] = ProcessInfo.processInfo.environment,
        home: String = NSHomeDirectory()
    ) -> URL {
        if let raw = env["OMB_DATA_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            let expanded: String
            if raw == "~" {
                expanded = home
            } else if raw.hasPrefix("~/") {
                expanded = (home as NSString).appendingPathComponent(String(raw.dropFirst(2)))
            } else {
                expanded = (raw as NSString).expandingTildeInPath
            }
            return URL(fileURLWithPath: expanded)
        }
        return URL(fileURLWithPath: home).appendingPathComponent(".openmausbot")
    }

    // MARK: - 时间解析（兼容 .060Z 毫秒小数与无小数格式）

    public static func parseDate(_ s: String) -> Date? {
        dateLock.lock()
        defer { dateLock.unlock() }
        if let d = fractionalISOFormatter.date(from: s) { return d }
        return plainISOFormatter.date(from: s)
    }

    public func currentDayKey() -> Int {
        dayKey(now())
    }

    private func dayKey(_ d: Date) -> Int {
        let c = calendar.dateComponents([.year, .month, .day], from: d)
        return (c.year ?? 0) * 10_000 + (c.month ?? 0) * 100 + (c.day ?? 0)
    }

    // MARK: - 增量读取

    /// 追平 groups.json 与所有月度 YYYY-MM.jsonl（跳过 usage/spans/ 等子目录），返回是否有变化。
    @discardableResult
    public func catchUp() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        var changed = loadGroups()
        let usageDir = dataDir.appendingPathComponent("usage")
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: usageDir.path)) ?? [])
            .filter { $0.range(of: #"^\d{4}-\d{2}\.jsonl$"#, options: .regularExpression) != nil }
            .sorted()

        var needRebuildCrossParent = false
        for gone in Set(cursors.keys).subtracting(names) {
            cursors[gone] = nil
            buckets[gone] = nil
            crossParentByFile[gone] = nil
            needRebuildCrossParent = true
            changed = true
        }
        for name in names {
            let fullPath = usageDir.appendingPathComponent(name).path
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: fullPath, isDirectory: &isDir), !isDir.boolValue else {
                continue
            }
            let (fileChanged, resetFile) = ingest(name, path: fullPath)
            if fileChanged { changed = true }
            if resetFile { needRebuildCrossParent = true }
        }
        if needRebuildCrossParent {
            rebuildCrossParent()
        }
        return changed
    }

    internal func cursorOffset(for fileName: String) -> UInt64? {
        lock.lock()
        defer { lock.unlock() }
        return cursors[fileName]?.offset
    }

    private func loadGroups() -> Bool {
        let path = dataDir.appendingPathComponent("groups.json").path
        var st = stat()
        guard stat(path, &st) == 0 else {
            let had = !groups.isEmpty
            groups = []
            groupsStamp = nil
            return had
        }
        let mtimeNs = Int64(st.st_mtimespec.tv_sec) &* 1_000_000_000 &+ Int64(st.st_mtimespec.tv_nsec)
        let stamp = (UInt64(st.st_ino), Int64(st.st_size), mtimeNs)
        if let old = groupsStamp, old == stamp { return false }
        guard let data = FileManager.default.contents(atPath: path),
              let list = try? JSONDecoder().decode([GroupEntry].self, from: data) else {
            return false
        }
        groupsStamp = stamp
        groups = list
        return true
    }

    private func ingest(_ name: String, path: String) -> (changed: Bool, reset: Bool) {
        var st = stat()
        guard stat(path, &st) == 0 else { return (false, false) }
        let inode = UInt64(st.st_ino)
        let size = UInt64(st.st_size)
        var cur = cursors[name] ?? FileCursor(inode: inode, offset: 0)
        var changed = false
        var reset = false

        if cur.inode != inode || size < cur.offset {
            buckets[name] = nil
            crossParentByFile[name] = nil
            cur = FileCursor(inode: inode, offset: 0)
            changed = true
            reset = true
        }
        if size == cur.offset {
            cursors[name] = cur
            return (changed, reset)
        }
        guard let fh = FileHandle(forReadingAtPath: path) else { return (changed, reset) }
        defer { try? fh.close() }
        do {
            try fh.seek(toOffset: cur.offset)
        } catch {
            return (changed, reset)
        }
        guard let data = try? fh.readToEnd(), let lastNL = data.lastIndex(of: 0x0A) else {
            cursors[name] = cur
            return (changed, reset)
        }

        let complete = data[data.startIndex...lastNL]
        let decoder = JSONDecoder()
        var map = buckets[name] ?? [:]
        var fileParents = crossParentByFile[name] ?? [:]

        for line in complete.split(separator: 0x0A, omittingEmptySubsequences: true) {
            guard let row = try? decoder.decode(UsageRow.self, from: Data(line)) else { continue }
            apply(row, into: &map, fileParents: &fileParents)
        }

        buckets[name] = map
        crossParentByFile[name] = fileParents
        cur.offset += UInt64(complete.count)
        cursors[name] = cur
        return (true, reset)
    }

    private func rebuildCrossParent() {
        crossParent = [:]
        for name in crossParentByFile.keys.sorted() {
            if let map = crossParentByFile[name] {
                for (tid, parentTid) in map {
                    crossParent[tid] = parentTid
                }
            }
        }
    }

    private func apply(_ row: UsageRow, into map: inout [BucketKey: Totals], fileParents: inout [String: String]) {
        guard let tid = row.threadId, !tid.isEmpty,
              let at = row.at,
              let date = Self.parseDate(at) else { return }

        // Tier 2：仅当 parent.threadId 非空且 != threadId 时记录，绝不被自引用覆盖
        if let p = row.parent?.threadId, !p.isEmpty, p != tid {
            fileParents[tid] = p
            crossParent[tid] = p
        }

        let rawInput = max(0, row.input ?? 0)
        let cached = min(rawInput, max(0, row.cachedInput ?? 0))
        let output = max(0, row.output ?? 0)
        var t = Totals()

        if row.usageStatus == "unavailable" && rawInput == 0 && output == 0 && row.outcome?.status == "error" {
            t.failedAttempts = 1
        } else {
            t.newInput = rawInput - cached
            t.cachedRead = cached
            t.output = output
            t.turns = 1
            if let c = row.costUsd, c.isFinite, c > 0 {
                t.pricedTurns = 1
                t.costUsd = c
            } else {
                t.unpricedTurns = 1
            }
        }

        let key = BucketKey(
            threadId: tid,
            day: dayKey(date),
            bot: row.botName ?? "未知机器人",
            model: row.model ?? "未知模型"
        )
        map[key, default: Totals()].add(t)
    }

    // MARK: - 三级线程归属

    func attribution(of thread: String, direct: [String: String]) -> UsageAttribution {
        var current = thread
        var seen: Set<String> = []
        for _ in 0...Self.maxParentDepth {
            if let g = direct[current] { return .group(g) }
            guard let parent = crossParent[current], seen.insert(current).inserted else { break }
            current = parent
        }
        if thread.hasPrefix("memory-") || thread.hasPrefix("skill-") || thread.hasPrefix("setup-") {
            return .system
        }
        return .privateChat
    }

    public func attribution(of thread: String) -> UsageAttribution {
        lock.lock()
        defer { lock.unlock() }
        return attribution(of: thread, direct: directMap())
    }

    private func directMap() -> [String: String] {
        var m: [String: String] = [:]
        for g in groups {
            guard let id = g.id, !id.isEmpty else { continue }
            if let t = g.threadId, !t.isEmpty { m[t] = id }
            for task in g.tasks ?? [] {
                if let t = task.threadId, !t.isEmpty { m[t] = id }
            }
        }
        return m
    }

    // MARK: - 快照聚合

    public func snapshot(window: UsageWindow, sort: UsageSort = .tokens) -> UsageSnapshot {
        lock.lock()
        defer { lock.unlock() }
        let today = dayKey(now())
        let direct = directMap()
        var memo: [String: UsageAttribution] = [:]
        var byGroup: [String: [String: Totals]] = [:]
        var sys: [String: Totals] = [:]
        var priv: [String: Totals] = [:]

        for map in buckets.values {
            for (k, t) in map {
                switch window {
                case .today:
                    if k.day != today { continue }
                case .month:
                    if k.day / 100 != today / 100 { continue }
                case .all:
                    break
                }
                let attr: UsageAttribution
                if let cached = memo[k.threadId] {
                    attr = cached
                } else {
                    attr = attribution(of: k.threadId, direct: direct)
                    memo[k.threadId] = attr
                }
                let mk = k.bot + "\u{1}" + k.model
                switch attr {
                case .group(let id):
                    byGroup[id, default: [:]][mk, default: Totals()].add(t)
                case .system:
                    sys[mk, default: Totals()].add(t)
                case .privateChat:
                    priv[mk, default: Totals()].add(t)
                }
            }
        }

        func build(id: String, name: String, _ parts: [String: Totals]?) -> GroupUsage {
            var total = Totals()
            var models: [ModelUsage] = []
            for (k, t) in parts ?? [:] {
                total.add(t)
                let p = k.components(separatedBy: "\u{1}")
                models.append(ModelUsage(bot: p[0], model: p.count > 1 ? p[1] : "", totals: t))
            }
            models.sort {
                if $0.totals.totalTokens != $1.totals.totalTokens {
                    return $0.totals.totalTokens > $1.totals.totalTokens
                }
                return $0.id < $1.id
            }
            return GroupUsage(id: id, name: name, totals: total, models: models)
        }

        var list: [GroupUsage] = []
        var seen: Set<String> = []
        for g in groups {
            guard let id = g.id, !id.isEmpty, seen.insert(id).inserted else { continue }
            list.append(build(id: id, name: g.name ?? "未命名群聊", byGroup[id]))
        }

        list.sort { a, b in
            let az = a.totals.turns == 0
            let bz = b.totals.turns == 0
            if az != bz { return bz }
            let (x, y): (Double, Double) = sort == .tokens
                ? (Double(a.totals.totalTokens), Double(b.totals.totalTokens))
                : (a.totals.costUsd, b.totals.costUsd)
            if x != y { return x > y }
            if a.totals.totalTokens != b.totals.totalTokens {
                return a.totals.totalTokens > b.totals.totalTokens
            }
            return a.name < b.name
        }

        let system = build(id: "system", name: Self.systemName, sys)
        let privateChats = build(id: "private", name: Self.privateName, priv)
        var groupTotal = Totals()
        for g in list { groupTotal.add(g.totals) }
        var total = groupTotal
        total.add(system.totals)
        total.add(privateChats.totals)

        return UsageSnapshot(
            window: window,
            groups: list,
            system: system,
            privateChats: privateChats,
            groupTotal: groupTotal,
            total: total
        )
    }
}
