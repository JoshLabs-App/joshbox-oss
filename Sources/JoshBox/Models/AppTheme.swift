import SwiftUI

enum AppAppearance: String, CaseIterable, Identifiable {
    case dark
    case light
    case system

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .dark: return "深色"
        case .light: return "浅色"
        case .system: return "跟随系统"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .dark: return .dark
        case .light: return .light
        case .system: return nil
        }
    }

    static let storageKey = "joshbox.appearance"
}

/// JoshBox 单一系统色彩总表（SwiftUI 唯一色值定义真源，业务视图严禁硬编码野生色值）
enum JoshBoxPalette {
    // MARK: - 模块分类语义色
    static let categorySystemControl = Color(red: 0.28, green: 0.80, blue: 0.92)
    static let categoryDiskCleaner = Color(red: 0.30, green: 0.84, blue: 0.56)
    static let categoryLanTransfer = Color(red: 0.45, green: 0.54, blue: 0.98)
    static let categorySystemMonitor = Color(red: 0.72, green: 0.46, blue: 0.96)
    static let categoryBizEfficiency = Color(red: 0.96, green: 0.62, blue: 0.22)
    static let categoryEnglishLearning = Color(red: 0.24, green: 0.72, blue: 0.96)
    static let categoryFocusLife = Color(red: 0.22, green: 0.82, blue: 0.72)

    // MARK: - 装机库分类语义色
    static let appsSelfSuite = Color(red: 0.22, green: 0.82, blue: 0.88)
    static let appsAIColumn = Color(red: 0.76, green: 0.52, blue: 1.0)
    static let appsHeaderIcon = Color(red: 0.78, green: 0.56, blue: 1.0)
    static let appsInputEfficiency = Color(red: 0.28, green: 0.80, blue: 0.94)
    static let appsCommOffice = Color(red: 0.32, green: 0.84, blue: 0.56)
    static let appsBrowserNetwork = Color(red: 0.45, green: 0.56, blue: 0.98)
    static let appsDevTools = Color(red: 0.96, green: 0.68, blue: 0.30)
    static let appsMediaDesign = Color(red: 0.96, green: 0.45, blue: 0.64)

    // MARK: - 云剪贴板内容类型语义色
    static let clipboardBrandCyan = Color(red: 0.36, green: 0.78, blue: 0.96)
    static let clipboardTextGreen = Color(red: 0.34, green: 0.84, blue: 0.58)
    static let clipboardFilePurple = Color(red: 0.74, green: 0.52, blue: 0.98)
}

struct ThemePalette {
    let isDark: Bool

    init(_ colorScheme: ColorScheme) {
        self.isDark = (colorScheme == .dark)
    }

    var sidebarBG: Color {
        isDark ? Color(red: 0.125, green: 0.133, blue: 0.149) : Color(red: 0.945, green: 0.950, blue: 0.962)
    }

    var canvasBG: Color {
        isDark ? Color(red: 0.094, green: 0.094, blue: 0.106) : Color(red: 0.980, green: 0.982, blue: 0.988)
    }

    var favoritesPaneBG: Color {
        isDark ? Color.white.opacity(0.015) : Color(red: 0.958, green: 0.963, blue: 0.974)
    }

    var divider: Color {
        isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.08)
    }

    var subtleDivider: Color {
        isDark ? Color.white.opacity(0.06) : Color.black.opacity(0.06)
    }

    var cardBG: Color {
        isDark ? Color.white.opacity(0.04) : Color.white
    }

    var cardHoverBG: Color {
        isDark ? Color.white.opacity(0.07) : Color(red: 0.992, green: 0.994, blue: 1.0)
    }

    var cardBorder: Color {
        isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.09)
    }

    var cardHoverBorder: Color {
        isDark ? Color.white.opacity(0.18) : Color.black.opacity(0.18)
    }

    var selectionBG: Color {
        isDark ? Color.white.opacity(0.12) : Color.black.opacity(0.08)
    }

    var inputBG: Color {
        isDark ? Color.white.opacity(0.05) : Color.white
    }

    var inputBorder: Color {
        isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.12)
    }

    var inputFocusBorder: Color {
        isDark ? Color.white.opacity(0.26) : Color.accentColor.opacity(0.55)
    }

    var consoleBG: Color {
        isDark ? Color.black.opacity(0.28) : Color.black.opacity(0.045)
    }

    var previewBG: Color {
        isDark ? Color.black.opacity(0.24) : Color.black.opacity(0.04)
    }

    var primaryText: Color {
        isDark ? Color.white : Color(red: 0.11, green: 0.12, blue: 0.14)
    }

    var bodyText: Color {
        isDark ? Color.white.opacity(0.86) : Color(red: 0.18, green: 0.19, blue: 0.22)
    }

    var secondaryText: Color {
        isDark ? Color.white.opacity(0.56) : Color(red: 0.42, green: 0.44, blue: 0.49)
    }

    var selfSuiteBadgeText: Color {
        isDark ? Color(red: 0.36, green: 0.90, blue: 0.88) : Color.teal
    }

    var aiColumnBadgeText: Color {
        isDark ? Color(red: 0.80, green: 0.62, blue: 1.0) : Color.purple
    }
}
