import AppKit
import SwiftUI

struct MainView: View {
    @EnvironmentObject private var store: ToolStore
    @EnvironmentObject private var sync: SyncClient
    @EnvironmentObject private var clipboard: CloudClipboardService
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("joshbox.sidebarWidth") private var savedSidebarWidth: Double = 224
    @AppStorage("joshbox.sidebarMode") private var manualSidebarModeRaw: Int = MainSidebarDisplayMode.expanded.rawValue

    @StateObject private var metrics = AppMetricsMonitor()
    @StateObject private var frequent = FrequentToolsStore()
    @State private var selection: MainTreeSelection = .all
    // 原有分类默认全部收起，左边栏默认聚焦于「常用软件」
    @State private var expandedCategories: Set<String> = []
    @State private var searchText = ""
    @State private var activeTool: CatalogTool?
    @State private var activeManifest: ModuleManifest?
    @State private var activeModuleDir: String?
    @State private var previewInstallTool: CatalogTool?
    @State private var showSettings = false
    @State private var showAccountSheet = false
    @State private var showFloatingDrawer = false
    @State private var dragStartWidth: CGFloat?
    @State private var dragInitialExpandedWidth: CGFloat = 224
    @State private var isDraggingSplitter = false
    @State private var isSplitterHovered = false
    @FocusState private var isSearchFocused: Bool

    private var theme: ThemePalette { ThemePalette(colorScheme) }

    private var manualSidebarMode: MainSidebarDisplayMode {
        MainSidebarDisplayMode(rawValue: manualSidebarModeRaw) ?? .expanded
    }

    private func windowAllowedMode(for windowWidth: CGFloat) -> MainSidebarDisplayMode {
        if windowWidth < MainLayoutMetrics.autoHideIconsWindowWidth {
            return .hidden
        } else if windowWidth < MainLayoutMetrics.autoCollapseTextWindowWidth {
            return .compactIcons
        } else {
            return .expanded
        }
    }

    private func effectiveSidebarMode(for windowWidth: CGFloat) -> MainSidebarDisplayMode {
        let allowed = windowAllowedMode(for: windowWidth)
        return MainSidebarDisplayMode(rawValue: min(manualSidebarMode.rawValue, allowed.rawValue)) ?? .hidden
    }

    private func effectiveSidebarWidth(for mode: MainSidebarDisplayMode) -> CGFloat {
        switch mode {
        case .hidden:
            return 0
        case .compactIcons:
            return MainLayoutMetrics.collapsedSidebarWidth
        case .expanded:
            return min(
                max(CGFloat(savedSidebarWidth), MainLayoutMetrics.minExpandedSidebarWidth),
                MainLayoutMetrics.maxExpandedSidebarWidth
            )
        }
    }

    private var frequentToolsList: [CatalogTool] {
        frequent.sortedFrequentTools(allTools: store.allTools, installed: store.installed)
    }

    private var allCategories: [(category: String, tools: [CatalogTool])] {
        MainCategoryStyle.groupTools(store.allTools)
    }

