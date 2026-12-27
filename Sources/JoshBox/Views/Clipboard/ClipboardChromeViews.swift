import AppKit
import SwiftUI

enum ClipboardFilter: String, CaseIterable, Identifiable {
    case all = "全部"
    case image = "图片"
    case text = "文字"
    case file = "文件"

    var id: String { rawValue }
}

struct FavoriteEditorTarget: Identifiable {
    let id: String
    let editingID: String?
    let initialTitle: String
    let initialContent: String
    let initialPinned: Bool

    static func createNew(prefill: String = "") -> FavoriteEditorTarget {
        FavoriteEditorTarget(
            id: "new-\(UUID().uuidString)",
            editingID: nil,
            initialTitle: "",
            initialContent: prefill,
            initialPinned: false
        )
    }

    static func edit(_ fav: ClipboardFavorite) -> FavoriteEditorTarget {
        FavoriteEditorTarget(
            id: "edit-\(fav.id)",
            editingID: fav.id,
            initialTitle: fav.hasCustomTitle ? fav.title : "",
            initialContent: fav.textContent,
            initialPinned: fav.isPinned
        )
    }
}

enum CompactClipboardTab: String {
    case favorites
    case recent
}

// MARK: - Header & Sync Banner

struct ClipboardHeaderBar: View {
    @EnvironmentObject private var sync: SyncClient
    @EnvironmentObject private var service: CloudClipboardService
    @Environment(\.colorScheme) private var colorScheme

    let availW: CGFloat
    let canShowBothColumns: Bool
    let isRightCollapsed: Bool
    let onPickFileAndUpload: () -> Void
    let onToggleRightCollapsed: () -> Void
    let onRequestClearConfirm: () -> Void

    private var theme: ThemePalette { ThemePalette(colorScheme) }

