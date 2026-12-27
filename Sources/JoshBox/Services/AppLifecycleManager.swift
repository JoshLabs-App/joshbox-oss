import AppKit
import CryptoKit
import Foundation

enum AppLifecycleManager {
    // MARK: - Module Directory & Manifest Resolution

    static func bundledManifest(for toolID: String) -> ModuleManifest? {
        if let bURL = Bundle.main.resourceURL?
            .appendingPathComponent("BuiltinModules", isDirectory: true)
            .appendingPathComponent(toolID, isDirectory: true)
            .appendingPathComponent("tool.json"),
           let data = try? Data(contentsOf: bURL),
           let m = try? JSONDecoder().decode(ModuleManifest.self, from: data) {
            return m
        }
        return nil
    }

    /// 解析命令模块实际运行目录（优先取版本更高的已热更目录，否则使用主包内置 BuiltinModules）
    static func resolveCommandModuleDir(for tool: CatalogTool, installedRecord: InstalledToolRecord?) -> String? {
        let fm = FileManager.default
        let bundledURL = Bundle.main.resourceURL?
            .appendingPathComponent("BuiltinModules", isDirectory: true)
            .appendingPathComponent(tool.id, isDirectory: true)

        if let record = installedRecord, fm.fileExists(atPath: record.installPath) {
            if let bURL = bundledURL,
               fm.fileExists(atPath: bURL.appendingPathComponent("tool.json").path),
               let bVer = bundledManifest(for: tool.id)?.version,
               SemVer(bVer) > SemVer(record.version) {
                return bURL.path
            }
            return record.installPath
        }

        if let bURL = bundledURL, fm.fileExists(atPath: bURL.appendingPathComponent("tool.json").path) {
            return bURL.path
        }

        // 开发态直接运行 swift run 时的工作区回退路径
        let devFallback = URL(fileURLWithPath: fm.currentDirectoryPath)
            .appendingPathComponent("Modules", isDirectory: true)
            .appendingPathComponent(tool.id, isDirectory: true)
        if fm.fileExists(atPath: devFallback.appendingPathComponent("tool.json").path) {
            return devFallback.path
        }

        return nil
    }

    static func loadManifest(for tool: CatalogTool, installedRecord: InstalledToolRecord?) -> ModuleManifest? {
        guard let dir = resolveCommandModuleDir(for: tool, installedRecord: installedRecord) else { return nil }
        let manifestURL = URL(fileURLWithPath: dir).appendingPathComponent("tool.json")
        guard let data = try? Data(contentsOf: manifestURL) else { return nil }
        return try? JSONDecoder().decode(ModuleManifest.self, from: data)
    }

    // MARK: - Local Index & Preferences Persistence

    static func loadInstalledIndex(from url: URL) -> [String: InstalledToolRecord]? {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(LossyDecodableArray<InstalledToolRecord>.self, from: data) else {
            return nil
        }
        return InputGuards.indexKeepingFirst(decoded.elements, source: "已安装索引") { $0.id }
    }

    static func saveInstalledIndex(_ installed: [String: InstalledToolRecord], to url: URL) {
        let list = Array(installed.values).sorted { $0.id < $1.id }
        try? AtomicFileStore.writeJSON(list, to: url)
    }

    static func pruneMissingInstalledRecords(_ installed: inout [String: InstalledToolRecord]) -> Bool {
        var changed = false
        for (id, record) in installed where !FileManager.default.fileExists(atPath: record.installPath) {
            installed.removeValue(forKey: id)
            changed = true
        }
        return changed
    }

    static func loadModulePrefs(from url: URL) -> [String: [String: String]]? {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([String: [String: String]].self, from: data) else {
            return nil
        }
        return decoded
    }

    // MARK: - Sub-App Process Lifecycle & Finder Integration

    static func isAppRunning(record: InstalledToolRecord?, excludingPID: pid_t? = nil) -> Bool {
        guard let record, record.kind == .app else { return false }
        let targetPath = URL(fileURLWithPath: record.installPath).standardizedFileURL.path
        return NSWorkspace.shared.runningApplications.contains { app in
            if let excludingPID, app.processIdentifier == excludingPID { return false }
            return !app.isTerminated && app.bundleURL?.standardizedFileURL.path == targetPath
        }
    }

