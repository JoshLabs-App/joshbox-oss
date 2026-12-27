import AppKit
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var store: ToolStore
    @ObservedObject private var updater = HostAutoUpdater.shared
    @AppStorage(AppAppearance.storageKey) private var appearanceRaw = AppAppearance.dark.rawValue
    @State private var draftURL = ""

    var body: some View {
        Form {
            Section("外观主题") {
                Picker("界面模式", selection: $appearanceRaw) {
                    ForEach(AppAppearance.allCases) { mode in
                        Text(mode.displayName).tag(mode.rawValue)
                    }
                }
                .pickerStyle(.segmented)
            }

            Section("无感自动更新与资源策略") {
                Toggle("自动检查并无感热更功能模块与软件清单", isOn: $store.autoUpdateModules)
                Toggle("自动预下载主程序更新（关窗退出时无感换新）", isOn: $updater.autoUpdateHost)

                Text("启动第 0 毫秒直接加载本地缓存秒开；1.5 秒后在后台通过 ETag 与 Ed25519 签名校验静默检查更新。空闲模块直接原子替换，主程序新版在关闭窗口时自动无感生效，全程零弹窗打扰。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack(spacing: 10) {
                    Button("立即检查更新") {
                        Task { await store.loadCatalog(autoUpdateIfEnabled: true, silentBackground: false) }
                    }
                    .controlSize(.small)

                    Button("重置本地目录缓存") {
                        store.clearCatalogCache()
                    }
                    .controlSize(.small)
                }
            }

            Section("模块目录源（Catalog URL）") {
                TextField("https://.../catalog.json 或 file:///...", text: $draftURL)
                    .textFieldStyle(.roundedBorder)

                HStack(spacing: 10) {
                    Button("保存并刷新目录") {
                        store.catalogURLString = draftURL.trimmingCharacters(in: .whitespacesAndNewlines)
                        Task { await store.loadCatalog(autoUpdateIfEnabled: true, silentBackground: false) }
                    }
                    .buttonStyle(.borderedProminent)

                    Button("恢复官方源") {
                        let def = ToolStore.detectDefaultCatalogURL()
                        draftURL = def
                        store.catalogURLString = def
                        Task { await store.loadCatalog(autoUpdateIfEnabled: true, silentBackground: false) }
                    }
                }
            }

            Section("改进建议") {
                LabeledContent("哪里不好用、想要什么功能，写给我们（可附截图）") {
                    Button("写建议") { openFeedbackForm() }
                }
            }

            Section("本地存储位置（零系统侵入）") {
                LabeledContent("轻功能模块目录") {
                    Button("在访达中打开") {
                        NSWorkspace.shared.open(store.modulesDir)
                    }
                }
                LabeledContent("独立子应用目录") {
                    Button("在访达中打开") {
                        NSWorkspace.shared.open(store.appsDir)
                    }
                }
                Text("模块目录：\(store.modulesDir.path)\n应用目录：\(store.appsDir.path)")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            draftURL = store.catalogURLString
        }
    }

    /// 共用改进留言表单（JoshLabsFeedback 仓库，feedback.joshlabs.app），用系统浏览器打开，主壳不引入 WebKit
    private func openFeedbackForm() {
        var parts = URLComponents(string: "https://feedback.joshlabs.app/")!
        parts.queryItems = [
            URLQueryItem(name: "app", value: "joshbox"),
            URLQueryItem(name: "v", value: updater.currentAppVersion),
            URLQueryItem(name: "p", value: "mac"),
            URLQueryItem(name: "r", value: "settings"),
        ]
        if let url = parts.url { NSWorkspace.shared.open(url) }
    }
}
