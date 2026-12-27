import Foundation
import XCTest
@testable import JoshBox

/// 两端对拍：Mac 端拼出的签名原文必须与 Windows 端（Windows/src/catalog_verify.rs 的测试读同一份黄金文件）逐字节相同，
/// 并且线上真实目录样本在 Mac 端验签通过。任何一端改了拼法，两边的测试会同时变红。
final class CatalogPayloadParityTests: XCTestCase {
    private var dataDir: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Windows").appendingPathComponent("test-data")
    }

    private func load(_ name: String) throws -> Data {
        try Data(contentsOf: dataDir.appendingPathComponent(name))
    }

    func testMacPayloadEqualsGoldenFileByteForByte() throws {
        let doc = try JSONDecoder().decode(CatalogDocument.self, from: try load("catalog-sample.json"))
        let golden = try load("catalog-sample.payload.txt")
        XCTAssertEqual(Array(doc.canonicalSigningPayload), Array(golden))
    }

    func testRealSamplesVerifyOnMac() throws {
        for name in ["catalog-sample.json", "catalog-sample-older.json"] {
            let doc = try JSONDecoder().decode(CatalogDocument.self, from: try load(name))
            XCTAssertNoThrow(
                try CatalogSignatureVerifier.verifyCatalogSignatureIfNeeded(doc, sourceURL: URL(string: "https://joshlabs.app/joshbox/catalog.json")!),
                name
            )
        }
    }

    func testMacRejectsSignatureFromOtherContent() throws {
        var obj = try XCTUnwrap(try JSONSerialization.jsonObject(with: try load("catalog-sample.json")) as? [String: Any])
        let older = try XCTUnwrap(try JSONSerialization.jsonObject(with: try load("catalog-sample-older.json")) as? [String: Any])
        obj["signature"] = older["signature"]
        let doc = try JSONDecoder().decode(CatalogDocument.self, from: try JSONSerialization.data(withJSONObject: obj))
        XCTAssertThrowsError(
            try CatalogSignatureVerifier.verifyCatalogSignatureIfNeeded(doc, sourceURL: URL(string: "https://joshlabs.app/joshbox/catalog.json")!)
        )
    }
}
