import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct MainCardsHomeView: View {
    @EnvironmentObject private var store: ToolStore
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var frequent: FrequentToolsStore

    let windowWidth: CGFloat
    @Binding var selection: MainTreeSelection
    @Binding var searchText: String
    var isSearchFocused: FocusState<Bool>.Binding
    let filteredFlatTools: [CatalogTool]
    let visibleGroups: [(category: String, tools: [CatalogTool])]
    let activeToolID: String?
    let onOpenTool: (CatalogTool) -> Void
    let onReloadActiveWorkspace: (CatalogTool) -> Void
    let onCloseToolWorkspace: () -> Void
    let onPreviewInstall: (CatalogTool) -> Void
    let onShowAccountSheet: () -> Void

    private var theme: ThemePalette { ThemePalette(colorScheme) }

    var body: some View {
        let isCompactWindow = windowWidth < MainLayoutMetrics.autoHideIconsWindowWidth

        VStack(spacing: 0) {
            // Top Command & Instant Search Bar
            HStack(spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: "bolt.magnifyingglass")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.cyan)
                    TextField("输入指令或工具名，按回车直达…", text: $searchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13))
                        .focused(isSearchFocused)
                        .onSubmit {
                            if let first = filteredFlatTools.first {
                                onOpenTool(first)
                            }
                        }
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    } else {
                        Text("⌘K")
                            .font(.system(size: 11, weight: .medium, design: .rounded))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(theme.selectionBG, in: RoundedRectangle(cornerRadius: 4))
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .frame(maxWidth: 380)
                .background(theme.inputBG, in: RoundedRectangle(cornerRadius: 9))
                .overlay(
                    RoundedRectangle(cornerRadius: 9)
                        .strokeBorder(isSearchFocused.wrappedValue ? theme.inputFocusBorder : theme.inputBorder, lineWidth: 1)
                )
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, isCompactWindow ? 14 : 26)
            .padding(.top, isCompactWindow ? 10 : 16)
            .padding(.bottom, 12)

            Divider().overlay(theme.subtleDivider)
            MainStatusBannerStack()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 22) {
                    if selection == .all && searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        MainInstantCloudDropStrip(
                            isCompact: isCompactWindow,
                            onSelectClipboard: { selection = .clipboard },
                            onShowAccountSheet: onShowAccountSheet
                        )
                    }

                    if visibleGroups.isEmpty {
                        ContentUnavailableView(
                            selection == .frequent ? "暂无常用软件记录" : "未找到匹配工具",
                            systemImage: selection == .frequent ? "flame" : "square.grid.2x2",
                            description: Text(selection == .frequent
                                              ? "点击任意工具使用后，会自动按你的调用频率排入左侧「常用软件」。"
                                              : "尝试更换关键词，或切换到左侧「常用软件库」检索 40 款装机软件。")
                        )
                        .padding(.top, 48)
                    } else {
                        ForEach(visibleGroups, id: \.category) { group in
                            VStack(alignment: .leading, spacing: 11) {
                                Text(group.category)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(theme.secondaryText)
                                    .lineLimit(1)

                                LazyVGrid(
                                    columns: [GridItem(.adaptive(minimum: 210, maximum: 380), spacing: 14)],
                                    alignment: .leading,
                                    spacing: 13
                                ) {
                                    ForEach(group.tools) { tool in
                                        GlassToolCard(
                                            tool: tool,
                                            accent: MainCategoryStyle.accentColor(for: tool.category),
                                            usageCount: selection == .frequent ? frequent.count(for: tool.id) : 0,
                                            isInstalled: store.isInstalled(tool.id),
                                            hasUpdate: store.hasUpdate(for: tool),
                                            isBusy: store.busyToolIDs.contains(tool.id),
                                            onQuickOpenWeb: tool.homepage != nil ? {
                                                frequent.recordUsage(toolID: tool.id)
                                                if let hp = tool.homepage, let url = URL(string: hp) {
                                                    NSWorkspace.shared.open(url)
                                                }
                                            } : nil
                                        ) {
                                            onOpenTool(tool)
                                        }
                                        .contextMenu {
                                            MainToolContextMenu(
                                                frequent: frequent,
                                                tool: tool,
                                                inFrequentSection: selection == .frequent,
                                                activeToolID: activeToolID,
                                                onOpenTool: onOpenTool,
                                                onReloadActiveWorkspace: onReloadActiveWorkspace,
                                                onCloseToolWorkspace: onCloseToolWorkspace,
                                                onPreviewInstall: onPreviewInstall
                                            )
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, isCompactWindow ? 14 : 26)
                .padding(.vertical, isCompactWindow ? 14 : 18)
            }
        }
    }
}

struct MainInstantCloudDropStrip: View {
    @EnvironmentObject private var sync: SyncClient
    @EnvironmentObject private var clipboard: CloudClipboardService
    @Environment(\.colorScheme) private var colorScheme

    let isCompact: Bool
    let onSelectClipboard: () -> Void
    let onShowAccountSheet: () -> Void

    @State private var isHomeDropTargeted = false

    private var theme: ThemePalette { ThemePalette(colorScheme) }

    var body: some View {
        HStack(spacing: isCompact ? 9 : 12) {
            Image(systemName: "doc.on.clipboard.fill")
                .font(.system(size: 15))
                .foregroundStyle(.cyan)
                .frame(width: 32, height: 32)
                .background(Color.cyan.opacity(0.14), in: RoundedRectangle(cornerRadius: 9, style: .continuous))

            if sync.isSignedIn {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("跨端云闪传")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(theme.primaryText)
                            .lineLimit(1)
                        if !isCompact {
                            if let latest = clipboard.items.first {
                                Text("最新：\(latest.title)")
                                    .font(.system(size: 12))
                                    .foregroundStyle(theme.secondaryText)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            } else {
                                Text("按 ⇧⌘V 一键同步剪贴板，或直接拖入截图与文件")
                                    .font(.system(size: 12))
                                    .foregroundStyle(theme.secondaryText)
                                    .lineLimit(1)
                            }
                        }
                    }
                    if let msg = clipboard.statusMessage ?? clipboard.errorMessage {
                        Text(msg)
                            .font(.system(size: 11))
                            .foregroundStyle(clipboard.errorMessage != nil ? .orange : .green)
                            .lineLimit(1)
                    } else if isCompact, let latest = clipboard.items.first {
                        Text(latest.title)
                            .font(.system(size: 11))
                            .foregroundStyle(theme.secondaryText)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 4)

                if !isCompact, let latest = clipboard.items.first {
                    Button {
                        Task { await clipboard.copyToSystemPasteboard(latest, using: sync) }
                    } label: {
                        Label("复制最新", systemImage: "doc.on.doc")
                            .font(.caption)
                            .lineLimit(1)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                Button {
                    Task { await clipboard.uploadFromSystemPasteboard(using: sync) }
                } label: {
                    if clipboard.isUploading {
                        ProgressView().controlSize(.small)
                    } else {
                        Label(isCompact ? "闪传" : "推上云端 ⇧⌘V", systemImage: "arrow.up.circle.fill")
                            .font(.caption)
                            .lineLimit(1)
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(clipboard.isUploading)

                Button {
                    onSelectClipboard()
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("展开完整云剪贴板历史")
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text("跨端云剪贴板")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(theme.primaryText)
                        .lineLimit(1)
                    if !isCompact {
                        Text("登录同一邮箱即可在多台电脑间秒传截图、文字与文件")
                            .font(.system(size: 11.5))
                            .foregroundStyle(theme.secondaryText)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                Button("开启同步") {
                    onShowAccountSheet()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, isCompact ? 11 : 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isHomeDropTargeted ? Color.cyan.opacity(0.14) : theme.cardBG)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(isHomeDropTargeted ? Color.cyan : theme.cardBorder, lineWidth: 1)
        )
        .onDrop(of: [.fileURL], isTargeted: $isHomeDropTargeted) { providers in
            guard sync.isSignedIn else {
                onShowAccountSheet()
                return false
            }
            for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    let url: URL? = (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) } ?? (item as? URL)
                    if let url {
                        Task { @MainActor in
                            await clipboard.uploadFileURL(url, using: sync)
                        }
                    }
                }
            }
            return true
        }
    }
}

struct GlassToolCard: View {
    @Environment(\.colorScheme) private var colorScheme
    let tool: CatalogTool
    let accent: Color
    let usageCount: Int
    let isInstalled: Bool
    let hasUpdate: Bool
    let isBusy: Bool
    let onQuickOpenWeb: (() -> Void)?
    let action: () -> Void

    @State private var isHovered = false

    private var subtitleBadge: (text: String, color: Color?) {
        if hasUpdate {
            return ("有更新", .orange)
        }
        switch tool.effectiveRuntime {
        case .builtin:
            return ("免装即用", .green.opacity(0.88))
        case .native:
            return ("原生微工具", .mint)
        case .link:
            return ("官方直达", nil)
        case .app, .command:
            return isInstalled ? ("已安装 · \(tool.formattedSize)", .green.opacity(0.88)) : ("按需安装 · \(tool.formattedSize)", nil)
        case .unknown:
            return ("需升级主壳", .orange)
        }
    }

    var body: some View {
        let theme = ThemePalette(colorScheme)
        let sub = subtitleBadge

        Button(action: action) {
            HStack(spacing: 13) {
                ZStack {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(accent.opacity(0.14))
                        .frame(width: 42, height: 42)
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .strokeBorder(accent.opacity(isHovered ? 0.65 : 0.30), lineWidth: 1)
                        )

                    if isBusy {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: tool.icon)
                            .font(.system(size: 18, weight: .medium))
                            .foregroundStyle(accent)
                    }
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(tool.name)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(theme.primaryText)
                        .lineLimit(1)

                    HStack(spacing: 6) {
                        Text(sub.text)
                            .font(.system(size: 11))
                            .foregroundStyle(sub.color ?? theme.secondaryText)
                            .lineLimit(1)

                        if usageCount > 0 {
                            Text("调用 \(usageCount) 次")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(accent)
                                .lineLimit(1)
                        }
                    }
                }

                Spacer(minLength: 4)

                if let onQuickOpenWeb, tool.effectiveRuntime == .link {
                    Button(action: onQuickOpenWeb) {
                        Image(systemName: "arrow.up.right.circle")
                            .font(.system(size: 15))
                            .foregroundStyle(theme.secondaryText.opacity(isHovered ? 1.0 : 0.65))
                    }
                    .buttonStyle(.plain)
                    .help("一键在浏览器打开官网")
                } else if !tool.isZeroInstall && !isInstalled && !isBusy {
                    Image(systemName: "arrow.down.circle")
                        .font(.system(size: 14))
                        .foregroundStyle(theme.secondaryText.opacity(isHovered ? 1.0 : 0.65))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(isHovered ? theme.cardHoverBG : theme.cardBG)
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [accent.opacity(theme.isDark ? (isHovered ? 0.13 : 0.06) : (isHovered ? 0.08 : 0.035)), .clear],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                }
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                accent.opacity(isHovered ? 0.55 : 0.25),
                                isHovered ? theme.cardHoverBorder : theme.cardBorder
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1
                    )
            )
            .shadow(color: theme.isDark ? .clear : Color.black.opacity(0.04), radius: 4, x: 0, y: 1)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(tool.summary)
    }
}
