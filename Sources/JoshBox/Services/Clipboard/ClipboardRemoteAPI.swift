import Foundation

enum ClipboardRemoteAPI {
    typealias AuthCredentials = (baseURL: String, token: String)

    static func makeEphemeralSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpMaximumConnectionsPerHost = 3
        config.timeoutIntervalForRequest = 30
        return URLSession(configuration: config)
    }

    static func fetchClipboardList(
        creds: AuthCredentials,
        effectiveLimit: Int,
        urlSession: URLSession
    ) async throws -> (items: [CloudClipboardItem], favorites: [ClipboardFavorite]?) {
        guard let url = URL(string: creds.baseURL + "/v1/clipboard/list?limit=\(effectiveLimit)") else {
            throw makeError("同步服务地址无效")
        }
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.httpMethod = "GET"
        req.setValue("Bearer \(creds.token)", forHTTPHeaderField: "Authorization")

        let (data, response) = try await urlSession.data(for: req)
        try validateHTTP(data: data, response: response)

        struct ListResp: Decodable {
            let items: LossyDecodableArray<CloudClipboardItem>
            let favorites: LossyDecodableArray<ClipboardFavorite>?
        }
        let decoded = try JSONDecoder().decode(ListResp.self, from: data)
        return (decoded.items.elements, decoded.favorites?.elements)
    }

    static func uploadTextItem(
        creds: AuthCredentials,
        title: String,
        rawText: String,
        sha256: String,
        urlSession: URLSession
    ) async throws -> CloudClipboardItem {
        guard let url = URL(string: creds.baseURL + "/v1/clipboard/items") else {
            throw makeError("同步服务地址无效")
        }
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(creds.token)", forHTTPHeaderField: "Authorization")
        req.setValue(sha256, forHTTPHeaderField: "X-Clipboard-SHA256")

        let payload: [String: Any] = [
            "kind": "text",
            "title": title,
            "textContent": rawText,
            "sha256": sha256
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await urlSession.data(for: req)
        try validateHTTP(data: data, response: response)

        struct CreateResp: Codable { let item: CloudClipboardItem }
        return try JSONDecoder().decode(CreateResp.self, from: data).item
    }

    static func uploadOrDedupBinary(
        creds: AuthCredentials,
        kind: ClipboardItemKind,
        title: String,
        mimeType: String,
        data: Data,
        urlSession: URLSession
    ) async throws -> (item: CloudClipboardItem, wasInstantDedup: Bool) {
        let sha = ClipboardPayloadUtils.sha256Hex(data)
        if let deduped = try await tryInstantDedupUpload(
            creds: creds,
            sha256: sha,
            kind: kind.rawValue,
            title: title,
            mimeType: mimeType,
            sizeBytes: data.count,
            urlSession: urlSession
        ) {
            return (deduped, true)
        }
        let created = try await uploadBinaryItem(
            creds: creds,
            kind: kind,
            title: title,
            mimeType: mimeType,
            sha256: sha,
            data: data,
            urlSession: urlSession
        )
        return (created, false)
    }

    static func tryInstantDedupUpload(
        creds: AuthCredentials,
        sha256: String,
        kind: String,
        title: String,
        mimeType: String,
        sizeBytes: Int,
        urlSession: URLSession
    ) async throws -> CloudClipboardItem? {
        guard let url = URL(string: creds.baseURL + "/v1/clipboard/check") else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(creds.token)", forHTTPHeaderField: "Authorization")
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "sha256": sha256,
            "kind": kind,
            "title": title,
            "mimeType": mimeType,
            "sizeBytes": sizeBytes
        ])

        let (data, response) = try await urlSession.data(for: req)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            return nil
        }
        struct CheckResp: Codable {
            let hit: Bool
            let item: CloudClipboardItem?
        }
        if let decoded = try? JSONDecoder().decode(CheckResp.self, from: data), decoded.hit {
            return decoded.item
        }
        return nil
    }

    static func uploadBinaryItem(
        creds: AuthCredentials,
        kind: ClipboardItemKind,
        title: String,
        mimeType: String,
        sha256: String,
        data: Data,
        urlSession: URLSession
    ) async throws -> CloudClipboardItem {
        guard let url = URL(string: creds.baseURL + "/v1/clipboard/items") else {
            throw makeError("同步服务地址无效")
        }
        var req = URLRequest(url: url, timeoutInterval: 45)
        req.httpMethod = "POST"
        req.setValue("Bearer \(creds.token)", forHTTPHeaderField: "Authorization")
        req.setValue(mimeType, forHTTPHeaderField: "Content-Type")
        req.setValue(kind.rawValue, forHTTPHeaderField: "X-Clipboard-Kind")
        req.setValue(mimeType, forHTTPHeaderField: "X-Clipboard-Mime")
        req.setValue(sha256, forHTTPHeaderField: "X-Clipboard-SHA256")
        let encodedTitle = title.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? title
        req.setValue(encodedTitle, forHTTPHeaderField: "X-Clipboard-Title")
        req.httpBody = data

        let (respData, response) = try await urlSession.data(for: req)
        try validateHTTP(data: respData, response: response)

        struct CreateResp: Codable { let item: CloudClipboardItem }
        return try JSONDecoder().decode(CreateResp.self, from: respData).item
    }

    static func fetchBlob(
        itemID: String,
        blobDiskCacheDir: URL,
        creds: AuthCredentials?,
        urlSession: URLSession
    ) async throws -> Data {
        let diskFile = blobDiskCacheDir.appendingPathComponent(itemID)
        if let cached = try? Data(contentsOf: diskFile), !cached.isEmpty {
            return cached
        }

        guard let creds else {
            throw makeError("未登录")
        }
        guard let url = URL(string: creds.baseURL + "/v1/clipboard/items/\(itemID)/blob") else {
            throw makeError("同步服务地址无效")
        }
        var req = URLRequest(url: url, timeoutInterval: 45)
        req.httpMethod = "GET"
        req.setValue("Bearer \(creds.token)", forHTTPHeaderField: "Authorization")

        let (data, response) = try await urlSession.data(for: req)
        try validateHTTP(data: data, response: response)
        try? AtomicFileStore.write(data, to: diskFile)
        return data
    }

    static func pushFavoriteToCloud(
        _ fav: ClipboardFavorite,
        creds: AuthCredentials,
        urlSession: URLSession
    ) async throws -> ClipboardFavorite {
        guard let url = URL(string: creds.baseURL + "/v1/clipboard/favorites") else {
            throw makeError("同步服务地址无效")
        }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(creds.token)", forHTTPHeaderField: "Authorization")

        var payload: [String: Any] = [
            "title": fav.title,
            "textContent": fav.textContent,
            "isPinned": fav.isPinned
        ]
        if !fav.id.hasPrefix("local-") {
            payload["id"] = fav.id
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await urlSession.data(for: req)
        try validateHTTP(data: data, response: response)
        struct FavResp: Codable { let favorite: ClipboardFavorite }
        return try JSONDecoder().decode(FavResp.self, from: data).favorite
    }

    static func updateFavoriteInCloud(
        _ fav: ClipboardFavorite,
        creds: AuthCredentials,
        urlSession: URLSession
    ) async throws -> ClipboardFavorite {
        guard let url = URL(string: creds.baseURL + "/v1/clipboard/favorites/\(fav.id)") else {
            throw makeError("同步服务地址无效")
        }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.httpMethod = "PUT"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(creds.token)", forHTTPHeaderField: "Authorization")

        let payload: [String: Any] = [
            "title": fav.title,
            "textContent": fav.textContent,
            "isPinned": fav.isPinned
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await urlSession.data(for: req)
        try validateHTTP(data: data, response: response)
        struct FavResp: Codable { let favorite: ClipboardFavorite }
        return try JSONDecoder().decode(FavResp.self, from: data).favorite
    }

    static func deleteFavoriteFromCloud(
        favID: String,
        creds: AuthCredentials,
        urlSession: URLSession
    ) async throws {
        guard let url = URL(string: creds.baseURL + "/v1/clipboard/favorites/\(favID)") else {
            throw makeError("同步服务地址无效")
        }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.httpMethod = "DELETE"
        req.setValue("Bearer \(creds.token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await urlSession.data(for: req)
        try validateHTTP(data: data, response: response)
    }

    static func deleteItemFromCloud(
        itemID: String,
        creds: AuthCredentials,
        urlSession: URLSession
    ) async throws {
        guard let url = URL(string: creds.baseURL + "/v1/clipboard/items/\(itemID)") else {
            throw makeError("同步服务地址无效")
        }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.httpMethod = "DELETE"
        req.setValue("Bearer \(creds.token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await urlSession.data(for: req)
        try validateHTTP(data: data, response: response)
    }

    static func clearAllItemsFromCloud(
        creds: AuthCredentials,
        urlSession: URLSession
    ) async throws {
        guard let url = URL(string: creds.baseURL + "/v1/clipboard/items") else {
            throw makeError("同步服务地址无效")
        }
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.httpMethod = "DELETE"
        req.setValue("Bearer \(creds.token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await urlSession.data(for: req)
        try validateHTTP(data: data, response: response)
    }

    static func validateHTTP(data: Data, response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { return }
        guard (200...299).contains(http.statusCode) else {
            struct ErrBody: Codable { let error: String? }
            let msg = (try? JSONDecoder().decode(ErrBody.self, from: data))?.error
                ?? "请求失败 (HTTP \(http.statusCode))"
            throw makeError(msg, code: http.statusCode)
        }
    }

    static func makeError(_ message: String, code: Int = -1) -> NSError {
        NSError(domain: "JoshBoxClipboard", code: code, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