    /// 判断 NSWorkspace 启动/退出通知是否命中目标子应用（缺失 bundleURL 时保守返回 true 触发重查）
    static func matchesWorkspaceAppNotification(_ notification: Notification, record: InstalledToolRecord) -> Bool {
        guard record.kind == .app else { return false }
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
            return true
        }
        guard let bundlePath = app.bundleURL?.standardizedFileURL.path else {
            return true
        }
        let targetPath = URL(fileURLWithPath: record.installPath).standardizedFileURL.path
        return bundlePath == targetPath
    }

    /// 启动前校验：记录里的 appBundleName 不合规就不启动，返回给用户看的原因。
    static func launchBlockReason(record: InstalledToolRecord?) -> String? {
        guard let problem = InputGuards.appBundleNameProblem(record?.appBundleName) else { return nil }
        InputGuards.log.error("拒绝启动 \(record?.id ?? "?", privacy: .public)：\(problem, privacy: .public)")
        return "启动失败：\(problem)，已拒绝启动该工具。"
    }

    static func openInstalledApp(
        toolID: String,
        record: InstalledToolRecord?,
        onError: @escaping @MainActor (String) -> Void
    ) {
        guard let record, record.kind == .app else { return }
        if let reason = launchBlockReason(record: record) {
            Task { @MainActor in onError(reason) }
            return
        }
        if toolID == "omb-usage-monitor" && isAppRunning(record: record) {
            DistributedNotificationCenter.default().post(
                name: Notification.Name("com.joshbox.omb-usage-monitor.openPopover"),
                object: nil
            )
        }
        let appURL = URL(fileURLWithPath: record.installPath)
        let config = NSWorkspace.OpenConfiguration()
        NSWorkspace.shared.openApplication(at: appURL, configuration: config) { _, error in
            if let error {
                Task { @MainActor in
                    onError("启动失败：\(error.localizedDescription)")
                }
            }
        }
    }

    static func requestGracefulQuitForApp(record: InstalledToolRecord?) async -> Bool {
        guard let record else { return true }
        let targetPath = URL(fileURLWithPath: record.installPath).standardizedFileURL.path
        for app in NSWorkspace.shared.runningApplications where app.bundleURL?.standardizedFileURL.path == targetPath {
            app.terminate()
        }
        for _ in 0..<25 {
            if !isAppRunning(record: record) { return true }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return !isAppRunning(record: record)
    }

    static func revealInFinder(installedRecord: InstalledToolRecord?, fallbackBuiltinDir: String?) {
        if let record = installedRecord {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: record.installPath)])
        } else if let builtinDir = fallbackBuiltinDir {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: builtinDir)])
        }
    }

    /// 卸载子应用前清理其 SMAppService 开机自启项（仅对显式声明支持的子应用同步执行，绝不阻塞卸载）
    static func unregisterLoginItemIfSupported(appURL: URL) {
        guard let bundle = Bundle(url: appURL),
              let info = bundle.infoDictionary,
              let executableURL = bundle.executableURL,
              FileManager.default.isExecutableFile(atPath: executableURL.path) else { return }

        let supportsFlag = (info["JoshBoxSupportsUnregisterLoginItem"] as? Bool) == true
        let isOMBMonitor = (info["CFBundleIdentifier"] as? String) == "com.joshlabs.omb-usage-monitor"
        guard supportsFlag || isOMBMonitor else { return }

        let proc = Process()
        proc.executableURL = executableURL
        proc.arguments = ["--unregister-login-item"]
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()
        do {
            try proc.run()
            let deadline = Date().addingTimeInterval(2.0)
            while proc.isRunning && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.05)
            }
            if proc.isRunning {
                proc.terminate()
            }
        } catch {
            // 清理自启项失败不阻断卸载
        }
    }

    // MARK: - Verified Archive Download, Extraction & Atomic Install

    static func downloadVerifyAndInstallPackage(
        tool: CatalogTool,
        downloadURL: URL,
        appsDir: URL,
        modulesDir: URL,
        urlSession: URLSession
    ) async throws -> (installPath: String, appBundleName: String?) {
        if let problem = InputGuards.appBundleNameProblem(tool.appBundleName) {
            InputGuards.log.error("拒绝安装 \(tool.id, privacy: .public)：\(problem, privacy: .public)")
            throw makeError("\(problem)，已拒绝安装。", code: 1010)
        }

        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("joshbox-install-\(tool.id)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let archiveURL = tmpRoot.appendingPathComponent("package.zip")
        let archiveData: Data
        if downloadURL.isFileURL {
            archiveData = try Data(contentsOf: downloadURL)
        } else {
            let (fetched, response) = try await urlSession.data(from: downloadURL)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                throw makeError("下载失败 (HTTP \(http.statusCode))", code: http.statusCode)
            }
            archiveData = fetched
        }

        let actualHash = SHA256.hash(data: archiveData).map { String(format: "%02x", $0) }.joined()
        if actualHash.lowercased() != tool.sha256.lowercased() {
            throw makeError("安全校验失败（SHA-256 不匹配），已拒绝安装。", code: 1001)
        }

        try AtomicFileStore.write(archiveData, to: archiveURL)

        let extractDir = tmpRoot.appendingPathComponent("extracted", isDirectory: true)
        try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)
        try await extractArchive(archiveURL: archiveURL, destination: extractDir)

        if tool.effectiveRuntime == .app {
            let appURL = try findAppBundle(in: extractDir, preferredName: tool.appBundleName)
            let resolvedAppBundleName = appURL.lastPathComponent
            let destURL = appsDir.appendingPathComponent(appURL.lastPathComponent, isDirectory: true)
            try atomicReplaceDirectory(from: appURL, to: destURL)
            return (destURL.path, resolvedAppBundleName)
        } else {
            let payloadDir = resolveModulePayloadDir(in: extractDir)
            let destURL = modulesDir.appendingPathComponent(tool.id, isDirectory: true)
            try atomicReplaceDirectory(from: payloadDir, to: destURL)
            ensureScriptsExecutable(in: destURL)
            return (destURL.path, tool.appBundleName)
        }
    }

    static func extractArchive(archiveURL: URL, destination: URL) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
                proc.arguments = ["-xk", archiveURL.path, destination.path]
                do {
                    try proc.run()
                    proc.waitUntilExit()
                    if proc.terminationStatus == 0 {
                        continuation.resume()
                    } else {
                        continuation.resume(throwing: NSError(
                            domain: "JoshBox",
                            code: Int(proc.terminationStatus),
                            userInfo: [NSLocalizedDescriptionKey: "解压失败 (ditto code \(proc.terminationStatus))"]
                        ))
                    }
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    static func findAppBundle(in dir: URL, preferredName: String?) throws -> URL {
        let fm = FileManager.default
        if let preferredName {
            let direct = dir.appendingPathComponent(preferredName)
            if fm.fileExists(atPath: direct.path) { return direct }
        }
        let items = try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        if let app = items.first(where: { $0.pathExtension == "app" }) {
            return app
        }
        for sub in items {
            if let nested = try? fm.contentsOfDirectory(at: sub, includingPropertiesForKeys: nil),
               let app = nested.first(where: { $0.pathExtension == "app" }) {
                return app
            }
        }
        throw makeError("安装包内未找到 .app 程序", code: 1004)
    }

    static func resolveModulePayloadDir(in extractDir: URL) -> URL {
        let fm = FileManager.default
        if fm.fileExists(atPath: extractDir.appendingPathComponent("tool.json").path) {
            return extractDir
        }
        if let items = try? fm.contentsOfDirectory(at: extractDir, includingPropertiesForKeys: nil) {
            for item in items where item.lastPathComponent != "__MACOSX" {
                if fm.fileExists(atPath: item.appendingPathComponent("tool.json").path) {
                    return item
                }
            }
        }
        return extractDir
    }

    static func atomicReplaceDirectory(from source: URL, to destination: URL) throws {
        let fm = FileManager.default
        let backup = destination.deletingLastPathComponent()
            .appendingPathComponent(".\(destination.lastPathComponent).bak-\(UUID().uuidString)")
        let hadExisting = fm.fileExists(atPath: destination.path)
        if hadExisting {
            try fm.moveItem(at: destination, to: backup)
        }
        do {
            try fm.moveItem(at: source, to: destination)
            if hadExisting {
                try? fm.removeItem(at: backup)
            }
        } catch {
            if hadExisting && !fm.fileExists(atPath: destination.path) {
                try? fm.moveItem(at: backup, to: destination)
            }
            throw error
        }
    }

    static func ensureScriptsExecutable(in dir: URL) {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }
        for item in items where item.pathExtension == "sh" || item.pathExtension == "command" || item.pathExtension == "py" {
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: item.path)
        }
    }

    private static func makeError(_ message: String, code: Int) -> NSError {
        NSError(domain: "JoshBox", code: code, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
