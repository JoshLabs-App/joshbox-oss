import OMBUsageMonitorCore
import SwiftUI

private struct ScrollContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct ChromeHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value += nextValue()
    }
}

struct UsagePopoverView: View {
    @ObservedObject var viewModel: UsageViewModel
    @State private var scrollContentHeight: CGFloat = 0
    @State private var chromeHeight: CGFloat = 148

    private var maxScrollHeight: CGFloat {
        max(240, viewModel.maxPopoverHeight - chromeHeight)
    }

    private var resolvedScrollHeight: CGFloat {
        let target: CGFloat
        if scrollContentHeight > 1 {
            target = ceil(scrollContentHeight)
        } else {
            let estimatedRows = CGFloat(max(viewModel.snapshot.groups.count, 1))
            target = estimatedRows * 54 + 64
        }
        return min(target, maxScrollHeight)
    }

    var body: some View {
        VStack(spacing: 0) {
            headerSection
                .background(heightReader(for: ChromeHeightKey.self))
            Divider()
            contentSection
            if viewModel.showSettings {
                Divider()
                settingsSection
                    .background(heightReader(for: ChromeHeightKey.self))
            }
            Divider()
            footerBar
                .background(heightReader(for: ChromeHeightKey.self))
        }
        .frame(width: 360)
        .background(.ultraThinMaterial)
        .onPreferenceChange(ChromeHeightKey.self) { height in
            let rounded = ceil(height) + 4
            if rounded > 40, abs(rounded - chromeHeight) > 0.5 {
                chromeHeight = rounded
            }
        }
    }

    private func heightReader<K: PreferenceKey>(for key: K.Type) -> some View where K.Value == CGFloat {
        GeometryReader { proxy in
            Color.clear.preference(key: key, value: proxy.size.height)
        }
    }

    // MARK: - 顶部控制与一行总览

