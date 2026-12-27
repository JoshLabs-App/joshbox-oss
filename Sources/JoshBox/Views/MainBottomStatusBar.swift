import AppKit
import SwiftUI

struct MainBottomStatusBar: View {
    @EnvironmentObject private var store: ToolStore
    @EnvironmentObject private var updater: HostAutoUpdater
    @EnvironmentObject private var sync: SyncClient
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(AppAppearance.storageKey) private var appearanceRaw = AppAppearance.dark.rawValue
    @ObservedObject var metrics: AppMetricsMonitor

    let windowWidth: CGFloat

    private var theme: ThemePalette { ThemePalette(colorScheme) }

    private var catalogUpdatedLabel: String {
        guard let raw = store.catalog?.updatedAt, !raw.isEmpty else { return "内置离线源" }
        let iso = ISO8601DateFormatter()
        if let date = iso.date(from: raw) {
            let fmt = DateFormatter()
            fmt.dateFormat = "MM-dd HH:mm"
            return fmt.string(from: date)
        }
        return raw
    }

    var body: some View {
        let isWide = windowWidth >= 660
        let isMedium = windowWidth >= 460

        HStack(spacing: isMedium ? 12 : 8) {
            Button {
                metrics.refreshOnce()
            } label: {
                HStack(spacing: 6) {
                    HStack(spacing: 4) {
                        Image(systemName: "memorychip")
                            .font(.system(size: 10))
                            .foregroundStyle(.green.opacity(0.85))
                        Text(String(format: "%.1f MB", metrics.memoryMB))
                            .lineLimit(1)
                    }
                    if isMedium {
                        Text("·")
                        Text("零后台常驻")
                            .foregroundStyle(theme.secondaryText)
                            .lineLimit(1)
                    }
                }
            }
            .buttonStyle(.plain)
            .help("按需静态快照（不跑后台定时器，点击可刷新当前内存占用）")

            if let stagedVer = updater.stagedVersion {
                Divider().frame(height: 11).overlay(theme.divider)
                Button {
                    updater.applyAndRelaunchNow()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "sparkles")
                            .foregroundStyle(.cyan)
                        Text(isWide ? "v\(stagedVer) 已无感就绪 · 点此重启（或关窗自动换新）" : "重启升至 v\(stagedVer)")
                            .foregroundStyle(.cyan)
                            .lineLimit(1)
                    }
                }
                .buttonStyle(.plain)
                .help("新版本已在后台下载并通过 SHA-256 与 Apple 代码签名校验；点击立即重启，或正常关闭窗口时自动无感替换")
            } else if isMedium,
               let hostUpdate = store.availableHostUpdate,
               let rawURL = hostUpdate.macDownloadURL,
               let dlURL = URL(string: rawURL) {
                Divider().frame(height: 11).overlay(theme.divider)
                Button {
                    NSWorkspace.shared.open(dlURL)
                } label: {
                    HStack(spacing: 4) {
                        if updater.isDownloadingUpdate {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "arrow.up.circle.fill")
                                .foregroundStyle(.cyan)
                        }
                        Text(updater.isDownloadingUpdate ? "正在无感准备 v\(hostUpdate.version)…" : "升级 v\(hostUpdate.version)")
                            .foregroundStyle(.cyan)
                            .lineLimit(1)
                    }
                }
                .buttonStyle(.plain)
            }

            if isWide {
                Divider().frame(height: 11).overlay(theme.divider)

                Button {
                    Task {
                        await store.loadCatalog(autoUpdateIfEnabled: store.autoUpdateModules)
                        await updater.checkAndStageIfNeeded(hostInfo: store.catalog?.latestHost)
                    }
                } label: {
                    HStack(spacing: 5) {
                        if store.catalog?.signature != nil {
                            Image(systemName: "checkmark.shield.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(.cyan.opacity(0.9))
                        }
                        if !store.updatableTools.isEmpty {
                            Circle().fill(.orange).frame(width: 6, height: 6)
                            Text("发现 \(store.updatableTools.count) 项更新 · 目录 \(catalogUpdatedLabel)")
                                .foregroundStyle(.orange)
                                .lineLimit(1)
                        } else {
                            Circle().fill(.green.opacity(0.8)).frame(width: 6, height: 6)
                            Text("目录：\(catalogUpdatedLabel)")
                                .foregroundStyle(theme.secondaryText)
                                .lineLimit(1)
                        }
                    }
                }
                .buttonStyle(.plain)
                .help(store.catalog?.signature != nil ? "Ed25519 签名校验已启用 · 点击静默检查目录与主程序更新" : "本地源模式 · 点击静默检查目录与主程序更新")
            }

            Spacer(minLength: 4)

            Button {
                appearanceRaw = (colorScheme == .dark ? AppAppearance.light.rawValue : AppAppearance.dark.rawValue)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: colorScheme == .dark ? "sun.max" : "moon.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(colorScheme == .dark ? .orange.opacity(0.85) : .indigo.opacity(0.85))
                    Text(colorScheme == .dark ? "浅色" : "深色")
                        .lineLimit(1)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(theme.selectionBG.opacity(0.75), in: RoundedRectangle(cornerRadius: 4))
            }
            .buttonStyle(.plain)
            .help(colorScheme == .dark ? "切换到浅色界面" : "切换到深色界面")
        }
        .font(.system(size: 11, design: .monospaced))
        .foregroundStyle(theme.secondaryText)
        .padding(.horizontal, isMedium ? 14 : 10)
        .frame(height: 28)
        .background(theme.sidebarBG)
    }
}
