import AppKit
import SwiftUI

// MARK: - Banners & Right Column: 最近 20 条复制

struct ClipboardBannerStack: View {
    @EnvironmentObject private var service: CloudClipboardService

    var body: some View {
        if let msg = service.statusMessage {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text(msg).font(.caption)
                Spacer()
                Button { service.statusMessage = nil } label: {
                    Image(systemName: "xmark").font(.caption2)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 7)
            .background(Color.green.opacity(0.12))
        }

        if let err = service.errorMessage {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(err).font(.caption).lineLimit(2)
                Spacer()
                Button { service.errorMessage = nil } label: {
                    Image(systemName: "xmark").font(.caption2)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 7)
            .background(Color.orange.opacity(0.14))
        }
    }
}

struct ClipboardRecentItemsPane: View {
    @EnvironmentObject private var sync: SyncClient
    @EnvironmentObject private var service: CloudClipboardService
    @Environment(\.colorScheme) private var colorScheme

    let filteredItems: [CloudClipboardItem]
    @Binding var filter: ClipboardFilter
    @Binding var searchText: String
    let onEditFavorite: (ClipboardFavorite) -> Void
    let onPreviewImage: (CloudClipboardItem) -> Void

    private var theme: ThemePalette { ThemePalette(colorScheme) }

    var body: some View {
        VStack(spacing: 0) {
            filterBar
            Divider().overlay(theme.subtleDivider)
            itemsCanvas
        }
    }

    private var filterPillsGroup: some View {
        HStack(spacing: 4) {
            ForEach(ClipboardFilter.allCases) { tab in
                Button {
                    filter = tab
                } label: {
                    Text(tab.rawValue)
                        .font(.system(size: 12, weight: filter == tab ? .semibold : .regular))
                        .lineLimit(1)
                        .foregroundStyle(filter == tab ? theme.primaryText : .secondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(
                            filter == tab ? theme.selectionBG : Color.clear,
                            in: Capsule()
                        )
                }
                .buttonStyle(.plain)
                .fixedSize()
            }
        }
    }

    private var capacityCountBadge: some View {
        Text("前 \(service.items.count)/\(CloudClipboardService.maxRecentItems) 条")
            .font(.system(size: 11, design: .monospaced))
            .lineLimit(1)
            .foregroundStyle(theme.secondaryText)
            .fixedSize()
    }

    private func searchInputBox(maxWidth: CGFloat?) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField("筛选记录…", text: $searchText)
                .textFieldStyle(.plain)
                .font(.caption)
            if !searchText.isEmpty {
                Button { searchText = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4.5)
        .frame(width: maxWidth, alignment: .leading)
        .frame(maxWidth: maxWidth == nil ? .infinity : nil, alignment: .leading)
        .background(theme.inputBG, in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(theme.inputBorder, lineWidth: 0.8))
    }

    private var filterBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                filterPillsGroup
                capacityCountBadge
                Spacer(minLength: 8)
                searchInputBox(maxWidth: 140)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    filterPillsGroup
                    Spacer(minLength: 4)
                    capacityCountBadge
                }
                searchInputBox(maxWidth: nil)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var itemsCanvas: some View {
        if filteredItems.isEmpty && !service.isLoading {
            Spacer()
            ContentUnavailableView(
                service.items.isEmpty ? "剪贴板记录还是空的" : "没有匹配的记录",
                systemImage: "doc.on.clipboard",
                description: Text(
                    service.items.isEmpty
                    ? "现在在任意软件按 ⌘C 复制文字或截图，会自动保留最新 \(CloudClipboardService.maxRecentItems) 条供你点选与收藏。"
                    : "尝试切换分类筛选或清空搜索关键词。"
                )
            )
            Spacer()
        } else {
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(filteredItems) { item in
                        let matchedFav = service.matchingFavorite(for: item)
                        ClipboardItemCard(
                            item: item,
                            isCurrentDevice: item.deviceId == sync.deviceId || item.deviceId == "local",
                            isFavorited: matchedFav != nil,
                            isCopied: service.recentlyCopiedID == item.id,
                            cachedImage: service.thumbnailCache[item.id],
                            isBusy: service.busyItemIDs.contains(item.id),
                            onCopy: { Task { await service.copyToSystemPasteboard(item, using: sync) } },
                            onToggleFavorite: { Task { await service.toggleFavorite(for: item, using: sync) } },
                            onEditFavorite: {
                                if let fav = matchedFav {
                                    onEditFavorite(fav)
                                }
                            },
                            onSave: { Task { await service.saveToDisk(item, using: sync) } },
                            onDelete: { Task { await service.deleteItem(item, using: sync) } },
                            onPreviewImage: { onPreviewImage(item) }
                        )
                        .task(id: item.id) {
                            if item.kind == .image {
                                await service.loadThumbnailIfNeeded(for: item, using: sync)
                            }
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            }
        }
    }
}

// MARK: - Recent Clipboard Item Card

struct ClipboardItemCard: View {
    @Environment(\.colorScheme) private var colorScheme
    let item: CloudClipboardItem
    let isCurrentDevice: Bool
    let isFavorited: Bool
    let isCopied: Bool
    let cachedImage: NSImage?
    let isBusy: Bool
    let onCopy: () -> Void
    let onToggleFavorite: () -> Void
    let onEditFavorite: () -> Void
    let onSave: () -> Void
    let onDelete: () -> Void
    let onPreviewImage: () -> Void

