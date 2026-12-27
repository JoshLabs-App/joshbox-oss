import Darwin
import Foundation

struct CommandRunResult: Sendable {
    let exitCode: Int32
    let output: String
}

/// 后台日志节流合并器：按 50ms 窗口批量上屏，防止高频输出打爆 @MainActor 与 SwiftUI 布局引擎
private final class LogCoalescer: @unchecked Sendable {
    private let lock = NSLock()
    private var pending = ""
    private var fullOutput = ""
    private var timer: DispatchSourceTimer?
    private let onFlush: @Sendable (String) -> Void
    private static let maxRetainedChars = 131_072

    init(onFlush: @escaping @Sendable (String) -> Void) {
        self.onFlush = onFlush
        let t = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        t.schedule(deadline: .now() + .milliseconds(50), repeating: .milliseconds(50))
        t.setEventHandler { [weak self] in
            self?.flushPending()
        }
        t.resume()
        self.timer = t
    }

    func append(_ chunk: String) {
        guard !chunk.isEmpty else { return }
        lock.lock()
        pending += chunk
        fullOutput += chunk
        if fullOutput.count > Self.maxRetainedChars {
            let overflow = fullOutput.count - Self.maxRetainedChars
            let idx = fullOutput.index(fullOutput.startIndex, offsetBy: overflow)
            fullOutput = String(fullOutput[idx...])
        }
        lock.unlock()
    }

    func finish() -> String {
        timer?.cancel()
        timer = nil
        flushPending()
        lock.lock()
        let out = fullOutput
        lock.unlock()
        return out
    }

    private func flushPending() {
        lock.lock()
        guard !pending.isEmpty else {
            lock.unlock()
            return
        }
        let batch = pending
        pending.removeAll(keepingCapacity: true)
        lock.unlock()
        onFlush(batch)
    }
}

/// 线程安全的进程组句柄：支持取消时连同全部子孙进程一并安全回收（杜绝后台孤儿进程）
private final class ProcessGroupBox: @unchecked Sendable {
    private let lock = NSLock()
    private var pid: pid_t = 0
    private var isCancelled = false

    func register(pid newPid: pid_t) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if isCancelled {
            return false
        }
        self.pid = newPid
        return true
    }

    var cancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isCancelled
    }

    func terminateGroup() {
        lock.lock()
        isCancelled = true
        let target = pid
        lock.unlock()
        guard target > 0 else { return }

        // 向独立进程组 (-pgid) 发送 SIGTERM；1.2 秒后若仍存活则升级为 SIGKILL
        _ = Darwin.kill(-target, SIGTERM)
        _ = Darwin.kill(target, SIGTERM)
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.2) {
            if Darwin.kill(target, 0) == 0 {
                _ = Darwin.kill(-target, SIGKILL)
                _ = Darwin.kill(target, SIGKILL)
            }
        }
    }
}

final class ActionRunner: Sendable {
    static let shared = ActionRunner()

    func run(
        scriptPath: String,
        arguments: [String],
        environment: [String: String],
        requiresAdmin: Bool,
        workingDirectory: String,
        timeoutSeconds: TimeInterval = 900,
        onOutput: @escaping @Sendable (String) -> Void
    ) async -> CommandRunResult {
        if requiresAdmin {
            return await runWithAdminPrivileges(
                scriptPath: scriptPath,
                arguments: arguments,
                environment: environment,
                onOutput: onOutput
            )
        }
        return await runIsolatedProcessGroup(
            executablePath: "/bin/bash",
            arguments: [scriptPath] + arguments,
            environment: environment,
            workingDirectory: workingDirectory,
            timeoutSeconds: timeoutSeconds,
            onOutput: onOutput
        )
    }

    func runExecutable(
        executablePath: String,
        arguments: [String],
        environment: [String: String],
        workingDirectory: String,
        timeoutSeconds: TimeInterval = 1800,
        onOutput: @escaping @Sendable (String) -> Void
    ) async -> CommandRunResult {
        await runIsolatedProcessGroup(
            executablePath: executablePath,
            arguments: arguments,
            environment: environment,
            workingDirectory: workingDirectory,
            timeoutSeconds: timeoutSeconds,
            onOutput: onOutput
        )
    }