    private var headerSection: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "chart.bar.xaxis")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text("OMB 消耗监控")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Button {
                    viewModel.sort = (viewModel.sort == .tokens) ? .cost : .tokens
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "arrow.up.arrow.down")
                            .font(.system(size: 10))
                        Text(viewModel.sort.title)
                            .font(.system(size: 11))
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.primary.opacity(0.06), in: Capsule())
                    .fixedSize(horizontal: true, vertical: false)
                }
                .buttonStyle(.plain)
                .help("切换按用量或按已知费用排序")
            }

            Picker("时间窗口", selection: $viewModel.window) {
                ForEach(UsageWindow.allCases) { win in
                    Text(win.title).tag(win)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            summaryLine
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private var summaryLine: some View {
        let totals = viewModel.snapshot.groupTotal
        let badge = CostBadge(totals)
        return HStack(alignment: .center, spacing: 5) {
            Text("\(viewModel.window.title)群聊")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)

            if totals.turns == 0 {
                Text("· 0 Token · 0 轮")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            } else {
                TotalsInlineStatsView(totals: totals, fontSize: 10.5, iconSize: 9.5)
            }
            Spacer(minLength: 4)
            if totals.turns > 0 {
                CostBadgePill(badge: badge)
            }
        }
    }

    // MARK: - 群聊列表与折叠私聊/系统后台

    private var contentSection: some View {
        let groupContext = ProgressContext(
            sort: viewModel.sort,
            totalsList: viewModel.snapshot.groups.map(\.totals)
        )
        return ScrollView(.vertical, showsIndicators: scrollContentHeight > maxScrollHeight) {
            VStack(spacing: 5) {
                if viewModel.snapshot.groups.isEmpty {
                    emptyState
                } else {
                    ForEach(viewModel.snapshot.groups) { group in
                        GroupRowView(
                            group: group,
                            progressContext: groupContext,
                            isExpanded: viewModel.expandedGroupIDs.contains(group.id),
                            onToggle: { viewModel.toggleExpanded(group.id) }
                        )
                    }
                }

                nonGroupSection
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(heightReader(for: ScrollContentHeightKey.self))
        }
        .frame(height: resolvedScrollHeight)
        .onPreferenceChange(ScrollContentHeightKey.self) { height in
            let rounded = ceil(height)
            if rounded > 1, abs(rounded - scrollContentHeight) > 0.5 {
                scrollContentHeight = rounded
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 4) {
            Text("暂无群聊记录")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
            Text("检测到 OpenMausBot 用量日志后将自动更新")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
    }

    private var nonGroupSection: some View {
        var combined = viewModel.snapshot.privateChats.totals
        combined.add(viewModel.snapshot.system.totals)
        let nonGroupContext = ProgressContext(
            sort: viewModel.sort,
            totalsList: [viewModel.snapshot.privateChats.totals, viewModel.snapshot.system.totals]
                + viewModel.snapshot.groups.map(\.totals)
        )
        return VStack(spacing: 4) {
            Divider()
                .padding(.vertical, 4)
            Button {
                viewModel.showNonGroupSection.toggle()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: viewModel.showNonGroupSection ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .frame(width: 10)
                    Text("私聊与系统后台")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if combined.turns == 0 {
                        Text("0 轮")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                            .monospacedDigit()
                    } else {
                        HStack(spacing: 5) {
                            HStack(spacing: 2) {
                                Image(systemName: "flame.fill")
                                    .font(.system(size: 9))
                                    .foregroundStyle(.tertiary)
                                Text("实耗 \(UsageFormat.compact(combined.realTokens))")
                            }
                            HStack(spacing: 2) {
                                Image(systemName: "bubble.left.and.bubble.right")
                                    .font(.system(size: 9))
                                    .foregroundStyle(.tertiary)
                                Text("\(combined.turns) 轮")
                            }
                        }
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                        .monospacedDigit()
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if viewModel.showNonGroupSection {
                GroupRowView(
                    group: viewModel.snapshot.privateChats,
                    progressContext: nonGroupContext,
                    isExpanded: viewModel.expandedGroupIDs.contains(viewModel.snapshot.privateChats.id),
                    onToggle: { viewModel.toggleExpanded(viewModel.snapshot.privateChats.id) }
                )
                GroupRowView(
                    group: viewModel.snapshot.system,
                    progressContext: nonGroupContext,
                    isExpanded: viewModel.expandedGroupIDs.contains(viewModel.snapshot.system.id),
                    onToggle: { viewModel.toggleExpanded(viewModel.snapshot.system.id) }
                )
            }
        }
    }

    // MARK: - 菜单栏样式设置抽屉

    private var settingsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("菜单栏样式")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Picker("菜单栏样式", selection: $viewModel.displayMode) {
                    ForEach(StatusBarDisplayMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .controlSize(.small)
            }
            if let message = viewModel.launchAtLoginMessage {
                Text(message)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    // MARK: - 底栏：开机自启 / 样式设置 / 刷新 / 退出

    private var footerBar: some View {
        HStack(spacing: 10) {
            Toggle(isOn: Binding(
                get: { viewModel.launchAtLogin },
                set: { viewModel.setLaunchAtLogin($0) }
            )) {
                Text("开机自启")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .toggleStyle(.checkbox)
            .controlSize(.small)

            Spacer()

            Button {
                viewModel.showSettings.toggle()
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 12))
                    .foregroundStyle(viewModel.showSettings ? .primary : .secondary)
            }
            .buttonStyle(.plain)
            .help("菜单栏显示设置")

            Button {
                viewModel.refresh()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("手动刷新")

            Button("退出") {
                viewModel.quitApp()
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

// MARK: - 比例计算与消耗可视进度条

private struct BarMetrics: Equatable {
    /// 主轨道比例（按用量时为总耗占比，按费用且 maxCost > 0 时为费用占比）
    let primaryRatio: Double
    /// 实耗前景比例（按用量时为实耗占比，按费用时为 nil）
    let secondaryRatio: Double?
}

private struct ProgressContext: Equatable {
    let sort: UsageSort
    let maxTokens: Int
    let maxCost: Double

    init(sort: UsageSort, totalsList: [Totals]) {
        self.sort = sort
        self.maxTokens = max(totalsList.map(\.totalTokens).max() ?? 0, 1)
        self.maxCost = totalsList.map(\.costUsd).max() ?? 0
    }

    func metrics(for totals: Totals) -> BarMetrics {
        guard totals.turns > 0 else {
            return BarMetrics(primaryRatio: 0, secondaryRatio: nil)
        }
        if sort == .cost && maxCost > 0 {
            let costRatio = min(max(totals.costUsd / maxCost, 0), 1)
            return BarMetrics(primaryRatio: costRatio, secondaryRatio: nil)
        }
        let totalRatio = min(max(Double(totals.totalTokens) / Double(maxTokens), 0), 1)
        let realRatio = min(max(Double(totals.realTokens) / Double(maxTokens), 0), totalRatio)
        return BarMetrics(primaryRatio: totalRatio, secondaryRatio: realRatio)
    }
}

private struct UsageProgressBar: View {
    let metrics: BarMetrics
    let hasUsage: Bool
    var height: CGFloat = 3.5

    private var tierColor: Color {
        switch metrics.primaryRatio {
        case 0.70...:
            return .orange
        case 0.25..<0.70:
            return .blue
        default:
            return .teal
        }
    }

    var body: some View {
        GeometryReader { proxy in
            let fullWidth = max(0, proxy.size.width)
            let primaryWidth = metrics.primaryRatio > 0
                ? min(fullWidth, max(height, fullWidth * metrics.primaryRatio))
                : 0
            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(Color.primary.opacity(hasUsage ? 0.08 : 0.045))
                    .frame(width: fullWidth, height: height)

                if let secondary = metrics.secondaryRatio {
                    if primaryWidth > 0 {
                        Capsule(style: .continuous)
                            .fill(tierColor.opacity(0.38))
                            .frame(width: primaryWidth, height: height)
                    }
                    if secondary > 0 {
                        let realWidth = min(primaryWidth, max(height, fullWidth * secondary))
                        Capsule(style: .continuous)
                            .fill(tierColor.opacity(0.95))
                            .frame(width: realWidth, height: height)
                    }
                } else if primaryWidth > 0 {
                    Capsule(style: .continuous)
                        .fill(tierColor.opacity(0.90))
                        .frame(width: primaryWidth, height: height)
                }
            }
            .animation(.easeOut(duration: 0.18), value: metrics)
        }
        .frame(height: height)
    }
}

// MARK: - 紧凑图标化指标行

private struct TotalsInlineStatsView: View {
    let totals: Totals
    var fontSize: CGFloat = 10.5
    var iconSize: CGFloat = 9.5

    var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: 2.5) {
                Image(systemName: "flame.fill")
                    .font(.system(size: iconSize))
                    .foregroundStyle(Color.orange.opacity(0.85))
                Text("实耗 \(UsageFormat.compact(totals.realTokens))")
            }

            if totals.cachedRead > 0 {
                HStack(spacing: 2.5) {
                    Image(systemName: "cpu")
                        .font(.system(size: iconSize))
                        .foregroundStyle(.tertiary)
                    Text("总 \(UsageFormat.compact(totals.totalTokens))")
                }
            }

            HStack(spacing: 2.5) {
                Image(systemName: "bubble.left.and.bubble.right")
                    .font(.system(size: iconSize))
                    .foregroundStyle(.tertiary)
                Text("\(totals.turns) 轮")
            }
        }
        .font(.system(size: fontSize))
        .foregroundStyle(.secondary)
        .monospacedDigit()
        .lineLimit(1)
    }
}

// MARK: - 群聊单行与展开明细

private struct GroupRowView: View {
    let group: GroupUsage
    let progressContext: ProgressContext
    let isExpanded: Bool
    let onToggle: () -> Void

    private var hasDetails: Bool {
        !group.models.isEmpty || group.totals.failedAttempts > 0
    }

    var body: some View {
        let barMetrics = progressContext.metrics(for: group.totals)
        VStack(alignment: .leading, spacing: 0) {
            Button(action: {
                if hasDetails { onToggle() }
            }) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .center, spacing: 8) {
                        VStack(alignment: .leading, spacing: 2.5) {
                            HStack(spacing: 4) {
                                Text(group.name)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(group.totals.turns == 0 ? .secondary : .primary)
                                    .lineLimit(1)
                                if hasDetails {
                                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                                        .font(.system(size: 9, weight: .semibold))
                                        .foregroundStyle(.tertiary)
                                }
                            }

                            if group.totals.turns == 0 {
                                HStack(spacing: 3) {
                                    Image(systemName: "minus.circle")
                                        .font(.system(size: 9.5))
                                        .foregroundStyle(.quaternary)
                                    Text("0 Token · 0 轮")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.tertiary)
                                        .monospacedDigit()
                                        .lineLimit(1)
                                }
                            } else {
                                TotalsInlineStatsView(totals: group.totals)
                            }
                        }
                        Spacer(minLength: 6)
                        if group.totals.turns > 0 {
                            CostBadgePill(badge: group.badge)
                        }
                    }

                    UsageProgressBar(
                        metrics: barMetrics,
                        hasUsage: group.totals.turns > 0,
                        height: 3.5
                    )
                }
                .padding(.horizontal, 8)
                .padding(.top, 7)
                .padding(.bottom, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded && hasDetails {
                let modelContext = ProgressContext(
                    sort: progressContext.sort,
                    totalsList: group.models.map(\.totals)
                )
                VStack(alignment: .leading, spacing: 5) {
                    if let note = group.badge.note {
                        Text(note)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                    if group.totals.failedAttempts > 0 {
                        HStack(spacing: 3) {
                            Image(systemName: "exclamationmark.triangle")
                                .font(.system(size: 9.5))
                                .foregroundStyle(.tertiary)
                            Text("另有 \(group.totals.failedAttempts) 次 0 Token 失败重试（未计入轮次）")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.tertiary)
                                .monospacedDigit()
                        }
                    }
                    ForEach(group.models) { item in
                        ModelDetailRow(
                            item: item,
                            barMetrics: modelContext.metrics(for: item.totals)
                        )
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.primary.opacity(isExpanded ? 0.055 : 0.025))
        )
    }
}

private struct ModelDetailRow: View {
    let item: ModelUsage
    let barMetrics: BarMetrics

    var body: some View {
        VStack(alignment: .leading, spacing: 3.5) {
            HStack(spacing: 5) {
                Image(systemName: "cpu")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.tertiary)
                Text("\(item.bot) · \(item.model)")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                HStack(spacing: 3) {
                    Image(systemName: item.totals.turns > 0 ? "bubble.left.and.bubble.right" : "exclamationmark.triangle")
                        .font(.system(size: 9))
                        .foregroundStyle(.tertiary)
                    Text(item.totals.turns > 0 ? "\(item.totals.turns) 轮 · \(item.badge.text)" : "失败 \(item.totals.failedAttempts) 次")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                }
                .fixedSize(horizontal: true, vertical: false)
            }

            if item.totals.turns > 0 {
                HStack(spacing: 7) {
                    HStack(spacing: 2) {
                        Image(systemName: "arrow.down.right.circle")
                            .font(.system(size: 9))
                            .foregroundStyle(.tertiary)
                        Text("入 \(UsageFormat.compact(item.totals.newInput))")
                    }
                    HStack(spacing: 2) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 9))
                            .foregroundStyle(.tertiary)
                        Text("缓 \(UsageFormat.compact(item.totals.cachedRead))")
                    }
                    HStack(spacing: 2) {
                        Image(systemName: "arrow.up.right.circle")
                            .font(.system(size: 9))
                            .foregroundStyle(.tertiary)
                        Text("出 \(UsageFormat.compact(item.totals.output))")
                    }
                    if item.totals.failedAttempts > 0 {
                        HStack(spacing: 2) {
                            Image(systemName: "exclamationmark.triangle")
                                .font(.system(size: 9))
                                .foregroundStyle(Color.orange.opacity(0.8))
                            Text("败 \(item.totals.failedAttempts)")
                        }
                    }
                    Spacer(minLength: 0)
                }
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(1)

                UsageProgressBar(
                    metrics: barMetrics,
                    hasUsage: true,
                    height: 2.5
                )
            }
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 6)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }
}

private struct CostBadgePill: View {
    let badge: CostBadge

    var body: some View {
        HStack(spacing: 3.5) {
            if let iconName = iconSystemName {
                Image(systemName: iconName)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(iconColor)
            }
            Text(badge.text)
                .font(.system(size: 11, weight: .medium))
                .monospacedDigit()
                .lineLimit(1)
                .foregroundStyle(foregroundColor)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2.5)
        .background(backgroundColor, in: Capsule())
        .fixedSize(horizontal: true, vertical: false)
    }

    private var iconSystemName: String? {
        switch badge {
        case .none: return nil
        case .subscription: return "infinity"
        case .priced: return "dollarsign.circle.fill"
        case .mixed: return "dollarsign.circle"
        }
    }

    private var iconColor: Color {
        switch badge {
        case .none, .subscription: return .secondary
        case .priced: return Color.green.opacity(0.9)
        case .mixed: return Color.orange.opacity(0.9)
        }
    }

    private var foregroundColor: Color {
        switch badge {
        case .subscription, .none: return .secondary
        case .priced, .mixed: return .primary
        }
    }

    private var backgroundColor: Color {
        switch badge {
        case .subscription, .none: return Color.primary.opacity(0.07)
        case .priced, .mixed: return Color.primary.opacity(0.11)
        }
    }
}
