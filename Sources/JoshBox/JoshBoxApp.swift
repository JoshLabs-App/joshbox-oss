import AppKit
import SwiftUI

final class JoshBoxAppDelegate: NSObject, NSApplicationDelegate {
    /// 关闭最后一个主窗口后立即退出进程，杜绝无用后台常驻与内存占用
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    /// 退出瞬间自动套用已预下载并通过三重验签的主程序新版本，下次点开直接是最新版（全程零弹窗无感）
    func applicationWillTerminate(_ notification: Notification) {
        HostAutoUpdater.shared.applyStagedUpdateOnQuitIfReady()
    }
}

@main
struct JoshBoxApp: App {
    @NSApplicationDelegateAdaptor(JoshBoxAppDelegate.self) private var appDelegate
    @StateObject private var store = ToolStore()
    @StateObject private var sync = SyncClient()
    @StateObject private var clipboard = CloudClipboardService()
    @StateObject private var frequent = FrequentToolsStore()
    @ObservedObject private var updater = HostAutoUpdater.shared
    @AppStorage(AppAppearance.storageKey) private var appearanceRaw = AppAppearance.dark.rawValue

    private var appearance: AppAppearance {
        AppAppearance(rawValue: appearanceRaw) ?? .dark
    }

    var body: some Scene {
        WindowGroup {
            MainView()
                .environmentObject(store)
                .environmentObject(sync)
                .environmentObject(clipboard)
                .environmentObject(frequent)
                .environmentObject(updater)
                .preferredColorScheme(appearance.colorScheme)
                .frame(minWidth: 340, minHeight: 420)
                .onAppear {
                    let s = store
                    let c = sync
                    clipboard.startAutoCaptureIfNeeded(using: c)
                    s.onModuleInstallChanged = { [weak s, weak c] toolID, installed in
                        guard let s, let c else { return }
                        c.recordModuleInstallMutation(toolID: toolID, installed: installed, store: s)
                    }
                    s.onModulePrefChanged = { [weak s, weak c] toolID, fieldID, value in
                        guard let s, let c else { return }
                        c.recordModulePrefMutation(toolID: toolID, fieldID: fieldID, value: value, store: s)
                    }
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 980, height: 640)
        .commands {
            CommandGroup(replacing: .newItem) {}
        }
    }
}
