import SwiftUI

struct MainExpandedSidebarView: View {
    @EnvironmentObject private var store: ToolStore
    @EnvironmentObject private var sync: SyncClient
    @EnvironmentObject private var clipboard: CloudClipboardService
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("joshbox.sidebarMode") private var manualSidebarModeRaw: Int = MainSidebarDisplayMode.expanded.rawValue
    @AppStorage("joshbox.frequentExpanded") private var isFrequentExpanded: Bool = true

    @ObservedObject var frequent: FrequentToolsStore

    let isFloatingOverlay: Bool
    @Binding var selection: MainTreeSelection
    @Binding var expandedCategories: Set<String>
    @Binding var showFloatingDrawer: Bool
    @Binding var showAccountSheet: Bool
    @Binding var showSettings: Bool
    let activeToolID: String?
    let frequentToolsList: [CatalogTool]
    let allCategories: [(category: String, tools: [CatalogTool])]
    let onCloseToolWorkspace: () -> Void
    let onOpenTool: (CatalogTool) -> Void
    let onReloadActiveWorkspace: (CatalogTool) -> Void
    let onPreviewInstall: (CatalogTool) -> Void

    private var theme: ThemePalette { ThemePalette(colorScheme) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer().frame(height: 36)

            HStack(alignment: .center, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("JoshBox")
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                        .foregroundStyle(theme.primaryText)
                        .lineLimit(1)
                    Text("极轻")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.cyan)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Color.cyan.opacity(0.14), in: Capsule())
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                Button {
                    withAnimation(.snappy(duration: 0.18)) {
                        if isFloatingOverlay {
                            showFloatingDrawer = false
                        } else {
                            manualSidebarModeRaw = MainSidebarDisplayMode.compactIcons.rawValue
                        }
                    }
                } label: {
                    Image(systemName: isFloatingOverlay ? "xmark" : "sidebar.left")
                        .font(.system(size: isFloatingOverlay ? 12 : 13, weight: .medium))
                        .foregroundStyle(theme.secondaryText)
                        .frame(width: 26, height: 26)
                        .background(Color.primary.opacity(0.001))
                        .contentShape(RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .help(isFloatingOverlay ? "关闭侧边栏浮层" : "收起侧边栏为小图标（也可向左拖动边栏分界线）")
                .accessibilityLabel(isFloatingOverlay ? "关闭侧边栏" : "收起侧边栏")
            }
            .padding(.leading, 16)
            .padding(.trailing, 10)
            .padding(.bottom, 12)

            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    SidebarPrimaryItem(
                        title: "瞬时工作台",
                        icon: "bolt.horizontal.circle",
                        count: store.allTools.count,
                        isSelected: activeToolID == nil && selection == .all
                    ) {
                        onCloseToolWorkspace()
                        selection = .all
                        if isFloatingOverlay { showFloatingDrawer = false }
                    }

                    SidebarPrimaryItem(
                        title: "云剪贴板",
                        icon: "doc.on.clipboard",
                        count: clipboard.items.count,
                        isSelected: activeToolID == nil && selection == .clipboard
                    ) {
                        onCloseToolWorkspace()
                        selection = .clipboard
                        if isFloatingOverlay { showFloatingDrawer = false }
                    }

                    SidebarPrimaryItem(
                        title: "常用软件库",
                        icon: "shippingbox",
                        count: 0,
                        isSelected: activeToolID == nil && selection == .apps
                    ) {
                        onCloseToolWorkspace()
                        selection = .apps
                        if isFloatingOverlay { showFloatingDrawer = false }
                    }

                    SidebarPrimaryItem(
                        title: "就绪与已装",
                        icon: "checkmark.circle",
                        count: store.readyTools.count,
                        isSelected: activeToolID == nil && selection == .ready
                    ) {
                        onCloseToolWorkspace()
                        selection = .ready
                        if isFloatingOverlay { showFloatingDrawer = false }
                    }

                    Divider()
                        .overlay(theme.divider)
                        .padding(.vertical, 7)
                        .padding(.horizontal, 8)

                    // 常用软件：默认展开，按实际调用频率自动排序
                    frequentSectionExpanded

                    Divider()
                        .overlay(theme.subtleDivider)
                        .padding(.vertical, 7)
                        .padding(.horizontal, 8)

                    // 原有分类：默认全部收起
                    ForEach(allCategories, id: \.category) { group in
                        let isExpanded = expandedCategories.contains(group.category)
                        let isCatSelected = activeToolID == nil && selection == .category(group.category)

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 4) {
                                Button {
                                    withAnimation(.easeInOut(duration: 0.14)) {
                                        if isExpanded {
                                            _ = expandedCategories.remove(group.category)
                                        } else {
                                            _ = expandedCategories.insert(group.category)
                                        }
                                    }
                                } label: {
                                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                                        .font(.system(size: 9, weight: .semibold))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 18, height: 22)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                Button {
                                    onCloseToolWorkspace()
                                    if isCatSelected && isExpanded {
                                        withAnimation(.easeInOut(duration: 0.14)) {
                                            _ = expandedCategories.remove(group.category)
                                        }
                                    } else {
                                        selection = .category(group.category)
                                        if !isExpanded {
                                            withAnimation(.easeInOut(duration: 0.14)) {
                                                _ = expandedCategories.insert(group.category)
                                            }
                                        }
                                    }
                                } label: {
                                    HStack(spacing: 7) {
                                        Image(systemName: MainCategoryStyle.icon(for: group.category))
                                            .font(.system(size: 12))
                                            .foregroundStyle(.secondary)
                                            .frame(width: 16)
                                        Text(group.category)
                                            .font(.system(size: 13, weight: .medium))
                                            .foregroundStyle(isCatSelected ? theme.primaryText : theme.bodyText)
                                            .lineLimit(1)
                                        Spacer(minLength: 4)
                                        Text("\(group.tools.count)")
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(.tertiary)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.leading, 6)
                            .padding(.trailing, 10)
                            .padding(.vertical, 4)
                            .background(
                                isCatSelected ? theme.selectionBG : Color.clear,
                                in: RoundedRectangle(cornerRadius: 7)
                            )

                            if isExpanded {
                                ForEach(group.tools) { tool in
                                    SidebarToolLeaf(
                                        tool: tool,
                                        isReady: store.isReadyToUse(tool),
                                        hasUpdate: store.hasUpdate(for: tool),
                                        isActive: activeToolID == tool.id
                                    ) {
                                        if isFloatingOverlay { showFloatingDrawer = false }
                                        onOpenTool(tool)
                                    }
                                    .contextMenu {
                                        MainToolContextMenu(
                                            frequent: frequent,
                                            tool: tool,
                                            inFrequentSection: false,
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
                .padding(.horizontal, 10)
                .padding(.bottom, 10)
            }

            Divider().overlay(theme.divider)

            Button {
                if isFloatingOverlay { showFloatingDrawer = false }
                showAccountSheet = true
            } label: {
                HStack(spacing: 8) {
                    Circle()
                        .fill(sync.isSignedIn ? (sync.hasPendingChanges ? Color.orange : Color.green) : theme.secondaryText.opacity(0.45))
                        .frame(width: 7, height: 7)
                    Text(sync.isSignedIn ? (sync.email ?? "已登录") : "登录 · 多机同步")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(sync.isSignedIn ? theme.bodyText : .secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    if sync.isSyncing {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: sync.hasPendingChanges ? "arrow.triangle.2.circlepath.icloud" : "icloud")
                            .font(.caption)
                            .foregroundStyle(sync.isSignedIn ? .green.opacity(0.85) : .secondary)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Divider().overlay(theme.subtleDivider)

            HStack(spacing: 10) {
                Button {
                    Task { await store.loadCatalog(autoUpdateIfEnabled: store.autoUpdateModules) }
                } label: {
                    HStack(spacing: 5) {
                        if store.isLoadingCatalog {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                        Text("刷新")
                            .lineLimit(1)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)

                Spacer(minLength: 4)

                if !store.updatableTools.isEmpty {
                    Button {
                        Task {
                            for tool in store.updatableTools {
                                await store.install(tool: tool)
                            }
                        }
                    } label: {
                        Text("更新 \(store.updatableTools.count)")
                            .font(.caption2.weight(.semibold))
                            .lineLimit(1)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.orange.opacity(0.22), in: Capsule())
                            .foregroundStyle(.orange)
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    if isFloatingOverlay { showFloatingDrawer = false }
                    showSettings = true
                } label: {
                    Image(systemName: "gearshape")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("软件源与设置")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
    }

    private var frequentSectionExpanded: some View {
        let freqList = frequentToolsList
        let isFreqSelected = activeToolID == nil && selection == .frequent

        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Button {
                    withAnimation(.easeInOut(duration: 0.14)) {
                        isFrequentExpanded.toggle()
                    }
                } label: {
                    Image(systemName: isFrequentExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button {
                    onCloseToolWorkspace()
                    selection = .frequent
                    if !isFrequentExpanded {
                        withAnimation(.easeInOut(duration: 0.14)) {
                            isFrequentExpanded = true
                        }
                    }
                    if isFloatingOverlay { showFloatingDrawer = false }
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "flame.fill")
                            .font(.system(size: 12.5))
                            .foregroundStyle(Color.orange)
                            .frame(width: 16)
                        Text("常用软件")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(isFreqSelected ? theme.primaryText : theme.primaryText.opacity(0.92))
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        if !freqList.isEmpty {
                            Text("\(freqList.count)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.leading, 6)
            .padding(.trailing, 10)
            .padding(.vertical, 5)
            .background(
                isFreqSelected ? theme.selectionBG : Color.clear,
                in: RoundedRectangle(cornerRadius: 7)
            )
            .contextMenu {
                if frequent.hasAnyRecords {
                    Button("重置常用调用排序", role: .destructive) {
                        frequent.resetAll()
                    }
                }
            }

            if isFrequentExpanded {
                if freqList.isEmpty {
                    Text("调用任意工具后自动按频率排序")
                        .font(.system(size: 11.5))
                        .foregroundStyle(theme.secondaryText)
                        .lineLimit(1)
                        .padding(.leading, 28)
                        .padding(.vertical, 6)
                } else {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(freqList) { tool in
                            let count = frequent.count(for: tool.id)
                            SidebarFrequentToolRow(
                                tool: tool,
                                accent: MainCategoryStyle.accentColor(for: tool.category),
                                usageCount: count,
                                isReady: store.isReadyToUse(tool),
                                hasUpdate: store.hasUpdate(for: tool),
                                isBusy: store.busyToolIDs.contains(tool.id),
                                isActive: activeToolID == tool.id
                            ) {
                                if isFloatingOverlay { showFloatingDrawer = false }
                                onOpenTool(tool)
                            }
                            .help(MainCategoryStyle.frequentTooltip(for: tool, usageCount: count))
                            .contextMenu {
                                MainToolContextMenu(
                                    frequent: frequent,
                                    tool: tool,
                                    inFrequentSection: true,
                                    activeToolID: activeToolID,
                                    onOpenTool: onOpenTool,
                                    onReloadActiveWorkspace: onReloadActiveWorkspace,
                                    onCloseToolWorkspace: onCloseToolWorkspace,
                                    onPreviewInstall: onPreviewInstall
                                )
                            }
                        }
                    }
                    .animation(.snappy(duration: 0.22), value: freqList.map(\.id))
                }
            }
        }
    }
}

struct MainCollapsedSidebarView: View {
    @EnvironmentObject private var store: ToolStore
    @EnvironmentObject private var sync: SyncClient
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var frequent: FrequentToolsStore

    @Binding var selection: MainTreeSelection
    @Binding var showAccountSheet: Bool
    @Binding var showSettings: Bool
    let activeToolID: String?
    let frequentToolsList: [CatalogTool]
    let allCategories: [(category: String, tools: [CatalogTool])]
    let onToggleSidebarMode: () -> Void
    let onCloseToolWorkspace: () -> Void
    let onOpenTool: (CatalogTool) -> Void
    let onReloadActiveWorkspace: (CatalogTool) -> Void
    let onPreviewInstall: (CatalogTool) -> Void

    private var theme: ThemePalette { ThemePalette(colorScheme) }

    var body: some View {
        let freqList = frequentToolsList

        VStack(spacing: 0) {
            Spacer().frame(height: 36)

            Button {
                onToggleSidebarMode()
            } label: {
                Image(systemName: "sidebar.left")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(theme.secondaryText)
                    .frame(width: 40, height: 30)
                    .background(Color.primary.opacity(0.001))
                    .contentShape(RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)
            .help("展开侧边栏（也可向右拖动边栏分界线；继续向左拉可彻底收起图标）")
            .accessibilityLabel("展开侧边栏")
            .padding(.bottom, 6)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 6) {
                    SidebarCollapsedNavIcon(
                        icon: "bolt.horizontal.circle",
                        isSelected: activeToolID == nil && selection == .all,
                        tooltip: "瞬时工作台 (\(store.allTools.count))"
                    ) {
                        onCloseToolWorkspace()
                        selection = .all
                    }

                    SidebarCollapsedNavIcon(
                        icon: "doc.on.clipboard",
                        isSelected: activeToolID == nil && selection == .clipboard,
                        tooltip: "云剪贴板"
                    ) {
                        onCloseToolWorkspace()
                        selection = .clipboard
                    }

                    SidebarCollapsedNavIcon(
                        icon: "shippingbox",
                        isSelected: activeToolID == nil && selection == .apps,
                        tooltip: "常用软件库"
                    ) {
                        onCloseToolWorkspace()
                        selection = .apps
                    }

                    SidebarCollapsedNavIcon(
                        icon: "checkmark.circle",
                        isSelected: activeToolID == nil && selection == .ready,
                        tooltip: "就绪与已装 (\(store.readyTools.count))"
                    ) {
                        onCloseToolWorkspace()
                        selection = .ready
                    }

                    Divider()
                        .overlay(theme.divider)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 3)

                    // 常用软件小图标栏（按调用频率自动排序，纯图标零文字）
                    if freqList.isEmpty {
                        SidebarCollapsedNavIcon(
                            icon: "flame",
                            isSelected: activeToolID == nil && selection == .frequent,
                            tooltip: "常用软件（调用任意工具后自动排入）"
                        ) {
                            onCloseToolWorkspace()
                            selection = .all
                        }
                    } else {
                        VStack(spacing: 6) {
                            ForEach(freqList) { tool in
                                let count = frequent.count(for: tool.id)
                                SidebarCollapsedToolIcon(
                                    tool: tool,
                                    accent: MainCategoryStyle.accentColor(for: tool.category),
                                    isReady: store.isReadyToUse(tool),
                                    hasUpdate: store.hasUpdate(for: tool),
                                    isBusy: store.busyToolIDs.contains(tool.id),
                                    isActive: activeToolID == tool.id
                                ) {
                                    onOpenTool(tool)
                                }
                                .help(MainCategoryStyle.frequentTooltip(for: tool, usageCount: count))
                                .contextMenu {
                                    MainToolContextMenu(
                                        frequent: frequent,
                                        tool: tool,
                                        inFrequentSection: true,
                                        activeToolID: activeToolID,
                                        onOpenTool: onOpenTool,
                                        onReloadActiveWorkspace: onReloadActiveWorkspace,
                                        onCloseToolWorkspace: onCloseToolWorkspace,
                                        onPreviewInstall: onPreviewInstall
                                    )
                                }
                            }
                        }
                        .animation(.snappy(duration: 0.22), value: freqList.map(\.id))
                    }

                    Divider()
                        .overlay(theme.subtleDivider)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 3)

                    // 收起态下的全部分类快捷弹出菜单（仅展示居中文件夹小图标，不展示文字）
                    ZStack {
                        Image(systemName: "folder")
                            .font(.system(size: 14.5))
                            .foregroundStyle(theme.secondaryText)
                            .frame(width: 42, height: 36)
                            .allowsHitTesting(false)

                        Menu {
                            ForEach(allCategories, id: \.category) { group in
                                Menu(group.category) {
                                    Button("查看「\(group.category)」全部卡片") {
                                        onCloseToolWorkspace()
                                        selection = .category(group.category)
                                    }
                                    Divider()
                                    ForEach(group.tools) { tool in
                                        Button {
                                            onOpenTool(tool)
                                        } label: {
                                            Label(tool.name, systemImage: tool.icon)
                                        }
                                    }
                                }
                            }
                        } label: {
                            Rectangle()
                                .fill(Color.primary.opacity(0.01))
                                .frame(width: 42, height: 36)
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .opacity(0.015)
                    }
                    .frame(width: 42, height: 36)
                    .help("按分类快速调用工具")
                    .accessibilityLabel("全部分类菜单")
                }
                .frame(maxWidth: .infinity)
                .padding(.bottom, 8)
            }

            Divider().overlay(theme.divider)

            VStack(spacing: 4) {
                Button {
                    showAccountSheet = true
                } label: {
                    ZStack(alignment: .bottomTrailing) {
                        if sync.isSyncing {
                            ProgressView()
                                .controlSize(.mini)
                                .frame(width: 38, height: 30)
                        } else {
                            Image(systemName: sync.hasPendingChanges ? "arrow.triangle.2.circlepath.icloud" : "icloud")
                                .font(.system(size: 13.5))
                                .foregroundStyle(sync.isSignedIn ? .green.opacity(0.9) : theme.secondaryText)
                                .frame(width: 38, height: 30)
                        }
                        Circle()
                            .fill(sync.isSignedIn ? (sync.hasPendingChanges ? Color.orange : Color.green) : theme.secondaryText.opacity(0.4))
                            .frame(width: 6, height: 6)
                            .offset(x: -7, y: -5)
                    }
                    .contentShape(RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)
                .help(sync.isSignedIn ? "已登录：\(sync.email ?? "")（点击管理同步）" : "登录 · 多机同步")
                .accessibilityLabel("账号与多机同步")

                Button {
                    if !store.updatableTools.isEmpty {
                        Task {
                            for tool in store.updatableTools {
                                await store.install(tool: tool)
                            }
                        }
                    } else {
                        Task { await store.loadCatalog(autoUpdateIfEnabled: store.autoUpdateModules) }
                    }
                } label: {
                    ZStack(alignment: .topTrailing) {
                        if store.isLoadingCatalog {
                            ProgressView()
                                .controlSize(.mini)
                                .frame(width: 38, height: 28)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 13))
                                .foregroundStyle(!store.updatableTools.isEmpty ? Color.orange : theme.secondaryText)
                                .frame(width: 38, height: 28)
                        }
                        if !store.updatableTools.isEmpty {
                            Circle()
                                .fill(Color.orange)
                                .frame(width: 6, height: 6)
                                .offset(x: -8, y: 5)
                        }
                    }
                    .contentShape(RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)
                .help(!store.updatableTools.isEmpty ? "一键更新 \(store.updatableTools.count) 个模块" : "刷新模块目录")
                .accessibilityLabel("刷新目录")

                Button {
                    showSettings = true
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 13.5))
                        .foregroundStyle(theme.secondaryText)
                        .frame(width: 38, height: 28)
                        .contentShape(RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)
                .help("软件源与设置")
                .accessibilityLabel("软件源与设置")
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        }
    }
}
