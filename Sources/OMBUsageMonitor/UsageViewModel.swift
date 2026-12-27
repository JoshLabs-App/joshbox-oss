import AppKit
import Combine
import Foundation
import OMBUsageMonitorCore
import ServiceManagement

enum StatusBarDisplayMode: String, CaseIterable, Identifiable {
    case iconOnly
    case iconAndBrief

    var id: String { rawValue }

    var title: String {
        switch self {
        case .iconOnly: return "仅图标（最省电）"
        case .iconAndBrief: return "图标 + 今日简报"
        }
    }
}

@MainActor
final class UsageViewModel: ObservableObject {
    private static let displayModeKey = "ombUsageMonitor.displayMode"

    @Published var window: UsageWindow = .today {
        didSet { reloadSnapshot() }
    }
    @Published var sort: UsageSort = .tokens {
        didSet { reloadSnapshot() }
    }
    @Published var displayMode: StatusBarDisplayMode {
        didSet {
            UserDefaults.standard.set(displayMode.rawValue, forKey: Self.displayModeKey)
            service.liveBrief = (displayMode == .iconAndBrief)
            updateBriefText()
        }
    }
    @Published var launchAtLogin: Bool
    @Published var launchAtLoginMessage: String?
    @Published var expandedGroupIDs: Set<String> = []
    @Published var showNonGroupSection = false
    @Published var showSettings = false
    @Published private(set) var snapshot: UsageSnapshot
    @Published private(set) var briefText: String = ""
    @Published var maxPopoverHeight: CGFloat = 680

    var onBriefTextChange: ((String) -> Void)?

    let service: UsageService

    init(service: UsageService) {
        self.service = service
        let savedRaw = UserDefaults.standard.string(forKey: Self.displayModeKey)
        let mode = savedRaw.flatMap(StatusBarDisplayMode.init(rawValue:)) ?? .iconOnly
        self.displayMode = mode
        self.launchAtLogin = (SMAppService.mainApp.status == .enabled)
        self.snapshot = service.store.snapshot(window: .today, sort: .tokens)

        service.liveBrief = (mode == .iconAndBrief)
        service.onChange = { [weak self] in
            Task { @MainActor [weak self] in
                self?.reloadSnapshot()
            }
        }
        updateBriefText()
    }

    func start() {
        service.start()
    }

    func stop() {
        service.stop()
    }

    func popoverChanged(open: Bool) {
        service.popoverChanged(open: open)
        if open {
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
            reloadSnapshot()
        }
    }

    func refresh() {
        service.refresh()
    }

    func toggleExpanded(_ id: String) {
        if expandedGroupIDs.contains(id) {
            expandedGroupIDs.remove(id)
        } else {
            expandedGroupIDs.insert(id)
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        launchAtLoginMessage = nil
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
        } catch {
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
            launchAtLoginMessage = "需在已安装的 .app 中设置开机自启"
        }
    }

    func quitApp() {
        stop()
        NSApp.terminate(nil)
    }

    private func reloadSnapshot() {
        snapshot = service.store.snapshot(window: window, sort: sort)
        updateBriefText()
    }

    private func updateBriefText() {
        let next: String
        if displayMode == .iconAndBrief {
            let todayTotals: Totals
            if window == .today {
                todayTotals = snapshot.groupTotal
            } else {
                todayTotals = service.store.snapshot(window: .today, sort: .tokens).groupTotal
            }
            next = " " + UsageFormat.brief(todayTotals)
        } else {
            next = ""
        }
        if next != briefText {
            briefText = next
            onBriefTextChange?(next)
        }
    }
}
