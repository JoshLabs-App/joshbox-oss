import Foundation
import XCTest
@testable import OMBUsageMonitorCore

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var _value = 0

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return _value
    }

    @discardableResult
    func increment() -> Int {
        lock.lock()
        defer { lock.unlock() }
        _value += 1
        return _value
    }
}

final class OMBUsageMonitorCoreTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("omb-usage-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    // MARK: - Helpers

    private func writeFile(_ relPath: String, content: String, atomic: Bool = true) throws {
        let url = tempDir.appendingPathComponent(relPath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = Data(content.utf8)
        if atomic {
            try data.write(to: url, options: .atomic)
        } else {
            try data.write(to: url)
        }
    }

    private func writeJSONL(_ relPath: String, lines: [String], atomic: Bool = true) throws {
        let body = lines.joined(separator: "\n") + "\n"
        try writeFile(relPath, content: body, atomic: atomic)
    }

    private func appendFile(_ relPath: String, content: String) throws {
        let url = tempDir.appendingPathComponent(relPath)
        let fh = try FileHandle(forWritingTo: url)
        defer { try? fh.close() }
        try fh.seekToEnd()
        try fh.write(contentsOf: Data(content.utf8))
    }

    private func torontoCalendar() -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/Toronto")!
        return cal
    }

    // MARK: - 1. 根目录解析与毫秒 ISO8601

    func testRootResolutionAndISO8601Parsing() {
        let defaultRoot = UsageStore.resolveRoot(env: [:], home: "/Users/tester")
        XCTAssertEqual(defaultRoot.path, "/Users/tester/.openmausbot")

        let tildeRoot = UsageStore.resolveRoot(env: ["OMB_DATA_DIR": "~/custom-omb"], home: "/Users/tester")
        XCTAssertEqual(tildeRoot.path, "/Users/tester/custom-omb")

        let absRoot = UsageStore.resolveRoot(env: ["OMB_DATA_DIR": "/tmp/omb-data"], home: "/Users/tester")
        XCTAssertEqual(absRoot.path, "/tmp/omb-data")

        let withFrac = UsageStore.parseDate("2026-11-23T05:09:19.060Z")
        XCTAssertNotNil(withFrac)
        let withoutFrac = UsageStore.parseDate("2026-11-23T05:09:19Z")
        XCTAssertNotNil(withoutFrac)
        if let d1 = withFrac, let d2 = withoutFrac {
            XCTAssertEqual(d1.timeIntervalSince(d2), 0.060, accuracy: 0.002)
        }
        XCTAssertNil(UsageStore.parseDate("not-a-date"))
    }

    // MARK: - 2. 三级归属、自引用保护、防环与 groups.json 热重映射

    func testThreeTierAttributionAndHotRemap() throws {
        try writeFile("groups.json", content: """
        [
          {
            "id": "g-joshbox",
            "name": "JOSHBOX",
            "threadId": "t-main",
            "tasks": [{"threadId": "t-task-1"}]
          }
        ]
        """)

        var lines: [String] = [
            #"{"threadId":"t-main","botName":"MausBot","model":"gpt-6","input":100,"cachedInput":0,"output":20,"costUsd":0.02,"at":"2026-11-22T15:00:00.123Z"}"#,
            #"{"threadId":"t-child","parent":{"threadId":"t-task-1"},"botName":"JoshBox开发","model":"gemini-4-neon","input":200,"cachedInput":50,"output":40,"costUsd":null,"at":"2026-11-22T15:01:00.000Z"}"#,
            #"{"threadId":"t-child","parent":{"threadId":"t-child"},"botName":"JoshBox开发","model":"gemini-4-neon","input":100,"cachedInput":0,"output":10,"costUsd":null,"at":"2026-11-22T15:02:00.000Z"}"#,
            #"{"threadId":"t-loop-a","parent":{"threadId":"t-loop-b"},"botName":"BotA","model":"m","input":10,"output":5,"at":"2026-11-22T15:03:00.000Z"}"#,
            #"{"threadId":"t-loop-b","parent":{"threadId":"t-loop-a"},"botName":"BotB","model":"m","input":10,"output":5,"at":"2026-11-22T15:04:00.000Z"}"#,
            #"{"threadId":"memory-abc","botName":"MausBot","model":"m","input":30,"output":10,"at":"2026-11-22T15:05:00.000Z"}"#,
            #"{"threadId":"skill-xyz","botName":"MausBot","model":"m","input":20,"output":5,"at":"2026-11-22T15:06:00.000Z"}"#,
            #"{"threadId":"setup-123","botName":"MausBot","model":"m","input":10,"output":5,"at":"2026-11-22T15:07:00.000Z"}"#,
            #"{"threadId":"t-dm-later-group","botName":"MausBot","model":"m","input":500,"output":100,"at":"2026-11-22T15:08:00.000Z"}"#
        ]
        var prev = "t-main"
        for i in 1...9 {
            let tid = "t-d\(i)"
            lines.append(#"{"threadId":"\#(tid)","parent":{"threadId":"\#(prev)"},"botName":"Bot","model":"m","input":1,"output":0,"at":"2026-11-22T15:10:0\#(i).000Z"}"#)
            prev = tid
        }
        try writeJSONL("usage/2026-11.jsonl", lines: lines)

        let now = UsageStore.parseDate("2026-11-22T16:00:00Z")!
        let store = UsageStore(dataDir: tempDir, calendar: torontoCalendar(), now: { now })
        XCTAssertTrue(store.catchUp())

        XCTAssertEqual(store.attribution(of: "t-main"), .group("g-joshbox"))
        XCTAssertEqual(store.attribution(of: "t-task-1"), .group("g-joshbox"))
        XCTAssertEqual(store.attribution(of: "t-child"), .group("g-joshbox"))
        XCTAssertEqual(store.attribution(of: "t-d8"), .group("g-joshbox"))
        XCTAssertEqual(store.attribution(of: "t-d9"), .privateChat)
        XCTAssertEqual(store.attribution(of: "t-loop-a"), .privateChat)
        XCTAssertEqual(store.attribution(of: "memory-abc"), .system)
        XCTAssertEqual(store.attribution(of: "skill-xyz"), .system)
        XCTAssertEqual(store.attribution(of: "setup-123"), .system)
        XCTAssertEqual(store.attribution(of: "t-dm-later-group"), .privateChat)

        let snap1 = store.snapshot(window: .today)
        XCTAssertEqual(snap1.system.totals.turns, 3)
        XCTAssertEqual(snap1.privateChats.totals.turns, 4)

        // 原子更新 groups.json：改群名并把 t-dm-later-group 绑定为新任务线程（不重读 JSONL）
        let cursorBefore = store.cursorOffset(for: "2026-11.jsonl")
        try writeFile("groups.json", content: """
        [
          {
            "id": "g-joshbox",
            "name": "JOSHBOX-改名",
            "threadId": "t-main",
            "tasks": [{"threadId": "t-task-1"}, {"threadId": "t-dm-later-group"}]
          }
        ]
        """, atomic: true)

        XCTAssertTrue(store.catchUp())
        XCTAssertEqual(store.cursorOffset(for: "2026-11.jsonl"), cursorBefore)
        XCTAssertEqual(store.attribution(of: "t-dm-later-group"), .group("g-joshbox"))
        let snap2 = store.snapshot(window: .today)
        XCTAssertEqual(snap2.groups.first?.name, "JOSHBOX-改名")
        XCTAssertEqual(snap2.privateChats.totals.turns, 3)
    }

    // MARK: - 3. 跨时区日界、跨月扫描与跳过 usage/spans

    func testCrossTimezoneDayBoundaryAndCrossMonthScan() throws {
        try writeFile("groups.json", content: #"[{"id":"g1","name":"测试群","threadId":"t1"}]"#)

        // 多伦多本地时间 2026-11-30 22:00 EST == 2026-12-01T03:00:00Z
        // 1) 落在 2026-12.jsonl 中：2026-12-01T00:40:45.617Z -> 本地 2026-11-30 19:40 EST（应计入今日 & 本月）
        try writeJSONL("usage/2026-12.jsonl", lines: [
            #"{"threadId":"t1","botName":"B1","model":"m1","input":1000,"cachedInput":200,"output":100,"costUsd":0.10,"at":"2026-12-01T00:40:45.617Z"}"#
        ])
        // 2) 落在 2026-11.jsonl 中：2026-11-30T04:59:59.000Z -> 本地 2026-11-29 23:59 EST（不计入今日，计入本月）
        try writeJSONL("usage/2026-11.jsonl", lines: [
            #"{"threadId":"t1","botName":"B1","model":"m1","input":500,"cachedInput":0,"output":50,"costUsd":0.05,"at":"2026-11-30T04:59:59.000Z"}"#
        ])
        // 3) 落在 2026-10.jsonl 中：仅计入全部
        try writeJSONL("usage/2026-10.jsonl", lines: [
            #"{"threadId":"t1","botName":"B1","model":"m1","input":300,"cachedInput":0,"output":30,"costUsd":0.03,"at":"2026-10-15T12:00:00.000Z"}"#
        ])
        // 4) usage/spans/ 下的文件与非月度文件必须被跳过
        try writeJSONL("usage/spans/2026-11.jsonl", lines: [
            #"{"threadId":"t1","botName":"BAD","model":"m1","input":999999,"output":999999,"costUsd":99.0,"at":"2026-12-01T00:40:45.617Z"}"#
        ])
        try writeJSONL("usage/debug.jsonl", lines: [
            #"{"threadId":"t1","botName":"BAD","model":"m1","input":888888,"output":888888,"costUsd":88.0,"at":"2026-12-01T00:40:45.617Z"}"#
        ])

        let now = UsageStore.parseDate("2026-12-01T03:00:00Z")!
        let store = UsageStore(dataDir: tempDir, calendar: torontoCalendar(), now: { now })
        store.catchUp()

        let todaySnap = store.snapshot(window: .today)
        XCTAssertEqual(todaySnap.groups.first?.totals.turns, 1)
        XCTAssertEqual(todaySnap.groups.first?.totals.newInput, 800)
        XCTAssertEqual(todaySnap.groups.first?.totals.cachedRead, 200)
        XCTAssertEqual(todaySnap.groups.first?.totals.output, 100)
        XCTAssertEqual(todaySnap.groups.first?.totals.realTokens, 900)
        XCTAssertEqual(todaySnap.groups.first?.totals.totalTokens, 1100)

        let monthSnap = store.snapshot(window: .month)
        XCTAssertEqual(monthSnap.groups.first?.totals.turns, 2)
        XCTAssertEqual(monthSnap.groups.first?.totals.totalTokens, 1650)

        let allSnap = store.snapshot(window: .all)
        XCTAssertEqual(allSnap.groups.first?.totals.turns, 3)
        XCTAssertEqual(allSnap.groups.first?.totals.totalTokens, 1980)
    }

    // MARK: - 4. Token 拆分、0 Token 报错隔离、订阅徽标与排序

    func testTokensErrorFilterBadgesAndSorting() throws {
        try writeFile("groups.json", content: """
        [
          {"id":"g-sub","name":"纯订阅高耗群","threadId":"t-sub"},
          {"id":"g-mix","name":"混合计费群","threadId":"t-mix"},
          {"id":"g-tiny","name":"微量计费群","threadId":"t-tiny"},
          {"id":"g-zero","name":"零消耗群","threadId":"t-zero"}
        ]
        """)

        try writeJSONL("usage/2026-11.jsonl", lines: [
            #"{"threadId":"t-sub","botName":"Dev","model":"gemini-4-neon","input":100000,"cachedInput":92500,"output":2500,"costUsd":null,"at":"2026-11-22T15:00:00.000Z"}"#,
            #"{"threadId":"t-sub","botName":"Dev","model":"gpt-6.1-sol","input":0,"output":0,"costUsd":0,"usageStatus":"unavailable","outcome":{"status":"error"},"at":"2026-11-22T15:01:00.000Z"}"#,
            #"{"threadId":"t-mix","botName":"Arch","model":"gpt-6-astra","input":20000,"cachedInput":10000,"output":1000,"costUsd":1.42,"at":"2026-11-22T15:02:00.000Z"}"#,
            #"{"threadId":"t-mix","botName":"Dev","model":"gemini-4-neon","input":30000,"cachedInput":25000,"output":500,"costUsd":0,"at":"2026-11-22T15:03:00.000Z"}"#,
            #"{"threadId":"t-tiny","botName":"Bot","model":"gpt-mini","input":500,"cachedInput":600,"output":100,"costUsd":0.004,"at":"2026-11-22T15:04:00.000Z"}"#
        ])

        let now = UsageStore.parseDate("2026-11-22T16:00:00Z")!
        let store = UsageStore(dataDir: tempDir, calendar: torontoCalendar(), now: { now })
        store.catchUp()

        // 默认按 totalTokens 降序
        let byTokens = store.snapshot(window: .today, sort: .tokens)
        XCTAssertEqual(byTokens.groups.map(\.id), ["g-sub", "g-mix", "g-tiny", "g-zero"])

        let sub = byTokens.groups[0]
        XCTAssertEqual(sub.totals.turns, 1)
        XCTAssertEqual(sub.totals.failedAttempts, 1)
        XCTAssertEqual(sub.totals.newInput, 7500)
        XCTAssertEqual(sub.totals.cachedRead, 92500)
        XCTAssertEqual(sub.totals.realTokens, 10000)
        XCTAssertEqual(sub.totals.totalTokens, 102500)
        XCTAssertEqual(sub.badge, .subscription)
        XCTAssertEqual(sub.badge.text, "订阅额度")

        let mix = byTokens.groups[1]
        XCTAssertEqual(mix.badge, .mixed(1.42, unpricedTurns: 1))
        XCTAssertEqual(mix.badge.text, "$1.42 + 订阅")
        XCTAssertEqual(mix.badge.note, "含 1 轮订阅免计价模型")

        let tiny = byTokens.groups[2]
        XCTAssertEqual(tiny.totals.newInput, 0)
        XCTAssertEqual(tiny.totals.cachedRead, 500)
        XCTAssertEqual(tiny.badge.text, "< $0.01")

        let zero = byTokens.groups[3]
        XCTAssertEqual(zero.totals.turns, 0)
        XCTAssertEqual(zero.badge, .none)
        XCTAssertEqual(UsageFormat.summary(zero.totals), "0 Token · 0 轮 · —")

        // 切换按费用降序：混合($1.42) > 微量($0.004) > 纯订阅($0 但有消耗) > 零消耗
        let byCost = store.snapshot(window: .today, sort: .cost)
        XCTAssertEqual(byCost.groups.map(\.id), ["g-mix", "g-tiny", "g-sub", "g-zero"])
    }

    // MARK: - 5. inode 轮转、末尾 \n 半行截断与损坏行容错

    func testIncrementalCursorPartialLineCorruptLineAndInodeReset() throws {
        try writeFile("groups.json", content: #"[{"id":"g1","name":"增量群","threadId":"t1"}]"#)

        let line1 = #"{"threadId":"t1","botName":"B","model":"m","input":100,"output":20,"costUsd":0.10,"at":"2026-11-22T15:00:00.000Z"}"# + "\n"
        let halfLine2 = #"{"threadId":"t1","botName":"B","model":"m","input":200,"#
        try writeFile("usage/2026-11.jsonl", content: line1 + halfLine2, atomic: false)

        let now = UsageStore.parseDate("2026-11-22T16:00:00Z")!
        let store = UsageStore(dataDir: tempDir, calendar: torontoCalendar(), now: { now })
        XCTAssertTrue(store.catchUp())

        XCTAssertEqual(store.cursorOffset(for: "2026-11.jsonl"), UInt64(Data(line1.utf8).count))
        XCTAssertEqual(store.snapshot(window: .today).groups.first?.totals.turns, 1)
        XCTAssertEqual(store.snapshot(window: .today).groups.first?.totals.newInput, 100)

        XCTAssertFalse(store.catchUp())
        XCTAssertEqual(store.snapshot(window: .today).groups.first?.totals.turns, 1)

        let restLine2 = #""output":30,"costUsd":0.20,"at":"2026-11-22T15:01:00.000Z"}"# + "\n"
        let corrupt = "{broken json line\n"
        let line3 = #"{"threadId":"t1","botName":"B","model":"m","input":300,"output":40,"costUsd":0.30,"at":"2026-11-22T15:02:00.000Z"}"# + "\n"
        try appendFile("usage/2026-11.jsonl", content: restLine2 + corrupt + line3)

        XCTAssertTrue(store.catchUp())
        let afterAppend = store.snapshot(window: .today).groups.first!.totals
        XCTAssertEqual(afterAppend.turns, 3)
        XCTAssertEqual(afterAppend.newInput, 600)
        XCTAssertEqual(afterAppend.output, 90)
        XCTAssertEqual(afterAppend.costUsd, 0.60, accuracy: 0.0001)

        // 原子替换为新 inode 且更短的文件 -> 自动重置桶与偏移
        let replaced = #"{"threadId":"t1","botName":"B","model":"m","input":50,"output":5,"costUsd":0.05,"at":"2026-11-22T15:05:00.000Z"}"# + "\n"
        try writeFile("usage/2026-11.jsonl", content: replaced, atomic: true)

        XCTAssertTrue(store.catchUp())
        let afterReplace = store.snapshot(window: .today).groups.first!.totals
        XCTAssertEqual(afterReplace.turns, 1)
        XCTAssertEqual(afterReplace.newInput, 50)
        XCTAssertEqual(afterReplace.output, 5)
    }

    // MARK: - 6. UsageService 惰性门控与空目录容错

    func testUsageServiceLazyGatingAndMissingFilesTolerance() throws {
        let now = UsageStore.parseDate("2026-11-22T16:00:00Z")!
        let store = UsageStore(dataDir: tempDir, calendar: torontoCalendar(), now: { now })

        XCTAssertFalse(store.catchUp())
        XCTAssertEqual(store.snapshot(window: .today).total.turns, 0)

        let service = UsageService(store: store, debounce: 0.05)
        let notified = expectation(description: "catchUp on popover open")
        let counter = LockedCounter()
        service.onChange = {
            if counter.increment() == 2 {
                notified.fulfill()
            }
        }

        // 初次追平（counter == 1）
        service.catchUpNow(forceNotify: true)
        XCTAssertEqual(counter.value, 1)
        XCTAssertFalse(service.needsCatchUp)

        // Popover 关闭且为仅图标模式：写入新日志并触发事件，仅标记 needsCatchUp，不立即读盘
        try writeFile("groups.json", content: #"[{"id":"g1","name":"惰性群","threadId":"t1"}]"#)
        try writeJSONL("usage/2026-11.jsonl", lines: [
            #"{"threadId":"t1","botName":"B","model":"m","input":123,"output":7,"at":"2026-11-22T15:00:00.000Z"}"#
        ])
        service.handleEvent()
        XCTAssertTrue(service.needsCatchUp)
        XCTAssertEqual(counter.value, 1)
        XCTAssertEqual(store.snapshot(window: .today).total.turns, 0)

        // 打开 Popover -> 立即触发补读并通知
        service.popoverChanged(open: true)
        wait(for: [notified], timeout: 2.0)
        XCTAssertFalse(service.needsCatchUp)
        XCTAssertEqual(store.snapshot(window: .today).groups.first?.totals.turns, 1)
        service.stop()
    }
}
