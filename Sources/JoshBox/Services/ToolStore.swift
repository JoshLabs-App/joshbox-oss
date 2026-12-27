import Foundation
import JoshBoxAudience

@MainActor
final class ToolStore: ObservableObject {
    @Published var catalog: CatalogDocument?
    @Published var installed: [String: InstalledToolRecord] = [:]
    @Published var modulePrefs: [String: [String: String]] = [:]
    @Published var busyToolIDs: Set<String> = []
    @Published var runningCommandToolIDs: Set<String> = []
    @Published var statusBanner: String?
    @Published var errorMessage: String?
    @Published var isLoadingCatalog = false

    /// 供 SyncClient 记录带时间戳的 LWW 变更与墓碑
    var onModuleInstallChanged: ((_ toolID: String, _ isInstalled: Bool) -> Void)?
    var onModulePrefChanged: ((_ toolID: String, _ fieldID: String, _ value: String) -> Void)?

    @Published var catalogURLString: String {
        didSet { UserDefaults.standard.set(catalogURLString, forKey: Self.catalogURLKey) }
    }

    @Published var autoUpdateModules: Bool {
        didSet { UserDefaults.standard.set(autoUpdateModules, forKey: Self.autoUpdateKey) }
    }

    private static let catalogURLKey = "joshbox.catalogURL"
    private static let catalogETagKey = "joshbox.catalogETag"
    private static let lastAutoCheckAtKey = "joshbox.lastAutoCatalogCheckAt"
    private static let autoUpdateKey = "joshbox.autoUpdateModules"
    private static let autoCheckCooldownSeconds: TimeInterval = 900 // 15 分钟冷却，避免频繁冷启动重复请求

    /// 官方目录 Ed25519 验证公钥（32 字节 hex）
    static let officialCatalogPublicKeyHex = CatalogSignatureVerifier.officialCatalogPublicKeyHex
    static let officialCatalogURL = CatalogSignatureVerifier.officialCatalogURL

    let supportDir: URL
    let modulesDir: URL
    let appsDir: URL
    let installedIndexURL: URL
    let modulePrefsURL: URL
    let catalogCacheURL: URL

    private var hasLoadedModulePrefs = false

