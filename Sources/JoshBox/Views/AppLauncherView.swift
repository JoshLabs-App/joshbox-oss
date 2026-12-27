import AppKit
import SwiftUI

struct AppLauncherView: View {
    @EnvironmentObject private var store: ToolStore
    let tool: CatalogTool
    let record: InstalledToolRecord

    @State private var running = false
    @State private var quitting = false

    var body: some View {
        VStack(spacing: 20) {
            Spacer()

            Image(systemName: tool.icon)
                .font(.system(size: 56))
                .foregroundStyle(.tint)
                .frame(width: 96, height: 96)
                .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 22))

            VStack(spacing: 6) {
                Text(tool.name)
                    .font(.title2.weight(.semibold))
                Text(tool.description)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 460)
            }

            HStack(spacing: 8) {
                Circle()
                    .fill(running ? Color.green : Color.secondary.opacity(0.4))
                    .frame(width: 9, height: 9)
                Text(running ? "正在运行中" : "未运行")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 12) {
                Button {
                    store.openInstalledApp(toolID: tool.id)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                        running = store.isAppRunning(toolID: tool.id)
                    }
                } label: {
                    Label(running ? "切换到应用" : "打开应用", systemImage: "arrow.up.forward.app.fill")
                        .frame(minWidth: 130)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                if running {
                    Button {
                        quitting = true
                        Task {
                            _ = await store.quitInstalledApp(toolID: tool.id)
                            try? await Task.sleep(nanoseconds: 250_000_000)
                            running = store.isAppRunning(toolID: tool.id)
                            quitting = false
                        }
                    } label: {
                        Label("退出运行", systemImage: "power")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .disabled(quitting)
                }

                Button {
                    store.revealInFinder(tool: tool)
                } label: {
                    Label("在访达中显示", systemImage: "folder")
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }

            VStack(spacing: 4) {
                Text("安装路径（用户目录，Spotlight 可直接搜索）")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(record.installPath)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            .padding(.top, 8)

            Spacer()
        }
        .padding(24)
        .onAppear {
            running = store.isAppRunning(toolID: tool.id)
        }
        .onChange(of: record.installPath) { _, _ in
            running = store.isAppRunning(toolID: tool.id)
            quitting = false
        }
        .onReceive(
            NSWorkspace.shared.notificationCenter.publisher(
                for: NSWorkspace.didTerminateApplicationNotification
            )
        ) { note in
            guard AppLifecycleManager.matchesWorkspaceAppNotification(note, record: record) else { return }
            let terminatedApp = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            running = AppLifecycleManager.isAppRunning(record: record, excludingPID: terminatedApp?.processIdentifier)
            if !running {
                quitting = false
            }
        }
        .onReceive(
            NSWorkspace.shared.notificationCenter.publisher(
                for: NSWorkspace.didLaunchApplicationNotification
            )
        ) { note in
            guard AppLifecycleManager.matchesWorkspaceAppNotification(note, record: record) else { return }
            running = store.isAppRunning(toolID: tool.id)
        }
    }
}
