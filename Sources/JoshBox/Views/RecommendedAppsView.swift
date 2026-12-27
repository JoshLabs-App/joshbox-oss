import JoshBoxAudience
import SwiftUI

struct RecommendedAppsView: View {
    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var sync: SyncClient
    @StateObject private var service = RecommendedAppsService()
    @State private var selectedCategory: String = "全部"
    @State private var searchText = ""
    @State private var selectedIDs: Set<String> = []
    @State private var showConsole = false

    private var theme: ThemePalette { ThemePalette(colorScheme) }

    /// 按登录身份过滤后的清单：owner 条目只给主人看
    private var visibleApps: [RecommendedApp] {
        service.apps.filter { OwnerGate.isVisible(audience: $0.audience, isOwner: sync.isOwner) }
    }

    private var categories: [String] {
        var found = Set(visibleApps.map(\.category))
        var ordered = ["全部"]
        for cat in RecommendedAppsService.categoryOrder where found.contains(cat) {
            ordered.append(cat)
            found.remove(cat)
        }
        ordered.append(contentsOf: found.sorted())
        return ordered
    }

    private var groupedApps: [(category: String, apps: [RecommendedApp])] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = visibleApps.filter { app in
            if selectedCategory != "全部" && app.category != selectedCategory {
                return false
            }
            guard !query.isEmpty else { return true }
            return app.name.lowercased().contains(query) ||
                app.summary.lowercased().contains(query) ||
                app.category.lowercased().contains(query)
        }

        var map: [String: [RecommendedApp]] = [:]
        for app in filtered {
            map[app.category, default: []].append(app)
        }