    private func runIsolatedProcessGroup(
        executablePath: String,
        arguments: [String],
        environment: [String: String],
        workingDirectory: String,
        timeoutSeconds: TimeInterval,
        onOutput: @escaping @Sendable (String) -> Void
    ) async -> CommandRunResult {
        let pgBox = ProcessGroupBox()

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    if pgBox.cancelled || Task.isCancelled {
                        continuation.resume(returning: CommandRunResult(exitCode: -2, output: ""))
                        return
                    }

                    let coalescer = LogCoalescer(onFlush: onOutput)
                    var pipeFDs: [Int32] = [0, 0]
                    guard Darwin.pipe(&pipeFDs) == 0 else {
                        let msg = "执行失败：无法创建进程通信管道\n"
                        onOutput(msg)
                        continuation.resume(returning: CommandRunResult(exitCode: -1, output: msg))
                        return
                    }
                    let readFD = pipeFDs[0]
                    let writeFD = pipeFDs[1]

                    var fileActions: posix_spawn_file_actions_t?
                    posix_spawn_file_actions_init(&fileActions)
                    defer { posix_spawn_file_actions_destroy(&fileActions) }
                    posix_spawn_file_actions_addclose(&fileActions, readFD)
                    posix_spawn_file_actions_adddup2(&fileActions, writeFD, STDOUT_FILENO)
                    posix_spawn_file_actions_adddup2(&fileActions, writeFD, STDERR_FILENO)
                    posix_spawn_file_actions_addclose(&fileActions, writeFD)
                    _ = workingDirectory.withCString { cwdPtr in
                        posix_spawn_file_actions_addchdir_np(&fileActions, cwdPtr)
                    }

                    var attr: posix_spawnattr_t?
                    posix_spawnattr_init(&attr)
                    defer { posix_spawnattr_destroy(&attr) }
                    // 创建独立进程组 (pgid = child pid)，确保取消时连同所有子进程一并终止
                    posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP))
                    posix_spawnattr_setpgroup(&attr, 0)

                    var mergedEnv = ProcessInfo.processInfo.environment
                    for (k, v) in environment {
                        mergedEnv[k] = v
                    }

                    let argvStrings = [executablePath] + arguments
                    let envStrings = mergedEnv.map { "\($0.key)=\($0.value)" }

                    let cArgs = argvStrings.map { strdup($0) } + [nil]
                    let cEnvs = envStrings.map { strdup($0) } + [nil]
                    defer {
                        for ptr in cArgs where ptr != nil { free(ptr) }
                        for ptr in cEnvs where ptr != nil { free(ptr) }
                    }

                    var childPid: pid_t = 0
                    let spawnErr = executablePath.withCString { execPtr in
                        posix_spawn(&childPid, execPtr, &fileActions, &attr, cArgs, cEnvs)
                    }
                    Darwin.close(writeFD)

                    if spawnErr != 0 {
                        Darwin.close(readFD)
                        let errStr = String(cString: strerror(spawnErr))
                        let msg = "启动脚本失败: \(errStr)\n"
                        onOutput(msg)
                        continuation.resume(returning: CommandRunResult(exitCode: -1, output: msg))
                        return
                    }

                    if !pgBox.register(pid: childPid) {
                        _ = Darwin.kill(-childPid, SIGTERM)
                        _ = Darwin.kill(childPid, SIGKILL)
                    }

                    // 超时看门狗：防止异常脚本无限挂死
                    let watchdog = DispatchWorkItem {
                        coalescer.append("\n⚠ 执行超时（超过 \(Int(timeoutSeconds)) 秒），已自动安全中止进程组。\n")
                        pgBox.terminateGroup()
                    }
                    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeoutSeconds, execute: watchdog)

                    // 持续排空管道直至 EOF，彻底杜绝 64KB 管道写满死锁
                    var buf = [UInt8](repeating: 0, count: 8192)
                    while true {
                        let n = Darwin.read(readFD, &buf, buf.count)
                        if n > 0 {
                            let str = String(decoding: buf[0..<n], as: UTF8.self)
                            coalescer.append(str)
                        } else if n < 0 && errno == EINTR {
                            continue
                        } else {
                            break
                        }
                    }
                    Darwin.close(readFD)

                    var status: Int32 = 0
                    while waitpid(childPid, &status, 0) < 0 && errno == EINTR {}
                    watchdog.cancel()

                    let finalOutput = coalescer.finish()
                    let exitCode: Int32
                    if (status & 0x7f) == 0 {
                        exitCode = (status >> 8) & 0xff
                    } else {
                        exitCode = pgBox.cancelled ? -2 : -1
                    }
                    continuation.resume(returning: CommandRunResult(exitCode: exitCode, output: finalOutput))
                }
            }
        } onCancel: {
            pgBox.terminateGroup()
        }
    }

    private func runWithAdminPrivileges(
        scriptPath: String,
        arguments: [String],
        environment: [String: String],
        onOutput: @escaping @Sendable (String) -> Void
    ) async -> CommandRunResult {
        let process = Process()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    var envPrefix = ""
                    for (k, v) in environment where k.hasPrefix("JOSHBOX_") {
                        envPrefix += "\(k)=\(Self.shellQuote(v)) "
                    }
                    let quotedArgs = ([scriptPath] + arguments).map { Self.shellQuote($0) }.joined(separator: " ")
                    let shellCommand = "\(envPrefix)/bin/bash \(quotedArgs)"
                    let appleScript = "do shell script \"\(Self.escapeForAppleScript(shellCommand))\" with administrator privileges"

                    process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                    process.arguments = ["-e", appleScript]

                    let pipe = Pipe()
                    process.standardOutput = pipe
                    process.standardError = pipe

                    let coalescer = LogCoalescer(onFlush: onOutput)
                    let drainGroup = DispatchGroup()
                    drainGroup.enter()

                    // 关键修复：异步排空管道后再等待进程退出，彻底根治 >64KB 输出永久死锁
                    DispatchQueue.global(qos: .utility).async {
                        let handle = pipe.fileHandleForReading
                        while true {
                            let data = handle.availableData
                            if data.isEmpty { break }
                            coalescer.append(String(decoding: data, as: UTF8.self))
                        }
                        drainGroup.leave()
                    }

                    do {
                        try process.run()
                        drainGroup.wait()
                        process.waitUntilExit()
                        let combined = coalescer.finish()
                        continuation.resume(returning: CommandRunResult(exitCode: process.terminationStatus, output: combined))
                    } catch {
                        try? pipe.fileHandleForReading.close()
                        drainGroup.wait()
                        _ = coalescer.finish()
                        let msg = "管理员提权执行失败: \(error.localizedDescription)\n"
                        onOutput(msg)
                        continuation.resume(returning: CommandRunResult(exitCode: -1, output: msg))
                    }
                }
            }
        } onCancel: {
            if process.isRunning {
                process.terminate()
            }
        }
    }

    private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func escapeForAppleScript(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }
}
