import AppKit
import SwiftUI

struct MainToolWorkspaceContainer: View {
    @EnvironmentObject private var store: ToolStore
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var frequent: FrequentToolsStore

    let tool: CatalogTool
    let activeManifest: ModuleManifest?
    let activeModuleDir: String?
    let onCloseWorkspace: () -> Void
    let onReloadActiveWorkspace: (CatalogTool) -> Void

    private var theme: ThemePalette { ThemePalette(colorScheme) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button {
                    onCloseWorkspace()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                        Text("返回")
                            .lineLimit(1)
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)

                Divider().frame(height: 14)

                Image(systemName: tool.icon)
                    .foregroundStyle(MainCategoryStyle.accentColor(for: tool.category))
                Text(tool.name)
                    .font(.headline)
                    .lineLimit(1)

                Text(tool.effectiveRuntime.badgeLabel)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(theme.selectionBG, in: Capsule())

                Spacer(minLength: 4)

                if store.hasUpdate(for: tool) {
                    Button {
                        Task {
                            await store.install(tool: tool)
                            onReloadActiveWorkspace(tool)
                        }
                    } label: {
                        Label("更新至 v\(tool.version)", systemImage: "arrow.triangle.2.circlepath")
                            .font(.caption)
                            .lineLimit(1)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }

                if store.isInstalled(tool.id) || tool.effectiveRuntime == .builtin {
                    Menu {
                        Button("在访达中显示目录") { store.revealInFinder(tool: tool) }
                        if !tool.isZeroInstall {
                            Button("重新安装") {
                                Task {
                                    await store.install(tool: tool)
                                    onReloadActiveWorkspace(tool)
                                }
                            }
                        }
                        if store.isInstalled(tool.id) {
                            Divider()
                            Button(tool.isZeroInstall ? "移除热更包并恢复内置版" : "卸载", role: .destructive) {
                                store.uninstall(toolID: tool.id)
                                if !tool.isZeroInstall {
                                    frequent.clearTool(toolID: tool.id)
                                    onCloseWorkspace()
                                } else {
                                    onReloadActiveWorkspace(tool)
                                }
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                    }
                    .menuStyle(.borderlessButton)
                    .frame(width: 26)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 15)
            .padding(.bottom, 12)

            Divider().overlay(theme.subtleDivider)
            MainStatusBannerStack()

            switch tool.effectiveRuntime {
            case .builtin, .command:
                if let manifest = activeManifest, let dir = activeModuleDir {
                    CommandWorkspaceView(tool: tool, manifest: manifest, moduleDir: dir)
                        .id(tool.id + "-" + manifest.version)
                } else {
                    ContentUnavailableView(
                        "模块资源尚未准备就绪",
                        systemImage: "arrow.down.circle",
                        description: Text("请点击右上角下载或刷新软件源。")
                    )
                }
            case .native, .link, .unknown:
                NativeShowcaseView(tool: tool, accent: MainCategoryStyle.accentColor(for: tool.category))
                    .id(tool.id)
            case .app:
                if let record = store.installed[tool.id] {
                    AppLauncherView(tool: tool, record: record)
                        .id(tool.id)
                }
            }
        }
    }
}

struct MainStatusBannerStack: View {
    @EnvironmentObject private var store: ToolStore

    var body: some View {
        if let banner = store.statusBanner {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text(banner).font(.caption).lineLimit(1)
                Spacer(minLength: 4)
                Button { store.statusBanner = nil } label: {
                    Image(systemName: "xmark").font(.caption2)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 7)
            .background(Color.green.opacity(0.12))
        }

        if let error = store.errorMessage {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(error).font(.caption).lineLimit(2)
                Spacer(minLength: 4)
                Button { store.errorMessage = nil } label: {
                    Image(systemName: "xmark").font(.caption2)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 7)
            .background(Color.orange.opacity(0.14))
        }
    }
}

struct MainToolContextMenu: View {
    @EnvironmentObject private var store: ToolStore
    @ObservedObject var frequent: FrequentToolsStore

    let tool: CatalogTool
    let inFrequentSection: Bool
    let activeToolID: String?
    let onOpenTool: (CatalogTool) -> Void
    let onReloadActiveWorkspace: (CatalogTool) -> Void
    let onCloseToolWorkspace: () -> Void
    let onPreviewInstall: (CatalogTool) -> Void

    var body: some View {
        if store.isReadyToUse(tool) {
            Button("打开") { onOpenTool(tool) }
            if let hp = tool.homepage, let url = URL(string: hp) {
                Button("在浏览器中直达官网") {
                    frequent.recordUsage(toolID: tool.id)
                    NSWorkspace.shared.open(url)
                }
            }
            if store.hasUpdate(for: tool) {
                Button("更新至 v\(tool.version)") {
                    Task {
                        await store.install(tool: tool)
                        if activeToolID == tool.id {
                            onReloadActiveWorkspace(tool)
                        }
                    }
                }
            }
            if store.isInstalled(tool.id) || tool.effectiveRuntime == .builtin {
                Button("在访达中显示") { store.revealInFinder(tool: tool) }
            }
            if inFrequentSection {
                Divider()
                Button("从常用软件中移除") {
                    frequent.removeFromFrequent(toolID: tool.id)
                }
            }
            if store.isInstalled(tool.id) {
                Divider()
                Button(tool.isZeroInstall ? "移除热更覆盖包" : "卸载", role: .destructive) {
                    store.uninstall(toolID: tool.id)
                    if !tool.isZeroInstall {
                        frequent.clearTool(toolID: tool.id)
                        if activeToolID == tool.id {
                            onCloseToolWorkspace()
                        }
                    }
                }
            }
        } else {
            Button("立即下载安装 (\(tool.formattedSize))") {
                Task { await store.install(tool: tool) }
            }
            Button("查看简介") {
                onPreviewInstall(tool)
            }
            if inFrequentSection {
                Divider()
                Button("从常用软件中移除") {
                    frequent.removeFromFrequent(toolID: tool.id)
                }
            }
        }
    }
}

struct InstallSheetView: View {
    @EnvironmentObject private var store: ToolStore
    @Environment(\.dismiss) private var dismiss
    let tool: CatalogTool
    let onInstalled: () -> Void

    private var isBusy: Bool {
        store.busyToolIDs.contains(tool.id)
    }

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: tool.icon)
                .font(.system(size: 34))
                .foregroundStyle(.tint)
                .frame(width: 66, height: 66)
                .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 16))

            VStack(spacing: 6) {
                Text(tool.name)
                    .font(.title3.weight(.semibold))
                Text("\(tool.category) · \(tool.formattedSize) · v\(tool.version) · SHA-256 强校验")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Text(tool.description)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 10) {
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)

                Button {
                    Task {
                        await store.install(tool: tool)
                        if store.isInstalled(tool.id) {
                            onInstalled()
                        }
                    }
                } label: {
                    if isBusy {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("按需下载并启动", systemImage: "arrow.down.circle.fill")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isBusy)
                .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 4)
        }
        .padding(24)
        .frame(width: 390)
    }
}
