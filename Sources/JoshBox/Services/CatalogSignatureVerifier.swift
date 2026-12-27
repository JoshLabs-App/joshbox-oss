import CryptoKit
import Foundation

enum CatalogFetchOutcome {
    case notModified
    case updated(document: CatalogDocument, rawData: Data, newETag: String?)
}

enum CatalogSignatureVerifier {
    /// 官方目录 Ed25519 验证公钥（32 字节 hex）
    static let officialCatalogPublicKeyHex = "0d50029e1d2654f2fd1d254fe0369be3631a43a3ffef9550698a285e6b01d794"
    static let officialCatalogURL = "https://joshlabs.app/joshbox/catalog.json"

    /// 拉取并验证在线或本地文件源目录（支持 ETag 304 零流量增量校验）
    static func fetchVerifiedCatalog(
        url: URL,
        trimmedURL: String,
        hasCachedCatalog: Bool,
        savedETag: String?,
        urlSession: URLSession
    ) async throws -> CatalogFetchOutcome {
        let data: Data
        var newETag: String?

        if url.isFileURL {
            data = try Data(contentsOf: url)
        } else {
            var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
            req.setValue("JoshBox/0.3", forHTTPHeaderField: "User-Agent")
            if trimmedURL == officialCatalogURL,
               hasCachedCatalog,
               let savedETag {
                req.setValue(savedETag, forHTTPHeaderField: "If-None-Match")
            }

            let (fetched, response) = try await urlSession.data(for: req)
            if let http = response as? HTTPURLResponse {
                if http.statusCode == 304 {
                    return .notModified
                }
                if !(200...299).contains(http.statusCode) {
                    throw makeError("拉取目录失败 (HTTP \(http.statusCode))", code: http.statusCode)
                }
                newETag = http.value(forHTTPHeaderField: "ETag")
            }
            data = fetched
        }

        let decoded = try JSONDecoder().decode(CatalogDocument.self, from: data)
        try verifyCatalogSignatureIfNeeded(decoded, sourceURL: url)
        return .updated(document: decoded, rawData: data, newETag: newETag)
    }

    /// 验证 Ed25519 目录数字签名：官方 HTTPS 源或携带签名的目录若被篡改立即阻断
    static func verifyCatalogSignatureIfNeeded(_ doc: CatalogDocument, sourceURL: URL) throws {
        let isOfficial = sourceURL.absoluteString.hasPrefix("https://joshlabs.app/")
        guard let sigHex = doc.signature, !sigHex.isEmpty else {
            // 兼容线上旧版 schemaVersion == 1 尚未发布 v2 签名的过渡期，一旦升至 schemaVersion >= 2 且为官方源则强制要求签名
            if isOfficial && doc.schemaVersion >= 2 {
                throw makeError("官方目录缺少数字签名，已拒绝加载", code: 1010)
            }
            return
        }

        let pubHex = isOfficial ? officialCatalogPublicKeyHex : (doc.publicKey ?? officialCatalogPublicKeyHex)
        guard let pubData = hexToData(pubHex), pubData.count == 32,
              let sigData = hexToData(sigHex), sigData.count == 64 else {
            throw makeError("目录签名格式损坏", code: 1011)
        }

        let pubKey = try Curve25519.Signing.PublicKey(rawRepresentation: pubData)
        guard pubKey.isValidSignature(sigData, for: doc.canonicalSigningPayload) else {
            throw makeError("安全告警：目录 Ed25519 数字签名校验不通过，疑似被篡改，已阻断更新！", code: 1012)
        }
    }

    static func resolveDownloadURL(_ raw: String, catalogURLString: String) throws -> URL {
        if raw.hasPrefix("http://") || raw.hasPrefix("https://") || raw.hasPrefix("file://") {
            guard let url = URL(string: raw) else {
                throw makeError("无效下载地址", code: 1002)
            }
            return url
        }
        guard let catalogURL = URL(string: catalogURLString) else {
            throw makeError("无法解析相对路径", code: 1003)
        }
        return catalogURL.deletingLastPathComponent().appendingPathComponent(raw)
    }

    /// 零等待冷启动：对比本地缓存与主包内置快照，取较新者秒开，绝不因网络离线白屏
    static func loadInitialCatalogZeroWait(catalogCacheURL: URL) -> CatalogDocument? {
        let cached: CatalogDocument? = {
            guard let data = try? Data(contentsOf: catalogCacheURL) else { return nil }
            return try? JSONDecoder().decode(CatalogDocument.self, from: data)
        }()

        let bundled: CatalogDocument? = {
            if let bURL = Bundle.main.url(forResource: "bundled_catalog", withExtension: "json"),
               let data = try? Data(contentsOf: bURL),
               let doc = try? JSONDecoder().decode(CatalogDocument.self, from: data) {
                return doc
            }
            let devURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent("dist/catalog.json")
            if let data = try? Data(contentsOf: devURL),
               let doc = try? JSONDecoder().decode(CatalogDocument.self, from: data) {
                return doc
            }
            return nil
        }()

        switch (cached, bundled) {
        case let (c?, b?):
            return (b.schemaVersion > c.schemaVersion || b.updatedAt > c.updatedAt) ? b : c
        case let (c?, nil):
            return c
        case let (nil, b?):
            return b
        case (nil, nil):
            return nil
        }
    }

    static func hexToData(_ hex: String) -> Data? {
        let clean = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count % 2 == 0 else { return nil }
        var out = Data(capacity: clean.count / 2)
        var idx = clean.startIndex
        for _ in 0..<(clean.count / 2) {
            let next = clean.index(idx, offsetBy: 2)
            guard let byte = UInt8(clean[idx..<next], radix: 16) else { return nil }
            out.append(byte)
            idx = next
        }
        return out
    }

    private static func makeError(_ message: String, code: Int) -> NSError {
        NSError(domain: "JoshBox", code: code, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
