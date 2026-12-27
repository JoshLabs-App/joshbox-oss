import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct CloudClipboardView: View {
    @EnvironmentObject private var sync: SyncClient
    @EnvironmentObject private var service: CloudClipboardService
    @Environment(\.colorScheme) private var colorScheme
    let onRequestLogin: () -> Void

    private var theme: ThemePalette { ThemePalette(colorScheme) }

    /// 当三栏模式下右侧内容区可用宽度小于该阈值（或手动将中栏分界线拉近右边缘）时，自动收起右栏（最近 20 条复制）
    private static let autoCollapseRightPaneWidth: CGFloat = 600
    private static let minFavoritesPaneWidth: CGFloat = 195
    private static let minRecentPaneWidth: CGFloat = 240
    private static let snapCollapseRightMargin: CGFloat = 165

    @AppStorage("joshbox.clipboard.favoritesWidth") private var favoritesColumnWidth: Double = 244
    @AppStorage("joshbox.clipboard.rightCollapsed") private var manualRightCollapsed: Bool = false
    @State private var compactTab: CompactClipboardTab = .favorites
    @State private var dragStartWidth: CGFloat?
    @State private var dragInitialFavWidth: CGFloat = 244
    @State private var isDraggingSplitter = false
    @State private var isSplitterHovered = false

    @State private var filter: ClipboardFilter = .all
    @State private var searchText = ""
    @State private var favoriteSearchText = ""
    @State private var quickText = ""
    @State private var isDropTargeted = false
    @State private var previewImageItem: CloudClipboardItem?
    @State private var editorTarget: FavoriteEditorTarget?
    @State private var showClearConfirm = false

    private var filteredItems: [CloudClipboardItem] {
        let byKind: [CloudClipboardItem]
        switch filter {
        case .all:
            byKind = service.items
        case .image:
            byKind = service.items.filter { $0.kind == .image }
        case .text:
            byKind = service.items.filter { $0.kind == .text }
        case .file:
            byKind = service.items.filter {
                if case .file = $0.kind { return true }
                if case .unknown = $0.kind { return true }
                return false
            }
        }

        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return byKind }
        return byKind.filter { item in
            item.title.lowercased().contains(query) ||
            (item.textContent?.lowercased().contains(query) ?? false) ||
            item.deviceName.lowercased().contains(query)
        }
    }

    private var filteredFavorites: [ClipboardFavorite] {
        let query = favoriteSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return service.favorites }
        return service.favorites.filter { fav in
            fav.title.lowercased().contains(query) ||
            fav.textContent.lowercased().contains(query)
        }
    }

    var body: some View {
        GeometryReader { outerGeo in
            let paneW = max(outerGeo.size.width, 300)
            let canShowBothColumns = paneW >= Self.autoCollapseRightPaneWidth
            let isRightCollapsed = !canShowBothColumns || manualRightCollapsed

            VStack(spacing: 0) {
                ClipboardHeaderBar(
                    availW: paneW,
                    canShowBothColumns: canShowBothColumns,
                    isRightCollapsed: isRightCollapsed,
                    onPickFileAndUpload: pickFileAndUpload,
                    onToggleRightCollapsed: {
                        withAnimation(.snappy(duration: 0.18)) {
                            manualRightCollapsed.toggle()
                        }
                    },
                    onRequestClearConfirm: { showClearConfirm = true }
                )
                Divider().overlay(theme.subtleDivider)

                if !sync.isSignedIn {
                    ClipboardLocalModeSyncBanner(
                        isCompact: paneW < 540,
                        onRequestLogin: onRequestLogin
                    )
                    Divider().overlay(theme.subtleDivider)
                }

                ClipboardComposerBar(
                    isCompact: paneW < 460,
                    quickText: $quickText,
                    onOpenNewFavoriteEditor: { editorTarget = .createNew() }
                )
                Divider().overlay(theme.subtleDivider)
                ClipboardBannerStack()

                GeometryReader { splitGeo in
                    let availW = max(splitGeo.size.width, 300)
                    let maxAllowedLeft = max(Self.minFavoritesPaneWidth, availW - Self.minRecentPaneWidth - 1)
                    let leftW = min(max(CGFloat(favoritesColumnWidth), Self.minFavoritesPaneWidth), maxAllowedLeft)
                    let rightW = max(Self.minRecentPaneWidth, availW - leftW - 1)

                    if isRightCollapsed {
                        HStack(spacing: 0) {
                            ClipboardCollapsedSingleColumnView(
                                compactTab: $compactTab,
                                canReopenRightSplit: canShowBothColumns && manualRightCollapsed,
                                onNewFavorite: { editorTarget = .createNew() },
                                onReopenRightSplit: {
                                    withAnimation(.snappy(duration: 0.18)) {
                                        manualRightCollapsed = false
                                    }
                                },
                                favoritesContent: {
                                    ClipboardFavoritesListContent(
                                        filteredFavorites: filteredFavorites,
                                        favoriteSearchText: $favoriteSearchText,
                                        onEditFavorite: { editorTarget = .edit($0) }
                                    )
                                },
                                recentContent: {
                                    recentItemsPane
                                }
                            )
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .clipped()

                            if canShowBothColumns && manualRightCollapsed {
                                // 宽窗下手动收起右栏后，右侧边缘保留细微拖回热区
                                Color.clear
                                    .frame(width: 4)
                                    .overlay(alignment: .trailing) {
                                        ClipboardResizeCursorArea()
                                            .frame(width: 8)
                                            .contentShape(Rectangle())
                                            .gesture(splitterDragGesture(availW: availW, isCurrentlyCollapsed: true))
                                    }
                            }
                        }
                        .coordinateSpace(name: "clipSplit")
                    } else {
                        HStack(spacing: 0) {
                            ClipboardFavoritesSidebar(
                                filteredFavorites: filteredFavorites,
                                favoriteSearchText: $favoriteSearchText,
                                onNewFavorite: { editorTarget = .createNew() },
                                onEditFavorite: { editorTarget = .edit($0) }
                            )
                            .frame(width: leftW, height: splitGeo.size.height)
                            .clipped()

                            ClipboardFavoritesSplitter(
                                isDraggingSplitter: isDraggingSplitter,
                                isSplitterHovered: $isSplitterHovered,
                                onDoubleTapToggle: {
                                    withAnimation(.snappy(duration: 0.18)) {
                                        manualRightCollapsed.toggle()
                                    }
                                },
                                dragGesture: splitterDragGesture(availW: availW, isCurrentlyCollapsed: false)
                            )

                            recentItemsPane
                                .frame(width: rightW, height: splitGeo.size.height)
                                .clipped()
                        }
                        .coordinateSpace(name: "clipSplit")
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .animation(isDraggingSplitter ? nil : .snappy(duration: 0.18), value: isRightCollapsed)
            }
            .frame(width: outerGeo.size.width, height: outerGeo.size.height)
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                    .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        VStack(spacing: 8) {
                            Image(systemName: "arrow.up.doc.fill")
                                .font(.system(size: 32))
                                .foregroundStyle(.tint)
                            Text("松手即可上传到跨设备云剪贴板")
                                .font(.headline)
                        }
                    )
                    .padding(16)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDroppedProviders(providers)
            return true
        }
        .sheet(item: $previewImageItem) { item in
            ImageLightboxSheet(
                item: item,
                thumbnailImage: service.thumbnailCache[item.id],
                loadFullImage: { await service.loadFullImage(for: item, using: sync) },
                onCopy: { Task { await service.copyToSystemPasteboard(item, using: sync) } },
                onSave: { Task { await service.saveToDisk(item, using: sync) } }
            )
        }
        .sheet(item: $editorTarget) { target in
            FavoriteEditorSheet(
                isEditing: target.editingID != nil,
                initialTitle: target.initialTitle,
                initialContent: target.initialContent,
                initialPinned: target.initialPinned
            ) { title, content, isPinned in
                Task {
                    await service.saveFavorite(
                        editingID: target.editingID,
                        title: title,
                        textContent: content,
                        isPinned: isPinned,
                        using: sync
                    )
                }
            }
        }
        .alert("确认清空最近剪贴板历史？", isPresented: $showClearConfirm) {
            Button("取消", role: .cancel) {}
            Button("清空历史记录", role: .destructive) {
                Task { await service.clearAll(using: sync) }
            }
        } message: {
            Text("将清空右侧最近 \(CloudClipboardService.maxRecentItems) 条复制记录；左侧收藏的「常用调用句」会完整保留。")
        }
        .task(id: sync.email) {
            if sync.isSignedIn {
                await service.fetchItems(using: sync, limit: CloudClipboardService.maxRecentItems)
            }
        }
        .onDisappear {
            service.releaseMemory()
        }
    }

    private var recentItemsPane: some View {
        ClipboardRecentItemsPane(
            filteredItems: filteredItems,
            filter: $filter,
            searchText: $searchText,
            onEditFavorite: { editorTarget = .edit($0) },
            onPreviewImage: { previewImageItem = $0 }
        )
    }

    // MARK: - Split Drag & File Upload Helpers

    private func splitterDragGesture(availW: CGFloat, isCurrentlyCollapsed: Bool) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .named("clipSplit"))
            .onChanged { value in
                if dragStartWidth == nil {
                    if isCurrentlyCollapsed {
                        dragStartWidth = availW
                        dragInitialFavWidth = min(
                            max(CGFloat(favoritesColumnWidth), Self.minFavoritesPaneWidth),
                            availW - Self.minRecentPaneWidth - 1
                        )
                    } else {
                        let currentLeft = min(
                            max(CGFloat(favoritesColumnWidth), Self.minFavoritesPaneWidth),
                            max(Self.minFavoritesPaneWidth, availW - Self.minRecentPaneWidth - 1)
                        )
                        dragStartWidth = currentLeft
                        dragInitialFavWidth = currentLeft
                    }
                    isDraggingSplitter = true
                }
                guard let startW = dragStartWidth else { return }
                let proposed = startW + (value.location.x - value.startLocation.x)
                let remainingRight = availW - proposed

                if remainingRight < Self.snapCollapseRightMargin {
                    favoritesColumnWidth = Double(dragInitialFavWidth)
                    if !manualRightCollapsed {
                        withAnimation(.easeOut(duration: 0.14)) {
                            manualRightCollapsed = true
                        }
                    }
                } else {
                    let maxLeft = max(Self.minFavoritesPaneWidth, availW - Self.minRecentPaneWidth - 1)
                    let clamped = min(max(proposed, Self.minFavoritesPaneWidth), maxLeft)
                    favoritesColumnWidth = Double(clamped)
                    if manualRightCollapsed {
                        withAnimation(.easeOut(duration: 0.14)) {
                            manualRightCollapsed = false
                        }
                    }
                }
            }
            .onEnded { _ in
                dragStartWidth = nil
                isDraggingSplitter = false
            }
    }

    private func pickFileAndUpload() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "上传到云剪贴板"
        if panel.runModal() == .OK, let url = panel.url {
            Task { await service.uploadFileURL(url, using: sync) }
        }
    }

    private func handleDroppedProviders(_ providers: [NSItemProvider]) {
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    let resolvedURL: URL?
                    if let data = item as? Data {
                        resolvedURL = URL(dataRepresentation: data, relativeTo: nil)
                    } else if let url = item as? URL {
                        resolvedURL = url
                    } else {
                        resolvedURL = nil
                    }
                    if let fileURL = resolvedURL {
                        Task { @MainActor in
                            await service.uploadFileURL(fileURL, using: sync)
                        }
                    }
                }
            }
        }
    }
}