    private lazy var urlSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpMaximumConnectionsPerHost = 2
        config.timeoutIntervalForRequest = 20
        return URLSession(configuration: config)
    }()

    init() {
        let fm = FileManager.default
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        self.supportDir = appSupport.appendingPathComponent("JoshBox", isDirectory: true)
        self.modulesDir = supportDir.appendingPathComponent("modules", isDirectory: true)
        self.appsDir = fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications", isDirectory: true)
            .appendingPathComponent("JoshBox", isDirectory: true)
        self.installedIndexURL = supportDir.appendingPathComponent("installed.json")
        self.modulePrefsURL = supportDir.appendingPathComponent("module_prefs.json")
        self.catalogCacheURL = supportDir.appendingPathComponent("catalog_cache.json")

        let savedURL = UserDefaults.standard.string(forKey: Self.catalogURLKey)
        self.catalogURLString = savedURL ?? Self.officialCatalogURL
        if UserDefaults.standard.object(forKey: Self.autoUpdateKey) == nil {
            self.autoUpdateModules = true
        } else {
            self.autoUpdateModules = UserDefaults.standard.bool(forKey: Self.autoUpdateKey)
        }

        if let loaded = AppLifecycleManager.loadInstalledIndex(from: installedIndexURL) {
            self.installed = loaded
        }
        self.catalog = CatalogSignatureVerifier.loadInitialCatalogZeroWait(catalogCacheURL: catalogCacheURL)
    }

    static func detectDefaultCatalogURL() -> String { officialCatalogURL }

    /// 当前登录账号是否主人（由 MainView 跟随 SyncClient.isOwner 同步）；决定 owner 工具是否出现
    @Published var viewerIsOwner = false

    /// 全部界面入口（列表、常用、已装、自动更新、云同步装模块）都从这里取，专用工具对非主人整体不可见
    var allTools: [CatalogTool] {
        (catalog?.tools ?? []).filter { OwnerGate.isVisible(audience: $0.audience, isOwner: viewerIsOwner) }
    }
    var readyTools: [CatalogTool] { allTools.filter { isReadyToUse($0) } }
    var installedTools: [CatalogTool] { allTools.filter { installed[$0.id] != nil } }
    var updatableTools: [CatalogTool] { allTools.filter { hasUpdate(for: $0) } }

    /// 检查主壳自身是否有新版本（免手动找包的一键升级提示）
    var availableHostUpdate: LatestHostInfo? {
        guard let latest = catalog?.latestHost else { return nil }
        let current = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.3.0"
        return SemVer(latest.version) > SemVer(current) ? latest : nil
    }

    func isInstalled(_ toolID: String) -> Bool { installed[toolID] != nil }

    func isReadyToUse(_ tool: CatalogTool) -> Bool {
        if tool.isZeroInstall {
            if tool.effectiveRuntime == .builtin {
                return resolveCommandModuleDir(for: tool) != nil
            }
            return true
        }
        return installed[tool.id] != nil
    }

    func activeVersion(for tool: CatalogTool) -> String? {
        if let record = installed[tool.id] {
            if tool.effectiveRuntime == .builtin,
               let bundledVer = AppLifecycleManager.bundledManifest(for: tool.id)?.version,
               SemVer(bundledVer) >= SemVer(record.version) {
                return bundledVer
            }
            return record.version
        }
        if tool.effectiveRuntime == .builtin {
            return AppLifecycleManager.bundledManifest(for: tool.id)?.version ?? tool.version
        }
        return nil
    }

    func hasUpdate(for tool: CatalogTool) -> Bool {
        switch tool.effectiveRuntime {
        case .link, .native, .unknown:
            return false
        case .builtin:
            guard let activeVer = activeVersion(for: tool) else { return false }
            return SemVer(tool.version) > SemVer(activeVer)
        case .command, .app:
            guard let record = installed[tool.id] else { return false }
            return SemVer(tool.version) > SemVer(record.version)
        }
    }

    func resolveCommandModuleDir(for tool: CatalogTool) -> String? {
        AppLifecycleManager.resolveCommandModuleDir(for: tool, installedRecord: installed[tool.id])
    }

    func loadManifest(for tool: CatalogTool) -> ModuleManifest? {
        AppLifecycleManager.loadManifest(for: tool, installedRecord: installed[tool.id])
    }

    // MARK: - Zero-Wait Cold Start & ETag Incremental Sync

    func loadCatalogIfNeeded() async {
        pruneMissingInstalledRecords()

        guard let current = catalog, !current.tools.isEmpty else {
            await loadCatalog(autoUpdateIfEnabled: autoUpdateModules, silentBackground: false)
            return
        }

        Task(priority: .utility) {
            await HostAutoUpdater.shared.checkAndStageIfNeeded(hostInfo: current.latestHost)
        }

        // Stale-While-Revalidate：首帧 0ms 秒开本地缓存后，延迟 1.5s 在后台零打扰检查最新目录与无感更新
        let lastCheck = UserDefaults.standard.double(forKey: Self.lastAutoCheckAtKey)
        guard Date().timeIntervalSince1970 - lastCheck >= Self.autoCheckCooldownSeconds else { return }

        Task(priority: .utility) { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled, let self else { return }
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.lastAutoCheckAtKey)
            await self.loadCatalog(autoUpdateIfEnabled: self.autoUpdateModules, silentBackground: true)
        }
    }

    func loadCatalog(autoUpdateIfEnabled: Bool = true, silentBackground: Bool = false) async {
        if !silentBackground {
            isLoadingCatalog = true
            errorMessage = nil
        }
        defer {
            if !silentBackground { isLoadingCatalog = false }
        }

        let trimmedURL = catalogURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmedURL) else {
            if !silentBackground { errorMessage = "软件源地址格式无效：\(catalogURLString)" }
            return
        }

        do {
            let outcome = try await CatalogSignatureVerifier.fetchVerifiedCatalog(
                url: url,
                trimmedURL: trimmedURL,
                hasCachedCatalog: catalog != nil,
                savedETag: UserDefaults.standard.string(forKey: Self.catalogETagKey),
                urlSession: urlSession
            )

            let decoded: CatalogDocument
            switch outcome {
            case .notModified:
                if !silentBackground { statusBanner = "目录已是最新（304 零流量校验）" }
                if let currentHost = catalog?.latestHost {
                    await HostAutoUpdater.shared.checkAndStageIfNeeded(hostInfo: currentHost)
                }
                return
            case let .updated(doc, rawData, newETag):
                decoded = doc
                self.catalog = doc
                try? AtomicFileStore.write(rawData, to: catalogCacheURL)
                if let newETag { UserDefaults.standard.set(newETag, forKey: Self.catalogETagKey) }
            }

            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.lastAutoCheckAtKey)
            pruneMissingInstalledRecords()

            if autoUpdateIfEnabled && autoUpdateModules {
                let idleUpdatable = updatableTools.filter { tool in
                    !runningCommandToolIDs.contains(tool.id) &&
                    !(tool.effectiveRuntime == .app && isAppRunning(toolID: tool.id))
                }
                if !idleUpdatable.isEmpty {
                    for tool in idleUpdatable {
                        await install(tool: tool, silent: silentBackground)
                    }
                    if !silentBackground {
                        statusBanner = "已无感更新 \(idleUpdatable.count) 个模块"
                    }
                }
            }

            await HostAutoUpdater.shared.checkAndStageIfNeeded(hostInfo: decoded.latestHost)
        } catch {
            if !silentBackground {
                errorMessage = "加载模块目录失败：\(error.localizedDescription)"
            }
        }
    }

    // MARK: - Safe Install & Uninstall (Running-Process & CS_KILL Guards)

    func install(tool: CatalogTool, triggerSync: Bool = true, silent: Bool = false) async {
        guard !busyToolIDs.contains(tool.id) else { return }
        if runningCommandToolIDs.contains(tool.id) {
            if !silent { errorMessage = "「\(tool.name)」正在执行任务，请等待完成后再更新。" }
            return
        }

        busyToolIDs.insert(tool.id)
        if !silent { errorMessage = nil }
        defer { busyToolIDs.remove(tool.id) }

        do {
            try ensureDirectoriesExist()

            let wasRunning = tool.effectiveRuntime == .app && isAppRunning(toolID: tool.id)
            if wasRunning {
                let terminated = await AppLifecycleManager.requestGracefulQuitForApp(record: installed[tool.id])
                if !terminated {
                    throw NSError(
                        domain: "JoshBox",
                        code: 1009,
                        userInfo: [NSLocalizedDescriptionKey: "「\(tool.name)」正在运行中，请先退出该应用后再执行更新。"]
                    )
                }
            }

            let downloadURL = try CatalogSignatureVerifier.resolveDownloadURL(
                tool.downloadURL,
                catalogURLString: catalogURLString
            )
            let result = try await AppLifecycleManager.downloadVerifyAndInstallPackage(
                tool: tool,
                downloadURL: downloadURL,
                appsDir: appsDir,
                modulesDir: modulesDir,
                urlSession: urlSession
            )

            installed[tool.id] = InstalledToolRecord(
                id: tool.id,
                version: tool.version,
                kind: tool.kind,
                installedAt: Date(),
                installPath: result.installPath,
                appBundleName: result.appBundleName
            )
            saveInstalledIndex()
            if triggerSync { onModuleInstallChanged?(tool.id, true) }
            if !silent && wasRunning { openInstalledApp(toolID: tool.id) }
            if !silent { statusBanner = "已就绪「\(tool.name)」v\(tool.version)" }
        } catch {
            if !silent { errorMessage = "安装「\(tool.name)」失败：\(error.localizedDescription)" }
        }
    }

    func uninstall(toolID: String, triggerSync: Bool = true) {
        guard let record = installed[toolID] else { return }
        if runningCommandToolIDs.contains(toolID) {
            errorMessage = "该模块正在执行任务，请先停止或等待任务结束后再卸载。"
            return
        }
        if record.kind == .app && isAppRunning(toolID: toolID) {
            errorMessage = "该子应用正在运行中，请先退出应用后再卸载。"
            return
        }

        do {
            let url = URL(fileURLWithPath: record.installPath)
            if FileManager.default.fileExists(atPath: url.path) {
                if record.kind == .app {
                    AppLifecycleManager.unregisterLoginItemIfSupported(appURL: url)
                }
                try FileManager.default.removeItem(at: url)
            }
            installed.removeValue(forKey: toolID)
            saveInstalledIndex()
            if triggerSync { onModuleInstallChanged?(toolID, false) }
            statusBanner = "已卸载并清理本地文件"
        } catch {
            errorMessage = "卸载失败：\(error.localizedDescription)"
        }
    }

    func openInstalledApp(toolID: String) {
        AppLifecycleManager.openInstalledApp(toolID: toolID, record: installed[toolID]) { [weak self] msg in
            self?.errorMessage = msg
        }
    }

    @discardableResult
    func quitInstalledApp(toolID: String) async -> Bool {
        errorMessage = nil
        let terminated = await AppLifecycleManager.requestGracefulQuitForApp(record: installed[toolID])
        if terminated {
            statusBanner = "已退出应用"
        } else {
            errorMessage = "应用未能自动退出，请在其菜单栏中手动退出。"
        }
        return terminated
    }

    func isAppRunning(toolID: String) -> Bool {
        AppLifecycleManager.isAppRunning(record: installed[toolID])
    }

    func revealInFinder(tool: CatalogTool) {
        AppLifecycleManager.revealInFinder(
            installedRecord: installed[tool.id],
            fallbackBuiltinDir: resolveCommandModuleDir(for: tool)
        )
    }

    // MARK: - Local Persistence & Module Preferences

    private func ensureDirectoriesExist() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: supportDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: modulesDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: appsDir, withIntermediateDirectories: true)
    }

    private func saveInstalledIndex() {
        AppLifecycleManager.saveInstalledIndex(installed, to: installedIndexURL)
    }

    private func pruneMissingInstalledRecords() {
        if AppLifecycleManager.pruneMissingInstalledRecords(&installed) {
            saveInstalledIndex()
        }
    }

    func ensureModulePrefsLoaded() {
        guard !hasLoadedModulePrefs else { return }
        hasLoadedModulePrefs = true
        if let loaded = AppLifecycleManager.loadModulePrefs(from: modulePrefsURL) {
            self.modulePrefs = loaded
        }
    }

    func prefs(for toolID: String) -> [String: String] {
        ensureModulePrefsLoaded()
        return modulePrefs[toolID] ?? [:]
    }

    func updateModulePref(toolID: String, fieldID: String, value: String, triggerSync: Bool = true) {
        ensureModulePrefsLoaded()
        var dict = modulePrefs[toolID] ?? [:]
        if dict[fieldID] == value { return }
        dict[fieldID] = value
        modulePrefs[toolID] = dict
        try? AtomicFileStore.writeJSON(modulePrefs, to: modulePrefsURL)
        if triggerSync { onModulePrefChanged?(toolID, fieldID, value) }
    }

    func replaceModulePrefs(_ prefs: [String: [String: String]]) {
        hasLoadedModulePrefs = true
        self.modulePrefs = prefs
        try? AtomicFileStore.writeJSON(modulePrefs, to: modulePrefsURL)
    }

    func clearCatalogCache() {
        try? FileManager.default.removeItem(at: catalogCacheURL)
        UserDefaults.standard.removeObject(forKey: Self.catalogETagKey)
        self.catalog = CatalogSignatureVerifier.loadInitialCatalogZeroWait(catalogCacheURL: catalogCacheURL)
        statusBanner = "已重置本地目录缓存"
    }
}
