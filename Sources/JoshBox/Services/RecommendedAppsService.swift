import AppKit
import Foundation

struct RecommendedAppsDocument: Decodable {
    let schemaVersion: Int
    let platform: String
    let updatedAt: String
    let apps: [RecommendedApp]

    enum CodingKeys: String, CodingKey {
        case schemaVersion, platform, updatedAt, apps
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = (try? c.decode(Int.self, forKey: .schemaVersion)) ?? 1
        self.platform = (try? c.decode(String.self, forKey: .platform)) ?? "macos"
        self.updatedAt = (try? c.decode(String.self, forKey: .updatedAt)) ?? ""
        self.apps = (try? c.decode(LossyDecodableArray<RecommendedApp>.self, forKey: .apps).elements) ?? []
    }
}

struct RecommendedApp: Codable, Identifiable, Hashable {
    let id: String
    let name: String
    let category: String
    let summary: String
    let brewCask: String?
    let brewFormula: String?
    let downloadUrl: String?
    /// 可见范围：public（缺省）/ owner / retired，见 `JoshBoxAudience.ToolAudience`
    let audience: String?

    /// 包名不合规时返回原因（含字段名与原值），合规或没填返回 nil。
    var brewPackageProblem: String? {
        for (field, value) in [("brewCask", brewCask), ("brewFormula", brewFormula)] {
            guard let value, !value.isEmpty else { continue }
            if !InputGuards.isValidBrewPackageName(value) {
                return "\(field) 「\(value)」不是合规的 Homebrew 包名"
            }
        }
        return nil
    }

    var supportsOneClickBrew: Bool {
        (brewCask != nil && !(brewCask?.isEmpty ?? true)) ||
        (brewFormula != nil && !(brewFormula?.isEmpty ?? true))
    }
}

@MainActor
final class RecommendedAppsService: ObservableObject {
    @Published var apps: [RecommendedApp] = []
    @Published var isLoadingCatalog = false
    @Published var isInstalling = false
    @Published var installingAppID: String?
    @Published var installLogs = ""
    @Published var statusMessage: String?
    @Published var errorMessage: String?

    static let remoteCatalogURL = "https://joshlabs.app/joshbox/apps-mac.json"
    private static let etagKey = "joshbox.appsMacETag"

    static let categoryOrder: [String] = [
        "JoshLabs 自研全家桶",
        "AI 专栏",
        "输入法与效率",
        "通讯与办公",
        "浏览器与网络",
        "开发工具",
        "影音与设计"
    ]

    private let cacheURL: URL
    private var activeTask: Task<Void, Never>?

