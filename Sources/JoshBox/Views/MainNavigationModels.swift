import SwiftUI

enum MainTreeSelection: Hashable {
    case all
    case ready
    case frequent
    case clipboard
    case apps
    case category(String)
}

enum MainSidebarDisplayMode: Int, Equatable {
    case hidden = 0        // 完全收起隐藏（窗口极窄 <480pt 或手动继续往左拉到底时，连侧边小图标也收起）
    case compactIcons = 1  // 侧边小图标栏（窗口拉窄 <660pt 或手动拉小边栏时，仅展示小图标、不展示文字）
    case expanded = 2      // 完整侧边栏（自由调节宽度 168..380pt）
}

enum MainLayoutMetrics {
    static let collapsedSidebarWidth: CGFloat = 74
    static let minExpandedSidebarWidth: CGFloat = 168
    static let maxExpandedSidebarWidth: CGFloat = 380
    static let collapseToIconsThreshold: CGFloat = 126
    static let collapseToHiddenThreshold: CGFloat = 36
    static let autoCollapseTextWindowWidth: CGFloat = 660   // 窗口拉小 < 660pt：左边文字栏自动收起为小图标
    static let autoHideIconsWindowWidth: CGFloat = 480      // 窗口再拉小 < 480pt：侧边小图标栏也自动收起隐藏
}

enum MainCategoryStyle {
    static let preferredOrder = [
        "系统控制",
        "磁盘清理",
        "局域网传输",
        "系统监控",
        "商业与效率",
        "英语学习",
        "专注与生活"
    ]

    static func groupTools(_ list: [CatalogTool]) -> [(category: String, tools: [CatalogTool])] {
        var order: [String] = []
        var map: [String: [CatalogTool]] = [:]
        for tool in list {
            if map[tool.category] == nil {
                order.append(tool.category)
                map[tool.category] = []
            }
            map[tool.category]?.append(tool)
        }
        let sortedCats = preferredOrder.filter { map[$0] != nil } + order.filter { !preferredOrder.contains($0) }
        return sortedCats.map { ($0, map[$0] ?? []) }
    }

    static func icon(for category: String) -> String {
        switch category {
        case "系统控制": return "gearshape"
        case "磁盘清理": return "internaldrive"
        case "局域网传输": return "network"
        case "系统监控": return "waveform.path.ecg.rectangle"
        case "商业与效率": return "briefcase"
        case "英语学习": return "character.book.closed"
        case "专注与生活": return "leaf"
        default: return "folder"
        }
    }

    static func accentColor(for category: String) -> Color {
        switch category {
        case "系统控制": return JoshBoxPalette.categorySystemControl
        case "磁盘清理": return JoshBoxPalette.categoryDiskCleaner
        case "局域网传输": return JoshBoxPalette.categoryLanTransfer
        case "系统监控": return JoshBoxPalette.categorySystemMonitor
        case "商业与效率": return JoshBoxPalette.categoryBizEfficiency
        case "英语学习": return JoshBoxPalette.categoryEnglishLearning
        case "专注与生活": return JoshBoxPalette.categoryFocusLife
        default: return Color.accentColor
        }
    }

    static func frequentTooltip(for tool: CatalogTool, usageCount: Int) -> String {
        if usageCount > 0 {
            return "\(tool.name) · 已调用 \(usageCount) 次\n\(tool.summary)"
        }
        return "\(tool.name)\n\(tool.summary)"
    }
}
