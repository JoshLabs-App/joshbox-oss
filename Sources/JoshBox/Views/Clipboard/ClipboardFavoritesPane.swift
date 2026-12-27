import SwiftUI

// MARK: - Left Column: 常用调用句 (Favorites)

struct ClipboardFavoritesSidebar: View {
    @EnvironmentObject private var service: CloudClipboardService
    @Environment(\.colorScheme) private var colorScheme

    let filteredFavorites: [ClipboardFavorite]
    @Binding var favoriteSearchText: String
    let onNewFavorite: () -> Void
    let onEditFavorite: (ClipboardFavorite) -> Void

    private var theme: ThemePalette { ThemePalette(colorScheme) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "star.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.orange)
                Text("常用调用句")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(theme.primaryText)
                    .lineLimit(1)

                if !service.favorites.isEmpty {
                    Text("\(service.favorites.count)")
                        .font(.caption2.monospacedDigit().weight(.medium))
                        .foregroundStyle(theme.secondaryText)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(theme.selectionBG, in: Capsule())
                }

                Spacer()

                Button(action: onNewFavorite) {
                    HStack(spacing: 3) {
                        Image(systemName: "plus")
                            .font(.system(size: 10, weight: .bold))
                        Text("新建")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(theme.selectionBG, in: Capsule())
                    .foregroundStyle(theme.primaryText)
                }
                .buttonStyle(.plain)
                .help("新建一条常用调用句")
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 8)

            Divider().overlay(theme.subtleDivider)

            ClipboardFavoritesListContent(
                filteredFavorites: filteredFavorites,
                favoriteSearchText: $favoriteSearchText,
                onEditFavorite: onEditFavorite
            )
        }
        .background(theme.favoritesPaneBG)
    }
}

struct ClipboardFavoritesListContent: View {
    @EnvironmentObject private var sync: SyncClient
    @EnvironmentObject private var service: CloudClipboardService
    @Environment(\.colorScheme) private var colorScheme

    let filteredFavorites: [ClipboardFavorite]
    @Binding var favoriteSearchText: String
    let onEditFavorite: (ClipboardFavorite) -> Void

    private var theme: ThemePalette { ThemePalette(colorScheme) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if service.favorites.count >= 5 || !favoriteSearchText.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    TextField("搜索调用句…", text: $favoriteSearchText)
                        .textFieldStyle(.plain)
                        .font(.caption)
                    if !favoriteSearchText.isEmpty {
                        Button { favoriteSearchText = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(theme.inputBG, in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(theme.inputBorder, lineWidth: 0.8))
                .padding(.horizontal, 12)
                .padding(.top, 8)
                .padding(.bottom, 4)
            }

            if filteredFavorites.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "star.bubble")
                        .font(.system(size: 28))
                        .foregroundStyle(theme.secondaryText.opacity(0.65))
                    Text(service.favorites.isEmpty ? "暂无常用调用句" : "没有匹配的调用句")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(theme.bodyText)
                    Text(
                        service.favorites.isEmpty
                        ? "在复制记录上点「收藏」，或点右上角「+ 新建」。收藏后列在这里，点一下即复制进剪贴板，在别处直接粘贴，也可随时点修改。"
                        : "尝试更换搜索关键词。"
                    )
                    .font(.caption)
                    .foregroundStyle(theme.secondaryText)
                    .multilineTextAlignment(.center)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 18)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(filteredFavorites) { fav in
                            FavoriteSnippetCard(
                                favorite: fav,
                                isCopied: service.recentlyCopiedID == fav.id,
                                onCopy: {
                                    service.copyFavoriteToPasteboard(fav)
                                },
                                onEdit: {
                                    onEditFavorite(fav)
                                },
                                onTogglePin: {
                                    Task { await service.togglePinFavorite(fav, using: sync) }
                                },
                                onDelete: {
                                    Task { await service.deleteFavorite(fav, using: sync) }
                                }
                            )
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                }
            }
        }
    }
}

// MARK: - Favorite Snippet Card (常用调用句卡片)

struct FavoriteSnippetCard: View {
    @Environment(\.colorScheme) private var colorScheme
    let favorite: ClipboardFavorite
    let isCopied: Bool
    let onCopy: () -> Void
    let onEdit: () -> Void
    let onTogglePin: () -> Void
    let onDelete: () -> Void

    @State private var isHovered = false

    private var theme: ThemePalette { ThemePalette(colorScheme) }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Button(action: onCopy) {
                VStack(alignment: .leading, spacing: 5) {
                    if favorite.isPinned || favorite.hasCustomTitle || isCopied {
                        HStack(spacing: 5) {
                            if favorite.isPinned {
                                Image(systemName: "pin.fill")
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(.orange)
                            }
                            if favorite.hasCustomTitle {
                                Text(favorite.title)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(theme.primaryText)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                            if isCopied {
                                HStack(spacing: 3) {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 9, weight: .bold))
                                    Text("已复制")
                                        .font(.system(size: 10, weight: .semibold))
                                }
                                .foregroundStyle(.green)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.green.opacity(0.15), in: Capsule())
                            }
                        }
                    }

                    Text(favorite.textContent)
                        .font(.system(size: 12.5))
                        .foregroundStyle(theme.primaryText)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("点击立刻复制到剪贴板：\n\(favorite.textContent)")

            HStack(spacing: 6) {
                Text(isCopied ? "✓ 已写入剪贴板，去别处 ⌘V 粘贴" : "点一下即复制")
                    .font(.system(size: 10.5))
                    .foregroundStyle(isCopied ? Color.green : theme.secondaryText)
                    .lineLimit(1)

                Spacer(minLength: 4)

                Button(action: onEdit) {
                    HStack(spacing: 3) {
                        Image(systemName: "pencil")
                            .font(.system(size: 10))
                        Text("修改")
                            .font(.system(size: 10.5, weight: .medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(theme.bodyText)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(theme.selectionBG, in: RoundedRectangle(cornerRadius: 5))
                }
                .buttonStyle(.plain)
                .fixedSize()
                .help("修改此条常用调用句")

                Button(role: .destructive, action: onDelete) {
                    Image(systemName: "trash")
                        .font(.system(size: 10.5))
                        .foregroundStyle(theme.secondaryText)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 2.5)
                }
                .buttonStyle(.plain)
                .help("取消收藏并移除")
            }
        }
        .padding(10)
        .background(
            isCopied
                ? Color.green.opacity(theme.isDark ? 0.11 : 0.08)
                : (isHovered ? theme.cardHoverBG : theme.cardBG),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    isCopied
                        ? Color.green.opacity(0.68)
                        : (isHovered ? theme.cardHoverBorder : theme.cardBorder),
                    lineWidth: 1
                )
        )
        .onHover { isHovered = $0 }
        .contextMenu {
            Button("复制调用句", action: onCopy)
            Button("修改内容…", action: onEdit)
            Button(favorite.isPinned ? "取消置顶" : "置顶此条", action: onTogglePin)
            Divider()
            Button("删除", role: .destructive, action: onDelete)
        }
    }
}
