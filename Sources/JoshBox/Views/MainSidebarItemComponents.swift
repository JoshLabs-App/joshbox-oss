import SwiftUI

struct SidebarPrimaryItem: View {
    @Environment(\.colorScheme) private var colorScheme
    let title: String
    let icon: String
    let count: Int
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        let theme = ThemePalette(colorScheme)
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 13))
                    .frame(width: 18)
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                Spacer(minLength: 4)
                if count > 0 {
                    Text("\(count)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .foregroundStyle(isSelected ? theme.primaryText : theme.bodyText)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                isSelected ? theme.selectionBG : Color.clear,
                in: RoundedRectangle(cornerRadius: 7)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct SidebarFrequentToolRow: View {
    @Environment(\.colorScheme) private var colorScheme
    let tool: CatalogTool
    let accent: Color
    let usageCount: Int
    let isReady: Bool
    let hasUpdate: Bool
    let isBusy: Bool
    let isActive: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        let theme = ThemePalette(colorScheme)
        Button(action: action) {
            HStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(accent.opacity(isActive ? 0.24 : (isHovered ? 0.18 : 0.12)))
                        .frame(width: 22, height: 22)
                    if isBusy {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: tool.icon)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(accent)
                    }
                }

                Text(tool.name)
                    .font(.system(size: 12.5, weight: isActive ? .medium : .regular))
                    .foregroundStyle(isActive ? theme.primaryText : theme.bodyText)
                    .lineLimit(1)

                Spacer(minLength: 4)

                if hasUpdate {
                    Circle().fill(.orange).frame(width: 6, height: 6)
                } else {
                    HStack(spacing: 5) {
                        if usageCount > 0 {
                            Text("\(usageCount)")
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.tertiary)
                        }
                        if isReady && !tool.isZeroInstall {
                            Circle().fill(.green.opacity(0.85)).frame(width: 5, height: 5)
                        }
                    }
                }
            }
            .padding(.leading, 18)
            .padding(.trailing, 8)
            .padding(.vertical, 5)
            .background(
                isActive ? theme.selectionBG : (isHovered ? theme.selectionBG.opacity(0.55) : Color.clear),
                in: RoundedRectangle(cornerRadius: 7)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

struct SidebarCollapsedNavIcon: View {
    @Environment(\.colorScheme) private var colorScheme
    let icon: String
    let isSelected: Bool
    let tooltip: String
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        let theme = ThemePalette(colorScheme)
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? theme.primaryText : theme.bodyText)
                .frame(width: 42, height: 36)
                .background(
                    isSelected ? theme.selectionBG : (isHovered ? theme.selectionBG.opacity(0.55) : Color.clear),
                    in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                )
                .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(tooltip)
        .accessibilityLabel(tooltip)
    }
}

struct SidebarCollapsedToolIcon: View {
    @Environment(\.colorScheme) private var colorScheme
    let tool: CatalogTool
    let accent: Color
    let isReady: Bool
    let hasUpdate: Bool
    let isBusy: Bool
    let isActive: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        let theme = ThemePalette(colorScheme)
        Button(action: action) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(
                        isActive
                        ? accent.opacity(theme.isDark ? 0.28 : 0.20)
                        : accent.opacity(isHovered ? 0.18 : 0.10)
                    )
                    .frame(width: 42, height: 40)
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(
                                accent.opacity(isActive ? 0.80 : (isHovered ? 0.50 : 0.24)),
                                lineWidth: isActive ? 1.4 : 1
                            )
                    )

                if isBusy {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: tool.icon)
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(accent)
                }

                if hasUpdate {
                    Circle()
                        .fill(.orange)
                        .frame(width: 6.5, height: 6.5)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .padding(4)
                } else if isReady && !tool.isZeroInstall {
                    Circle()
                        .fill(.green.opacity(0.9))
                        .frame(width: 5.5, height: 5.5)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        .padding(4.5)
                }
            }
            .frame(width: 42, height: 40)
            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityLabel(tool.name)
    }
}

struct SidebarToolLeaf: View {
    @Environment(\.colorScheme) private var colorScheme
    let tool: CatalogTool
    let isReady: Bool
    let hasUpdate: Bool
    let isActive: Bool
    let action: () -> Void

    var body: some View {
        let theme = ThemePalette(colorScheme)
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: tool.icon)
                    .font(.system(size: 11))
                    .foregroundStyle(isActive ? theme.primaryText : .secondary)
                    .frame(width: 15)
                Text(tool.name)
                    .font(.system(size: 12.5))
                    .foregroundStyle(isActive ? theme.primaryText : theme.bodyText)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if hasUpdate {
                    Circle().fill(.orange).frame(width: 6, height: 6)
                } else if isReady && !tool.isZeroInstall {
                    Circle().fill(.green.opacity(0.85)).frame(width: 5, height: 5)
                }
            }
            .padding(.leading, 26)
            .padding(.trailing, 8)
            .padding(.vertical, 5)
            .background(
                isActive ? theme.selectionBG : Color.clear,
                in: RoundedRectangle(cornerRadius: 6)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
