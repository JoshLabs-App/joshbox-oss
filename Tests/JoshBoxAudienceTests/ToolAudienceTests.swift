import Foundation
import XCTest
@testable import JoshBoxAudience

/// 可见性三种情况：未登录 / 普通账号 / 主人账号，直接读仓库里的 Modules/*/tool.json 与推荐清单正本。
final class ToolAudienceTests: XCTestCase {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    private func moduleManifests() throws -> [(id: String, audience: String?)] {
        let modulesDir = repoRoot.appendingPathComponent("Modules")
        let names = try FileManager.default.contentsOfDirectory(atPath: modulesDir.path).sorted()
        return try names.compactMap { name in
            let url = modulesDir.appendingPathComponent(name).appendingPathComponent("tool.json")
            guard let data = try? Data(contentsOf: url) else { return nil }
            let obj = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            return (obj["id"] as! String, obj["audience"] as? String)
        }
    }

    private func visibleIDs(email: String?) throws -> [String] {
        let owner = OwnerGate.isOwner(email: email)
        return try moduleManifests().filter { OwnerGate.isVisible(audience: $0.audience, isOwner: owner) }.map(\.id)
    }

    private let publicTools = ["cabinet-x", "durian-english", "jietuyi", "keep-awake", "openbizbooks",
                               "photoporter", "selah", "system-monitor", "unlearn-english"]
    private let ownerTools = ["build-cleaner", "disk-cleaner", "omb-usage-monitor"]

    func testSignedOutSeesOnlyPublicTools() throws {
        let ids = try visibleIDs(email: nil)
        print("[audience] 未登录可见: \(ids.joined(separator: ","))")
        XCTAssertEqual(ids, publicTools)
    }

    func testOtherAccountSeesOnlyPublicTools() throws {
        let ids = try visibleIDs(email: "someone@example.com")
        print("[audience] 普通账号可见: \(ids.joined(separator: ","))")
        XCTAssertEqual(ids, publicTools)
    }

    func testOwnerSeesPublicAndOwnerToolsButNotRetired() throws {
        // 主人邮箱不写进仓库：取本机 JoshBox 已登录邮箱（JOSHUA 的 Mac 上有），没有就只验布尔分支
        let local = UserDefaults(suiteName: "com.joshlabs.joshbox")?.string(forKey: "joshbox.accountEmail")
        let owner = local.map { OwnerGate.isOwner(email: $0) } ?? false
        let manifests = try moduleManifests()
        let ids = manifests.filter { OwnerGate.isVisible(audience: $0.audience, isOwner: true) }.map(\.id)
        print("[audience] 主人账号可见: \(ids.joined(separator: ","))（本机登录邮箱判定为主人: \(owner)）")
        XCTAssertEqual(ids, (publicTools + ownerTools).sorted())
        XCTAssertFalse(ids.contains("goodpro"), "已下架工具不应出现")
        if let local { XCTAssertTrue(OwnerGate.isOwner(email: "  " + local.uppercased() + " "), "大小写 / 空白不影响主人判定") }
    }

    func testAudienceDefaultsAndUnknownValues() {
        XCTAssertEqual(ToolAudience(raw: nil), .public, "旧目录没有 audience 字段时按 public 显示")
        XCTAssertEqual(ToolAudience(raw: ""), .public)
        XCTAssertEqual(ToolAudience(raw: "Owner"), .owner)
        XCTAssertEqual(ToolAudience(raw: "family"), .owner, "未知取值按 owner 收紧")
        XCTAssertFalse(ToolAudience.retired.isVisible(isOwner: true))
        XCTAssertFalse(OwnerGate.isOwner(email: nil))
        XCTAssertFalse(OwnerGate.isOwner(email: ""))
        XCTAssertFalse(OwnerGate.isOwner(email: "someone@example.com"))
    }

    func testRecommendedAppListsHaveNoRetiredOrUnknownAudience() throws {
        for rel in ["Sources/JoshBox/apps-mac.json", "Windows/src/apps-win.json"] {
            let data = try Data(contentsOf: repoRoot.appendingPathComponent(rel))
            let doc = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            let apps = try XCTUnwrap(doc["apps"] as? [[String: Any]])
            for app in apps {
                let raw = app["audience"] as? String
                XCTAssertTrue(raw == nil || raw == "public" || raw == "owner", "\(rel) \(app["id"] ?? "") audience=\(raw ?? "")")
            }
            XCTAssertFalse(apps.contains { ($0["id"] as? String) == "jl-goodpro" }, "\(rel) 仍含已下架的 GoodPro")
        }
    }
}