        var result: [(String, [RecommendedApp])] = []
        for cat in RecommendedAppsService.categoryOrder {
            if let list = map.removeValue(forKey: cat), !list.isEmpty {
                result.append((cat, list))
            }
        }
        for cat in map.keys.sorted() {
            if let list = map[cat], !list.isEmpty {
                result.append((cat, list))
            }
        }
        return result
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().overlay(theme.subtleDivider)
            bannerStack
            filterBar
            Divider().overlay(theme.subtleDivider)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 24) {
                    ForEach(groupedApps, id: \.category) { group in
                        VStack(alignment: .leading, spacing: 11) {
                            HStack(spacing: 8) {
                                Image(systemName: icon(for: group.category))
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(accentColor(for: group.category))
                                Text(group.category)
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundStyle((group.category == "JoshLabs 自研全家桶" || group.category == "AI 专栏") ? theme.primaryText : theme.bodyText)
                                if group.category == "JoshLabs 自研全家桶" {
                                    Text("官方直达")
                                        .font(.system(size: 10, weight: .semibold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.cyan.opacity(theme.isDark ? 0.24 : 0.14), in: Capsule())
                                        .foregroundStyle(theme.selfSuiteBadgeText)
                                } else if group.category == "AI 专栏" {
                                    Text("置顶推荐")
                                        .font(.system(size: 10, weight: .semibold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.purple.opacity(theme.isDark ? 0.24 : 0.14), in: Capsule())
                                        .foregroundStyle(theme.aiColumnBadgeText)
                                }
                                Text("\(group.apps.count)")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }

                            LazyVGrid(
                                columns: [GridItem(.adaptive(minimum: 255, maximum: 320), spacing: 12)],
                                alignment: .leading,
                                spacing: 12
                            ) {
                                ForEach(group.apps) { app in
                                    RecommendedAppCard(
                                        app: app,
                                        accent: accentColor(for: app.category),
                                        hasBrew: service.brewPath != nil,
                                        isSelected: selectedIDs.contains(app.id),
                                        isInstalling: service.installingAppID == app.id,
                                        isAnyInstalling: service.isInstalling,
                                        onToggleSelect: {
                                            if selectedIDs.contains(app.id) {
                                                selectedIDs.remove(app.id)
                                            } else {
                                                selectedIDs.insert(app.id)
                                            }
                                        },
                                        onInstall: {
                                            showConsole = true
                                            service.installApps([app])
                                        },
                                        onOpenWeb: {
                                            service.openHomepage(app)
                                        }
                                    )
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 18)
            }

            if showConsole || service.isInstalling || !service.installLogs.isEmpty {
                Divider().overlay(theme.divider)
                consoleDrawer
            }
        }
        .onDisappear {
            service.cancelActive()
            service.installLogs = ""
        }
    }

    // MARK: - Header & Filter

    private var headerBar: some View {
        HStack(spacing: 12) {
            Image(systemName: "shippingbox.fill")
                .font(.system(size: 16))
                .foregroundStyle(JoshBoxPalette.appsHeaderIcon)

            VStack(alignment: .leading, spacing: 2) {
                Text("常用软件装机库")
                    .font(.headline)
                Text(service.brewPath != nil
                     ? "已检测到 Homebrew：支持勾选批量一键安装，无 brew 项自动直达官网正版"
                     : "点击一键直达官网正版下载（安装 Homebrew 后可支持全自动静默装机）")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if !selectedIDs.isEmpty {
                Button {
                    let targets = visibleApps.filter { selectedIDs.contains($0.id) }
                    showConsole = true
                    service.installApps(targets)
                } label: {
                    Label("一键安装已选 (\(selectedIDs.count))", systemImage: "arrow.down.circle.fill")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(service.isInstalling)

                Button("取消选择") {
                    selectedIDs.removeAll()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(service.isInstalling)
            }

            Button {
                Task { await service.refreshFromRemote() }
            } label: {
                if service.isLoadingCatalog {
                    ProgressView().controlSize(.small)
                } else {
                    Label("更新清单", systemImage: "arrow.clockwise")
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(service.isLoadingCatalog)
        }
        .padding(.horizontal, 20)
        .padding(.top, 18)
        .padding(.bottom, 12)
    }

    private var filterBar: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(categories, id: \.self) { cat in
                        Button {
                            selectedCategory = cat
                        } label: {
                            Text(cat)
                                .font(.system(size: 12, weight: selectedCategory == cat ? .semibold : .regular))
                                .foregroundStyle(selectedCategory == cat ? theme.primaryText : .secondary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(
                                    selectedCategory == cat ? theme.selectionBG : Color.clear,
                                    in: Capsule()
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("搜索常用软件…", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.caption)
                    .frame(width: 150)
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
            .padding(.vertical, 4)
            .background(theme.inputBG, in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(theme.inputBorder, lineWidth: 0.8))
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var bannerStack: some View {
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

    private var consoleDrawer: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                if service.isInstalling {
                    ProgressView().controlSize(.mini)
                    Text("正在安装…").font(.caption.weight(.medium))
                } else {
                    Text("安装日志").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                }
                Spacer()
                if service.isInstalling {
                    Button("停止", role: .destructive) {
                        service.cancelActive()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                } else {
                    Button("收起") {
                        showConsole = false
                        service.installLogs = ""
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                }
            }

            ScrollView {
                Text(service.installLogs.isEmpty ? "准备开始…" : service.installLogs)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(theme.bodyText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .frame(height: 110)
            .padding(8)
            .background(theme.consoleBG, in: RoundedRectangle(cornerRadius: 8))
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(theme.sidebarBG.opacity(0.5))
    }

    private func icon(for category: String) -> String {
        switch category {
        case "JoshLabs 自研全家桶": return "cube.transparent.fill"
        case "AI 专栏": return "sparkles"
        case "输入法与效率": return "bolt.fill"
        case "通讯与办公": return "bubble.left.and.bubble.right.fill"
        case "浏览器与网络": return "globe"
        case "开发工具": return "chevron.left.forwardslash.chevron.right"
        case "影音与设计": return "play.rectangle.fill"
        default: return "square.grid.2x2"
        }
    }

    private func accentColor(for category: String) -> Color {
        switch category {
        case "JoshLabs 自研全家桶": return JoshBoxPalette.appsSelfSuite
        case "AI 专栏": return JoshBoxPalette.appsAIColumn
        case "输入法与效率": return JoshBoxPalette.appsInputEfficiency
        case "通讯与办公": return JoshBoxPalette.appsCommOffice
        case "浏览器与网络": return JoshBoxPalette.appsBrowserNetwork
        case "开发工具": return JoshBoxPalette.appsDevTools
        case "影音与设计": return JoshBoxPalette.appsMediaDesign
        default: return Color.accentColor
        }
    }
}

private struct RecommendedAppCard: View {
    @Environment(\.colorScheme) private var colorScheme
    let app: RecommendedApp
    let accent: Color
    let hasBrew: Bool
    let isSelected: Bool
    let isInstalling: Bool
    let isAnyInstalling: Bool
    let onToggleSelect: () -> Void
    let onInstall: () -> Void
    let onOpenWeb: () -> Void

    @State private var isHovered = false

    var body: some View {
        let theme = ThemePalette(colorScheme)
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top, spacing: 8) {
                Button(action: onToggleSelect) {
                    Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                        .font(.system(size: 14))
                        .foregroundStyle(isSelected ? accent : .secondary)
                }
                .buttonStyle(.plain)
                .padding(.top, 2)

                VStack(alignment: .leading, spacing: 3) {
                    Text(app.name)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(theme.primaryText)
                        .lineLimit(1)
                    Text(app.summary)
                        .font(.system(size: 11.5))
                        .foregroundStyle(theme.secondaryText)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
            }

            HStack(spacing: 8) {
                Text(hasBrew && app.supportsOneClickBrew ? "Brew 一键装" : "官网正版")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(accent)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(accent.opacity(theme.isDark ? 0.14 : 0.12), in: Capsule())

                Spacer()

                if isInstalling {
                    ProgressView().controlSize(.small)
                } else {
                    if app.downloadUrl != nil && hasBrew && app.supportsOneClickBrew {
                        Button("官网") { onOpenWeb() }
                            .buttonStyle(.borderless)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Button(action: onInstall) {
                        Text(hasBrew && app.supportsOneClickBrew ? "一键安装" : "去下载")
                            .font(.caption.weight(.medium))
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(isAnyInstalling)
                }
            }
        }
        .padding(13)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isHovered ? theme.cardHoverBG : theme.cardBG)
                if app.category == "AI 专栏" {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(LinearGradient(colors: [accent.opacity(theme.isDark ? 0.11 : 0.06), .clear], startPoint: .topLeading, endPoint: .bottomTrailing))
                }
            }
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    isSelected ? accent.opacity(0.75) : (isHovered ? theme.cardHoverBorder : theme.cardBorder),
                    lineWidth: 1
                )
        )
        .shadow(color: theme.isDark ? .clear : Color.black.opacity(0.035), radius: 3, x: 0, y: 1)
        .onHover { isHovered = $0 }
    }
}
