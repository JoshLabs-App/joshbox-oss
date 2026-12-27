import AppKit
import Foundation
import OMBUsageMonitorCore
import ServiceManagement

if CommandLine.arguments.contains("--unregister-login-item") {
    try? SMAppService.mainApp.unregister()
    exit(0)
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var viewModel: UsageViewModel?
    private var statusBarController: StatusBarController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let root = UsageStore.resolveRoot()
        let store = UsageStore(dataDir: root)
        let service = UsageService(store: store)
        let vm = UsageViewModel(service: service)
        let controller = StatusBarController(viewModel: vm)
        self.viewModel = vm
        self.statusBarController = controller
        vm.start()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        statusBarController?.showPopover()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        viewModel?.stop()
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