    @State private var isHovered = false

    private var theme: ThemePalette { ThemePalette(colorScheme) }

    private var accentColor: Color {
        switch item.kind {
        case .image: return JoshBoxPalette.clipboardBrandCyan
        case .text: return JoshBoxPalette.clipboardTextGreen
        case .file, .unknown: return JoshBoxPalette.clipboardFilePurple
        }
    }

    private var shortRelativeTime: String {
        let sec = max(0, Int(Date().timeIntervalSince(item.createdDate)))
        if sec < 60 { return "刚刚" }
        if sec < 3600 { return "\(sec / 60)分钟前" }
        if sec < 86_400 { return "\(sec / 3600)小时前" }
        return "\(sec / 86_400)天前"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Label(item.kind.displayName, systemImage: item.kind.systemImage)
                    .font(.caption2.weight(.semibold))
                    .lineLimit(1)
                    .foregroundStyle(accentColor)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(accentColor.opacity(0.14), in: Capsule())
                    .fixedSize()

                Text("\(item.deviceName) · \(shortRelativeTime)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(-1)

                Spacer(minLength: 4)

                if isBusy {
                    ProgressView().controlSize(.small)
                } else {
                    if item.kind == .text {
                        Button(action: onToggleFavorite) {
                            HStack(spacing: 3) {
                                Image(systemName: isFavorited ? "star.fill" : "star")
                                    .foregroundStyle(isFavorited ? .orange : theme.bodyText)
                                Text(isFavorited ? "已收藏" : "收藏")
                                    .lineLimit(1)
                                    .foregroundStyle(isFavorited ? .orange : theme.bodyText)
                            }
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3.5)
                            .background(
                                isFavorited ? Color.orange.opacity(0.15) : theme.selectionBG,
                                in: RoundedRectangle(cornerRadius: 6)
                            )
                        }
                        .buttonStyle(.plain)
                        .fixedSize()
                        .help(isFavorited ? "已在左侧常用调用句中，点击取消收藏" : "收藏到左侧「常用调用句」")
                    }

                    Button(action: onCopy) {
                        Label(
                            isCopied
                                ? "已复制"
                                : (item.kind == .image ? "复制图片" : (item.kind == .text ? "复制" : "复制文件")),
                            systemImage: isCopied ? "checkmark" : "doc.on.doc"
                        )
                        .font(.caption)
                        .lineLimit(1)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(isCopied ? .green : .accentColor)
                    .controlSize(.small)
                    .fixedSize()

                    if item.kind != .text {
                        Button(action: onSave) {
                            Image(systemName: "square.and.arrow.down")
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .fixedSize()
                        .help("另存为…")
                    }

                    if let url = item.detectedURL {
                        Button {
                            NSWorkspace.shared.open(url)
                        } label: {
                            Image(systemName: "safari")
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .fixedSize()
                        .help("在浏览器中打开链接")
                    }

                    Button(role: .destructive, action: onDelete) {
                        Image(systemName: "trash")
                            .font(.caption)
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .help("删除此条记录")
                }
            }

            switch item.kind {
            case .text:
                Button(action: onCopy) {
                    Text(item.textContent ?? item.title)
                        .font(.system(size: 13))
                        .foregroundStyle(theme.bodyText)
                        .lineLimit(5)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(theme.previewBG, in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("点一下自动复制进本机剪贴板")

            case .image:
                HStack(spacing: 12) {
                    Button(action: onPreviewImage) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 8)
                                .fill(theme.previewBG)
                                .frame(width: 200, height: 120)
                            if let img = cachedImage {
                                Image(nsImage: img)
                                    .resizable()
                                    .aspectRatio(contentMode: .fit)
                                    .frame(maxWidth: 200, maxHeight: 120)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                            } else {
                                VStack(spacing: 6) {
                                    ProgressView().controlSize(.small)
                                    Text("按需加载预览…")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .help("点击查看大图")

                    VStack(alignment: .leading, spacing: 5) {
                        Text(item.title)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(2)
                        Text("\(item.mimeType) · \(item.formattedSize)")
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                        Text("点击预览查看大图，或点「复制图片」直接粘贴到其他软件。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }

            case .file, .unknown:
                Button(action: onCopy) {
                    HStack(spacing: 12) {
                        Image(systemName: "doc.zipper")
                            .font(.system(size: 22))
                            .foregroundStyle(accentColor)
                            .frame(width: 42, height: 42)
                            .background(accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))

                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.title)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(theme.primaryText)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text("\(item.mimeType) · \(item.formattedSize) · 点击即可复制到剪贴板")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(10)
                    .background(theme.previewBG, in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(12)
        .background(
            isCopied
                ? Color.green.opacity(theme.isDark ? 0.09 : 0.06)
                : (isHovered ? theme.cardHoverBG : theme.cardBG),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    isCopied
                        ? Color.green.opacity(0.65)
                        : (isHovered ? theme.cardHoverBorder : theme.cardBorder),
                    lineWidth: 1
                )
        )
        .shadow(color: theme.isDark ? .clear : Color.black.opacity(0.035), radius: 3, x: 0, y: 1)
        .onHover { isHovered = $0 }
    }
}
