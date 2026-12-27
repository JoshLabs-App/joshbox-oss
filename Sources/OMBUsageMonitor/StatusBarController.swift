import AppKit
import Foundation
import OMBUsageMonitorCore
import SwiftUI

@MainActor
final class StatusBarController: NSObject, NSPopoverDelegate {
    static let openPopoverNotification = Notification.Name("com.joshbox.omb-usage-monitor.openPopover")

    private let statusItem: NSStatusItem
    private let popover: NSPopover
    private let viewModel: UsageViewModel
    private var dayObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?
    private var openObserver: NSObjectProtocol?

    init(viewModel: UsageViewModel) {
        self.viewModel = viewModel
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.popover = NSPopover()
        super.init()

        configureStatusItem()
        updateMaxPopoverHeight()
        configurePopover()
        configureNotifications()

        viewModel.onBriefTextChange = { [weak self] text in
            self?.applyStatusTitle(text)
        }
        applyStatusTitle(viewModel.briefText)
    }

    deinit {
        if let dayObserver { NotificationCenter.default.removeObserver(dayObserver) }
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        if let openObserver { DistributedNotificationCenter.default().removeObserver(openObserver) }
    }

    func showPopover() {
        guard let button = statusItem.button else { return }
        updateMaxPopoverHeight()
        if !popover.isShown {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    func togglePopover() {
        if popover.isShown {
            popover.performClose(nil)
        } else {
            showPopover()
        }
    }

    // MARK: - NSPopoverDelegate

    func popoverWillShow(_ notification: Notification) {
        updateMaxPopoverHeight()
        viewModel.popoverChanged(open: true)
    }

    func popoverDidClose(_ notification: Notification) {
        viewModel.popoverChanged(open: false)
    }

    // MARK: - 配置

    private func configureStatusItem() {
        guard let button = statusItem.button else { return }
        let image = NSImage(systemSymbolName: "chart.bar.xaxis", accessibilityDescription: "OMB 消耗监控")
        image?.isTemplate = true
        button.image = image
        button.imagePosition = .imageLeading
        button.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        button.target = self
        button.action = #selector(statusBarClicked)
    }

    private func configurePopover() {
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        let hosting = NSHostingController(rootView: UsagePopoverView(viewModel: viewModel))
        hosting.sizingOptions = [.preferredContentSize]
        popover.contentViewController = hosting
    }

    private func updateMaxPopoverHeight() {
        let screen = statusItem.button?.window?.screen ?? NSScreen.main
        let visibleHeight = screen?.visibleFrame.height ?? 900
        let next = max(480, floor(visibleHeight - 64))
        if abs(viewModel.maxPopoverHeight - next) > 0.5 {
            viewModel.maxPopoverHeight = next
        }
    }

    private func configureNotifications() {
        dayObserver = NotificationCenter.default.addObserver(
            forName: .NSCalendarDayChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.viewModel.refresh()
            }
        }

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.viewModel.refresh()
            }
        }

        openObserver = DistributedNotificationCenter.default().addObserver(
            forName: Self.openPopoverNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.showPopover()
            }
        }
    }

    private func applyStatusTitle(_ text: String) {
        guard let button = statusItem.button else { return }
        if button.title != text {
            button.title = text
        }
    }

    @objc private func statusBarClicked() {
        togglePopover()
    }
}
