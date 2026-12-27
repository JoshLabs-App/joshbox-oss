import AppKit
import CryptoKit
import Darwin
import Foundation

/// macOS 主壳静默无感自更新引擎（Chrome / Linear 同款：后台静默预下载 -> SHA-256 + CodeSign + TeamID 三重验签 -> 关窗退出自动替换或一键秒重启）
@MainActor
final class HostAutoUpdater: ObservableObject {
    static let shared = HostAutoUpdater()

    @Published private(set) var stagedVersion: String?
    @Published private(set) var isDownloadingUpdate = false

    nonisolated(unsafe) private(set) var stagedAppPathForTermination: String?
    nonisolated(unsafe) private(set) var targetAppPathForTermination: String?

    nonisolated private static let expectedBundleID = "com.joshlabs.joshbox"
    nonisolated private static let autoSelfUpdateKey = "joshbox.autoUpdateHost"

    @Published var autoUpdateHost: Bool {
        didSet {
            UserDefaults.standard.set(autoUpdateHost, forKey: Self.autoSelfUpdateKey)
        }
    }

    private lazy var urlSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 60
        return URLSession(configuration: config)
    }()

    private init() {
        if UserDefaults.standard.object(forKey: Self.autoSelfUpdateKey) == nil {
            self.autoUpdateHost = true
        } else {
            self.autoUpdateHost = UserDefaults.standard.bool(forKey: Self.autoSelfUpdateKey)
        }
    }

    var currentAppVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.3.0"
    }

    /// 检查并静默预下载主壳更新（全程不弹窗、不阻塞用户操作）
    func checkAndStageIfNeeded(hostInfo: LatestHostInfo?) async {
        guard autoUpdateHost,
              !isDownloadingUpdate,
              let info = hostInfo,
              SemVer(info.version) > SemVer(currentAppVersion),
              stagedVersion != info.version,
              let rawZipURL = info.macAppZipURL,
              let zipURL = URL(string: rawZipURL),
              let expectedSha = info.macSha256?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              expectedSha.count == 64 else {
            return
        }

        let currentAppURL = Bundle.main.bundleURL.standardizedFileURL
        // 仅当运行在真实的 .app 包内且父目录可写（非只读 DMG 卷 /Volumes/...）时启用无感替换
        guard currentAppURL.pathExtension == "app",
              !currentAppURL.path.hasPrefix("/Volumes/"),
              FileManager.default.isWritableFile(atPath: currentAppURL.deletingLastPathComponent().path) else {
            return
        }

        isDownloadingUpdate = true
        defer { isDownloadingUpdate = false }

        do {
            let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
            let stageRoot = caches
                .appendingPathComponent("com.joshlabs.joshbox", isDirectory: true)
                .appendingPathComponent("staged-host-\(info.version)", isDirectory: true)
            let stagedApp = stageRoot.appendingPathComponent("JoshBox.app", isDirectory: true)

            // 若上次已下载并验签好同一版本，直接就绪不重复费流量
            if FileManager.default.fileExists(atPath: stagedApp.path),
               Self.verifyAppBundleSecurity(candidateApp: stagedApp, currentApp: currentAppURL, requiredVersion: info.version) {
                self.stagedAppPathForTermination = stagedApp.path
                self.targetAppPathForTermination = currentAppURL.path
                self.stagedVersion = info.version
                return
            }

            try? FileManager.default.removeItem(at: stageRoot)
            try FileManager.default.createDirectory(at: stageRoot, withIntermediateDirectories: true)

            let zipData: Data
            if zipURL.isFileURL {
                zipData = try Data(contentsOf: zipURL)
            } else {
                let (fetched, resp) = try await urlSession.data(from: zipURL)
                guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                    return
                }
                zipData = fetched
            }

            // 安全门禁 1：强制比对由 Ed25519 目录签名保护的 SHA-256
            let actualSha = SHA256.hash(data: zipData).map { String(format: "%02x", $0) }.joined()
            guard actualSha == expectedSha else {
                try? FileManager.default.removeItem(at: stageRoot)
                return
            }

            let archiveFile = stageRoot.appendingPathComponent("host.zip")
            try AtomicFileStore.write(zipData, to: archiveFile)

            let extracted = try await Self.extractZip(archiveURL: archiveFile, into: stageRoot)
            try? FileManager.default.removeItem(at: archiveFile)
            guard extracted else {
                try? FileManager.default.removeItem(at: stageRoot)
                return
            }

            // 安全门禁 2 & 3：校验 BundleID、版本号、Apple CodeSign 严格完整性与开发者 TeamIdentifier 一致性
            guard FileManager.default.fileExists(atPath: stagedApp.path),
                  Self.verifyAppBundleSecurity(candidateApp: stagedApp, currentApp: currentAppURL, requiredVersion: info.version) else {
                try? FileManager.default.removeItem(at: stageRoot)
                return
            }

            // 清理可能残留的更早期版本暂存目录
            Self.pruneOtherStagedDirs(keeping: stageRoot.lastPathComponent, under: stageRoot.deletingLastPathComponent())

            self.stagedAppPathForTermination = stagedApp.path
            self.targetAppPathForTermination = currentAppURL.path
            self.stagedVersion = info.version
        } catch {
            // 后台无感更新静默容错，绝不弹窗干扰用户手头工作；下次启动自动重试
        }
    }

    /// 用户主动点击「重启生效」：派生原子替换守护命令并立即重启新版本
    func applyAndRelaunchNow() {
        guard let staged = stagedAppPathForTermination,
              let target = targetAppPathForTermination,
              FileManager.default.fileExists(atPath: staged) else {
            return
        }
        // 清空标记避免 applicationWillTerminate 重复触发
        stagedAppPathForTermination = nil
        Self.spawnDetachedSwapHelper(stagedAppPath: staged, targetAppPath: target, relaunch: true)
        NSApplication.shared.terminate(nil)
    }

    /// 关窗自然退出时在 NSApplicationDelegate.applicationWillTerminate 中调用：等当前进程退出后静默完成换新，下次点开即最新版
    nonisolated func applyStagedUpdateOnQuitIfReady() {
        guard let staged = stagedAppPathForTermination,
              let target = targetAppPathForTermination,
              FileManager.default.fileExists(atPath: staged) else {
            return
        }
        stagedAppPathForTermination = nil
        Self.spawnDetachedSwapHelper(stagedAppPath: staged, targetAppPath: target, relaunch: false)
    }

    // MARK: - Detached Atomic Swap & Cryptographic Bundle Verification

    nonisolated static func spawnDetachedSwapHelper(stagedAppPath: String, targetAppPath: String, relaunch: Bool) {
        let currentPID = getpid()
        // 独立进程组后台脚本：等待旧 PID 彻底退出 -> 备份旧 .app -> 原子移入新 .app -> 失败自动回滚 -> 可选重开
        let script = """
        PID="$1"
        STAGED="$2"
        TARGET="$3"
        RELAUNCH="$4"
        STAGE_PARENT="$(dirname "$STAGED")"
        BAK="${TARGET}.bak-$$"

        for _ in $(seq 1 40); do
          kill -0 "$PID" 2>/dev/null || break
          sleep 0.1
        done

        [ -d "$STAGED" ] || exit 0
        rm -rf "$BAK" 2>/dev/null || true
        if [ -d "$TARGET" ]; then
          mv "$TARGET" "$BAK" || exit 1
        fi
        if mv "$STAGED" "$TARGET"; then
          xattr -dr com.apple.quarantine "$TARGET" 2>/dev/null || true
          rm -rf "$BAK" "$STAGE_PARENT" 2>/dev/null || true
          if [ "$RELAUNCH" = "1" ]; then
            /usr/bin/open "$TARGET"
          fi
        else
          [ -d "$BAK" ] && mv "$BAK" "$TARGET"
          exit 1
        fi
        """

        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP))
        posix_spawnattr_setpgroup(&attr, 0)

        var fileActions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&fileActions)
        defer { posix_spawn_file_actions_destroy(&fileActions) }
        "/dev/null".withCString { devNull in
            _ = posix_spawn_file_actions_addopen(&fileActions, STDIN_FILENO, devNull, O_RDONLY, 0)
            _ = posix_spawn_file_actions_addopen(&fileActions, STDOUT_FILENO, devNull, O_WRONLY, 0)
            _ = posix_spawn_file_actions_addopen(&fileActions, STDERR_FILENO, devNull, O_WRONLY, 0)
        }

        let argv = [
            "/bin/sh", "-c", script, "joshbox-updater",
            "\(currentPID)", stagedAppPath, targetAppPath, relaunch ? "1" : "0"
        ]
        let cArgs = argv.map { strdup($0) } + [nil]
        let envStrings = ProcessInfo.processInfo.environment.map { "\($0.key)=\($0.value)" }
        let cEnvs = envStrings.map { strdup($0) } + [nil]
        defer {
            for p in cArgs where p != nil { free(p) }
            for p in cEnvs where p != nil { free(p) }
        }

        var pid: pid_t = 0
        _ = posix_spawn(&pid, "/bin/sh", &fileActions, &attr, cArgs, cEnvs)
    }

    nonisolated static func verifyAppBundleSecurity(candidateApp: URL, currentApp: URL, requiredVersion: String) -> Bool {
        let plistURL = candidateApp.appendingPathComponent("Contents/Info.plist")
        guard let plistData = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any],
              let bundleID = plist["CFBundleIdentifier"] as? String,
              bundleID == expectedBundleID,
              let ver = plist["CFBundleShortVersionString"] as? String,
              ver == requiredVersion else {
            return false
        }

        // 1. 验证代码签名完整性
        guard runCodesignVerify(appPath: candidateApp.path) else {
            return false
        }

        // 2. 若当前主程序拥有正式 Apple Developer TeamIdentifier，强制要求新包 TeamIdentifier 严格一致
        if let currentTeam = readTeamIdentifier(appPath: currentApp.path), !currentTeam.isEmpty, currentTeam != "not set" {
            guard let candidateTeam = readTeamIdentifier(appPath: candidateApp.path),
                  candidateTeam == currentTeam else {
                return false
            }
        }
        return true
    }

    private nonisolated static func runCodesignVerify(appPath: String) -> Bool {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        proc.arguments = ["--verify", "--deep", "--strict", appPath]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus == 0
        } catch {
            return false
        }
    }

    private nonisolated static func readTeamIdentifier(appPath: String) -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        proc.arguments = ["-dv", appPath]
        let errPipe = Pipe()
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = errPipe
        do {
            try proc.run()
            let data = errPipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0, let text = String(data: data, encoding: .utf8) else { return nil }
            for line in text.components(separatedBy: .newlines) where line.hasPrefix("TeamIdentifier=") {
                return String(line.dropFirst("TeamIdentifier=".count)).trimmingCharacters(in: .whitespaces)
            }
            return nil
        } catch {
            return nil
        }
    }

    private nonisolated static func extractZip(archiveURL: URL, into destination: URL) async throws -> Bool {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
                proc.arguments = ["-xk", archiveURL.path, destination.path]
                do {
                    try proc.run()
                    proc.waitUntilExit()
                    continuation.resume(returning: proc.terminationStatus == 0)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private nonisolated static func pruneOtherStagedDirs(keeping keepName: String, under parent: URL) {
        guard let items = try? FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil) else { return }
        for item in items where item.lastPathComponent.hasPrefix("staged-host-") && item.lastPathComponent != keepName {
            try? FileManager.default.removeItem(at: item)
        }
    }
}