    var body: some View {
        let isCompact = availW < 560

        HStack(spacing: isCompact ? 7 : 10) {
            Image(systemName: "doc.on.clipboard.fill")
                .font(.system(size: isCompact ? 14.5 : 16))
                .foregroundStyle(JoshBoxPalette.clipboardBrandCyan)

            if isCompact {
                Text("云剪贴板")
                    .font(.system(size: 13.5, weight: .semibold))
                    .lineLimit(1)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text("跨设备云剪贴板")
                        .font(.headline)
                        .lineLimit(1)
                    Text("自动保留前 \(CloudClipboardService.maxRecentItems) 个复制供选择 · 收藏常用调用句多机同步，点一下即复制")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .layoutPriority(-1)
            }

            Spacer(minLength: 4)

            Button {
                service.autoCaptureEnabled.toggle()
            } label: {
                HStack(spacing: 4) {
                    Circle()
                        .fill(service.autoCaptureEnabled ? Color.green : theme.secondaryText.opacity(0.5))
                        .frame(width: 6, height: 6)
                    Text(isCompact
                         ? (service.autoCaptureEnabled ? "\(CloudClipboardService.maxRecentItems)条" : "暂停")
                         : (service.autoCaptureEnabled ? "自动留\(CloudClipboardService.maxRecentItems)条" : "已暂停记录"))
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                        .foregroundStyle(service.autoCaptureEnabled ? theme.bodyText : .secondary)
                }
                .padding(.horizontal, isCompact ? 7 : 9)
                .padding(.vertical, 5)
                .background(theme.selectionBG, in: Capsule())
            }
            .buttonStyle(.plain)
            .fixedSize()
            .help("开启后，在任意软件按 ⌘C 复制文字或截图会自动保留最新 \(CloudClipboardService.maxRecentItems) 条（自动忽略密码管理器）")

            Button {
                Task { await service.uploadFromSystemPasteboard(using: sync) }
            } label: {
                if service.isUploading {
                    ProgressView().controlSize(.small)
                } else {
                    Label(isCompact ? "粘贴" : "粘贴剪贴板", systemImage: "clipboard.fill")
                        .lineLimit(1)
                }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .fixedSize()
            .disabled(service.isUploading)
            .keyboardShortcut("v", modifiers: [.command, .shift])
            .help("读取当前系统剪贴板中的图片、文字或文件并同步（快捷键 ⇧⌘V）")

            Button(action: onPickFileAndUpload) {
                if isCompact {
                    Image(systemName: "plus.circle")
                } else {
                    Label("传文件/图", systemImage: "plus.circle")
                        .lineLimit(1)
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .fixedSize()
            .disabled(service.isUploading)
            .help("上传图片或文件到云剪贴板")

            if sync.isSignedIn {
                Button {
                    Task { await service.fetchItems(using: sync, limit: CloudClipboardService.maxRecentItems) }
                } label: {
                    if service.isLoading {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize()
                .disabled(service.isLoading)
                .help("刷新多端最新同步内容")
            }

            if canShowBothColumns {
                Button(action: onToggleRightCollapsed) {
                    Image(systemName: "sidebar.right")
                        .font(.system(size: 13))
                        .foregroundStyle(isRightCollapsed ? Color.accentColor : .secondary)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize()
                .help(isRightCollapsed ? "展开右栏（最近 \(CloudClipboardService.maxRecentItems) 条复制）" : "收起右栏（仅看常用调用句）")
            }

            if !service.items.isEmpty {
                Menu {
                    Button("清空最近 \(CloudClipboardService.maxRecentItems) 条历史", role: .destructive) {
                        onRequestClearConfirm()
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(width: 24)
                .fixedSize()
            }
        }
        .padding(.horizontal, isCompact ? 12 : 18)
        .padding(.top, isCompact ? 11 : 16)
        .padding(.bottom, isCompact ? 9 : 12)
    }
}

struct ClipboardLocalModeSyncBanner: View {
    @Environment(\.colorScheme) private var colorScheme
    let isCompact: Bool
    let onRequestLogin: () -> Void

    private var theme: ThemePalette { ThemePalette(colorScheme) }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "icloud")
                .font(.caption)
                .foregroundStyle(JoshBoxPalette.clipboardBrandCyan)
            Text(isCompact
                 ? "本机离线保存中，登录可多机同步"
                 : "当前未登录多设备同步，前 \(CloudClipboardService.maxRecentItems) 条复制与常用调用句已保存在本机；登录同一账号即可在多台电脑间共享。")
                .font(.caption)
                .foregroundStyle(theme.secondaryText)
                .lineLimit(1)
            Spacer(minLength: 4)
            Button(isCompact ? "登录" : "登录多机同步", action: onRequestLogin)
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        .padding(.horizontal, isCompact ? 12 : 20)
        .padding(.vertical, 7)
        .background(theme.isDark ? Color.white.opacity(0.025) : Color.accentColor.opacity(0.05))
    }
}

// MARK: - Composer Bar & Collapsed Single-Column Switcher

struct ClipboardComposerBar: View {
    @EnvironmentObject private var sync: SyncClient
    @EnvironmentObject private var service: CloudClipboardService
    @Environment(\.colorScheme) private var colorScheme

    let isCompact: Bool
    @Binding var quickText: String
    let onOpenNewFavoriteEditor: () -> Void

    private var theme: ThemePalette { ThemePalette(colorScheme) }

    var body: some View {
        HStack(spacing: isCompact ? 6 : 8) {
            TextField(
                isCompact ? "输入文字回车同步，或点右侧存句…" : "输入或粘贴文字，回车同步到剪贴板…（也可直接存入左侧常用调用句，或拖入图片/文件）",
                text: $quickText
            )
            .textFieldStyle(.plain)
            .font(.system(size: 13))
            .padding(.horizontal, 11)
            .padding(.vertical, 7.5)
            .background(theme.inputBG, in: RoundedRectangle(cornerRadius: 8))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(theme.inputBorder, lineWidth: 1)
            )
            .onSubmit {
                let payload = quickText
                quickText = ""
                Task { await service.uploadText(payload, using: sync) }
            }

            Button("发送") {
                let payload = quickText
                quickText = ""
                Task { await service.uploadText(payload, using: sync) }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .fixedSize()
            .disabled(service.isUploading || quickText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            Button {
                let trimmed = quickText.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty {
                    onOpenNewFavoriteEditor()
                } else {
                    let payload = quickText
                    quickText = ""
                    Task {
                        await service.saveFavorite(
                            editingID: nil,
                            title: "",
                            textContent: payload,
                            isPinned: false,
                            using: sync
                        )
                    }
                }
            } label: {
                Label(isCompact ? "存句" : "存为调用句", systemImage: "star")
                    .lineLimit(1)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .fixedSize()
            .help("将输入框文字直接存到「常用调用句」，或打开新建窗口")
        }
        .padding(.horizontal, isCompact ? 12 : 20)
        .padding(.vertical, 9)
    }
}

struct ClipboardCollapsedSingleColumnView<FavoritesContent: View, RecentContent: View>: View {
    @EnvironmentObject private var service: CloudClipboardService
    @Environment(\.colorScheme) private var colorScheme

    @Binding var compactTab: CompactClipboardTab
    let canReopenRightSplit: Bool
    let onNewFavorite: () -> Void
    let onReopenRightSplit: () -> Void
    @ViewBuilder let favoritesContent: () -> FavoritesContent
    @ViewBuilder let recentContent: () -> RecentContent

    private var theme: ThemePalette { ThemePalette(colorScheme) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Button {
                    compactTab = .favorites
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "star.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.orange)
                        Text("常用调用句")
                            .font(.system(size: 12.5, weight: compactTab == .favorites ? .semibold : .regular))
                            .lineLimit(1)
                        if !service.favorites.isEmpty {
                            Text("\(service.favorites.count)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(theme.secondaryText)
                        }
                    }
                    .foregroundStyle(compactTab == .favorites ? theme.primaryText : theme.secondaryText)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(compactTab == .favorites ? theme.selectionBG : Color.clear, in: Capsule())
                }
                .buttonStyle(.plain)

                Button {
                    compactTab = .recent
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.system(size: 11))
                        Text("最近复制")
                            .font(.system(size: 12.5, weight: compactTab == .recent ? .semibold : .regular))
                            .lineLimit(1)
                        if !service.items.isEmpty {
                            Text("\(service.items.count)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(theme.secondaryText)
                        }
                    }
                    .foregroundStyle(compactTab == .recent ? theme.primaryText : theme.secondaryText)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(compactTab == .recent ? theme.selectionBG : Color.clear, in: Capsule())
                }
                .buttonStyle(.plain)

                Spacer(minLength: 4)

                if compactTab == .favorites {
                    Button(action: onNewFavorite) {
                        HStack(spacing: 3) {
                            Image(systemName: "plus")
                                .font(.system(size: 10, weight: .bold))
                            Text("新建")
                                .font(.system(size: 11, weight: .medium))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(theme.selectionBG, in: Capsule())
                        .foregroundStyle(theme.primaryText)
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                }

                if canReopenRightSplit {
                    Button(action: onReopenRightSplit) {
                        Image(systemName: "sidebar.right")
                            .font(.system(size: 12))
                            .foregroundStyle(theme.secondaryText)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 4)
                    }
                    .buttonStyle(.plain)
                    .help("展开右侧「最近复制」分栏")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(theme.favoritesPaneBG)

            Divider().overlay(theme.subtleDivider)

            if compactTab == .favorites {
                favoritesContent()
                    .background(theme.favoritesPaneBG)
            } else {
                recentContent()
            }
        }
    }
}

// MARK: - Splitter & Resize Cursor

struct ClipboardFavoritesSplitter<DragG: Gesture>: View {
    @Environment(\.colorScheme) private var colorScheme
    let isDraggingSplitter: Bool
    @Binding var isSplitterHovered: Bool
    let onDoubleTapToggle: () -> Void
    let dragGesture: DragG

    private var theme: ThemePalette { ThemePalette(colorScheme) }

    var body: some View {
        Rectangle()
            .fill((isDraggingSplitter || isSplitterHovered) ? Color.accentColor.opacity(0.65) : theme.divider)
            .frame(width: 1)
            .overlay {
                ClipboardResizeCursorArea()
                    .frame(width: 9)
                    .contentShape(Rectangle())
                    .onHover { isSplitterHovered = $0 }
                    .onTapGesture(count: 2, perform: onDoubleTapToggle)
                    .gesture(dragGesture)
            }
    }
}

struct ClipboardResizeCursorArea: NSViewRepresentable {
    func makeNSView(context: Context) -> ResizeCursorNSView {
        ResizeCursorNSView()
    }

    func updateNSView(_ nsView: ResizeCursorNSView, context: Context) {
        nsView.window?.invalidateCursorRects(for: nsView)
    }

    final class ResizeCursorNSView: NSView {
        override func resetCursorRects() {
            super.resetCursorRects()
            addCursorRect(bounds, cursor: .resizeLeftRight)
        }
    }
}