    private lazy var urlSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 20
        return URLSession(configuration: config)
    }()

    var brewPath: String? {
        for candidate in ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"] {
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        self.cacheURL = appSupport
            .appendingPathComponent("JoshBox", isDirectory: true)
            .appendingPathComponent("apps_mac_cache.json")

        self.apps = Self.loadInitialApps(cacheURL: cacheURL)
    }

    private static func loadInitialApps(cacheURL: URL) -> [RecommendedApp] {
        let cached: RecommendedAppsDocument? = {
            guard let data = try? Data(contentsOf: cacheURL) else { return nil }
            return try? JSONDecoder().decode(RecommendedAppsDocument.self, from: data)
        }()

        let bundled: RecommendedAppsDocument? = {
            if let bURL = Bundle.main.url(forResource: "apps-mac", withExtension: "json"),
               let data = try? Data(contentsOf: bURL),
               let doc = try? JSONDecoder().decode(RecommendedAppsDocument.self, from: data) {
                return doc
            }
            let devURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent("Sources/JoshBox/apps-mac.json")
            if let data = try? Data(contentsOf: devURL),
               let doc = try? JSONDecoder().decode(RecommendedAppsDocument.self, from: data) {
                return doc
            }
            return nil
        }()

        if let c = cached, !c.apps.isEmpty {
            if let b = bundled, b.updatedAt > c.updatedAt, !b.apps.isEmpty {
                return b.apps
            }
            return c.apps
        }
        return bundled?.apps ?? []
    }

    func cancelActive() {
        activeTask?.cancel()
        activeTask = nil
        isInstalling = false
        installingAppID = nil
    }

    func refreshFromRemote() async {
        isLoadingCatalog = true
        errorMessage = nil
        statusMessage = nil
        defer { isLoadingCatalog = false }

        guard let url = URL(string: Self.remoteCatalogURL) else { return }
        do {
            var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
            if !apps.isEmpty, let etag = UserDefaults.standard.string(forKey: Self.etagKey) {
                req.setValue(etag, forHTTPHeaderField: "If-None-Match")
            }
            let (data, response) = try await urlSession.data(for: req)
            if let http = response as? HTTPURLResponse {
                if http.statusCode == 304 {
                    statusMessage = "常用软件清单已是最新"
                    return
                }
                if !(200...299).contains(http.statusCode) {
                    throw NSError(domain: "JoshBoxApps", code: http.statusCode, userInfo: [
                        NSLocalizedDescriptionKey: "拉取软件清单失败 (HTTP \(http.statusCode))"
                    ])
                }
                if let newETag = http.value(forHTTPHeaderField: "ETag") {
                    UserDefaults.standard.set(newETag, forKey: Self.etagKey)
                }
            }
            let doc = try JSONDecoder().decode(RecommendedAppsDocument.self, from: data)
            guard !doc.apps.isEmpty else { return }
            self.apps = doc.apps
            try? AtomicFileStore.write(data, to: cacheURL)
            statusMessage = "已更新常用软件清单（共 \(doc.apps.count) 款）"
        } catch {
            errorMessage = "刷新在线清单失败（当前展示本地离线清单）：\(error.localizedDescription)"
        }
    }

    func installApps(_ targets: [RecommendedApp]) {
        guard !targets.isEmpty, !isInstalling else { return }
        isInstalling = true
        errorMessage = nil
        statusMessage = nil
        installLogs = ""

        activeTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.isInstalling = false
                self.installingAppID = nil
            }

            let brew = self.brewPath
            var successCount = 0
            var openedWebCount = 0
            var rejectedCount = 0

            for (idx, app) in targets.enumerated() {
                if Task.isCancelled {
                    self.appendLog("\n⚠ 已取消后续安装。\n")
                    break
                }
                self.installingAppID = app.id
                self.appendLog("▶ [\(idx + 1)/\(targets.count)] 正在处理「\(app.name)」…\n")

                if let problem = app.brewPackageProblem {
                    InputGuards.log.error("拒绝安装推荐应用 \(app.id, privacy: .public)：\(problem, privacy: .public)")
                    self.appendLog("✗ 「\(app.name)」的安装信息不合规（\(problem)），已拒绝安装。\n\n")
                    rejectedCount += 1
                    continue
                }

                if let brew, let cask = app.brewCask, !cask.isEmpty {
                    let res = await ActionRunner.shared.runExecutable(
                        executablePath: brew,
                        arguments: ["install", "--cask", cask],
                        environment: ["HOMEBREW_NO_AUTO_UPDATE": "1", "HOMEBREW_NO_ENV_HINTS": "1"],
                        workingDirectory: FileManager.default.homeDirectoryForCurrentUser.path
                    ) { [weak self] chunk in
                        Task { @MainActor [weak self] in
                            self?.appendLog(chunk)
                        }
                    }
                    if res.exitCode == 0 {
                        successCount += 1
                        self.appendLog("✓ 「\(app.name)」安装完成\n\n")
                    } else {
                        self.appendLog("✗ Brew 安装退出码 \(res.exitCode)，可点官网获取正版安装包。\n\n")
                    }
                } else if let brew, let formula = app.brewFormula, !formula.isEmpty {
                    let res = await ActionRunner.shared.runExecutable(
                        executablePath: brew,
                        arguments: ["install", formula],
                        environment: ["HOMEBREW_NO_AUTO_UPDATE": "1", "HOMEBREW_NO_ENV_HINTS": "1"],
                        workingDirectory: FileManager.default.homeDirectoryForCurrentUser.path
                    ) { [weak self] chunk in
                        Task { @MainActor [weak self] in
                            self?.appendLog(chunk)
                        }
                    }
                    if res.exitCode == 0 {
                        successCount += 1
                        self.appendLog("✓ 「\(app.name)」安装完成\n\n")
                    } else {
                        self.appendLog("✗ Brew 安装退出码 \(res.exitCode)\n\n")
                    }
                } else if let raw = app.downloadUrl, let url = URL(string: raw) {
                    NSWorkspace.shared.open(url)
                    openedWebCount += 1
                    let reason = brew == nil ? "本机未检测到 Homebrew，已打开官方正版下载页" : "已为你打开官方正版下载页"
                    self.appendLog("🌐 \(reason)：\(raw)\n\n")
                } else {
                    self.appendLog("⚠ 未配置安装方式\n\n")
                }
            }

            if rejectedCount > 0 {
                self.errorMessage = "有 \(rejectedCount) 款软件的安装信息不合规，已拒绝安装，详见安装日志。"
            }

            if !Task.isCancelled {
                if successCount > 0 && openedWebCount > 0 {
                    self.statusMessage = "已一键安装 \(successCount) 款，另打开 \(openedWebCount) 个官网下载页"
                } else if successCount > 0 {
                    self.statusMessage = "已成功安装 \(successCount) 款软件"
                } else if openedWebCount > 0 {
                    self.statusMessage = "已为你打开 \(openedWebCount) 个官方正版下载页"
                }
            }
        }
    }

    func openHomepage(_ app: RecommendedApp) {
        guard let raw = app.downloadUrl, let url = URL(string: raw) else { return }
        NSWorkspace.shared.open(url)
    }

    private func appendLog(_ text: String) {
        installLogs += text
        if installLogs.count > 65_536 {
            let idx = installLogs.index(installLogs.endIndex, offsetBy: -65_536)
            installLogs = String(installLogs[idx...])
        }
    }
}
