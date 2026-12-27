import Foundation
import JoshBoxAudience

struct SyncDeviceInfo: Codable, Identifiable, Hashable {
    let deviceId: String
    let deviceName: String
    let platform: String
    let createdAt: Int64
    let lastSeenAt: Int64
    let isCurrent: Bool

    var id: String { deviceId }
}

/// LWW (Last-Write-Wins) 模块安装/卸载墓碑状态，根除「卸载后一同步又自动复活」Bug
struct TimestampedModuleState: Codable, Equatable {
    var installed: Bool
    var updatedAt: Int64
}

struct TimestampedPrefState: Codable, Equatable {
    var value: String
    var updatedAt: Int64
}

struct CloudSyncState: Codable {
    let revision: Int
    let installedModules: [String]
    let modulePrefs: [String: [String: String]]
    let moduleStates: [String: TimestampedModuleState]?
    let prefStates: [String: [String: TimestampedPrefState]]?
    let updatedAt: Int64
}

private struct LocalSyncJournal: Codable {
    var moduleStates: [String: TimestampedModuleState] = [:]
    var prefStates: [String: [String: TimestampedPrefState]] = [:]
    var hasPendingPush: Bool = false
}

@MainActor
final class SyncClient: ObservableObject {
    @Published var email: String? {
        didSet { isOwner = OwnerGate.isOwner(email: email) }
    }
    /// 已登录账号是否主人（JOSHUA）：决定「仅主人可见」的专用工具是否出现
    @Published private(set) var isOwner = false
    @Published var devices: [SyncDeviceInfo] = []
    @Published var isBusy = false
    @Published var isSyncing = false
    @Published var lastSyncText: String?
    @Published var errorMessage: String?
    @Published var infoMessage: String?
    @Published var devDebugCode: String?
    /// 邮件确认登录：屏幕上显示的两位配对数字（确认页三选一点它）
    @Published var pairNumber: Int?
    private var linkPollTask: Task<Void, Never>?
    @Published private(set) var hasPendingChanges = false

    @Published var syncServerURL: String {
        didSet {
            UserDefaults.standard.set(syncServerURL, forKey: Self.serverURLKey)
        }
    }

    private static let serverURLKey = "joshbox.syncServerURL"
    private static let deviceIDKey = "joshbox.deviceId"
    private static let emailKey = "joshbox.accountEmail"
    private static let tokenKeychainKey = "auth_bearer_token"

