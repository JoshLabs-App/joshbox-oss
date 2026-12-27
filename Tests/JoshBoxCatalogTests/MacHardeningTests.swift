import Foundation
import XCTest
@testable import JoshBox

/// Mac 客户端加固（体检 M12 / M4 / M3）：重复 id 不崩、appBundleName 白名单、brew 包名白名单。
final class MacHardeningTests: XCTestCase {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    private func tmpDir() throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("joshbox-hardening-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: d) }
        return d
    }

    /// 以线上样本里的第一个工具为底板，改字段后解码成 CatalogTool。
    private func makeTool(id: String, appBundleName: Any?, kind: String = "app", runtime: String = "app") throws -> CatalogTool {
        let data = try Data(contentsOf: repoRoot.appendingPathComponent("Windows/test-data/catalog-sample.json"))
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var tool = try XCTUnwrap((root["tools"] as? [[String: Any]])?.first)
        tool["id"] = id
        tool["kind"] = kind
        tool["runtime"] = runtime
        tool["appBundleName"] = appBundleName ?? NSNull()
        return try JSONDecoder().decode(CatalogTool.self, from: JSONSerialization.data(withJSONObject: tool))
    }

    // MARK: - M12 重复 id 不崩

    func testInstalledIndexWithDuplicateIDsKeepsFirstAndDoesNotCrash() throws {
        let url = try tmpDir().appendingPathComponent("installed.json")
        let json = """
        [
          {"id":"dup","version":"1.0.0","kind":"app","installedAt":0,"installPath":"/first","appBundleName":null},
          {"id":"dup","version":"2.0.0","kind":"app","installedAt":0,"installPath":"/second","appBundleName":null},
          {"id":"other","version":"1.0.0","kind":"command","installedAt":0,"installPath":"/o","appBundleName":null}
        ]
        """
        try Data(json.utf8).write(to: url)
        let index = try XCTUnwrap(AppLifecycleManager.loadInstalledIndex(from: url))
        XCTAssertEqual(index.count, 2)
        XCTAssertEqual(index["dup"]?.installPath, "/first")
    }

    @MainActor
    func testFrequentToolsWithDuplicateCatalogIDsKeepsFirstAndDoesNotCrash() throws {
        let store = FrequentToolsStore(usageURL: try tmpDir().appendingPathComponent("usage.json"))
        let a = try makeTool(id: "dup", appBundleName: "A.app")
        let b = try makeTool(id: "dup", appBundleName: "B.app")
        store.recordUsage(toolID: "dup")
        let sorted = store.sortedFrequentTools(allTools: [a, b], installed: [:])
        XCTAssertEqual(sorted.count, 1)
        XCTAssertEqual(sorted.first?.appBundleName, "A.app")
    }

    // MARK: - M4 appBundleName 校验

    func testAppBundleNameAcceptsOrdinaryNames() {
        XCTAssertNil(InputGuards.appBundleNameProblem(nil), "没填不算违规")
        XCTAssertNil(InputGuards.appBundleNameProblem("PhotoPorterMac.app"))
        XCTAssertNil(InputGuards.appBundleNameProblem("JOSH本机资源负载.app"))
        XCTAssertNil(InputGuards.appBundleNameProblem("My App 2.app"))
    }

    func testAppBundleNameRejectsUnsafeNames() {
        let bad = ["", "../evil.app", "a/b.app", "/abs.app", "a\\b.app", "a..b.app", "..app", "Foo", "Foo.App", "Foo.app/", "Foo.app ", ".app.zip"]
        for name in bad {
            XCTAssertNotNil(InputGuards.appBundleNameProblem(name), "应拒绝：\(name.debugDescription)")
        }
    }

    func testEveryToolInLiveCatalogSnapshotPassesAppBundleNameCheck() throws {
        let data = try Data(contentsOf: repoRoot.appendingPathComponent("Windows/test-data/catalog-sample.json"))
        let doc = try JSONDecoder().decode(CatalogDocument.self, from: data)
        XCTAssertEqual(doc.tools.count, 12, "线上快照应有 12 个工具")
        for tool in doc.tools {
            XCTAssertNil(InputGuards.appBundleNameProblem(tool.appBundleName), tool.id)
        }
    }