    private var filteredFlatTools: [CatalogTool] {
        let base: [CatalogTool]
        switch selection {
        case .all:
            base = store.allTools
        case .ready:
            base = store.readyTools
        case .frequent:
            base = frequentToolsList
        case .clipboard, .apps:
            base = []
        case .category(let cat):
            base = store.allTools.filter { $0.category == cat }
        }

        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return base }
        return base.filter {
            $0.name.lowercased().contains(query) ||
            $0.summary.lowercased().contains(query) ||
            $0.category.lowercased().contains(query) ||
            $0.id.lowercased().contains(query)
        }
    }

    private var visibleGroups: [(category: String, tools: [CatalogTool])] {
        let list = filteredFlatTools
        if selection == .frequent {
            return list.isEmpty ? [] : [("常用软件 · 按调用频率自动排序", list)]
        }
        return MainCategoryStyle.groupTools(list)
    }

    var body: some View {
        GeometryReader { geo in
            let winWidth = max(geo.size.width, 320)
            let mode = effectiveSidebarMode(for: winWidth)
            let sbWidth = effectiveSidebarWidth(for: mode)

            ZStack(alignment: .leading) {
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        if mode != .hidden {
                            Group {
                                if mode == .compactIcons {
                                    MainCollapsedSidebarView(
                                        frequent: frequent,
                                        selection: $selection,
                                        showAccountSheet: $showAccountSheet,
                                        showSettings: $showSettings,
                                        activeToolID: activeTool?.id,
                                        frequentToolsList: frequentToolsList,
                                        allCategories: allCategories,
                                        onToggleSidebarMode: { toggleSidebarMode(windowWidth: winWidth, currentMode: .compactIcons) },
                                        onCloseToolWorkspace: closeToolWorkspace,
                                        onOpenTool: handleToolTap,
                                        onReloadActiveWorkspace: reloadActiveWorkspace,
                                        onPreviewInstall: { previewInstallTool = $0 }
                                    )
                                } else {
                                    MainExpandedSidebarView(
                                        frequent: frequent,
                                        isFloatingOverlay: false,
                                        selection: $selection,
                                        expandedCategories: $expandedCategories,
                                        showFloatingDrawer: $showFloatingDrawer,
                                        showAccountSheet: $showAccountSheet,
                                        showSettings: $showSettings,
                                        activeToolID: activeTool?.id,
                                        frequentToolsList: frequentToolsList,
                                        allCategories: allCategories,
                                        onCloseToolWorkspace: closeToolWorkspace,
                                        onOpenTool: handleToolTap,
                                        onReloadActiveWorkspace: reloadActiveWorkspace,
                                        onPreviewInstall: { previewInstallTool = $0 }
                                    )
                                }
                            }
                            .frame(width: sbWidth)
                            .background(theme.sidebarBG)
                            .clipped()

                            sidebarResizeSplitter(windowWidth: winWidth, currentMode: mode)
                                .zIndex(20)
                        } else if winWidth >= MainLayoutMetrics.autoHideIconsWindowWidth {
                            // 窗口足够宽但用户手动把侧边栏拖到底隐藏时，左侧保留细微拖出热区
                            Color.clear
                                .frame(width: 4)
                                .overlay(alignment: .leading) {
                                    ResizeCursorArea()
                                        .frame(width: 7)
                                        .contentShape(Rectangle())
                                        .gesture(sidebarDragGesture(windowWidth: winWidth, currentMode: mode))
                                }
                                .zIndex(20)
                        }

                        VStack(spacing: 0) {
                            if mode == .hidden {
                                compactHiddenSidebarTopBar(windowWidth: winWidth)
                                Divider().overlay(theme.subtleDivider)
                            }

                            rightArea(windowWidth: winWidth)
                                .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                        }
                        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                        .background(theme.canvasBG)
                        .clipped()
                    }
                    .coordinateSpace(name: "mainSplit")
                    .animation(isDraggingSplitter ? nil : .snappy(duration: 0.18), value: mode)

                    Rectangle()
                        .fill(theme.divider)
                        .frame(height: 1)

                    MainBottomStatusBar(
                        metrics: metrics,
                        windowWidth: winWidth
                    )
                }
                .frame(width: geo.size.width, height: geo.size.height)

                // 窄窗口或全收起态下点击左上角按钮唤出的抽屉式常用软件边栏
                if showFloatingDrawer {
                    Color.black.opacity(theme.isDark ? 0.42 : 0.22)
                        .ignoresSafeArea()
                        .onTapGesture {
                            withAnimation(.snappy(duration: 0.18)) {
                                showFloatingDrawer = false
                            }
                        }
                        .zIndex(30)

                    MainExpandedSidebarView(
                        frequent: frequent,
                        isFloatingOverlay: true,
                        selection: $selection,
                        expandedCategories: $expandedCategories,
                        showFloatingDrawer: $showFloatingDrawer,
                        showAccountSheet: $showAccountSheet,
                        showSettings: $showSettings,
                        activeToolID: activeTool?.id,
                        frequentToolsList: frequentToolsList,
                        allCategories: allCategories,
                        onCloseToolWorkspace: closeToolWorkspace,
                        onOpenTool: handleToolTap,
                        onReloadActiveWorkspace: reloadActiveWorkspace,
                        onPreviewInstall: { previewInstallTool = $0 }
                    )
                    .frame(width: min(228, max(188, winWidth - 54)))
                    .frame(maxHeight: .infinity)
                    .background(theme.sidebarBG)
                    .overlay(alignment: .trailing) {
                        Rectangle().fill(theme.divider).frame(width: 1)
                    }
                    .shadow(color: Color.black.opacity(0.28), radius: 16, x: 4, y: 0)
                    .transition(.move(edge: .leading))
                    .zIndex(31)
                }
            }
            .onChange(of: mode) { _, newMode in
                if newMode == .expanded && showFloatingDrawer {
                    showFloatingDrawer = false
                }
            }
        }
        .background(WindowMinSizeConfigurator(minWidth: 340, minHeight: 420))
        .ignoresSafeArea(.container, edges: .top)
        .sheet(item: $previewInstallTool) { tool in
            InstallSheetView(tool: tool) {
                previewInstallTool = nil
                frequent.recordUsage(toolID: tool.id)
                if tool.effectiveRuntime == .app {
                    store.openInstalledApp(toolID: tool.id)
                } else {
                    openToolWorkspace(tool)
                }
            }
            .environmentObject(store)
        }
        .sheet(isPresented: $showSettings) {
            VStack(spacing: 0) {
                HStack {
                    Text("软件源与设置")
                        .font(.headline)
                    Spacer()
                    Button("完成") { showSettings = false }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                Divider()
                SettingsView()
                    .environmentObject(store)
            }
            .frame(width: 520, height: 380)
        }
        .sheet(isPresented: $showAccountSheet) {
            AccountSyncSheet()
                .environmentObject(store)
                .environmentObject(sync)
        }
        .background(
            Group {
                Button("") {
                    closeToolWorkspace()
                    selection = .all
                    isSearchFocused = true
                }
                .keyboardShortcut("k", modifiers: .command)

                Button("") {
                    closeToolWorkspace()
                    selection = .all
                }
                .keyboardShortcut("1", modifiers: .command)

                Button("") {
                    closeToolWorkspace()
                    selection = .clipboard
                }
                .keyboardShortcut("2", modifiers: .command)

                Button("") {
                    closeToolWorkspace()
                    selection = .apps
                }
                .keyboardShortcut("3", modifiers: .command)

                Button("") {
                    if sync.isSignedIn {
                        Task { await clipboard.uploadFromSystemPasteboard(using: sync) }
                    } else {
                        showAccountSheet = true
                    }
                }
                .keyboardShortcut("v", modifiers: [.command, .shift])
            }
            .opacity(0)
        )
        .onReceive(sync.$isOwner) { owner in
            store.viewerIsOwner = owner
            if let tool = activeTool, !store.allTools.contains(where: { $0.id == tool.id }) {
                closeToolWorkspace()
            }
        }
        .task {
            if CommandLine.arguments.contains("--open-clipboard") {
                selection = .clipboard
            }
            await store.loadCatalogIfNeeded()
            if selection != .clipboard {
                isSearchFocused = true
            }
            if sync.isSignedIn && clipboard.items.isEmpty {
                await clipboard.fetchItems(using: sync, limit: 10)
            }
            metrics.refreshOnce()
        }
    }

    // MARK: - Top Compact Bar (When Sidebar & Icons Are Completely Hidden)

    private var currentSectionTitle: String {
        if let tool = activeTool {
            return tool.name
        }
        switch selection {
        case .all: return "瞬时工作台"
        case .ready: return "就绪与已装"
        case .frequent: return "常用软件"
        case .clipboard: return "云剪贴板"
        case .apps: return "常用软件库"
        case .category(let cat): return cat
        }
    }

    private func compactHiddenSidebarTopBar(windowWidth: CGFloat) -> some View {
        HStack(spacing: 8) {
            Spacer().frame(width: 72)

            Button {
                if windowWidth >= MainLayoutMetrics.autoCollapseTextWindowWidth {
                    withAnimation(.snappy(duration: 0.18)) {
                        manualSidebarModeRaw = MainSidebarDisplayMode.expanded.rawValue
                    }
                } else if windowWidth >= MainLayoutMetrics.autoHideIconsWindowWidth {
                    withAnimation(.snappy(duration: 0.18)) {
                        manualSidebarModeRaw = MainSidebarDisplayMode.compactIcons.rawValue
                    }
                } else {
                    withAnimation(.snappy(duration: 0.18)) {
                        showFloatingDrawer.toggle()
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "sidebar.left")
                        .font(.system(size: 13, weight: .medium))
                    Text("常用软件")
                        .font(.system(size: 11.5, weight: .medium))
                        .lineLimit(1)
                }
                .foregroundStyle(theme.bodyText)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(theme.selectionBG.opacity(0.8), in: RoundedRectangle(cornerRadius: 6))
                .contentShape(RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .help("唤出常用软件与侧边栏")

            Text(currentSectionTitle)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(theme.secondaryText)
                .lineLimit(1)

            Spacer(minLength: 4)
        }
        .padding(.trailing, 12)
        .frame(height: 38)
        .background(theme.sidebarBG)
    }

    // MARK: - Resizable Splitter

    private func sidebarResizeSplitter(windowWidth: CGFloat, currentMode: MainSidebarDisplayMode) -> some View {
        Rectangle()
            .fill(
                (isDraggingSplitter || isSplitterHovered)
                ? Color.accentColor.opacity(0.65)
                : theme.divider
            )
            .frame(width: 1)
            .overlay {
                ResizeCursorArea()
                    .frame(width: 9)
                    .contentShape(Rectangle())
                    .onHover { isSplitterHovered = $0 }
                    .onTapGesture(count: 2) {
                        toggleSidebarMode(windowWidth: windowWidth, currentMode: currentMode)
                    }
                    .gesture(sidebarDragGesture(windowWidth: max(windowWidth, 340), currentMode: currentMode))
            }
    }

    private func sidebarDragGesture(windowWidth: CGFloat, currentMode: MainSidebarDisplayMode) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .named("mainSplit"))
            .onChanged { value in
                if dragStartWidth == nil {
                    dragStartWidth = effectiveSidebarWidth(for: currentMode)
                    dragInitialExpandedWidth = currentMode == .expanded
                        ? effectiveSidebarWidth(for: .expanded)
                        : max(CGFloat(savedSidebarWidth), MainLayoutMetrics.minExpandedSidebarWidth)
                    isDraggingSplitter = true
                }
                guard let startW = dragStartWidth else { return }
                let proposed = startW + (value.location.x - value.startLocation.x)

                if proposed < MainLayoutMetrics.collapseToHiddenThreshold {
                    savedSidebarWidth = Double(max(dragInitialExpandedWidth, MainLayoutMetrics.minExpandedSidebarWidth))
                    if manualSidebarModeRaw != MainSidebarDisplayMode.hidden.rawValue {
                        withAnimation(.easeOut(duration: 0.14)) {
                            manualSidebarModeRaw = MainSidebarDisplayMode.hidden.rawValue
                        }
                    }
                } else if proposed < MainLayoutMetrics.collapseToIconsThreshold || windowWidth < MainLayoutMetrics.autoCollapseTextWindowWidth {
                    savedSidebarWidth = Double(max(dragInitialExpandedWidth, MainLayoutMetrics.minExpandedSidebarWidth))
                    if manualSidebarModeRaw != MainSidebarDisplayMode.compactIcons.rawValue {
                        withAnimation(.easeOut(duration: 0.14)) {
                            manualSidebarModeRaw = MainSidebarDisplayMode.compactIcons.rawValue
                        }
                    }
                } else {
                    let maxAllowed = min(
                        MainLayoutMetrics.maxExpandedSidebarWidth,
                        max(MainLayoutMetrics.minExpandedSidebarWidth, windowWidth - 300)
                    )
                    let clamped = min(max(proposed, MainLayoutMetrics.minExpandedSidebarWidth), maxAllowed)
                    savedSidebarWidth = Double(clamped)
                    if manualSidebarModeRaw != MainSidebarDisplayMode.expanded.rawValue {
                        withAnimation(.easeOut(duration: 0.14)) {
                            manualSidebarModeRaw = MainSidebarDisplayMode.expanded.rawValue
                        }
                    }
                }
            }
            .onEnded { _ in
                dragStartWidth = nil
                isDraggingSplitter = false
            }
    }

    private func toggleSidebarMode(windowWidth: CGFloat, currentMode: MainSidebarDisplayMode) {
        withAnimation(.snappy(duration: 0.18)) {
            if currentMode == .expanded {
                manualSidebarModeRaw = MainSidebarDisplayMode.compactIcons.rawValue
            } else if currentMode == .compactIcons {
                if windowWidth >= MainLayoutMetrics.autoCollapseTextWindowWidth {
                    if savedSidebarWidth < Double(MainLayoutMetrics.minExpandedSidebarWidth) {
                        savedSidebarWidth = 224
                    }
                    manualSidebarModeRaw = MainSidebarDisplayMode.expanded.rawValue
                } else {
                    showFloatingDrawer = true
                }
            } else {
                if windowWidth >= MainLayoutMetrics.autoCollapseTextWindowWidth {
                    manualSidebarModeRaw = MainSidebarDisplayMode.expanded.rawValue
                } else if windowWidth >= MainLayoutMetrics.autoHideIconsWindowWidth {
                    manualSidebarModeRaw = MainSidebarDisplayMode.compactIcons.rawValue
                } else {
                    showFloatingDrawer = true
                }
            }
        }
    }

    // MARK: - Right Main Canvas & Tool Navigation

    private func rightArea(windowWidth: CGFloat) -> some View {
        VStack(spacing: 0) {
            if let tool = activeTool {
                MainToolWorkspaceContainer(
                    frequent: frequent,
                    tool: tool,
                    activeManifest: activeManifest,
                    activeModuleDir: activeModuleDir,
                    onCloseWorkspace: closeToolWorkspace,
                    onReloadActiveWorkspace: reloadActiveWorkspace
                )
            } else if selection == .clipboard {
                CloudClipboardView(onRequestLogin: { showAccountSheet = true })
            } else if selection == .apps {
                RecommendedAppsView()
            } else {
                MainCardsHomeView(
                    frequent: frequent,
                    windowWidth: windowWidth,
                    selection: $selection,
                    searchText: $searchText,
                    isSearchFocused: $isSearchFocused,
                    filteredFlatTools: filteredFlatTools,
                    visibleGroups: visibleGroups,
                    activeToolID: activeTool?.id,
                    onOpenTool: handleToolTap,
                    onReloadActiveWorkspace: reloadActiveWorkspace,
                    onCloseToolWorkspace: closeToolWorkspace,
                    onPreviewInstall: { previewInstallTool = $0 },
                    onShowAccountSheet: { showAccountSheet = true }
                )
            }
        }
    }

    private func reloadActiveWorkspace(_ tool: CatalogTool) {
        activeTool = tool
        if tool.effectiveRuntime == .builtin || tool.effectiveRuntime == .command {
            activeModuleDir = store.resolveCommandModuleDir(for: tool)
            activeManifest = store.loadManifest(for: tool)
        } else {
            activeModuleDir = nil
            activeManifest = nil
        }
    }

    private func openToolWorkspace(_ tool: CatalogTool) {
        frequent.recordUsage(toolID: tool.id)
        reloadActiveWorkspace(tool)
        metrics.refreshOnce()
    }

    private func closeToolWorkspace() {
        activeTool = nil
        activeManifest = nil
        activeModuleDir = nil
    }

    private func handleToolTap(_ tool: CatalogTool) {
        guard !store.busyToolIDs.contains(tool.id) else { return }
        frequent.recordUsage(toolID: tool.id)
        if store.isReadyToUse(tool) {
            frequent.recordUsage(toolID: tool.id)
            if tool.effectiveRuntime == .app {
                store.openInstalledApp(toolID: tool.id)
            } else {
                openToolWorkspace(tool)
            }
        } else {
            previewInstallTool = tool
        }
    }
}