    private static let timeFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.dateFormat = "HH:mm:ss"
        return fmt
    }()

    private lazy var urlSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpMaximumConnectionsPerHost = 2
        config.timeoutIntervalForRequest = 15
        return URLSession(configuration: config)
    }()

    lazy var deviceId: String = {
        if let existing = UserDefaults.standard.string(forKey: Self.deviceIDKey) {
            return existing
        }
        let newID = UUID().uuidString.lowercased()
        UserDefaults.standard.set(newID, forKey: Self.deviceIDKey)
        return newID
    }()

    lazy var deviceName: String = {
        let raw = ProcessInfo.processInfo.hostName
        let trimmed = raw.hasSuffix(".local") ? String(raw.dropLast(6)) : raw
        return trimmed.isEmpty ? "Mac" : trimmed
    }()

    private let journalURL: URL
    private var journal = LocalSyncJournal()
    private var hasLoadedJournal = false
    private var cachedToken: String?
    private var hasLoadedTokenFromKeychain = false
    private var pushDebounceTask: Task<Void, Never>?

    var isSignedIn: Bool {
        email != nil && authToken != nil
    }

    func currentAuthCredentials() -> (baseURL: String, token: String)? {
        guard email != nil, let token = authToken else { return nil }
        let base = syncServerURL
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !base.isEmpty else { return nil }
        return (base, token)
    }

    private var authToken: String? {
        if !hasLoadedTokenFromKeychain {
            hasLoadedTokenFromKeychain = true
            cachedToken = KeychainHelper.load(key: Self.tokenKeychainKey)
        }
        return cachedToken
    }

    init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        self.journalURL = appSupport
            .appendingPathComponent("JoshBox", isDirectory: true)
            .appendingPathComponent("sync_journal.json")
        self.syncServerURL = UserDefaults.standard.string(forKey: Self.serverURLKey)
            ?? "https://joshbox-sync.example.com"
        self.email = UserDefaults.standard.string(forKey: Self.emailKey)
        self.isOwner = OwnerGate.isOwner(email: self.email)
    }

    // MARK: - Local Mutation Recording (Tombstone + Outbox)

    func recordModuleInstallMutation(toolID: String, installed: Bool, store: ToolStore) {
        ensureJournalLoaded(bootstrappingFrom: store)
        let now = Self.nowMillis()
        journal.moduleStates[toolID] = TimestampedModuleState(installed: installed, updatedAt: now)
        journal.hasPendingPush = true
        hasPendingChanges = true
        saveJournal()
        scheduleDebouncedPush(store: store)
    }

    func recordModulePrefMutation(toolID: String, fieldID: String, value: String, store: ToolStore) {
        ensureJournalLoaded(bootstrappingFrom: store)
        let now = Self.nowMillis()
        var fields = journal.prefStates[toolID] ?? [:]
        fields[fieldID] = TimestampedPrefState(value: value, updatedAt: now)
        journal.prefStates[toolID] = fields
        journal.hasPendingPush = true
        hasPendingChanges = true
        saveJournal()
        scheduleDebouncedPush(store: store)
    }

    private func scheduleDebouncedPush(store: ToolStore) {
        guard isSignedIn else { return }
        pushDebounceTask?.cancel()
        pushDebounceTask = Task { [weak self, weak store] in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard !Task.isCancelled, let self, let store else { return }
            await self.pushState(store: store)
        }
    }

    // MARK: - Auth & Sync API

    func requestCode(email rawEmail: String, store: ToolStore) async -> Bool {
        isBusy = true
        errorMessage = nil
        infoMessage = nil
        devDebugCode = nil
        stopLinkPolling()
        defer { isBusy = false }

        do {
            let trimmed = rawEmail.trimmingCharacters(in: .whitespacesAndNewlines)
            let payload: [String: Any] = ["email": trimmed, "deviceName": deviceName, "platform": "macOS"]
            let data = try await postJSON(path: "/v1/auth/request-code", body: payload, authenticated: false)
            struct Resp: Codable {
                let ok: Bool?
                let devCode: String?
                let pendingId: String?
                let pick: Int?
            }
            let decoded = try JSONDecoder().decode(Resp.self, from: data)
            if let devCode = decoded.devCode {
                self.devDebugCode = devCode
                self.infoMessage = "开发模式验证码：\(devCode)"
            } else {
                self.infoMessage = "登录邮件已发到 \(trimmed)"
            }
            if let pendingId = decoded.pendingId, let pick = decoded.pick {
                self.pairNumber = pick
                startLinkPolling(pendingId: pendingId, store: store)
            }
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func stopLinkPolling() {
        linkPollTask?.cancel()
        linkPollTask = nil
        pairNumber = nil
    }

    /// 原窗口每 2 秒问一次：邮件里确认并点对数字后自动登进；过期就停，提示用验证码或重发
    private func startLinkPolling(pendingId: String, store: ToolStore) {
        linkPollTask = Task { [weak self, weak store] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard !Task.isCancelled, let self, let store else { return }
                let payload: [String: Any] = [
                    "pendingId": pendingId, "deviceId": self.deviceId,
                    "deviceName": self.deviceName, "platform": "macOS"
                ]
                do {
                    let data = try await self.postJSON(path: "/v1/auth/verify-code", body: payload, authenticated: false)
                    self.linkPollTask = nil
                    self.pairNumber = nil
                    try await self.finishSignIn(data: data, store: store)
                    return
                } catch let err as NSError where err.code == 409 {
                    continue
                } catch let err as NSError where err.code == 401 {
                    self.linkPollTask = nil
                    self.pairNumber = nil
                    self.infoMessage = nil
                    self.errorMessage = "确认链接已失效，请输入验证码或重发"
                    return
                } catch {
                    continue // 网络瞬断：下一轮再问
                }
            }
        }
    }

    private func finishSignIn(data: Data, store: ToolStore) async throws {
        struct Resp: Codable {
            let token: String
            let email: String
            let sync: CloudSyncState
        }
        let decoded = try JSONDecoder().decode(Resp.self, from: data)
        KeychainHelper.save(key: Self.tokenKeychainKey, value: decoded.token)
        self.cachedToken = decoded.token
        self.hasLoadedTokenFromKeychain = true
        UserDefaults.standard.set(decoded.email, forKey: Self.emailKey)
        self.email = decoded.email
        store.viewerIsOwner = isOwner  // 先定可见范围，再合并云端已装模块，避免主人专用模块被漏装
        self.devDebugCode = nil
        self.errorMessage = nil
        self.infoMessage = "登录成功，正在合并同步状态…"

        await refreshDevices()
        await applyCloudState(decoded.sync, to: store, pushMergedBack: true)
    }

    func verifyCode(email rawEmail: String, code: String, store: ToolStore) async -> Bool {
        isBusy = true
        errorMessage = nil
        infoMessage = nil
        defer { isBusy = false }

        do {
            let payload: [String: Any] = [
                "email": rawEmail.trimmingCharacters(in: .whitespacesAndNewlines),
                "code": code.trimmingCharacters(in: .whitespacesAndNewlines),
                "deviceId": deviceId,
                "deviceName": deviceName,
                "platform": "macOS"
            ]
            let data = try await postJSON(path: "/v1/auth/verify-code", body: payload, authenticated: false)
            stopLinkPolling()
            try await finishSignIn(data: data, store: store)
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func refreshDevices() async {
        guard isSignedIn else { return }
        do {
            let data = try await getJSON(path: "/v1/auth/me")
            struct Resp: Codable {
                let email: String
                let devices: [SyncDeviceInfo]
            }
            let decoded = try JSONDecoder().decode(Resp.self, from: data)
            self.email = decoded.email
            self.devices = decoded.devices
        } catch {
            if let nsErr = error as NSError?, nsErr.code == 401 {
                clearLocalSession()
            }
        }
    }

    func revokeDevice(_ targetDeviceId: String) async {
        guard isSignedIn else { return }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }

        do {
            _ = try await postJSON(path: "/v1/auth/logout", body: ["deviceId": targetDeviceId], authenticated: true)
            if targetDeviceId == deviceId {
                clearLocalSession()
            } else {
                await refreshDevices()
                infoMessage = "已下线该设备"
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func logoutCurrentDevice() async {
        await revokeDevice(deviceId)
    }

    func syncNow(store: ToolStore) async {
        guard isSignedIn, !isSyncing else { return }
        isSyncing = true
        errorMessage = nil
        defer { isSyncing = false }

        do {
            let data = try await getJSON(path: "/v1/sync/pull")
            let cloud = try JSONDecoder().decode(CloudSyncState.self, from: data)
            await applyCloudState(cloud, to: store, pushMergedBack: true)
            await refreshDevices()
        } catch {
            errorMessage = "同步失败：\(error.localizedDescription)"
        }
    }

    func pushState(store: ToolStore) async {
        guard isSignedIn else { return }
        ensureJournalLoaded(bootstrappingFrom: store)
        store.ensureModulePrefsLoaded()

        do {
            let installedIDs = Array(store.installed.keys).sorted()
            let moduleStatesData = try JSONEncoder().encode(journal.moduleStates)
            let prefStatesData = try JSONEncoder().encode(journal.prefStates)
            let moduleStatesObj = (try? JSONSerialization.jsonObject(with: moduleStatesData)) ?? [:]
            let prefStatesObj = (try? JSONSerialization.jsonObject(with: prefStatesData)) ?? [:]

            let payload: [String: Any] = [
                "installedModules": installedIDs,
                "modulePrefs": store.modulePrefs,
                "moduleStates": moduleStatesObj,
                "prefStates": prefStatesObj
            ]
            _ = try await postJSON(path: "/v1/sync/push", body: payload, authenticated: true)
            journal.hasPendingPush = false
            hasPendingChanges = false
            saveJournal()
            updateLastSyncStamp()
        } catch {
            // 网络中断时保留 journal.hasPendingPush = true，下次同步自动补偿且不会丢失本地卸载墓碑
            journal.hasPendingPush = true
            hasPendingChanges = true
            saveJournal()
        }
    }

    // MARK: - LWW + Tombstone Deterministic Merge

    private func applyCloudState(_ cloud: CloudSyncState, to store: ToolStore, pushMergedBack: Bool) async {
        ensureJournalLoaded(bootstrappingFrom: store)
        store.ensureModulePrefsLoaded()

        // 1. 合并模块参数配置（按每个字段 updatedAt LWW 取较新值）
        var mergedPrefs = store.modulePrefs
        if let cloudPrefStates = cloud.prefStates, !cloudPrefStates.isEmpty {
            for (modID, cloudFields) in cloudPrefStates {
                var localFields = mergedPrefs[modID] ?? [:]
                var localMeta = journal.prefStates[modID] ?? [:]
                for (fieldKey, cloudEntry) in cloudFields {
                    let localTS = localMeta[fieldKey]?.updatedAt ?? 0
                    if cloudEntry.updatedAt >= localTS {
                        localFields[fieldKey] = cloudEntry.value
                        localMeta[fieldKey] = cloudEntry
                    }
                }
                mergedPrefs[modID] = localFields
                journal.prefStates[modID] = localMeta
            }
        } else {
            for (modID, cloudFields) in cloud.modulePrefs {
                var localFields = mergedPrefs[modID] ?? [:]
                let localMeta = journal.prefStates[modID] ?? [:]
                for (k, v) in cloudFields where localMeta[k] == nil {
                    localFields[k] = v
                }
                mergedPrefs[modID] = localFields
            }
        }
        store.replaceModulePrefs(mergedPrefs)

        // 2. 合并模块安装/卸载墓碑（LWW：若本地卸载时间晚于云端安装时间，绝不反向重装！）
        var effectiveModuleStates = journal.moduleStates
        if let cloudModStates = cloud.moduleStates, !cloudModStates.isEmpty {
            for (modID, cloudEntry) in cloudModStates {
                let localTS = effectiveModuleStates[modID]?.updatedAt ?? 0
                if cloudEntry.updatedAt > localTS {
                    effectiveModuleStates[modID] = cloudEntry
                }
            }
        } else {
            for modID in cloud.installedModules where effectiveModuleStates[modID] == nil {
                effectiveModuleStates[modID] = TimestampedModuleState(installed: true, updatedAt: cloud.updatedAt)
            }
        }
        journal.moduleStates = effectiveModuleStates
        saveJournal()

        var installedCount = 0
        for (modID, targetState) in effectiveModuleStates {
            if targetState.installed && !store.isInstalled(modID) {
                if let tool = store.allTools.first(where: { $0.id == modID && !$0.isZeroInstall }) {
                    await store.install(tool: tool, triggerSync: false)
                    installedCount += 1
                }
            } else if !targetState.installed && store.isInstalled(modID) {
                store.uninstall(toolID: modID, triggerSync: false)
            }
        }

        if pushMergedBack {
            await pushState(store: store)
        }

        updateLastSyncStamp()
        if installedCount > 0 {
            store.statusBanner = "云同步完成：已补装 \(installedCount) 个子应用"
        }
    }

    private func ensureJournalLoaded(bootstrappingFrom store: ToolStore) {
        guard !hasLoadedJournal else { return }
        hasLoadedJournal = true
        if let data = try? Data(contentsOf: journalURL),
           let loaded = try? JSONDecoder().decode(LocalSyncJournal.self, from: data) {
            self.journal = loaded
            self.hasPendingChanges = loaded.hasPendingPush
            return
        }
        // 首次从现有本地状态初始化基准时间戳
        var initial = LocalSyncJournal()
        for (id, rec) in store.installed {
            let ts = Int64(rec.installedAt.timeIntervalSince1970 * 1000)
            initial.moduleStates[id] = TimestampedModuleState(installed: true, updatedAt: ts)
        }
        store.ensureModulePrefsLoaded()
        for (modID, fields) in store.modulePrefs {
            var map: [String: TimestampedPrefState] = [:]
            for (k, v) in fields {
                map[k] = TimestampedPrefState(value: v, updatedAt: 1)
            }
            initial.prefStates[modID] = map
        }
        self.journal = initial
        saveJournal()
    }

    private func saveJournal() {
        try? AtomicFileStore.writeJSON(journal, to: journalURL, pretty: false)
    }

    private func clearLocalSession() {
        pushDebounceTask?.cancel()
        KeychainHelper.delete(key: Self.tokenKeychainKey)
        self.cachedToken = nil
        self.hasLoadedTokenFromKeychain = true
        UserDefaults.standard.removeObject(forKey: Self.emailKey)
        self.email = nil
        self.devices = []
        self.lastSyncText = nil
    }

    private func updateLastSyncStamp() {
        self.lastSyncText = Self.timeFormatter.string(from: Date())
    }

    private static func nowMillis() -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1000)
    }

    // MARK: - HTTP

    private func makeURL(path: String) throws -> URL {
        let base = syncServerURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: base + path) else {
            throw NSError(domain: "JoshBoxSync", code: -1, userInfo: [NSLocalizedDescriptionKey: "同步服务器地址无效"])
        }
        return url
    }

    private func getJSON(path: String) async throws -> Data {
        var req = URLRequest(url: try makeURL(path: path), timeoutInterval: 15)
        req.httpMethod = "GET"
        if let token = authToken {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await urlSession.data(for: req)
        try validateHTTP(data: data, response: response)
        return data
    }

    private func postJSON(path: String, body: [String: Any], authenticated: Bool) async throws -> Data {
        var req = URLRequest(url: try makeURL(path: path), timeoutInterval: 15)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if authenticated, let token = authToken {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await urlSession.data(for: req)
        try validateHTTP(data: data, response: response)
        return data
    }

    private func validateHTTP(data: Data, response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { return }
        guard (200...299).contains(http.statusCode) else {
            struct ErrBody: Codable { let error: String? }
            let msg = (try? JSONDecoder().decode(ErrBody.self, from: data))?.error
                ?? "请求失败 (HTTP \(http.statusCode))"
            throw NSError(domain: "JoshBoxSync", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: msg])
        }
    }
}