    func testInstallRefusesToolWithUnsafeAppBundleNameBeforeAnyIO() async throws {
        let tool = try makeTool(id: "evil", appBundleName: "../../evil.app")
        let dir = try tmpDir()
        do {
            _ = try await AppLifecycleManager.downloadVerifyAndInstallPackage(
                tool: tool,
                downloadURL: dir.appendingPathComponent("missing.zip"),
                appsDir: dir, modulesDir: dir, urlSession: .shared
            )
            XCTFail("应当拒绝安装")
        } catch {
            XCTAssertEqual((error as NSError).code, 1010, "应为 appBundleName 校验错误，实际：\(error)")
        }
    }

    func testLaunchRefusedWhenRecordHasUnsafeAppBundleName() throws {
        func record(_ name: String?) -> InstalledToolRecord {
            InstalledToolRecord(id: "x", version: "1.0.0", kind: .app, installedAt: Date(), installPath: "/Applications/X.app", appBundleName: name)
        }
        XCTAssertNil(AppLifecycleManager.launchBlockReason(record: record("X.app")))
        XCTAssertNil(AppLifecycleManager.launchBlockReason(record: record(nil)))
        XCTAssertNotNil(AppLifecycleManager.launchBlockReason(record: record("../X.app")))
    }

    // MARK: - M3 brew 包名校验

    func testBrewPackageNameAcceptsOrdinaryNames() {
        for name in ["git", "node", "visual-studio-code", "wpsoffice-cn", "clash-verge-rev", "python@3.12", "gcc+", "a_b.c", "7zip"] {
            XCTAssertTrue(InputGuards.isValidBrewPackageName(name), name)
        }
    }

    func testBrewPackageNameRejectsUnsafeNames() {
        let bad = ["", "someone/tap/pkg", "tap/pkg", "-flag", "--cask", "a b", "a;b", "a$(x)", "a\nb", "a\\b", "中文包", "a|b", "a&b", "a`b`", "a'b"]
        for name in bad {
            XCTAssertFalse(InputGuards.isValidBrewPackageName(name), "应拒绝：\(name.debugDescription)")
        }
    }

    private func app(cask: String?, formula: String?) throws -> RecommendedApp {
        let obj: [String: Any] = ["id": "t", "name": "T", "category": "c", "summary": "s",
                                  "brewCask": cask as Any? ?? NSNull(), "brewFormula": formula as Any? ?? NSNull()]
        return try JSONDecoder().decode(RecommendedApp.self, from: JSONSerialization.data(withJSONObject: obj))
    }

    func testRecommendedAppWithUnsafeBrewNameIsFlagged() throws {
        XCTAssertNotNil(try app(cask: "evil/tap/pkg", formula: nil).brewPackageProblem)
        XCTAssertNotNil(try app(cask: nil, formula: "--cask").brewPackageProblem)
        XCTAssertNotNil(try app(cask: "good", formula: "bad/one").brewPackageProblem, "任一字段不合规就整条拒绝")
        XCTAssertNil(try app(cask: "visual-studio-code", formula: nil).brewPackageProblem)
        XCTAssertNil(try app(cask: nil, formula: nil).brewPackageProblem, "没填 brew 字段不算违规，走官网下载")
    }

    func testEveryEntryInLiveAppsMacSnapshotPassesBrewCheck() throws {
        let data = try Data(contentsOf: repoRoot.appendingPathComponent("Tests/Fixtures/apps-mac-live-20261223.json"))
        let doc = try JSONDecoder().decode(RecommendedAppsDocument.self, from: data)
        XCTAssertEqual(doc.apps.count, 39, "线上 apps-mac.json（2026-12-11 版）应有 39 条")
        let withBrew = doc.apps.filter { $0.brewCask != nil || $0.brewFormula != nil }
        XCTAssertEqual(withBrew.count, 28)
        for a in doc.apps {
            XCTAssertNil(a.brewPackageProblem, a.id)
        }
    }
}
