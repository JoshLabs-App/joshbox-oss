import AppKit
import SwiftUI

struct CommandWorkspaceView: View {
    @EnvironmentObject private var store: ToolStore
    let tool: CatalogTool
    let manifest: ModuleManifest
    let moduleDir: String

    @State private var fieldValues: [String: String] = [:]
    @State private var statusResult: StatusResult?
    @State private var isCheckingStatus = false
    @State private var isRunningAction = false
    @State private var logs = ""
    @State private var pendingConfirmAction: ModuleAction?
    @State private var statusTask: Task<Void, Never>?
    @State private var actionTask: Task<Void, Never>?

    private static let maxLogChars = 65_536

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if manifest.statusCommand != nil {
                    statusCard
                }

                if let fields = manifest.fields, !fields.isEmpty {
                    fieldsCard(fields)
                }

                if let actions = manifest.actions, !actions.isEmpty {
                    actionsBar(actions)
                }

                consoleCard
            }
            .padding(20)
        }
        .onAppear {
            initializeFields()
            if manifest.statusCommand != nil {
                statusTask?.cancel()
                statusTask = Task { await refreshStatus() }
            }
        }
        .onDisappear {
            statusTask?.cancel()
            statusTask = nil
            actionTask?.cancel()
            actionTask = nil
            store.runningCommandToolIDs.remove(tool.id)
            logs = ""
        }
        .alert(
            "确认执行操作",
            isPresented: Binding(
                get: { pendingConfirmAction != nil },
                set: { if !$0 { pendingConfirmAction = nil } }
            ),
            presenting: pendingConfirmAction
        ) { action in
            Button("取消", role: .cancel) {}
            Button(action.label, role: action.style == .destructive ? .destructive : nil) {
                actionTask?.cancel()
                actionTask = Task { await executeAction(action) }
            }
        } message: { action in
            Text(action.confirmMessage ?? "确定要执行「\(action.label)」吗？")
        }
    }

    private var statusCard: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(statusResult?.active == true ? Color.green : Color.secondary.opacity(0.4))
                .frame(width: 12, height: 12)

            VStack(alignment: .leading, spacing: 2) {
                Text(statusResult?.title ?? "正在读取当前状态…")
                    .font(.headline)
                if let detail = statusResult?.detail, !detail.isEmpty {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            Button {
                Task { await refreshStatus() }
            } label: {
                if isCheckingStatus {
                    ProgressView().controlSize(.small)
                } else {
                    Label("刷新状态", systemImage: "arrow.clockwise")
                }
            }
            .disabled(isCheckingStatus || isRunningAction)
        }
        .padding(14)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
    }

    private func fieldsCard(_ fields: [ModuleField]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("参数配置")
                .font(.headline)

            ForEach(fields) { field in
                VStack(alignment: .leading, spacing: 4) {
                    Text(field.label)
                        .font(.subheadline.weight(.medium))

                    switch field.type {
                    case .directory:
                        HStack(spacing: 8) {
                            TextField("选择目录路径", text: binding(for: field))
                                .textFieldStyle(.roundedBorder)
                            Button("选择…") {
                                pickDirectory(for: field)
                            }
                        }
                    case .number, .text:
                        TextField("", text: binding(for: field))
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: field.type == .number ? 160 : .infinity)
                    case .toggle:
                        Toggle("", isOn: Binding(
                            get: { fieldValues[field.id] == "1" || fieldValues[field.id] == "true" },
                            set: {
                                let v = $0 ? "1" : "0"
                                fieldValues[field.id] = v
                                store.updateModulePref(toolID: tool.id, fieldID: field.id, value: v)
                            }
                        ))
                        .labelsHidden()
                    }

                    if let help = field.help, !help.isEmpty {
                        Text(help)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(14)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
    }

    private func actionsBar(_ actions: [ModuleAction]) -> some View {
        HStack(spacing: 10) {
            ForEach(actions) { action in
                actionButton(action)
            }
            if isRunningAction {
                ProgressView()
                    .controlSize(.small)
                Text("执行中…")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Button(role: .destructive) {
                    actionTask?.cancel()
                } label: {
                    Label("停止", systemImage: "stop.circle.fill")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("立即安全终止当前脚本及其全部子进程")
            }
            Spacer()
        }
    }

    @ViewBuilder
    private func actionButton(_ action: ModuleAction) -> some View {
        let trigger: () -> Void = {
            if let msg = action.confirmMessage, !msg.isEmpty {
                pendingConfirmAction = action
            } else {
                actionTask?.cancel()
                actionTask = Task { await executeAction(action) }
            }
        }

        if action.style == .primary {
            Button(action: trigger) {
                Label(action.label, systemImage: action.icon ?? "play.fill")
            }
            .buttonStyle(.borderedProminent)
            .disabled(isRunningAction)
        } else if action.style == .destructive {
            Button(role: .destructive, action: trigger) {
                Label(action.label, systemImage: action.icon ?? "trash")
            }
            .buttonStyle(.bordered)
            .disabled(isRunningAction)
        } else {
            Button(action: trigger) {
                Label(action.label, systemImage: action.icon ?? "play")
            }
            .buttonStyle(.bordered)
            .disabled(isRunningAction)
        }
    }

    private var consoleCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("运行输出")
                    .font(.headline)
                Spacer()
                Button("复制") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(logs, forType: .string)
                }
                .buttonStyle(.borderless)
                .font(.caption)
                .disabled(logs.isEmpty)

                Button("清空") {
                    logs = ""
                }
                .buttonStyle(.borderless)
                .font(.caption)
                .disabled(logs.isEmpty)
            }

            ScrollViewReader { proxy in
                ScrollView {
                    Text(logs.isEmpty ? "点击上方操作按钮开始运行…" : logs)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(logs.isEmpty ? .secondary : .primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding(12)
                        .id("bottom")
                }
                .frame(minHeight: 220, maxHeight: 360)
                .background(Color.black.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                .onChange(of: logs) {
                    // 无动画瞬时贴底，避免高频输出触发 SwiftUI 动画帧堆积卡顿
                    proxy.scrollTo("bottom", anchor: .bottom)
                }
            }
        }
    }

    // MARK: - Execution

    private func initializeFields() {
        guard let fields = manifest.fields else { return }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let saved = store.prefs(for: tool.id)
        for field in fields {
            if let syncedVal = saved[field.id] {
                fieldValues[field.id] = syncedVal
            } else if fieldValues[field.id] == nil {
                let def = (field.defaultValue ?? "").replacingOccurrences(of: "$HOME", with: home)
                fieldValues[field.id] = def
            }
        }
    }

    private func binding(for field: ModuleField) -> Binding<String> {
        Binding(
            get: { fieldValues[field.id] ?? "" },
            set: { newValue in
                fieldValues[field.id] = newValue
                store.updateModulePref(toolID: tool.id, fieldID: field.id, value: newValue)
            }
        )
    }

    private func pickDirectory(for field: ModuleField) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        if let current = fieldValues[field.id], !current.isEmpty {
            panel.directoryURL = URL(fileURLWithPath: current)
        }
        if panel.runModal() == .OK, let url = panel.url {
            fieldValues[field.id] = url.path
            store.updateModulePref(toolID: tool.id, fieldID: field.id, value: url.path)
        }
    }

    private func buildEnvironment() -> [String: String] {
        var env: [String: String] = [
            "JOSHBOX_MODULE_DIR": moduleDir,
            "JOSHBOX_TOOL_ID": tool.id
        ]
        for (k, v) in fieldValues {
            env["JOSHBOX_FIELD_\(k.uppercased())"] = v
        }
        return env
    }

    private func refreshStatus() async {
        guard let spec = manifest.statusCommand else { return }
        isCheckingStatus = true
        defer { isCheckingStatus = false }

        let scriptPath = URL(fileURLWithPath: moduleDir).appendingPathComponent(spec.script).path
        let result = await ActionRunner.shared.run(
            scriptPath: scriptPath,
            arguments: spec.args ?? [],
            environment: buildEnvironment(),
            requiresAdmin: spec.requiresAdmin ?? false,
            workingDirectory: moduleDir,
            timeoutSeconds: 30
        ) { _ in }

        if let data = result.output.trimmingCharacters(in: .whitespacesAndNewlines).data(using: .utf8),
           let parsed = try? JSONDecoder().decode(StatusResult.self, from: data) {
            statusResult = parsed
        } else {
            let trimmed = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
            statusResult = StatusResult(
                active: result.exitCode == 0,
                title: trimmed.isEmpty ? "状态未知" : trimmed,
                detail: nil
            )
        }
    }

    private func appendLog(_ chunk: String) {
        logs += chunk
        if logs.count > Self.maxLogChars {
            let overflow = logs.count - Self.maxLogChars
            let cutIndex = logs.index(logs.startIndex, offsetBy: overflow)
            logs = "…（已自动截断早期输出以节省内存）…\n" + logs[cutIndex...]
        }
    }

    private func executeAction(_ action: ModuleAction) async {
        isRunningAction = true
        store.runningCommandToolIDs.insert(tool.id)
        defer {
            isRunningAction = false
            store.runningCommandToolIDs.remove(tool.id)
        }

        appendLog("\n▶ \(action.label)\n")
        let scriptPath = URL(fileURLWithPath: moduleDir).appendingPathComponent(action.script).path
        let result = await ActionRunner.shared.run(
            scriptPath: scriptPath,
            arguments: action.args ?? [],
            environment: buildEnvironment(),
            requiresAdmin: action.requiresAdmin ?? false,
            workingDirectory: moduleDir
        ) { chunk in
            Task { @MainActor in
                appendLog(chunk)
            }
        }

        if Task.isCancelled || result.exitCode == -2 {
            appendLog("\n⚠ 已停止运行（相关子进程组已安全回收）\n")
            return
        }
        appendLog(result.exitCode == 0 ? "✓ 完成\n" : "✗ 退出码：\(result.exitCode)\n")

        if action.refreshStatusAfter == true || manifest.statusCommand != nil {
            await refreshStatus()
        }
    }
}
