import AppKit
import SwiftUI

/// 零 WebKit 进程开销的纯原生微工具与产品直达工作台（替代原先吃 80MB+ 内存的 WKWebView）
struct NativeShowcaseView: View {
    @Environment(\.colorScheme) private var colorScheme
    let tool: CatalogTool
    let accent: Color

    @State private var copiedToast = false

    private var theme: ThemePalette { ThemePalette(colorScheme) }

    private var resolvedLinks: [ToolActionLink] {
        if let links = tool.links, !links.isEmpty {
            return links
        }
        if let hp = tool.homepage, !hp.isEmpty {
            return [ToolActionLink(label: "打开官方主页", url: hp, primary: true)]
        }
        return []
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                heroCard

                if tool.effectiveRuntime == .native && tool.id == "selah" {
                    SelahPauseTimerCard(theme: theme)
                }

                if case .unknown = tool.effectiveRuntime {
                    upgradeRequiredCard
                }

                if let highlights = tool.highlights, !highlights.isEmpty {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 210, maximum: 320), spacing: 12)],
                        alignment: .leading,
                        spacing: 12
                    ) {
                        ForEach(highlights) { item in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(item.title)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(theme.primaryText)
                                Text(item.detail)
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(theme.secondaryText)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(16)
                            .background(theme.cardBG, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(theme.cardBorder, lineWidth: 1)
                            )
                        }
                    }
                }
            }
            .padding(24)
        }
        .overlay(alignment: .bottomTrailing) {
            if copiedToast {
                Label("已复制链接到剪贴板", systemImage: "checkmark.circle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Color.green.opacity(0.92), in: Capsule())
                    .padding(20)
                    .transition(.opacity)
            }
        }
    }

    private var heroCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let eyebrow = tool.eyebrow, !eyebrow.isEmpty {
                Text(eyebrow)
                    .font(.system(size: 11, weight: .semibold))
                    .tracking(0.5)
                    .foregroundStyle(accent)
            }

            Text(tool.name)
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(theme.primaryText)

            Text(tool.description)
                .font(.system(size: 13.5))
                .foregroundStyle(theme.bodyText)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 10) {
                ForEach(resolvedLinks) { link in
                    if link.primary == true {
                        Button {
                            openExternal(link.url)
                        } label: {
                            Label(link.label, systemImage: "arrow.up.right.circle.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                    } else {
                        Button {
                            openExternal(link.url)
                        } label: {
                            Text(link.label)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                    }
                }

                if let shareURL = tool.homepage ?? resolvedLinks.first?.url {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(shareURL, forType: .string)
                        withAnimation(.easeInOut(duration: 0.15)) { copiedToast = true }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                            withAnimation(.easeInOut(duration: 0.15)) { copiedToast = false }
                        }
                    } label: {
                        Label("复制链接", systemImage: "doc.on.doc")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                }
            }
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(22)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(theme.cardBG)
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [accent.opacity(theme.isDark ? 0.12 : 0.06), .clear],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
            }
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(accent.opacity(0.28), lineWidth: 1)
        )
    }

    private var upgradeRequiredCard: some View {
        HStack(spacing: 12) {
            Image(systemName: "arrow.up.circle.fill")
                .font(.title2)
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 3) {
                Text("此功能采用了新一代模块协议")
                    .font(.subheadline.weight(.semibold))
                Text("请升级至最新版 JoshBox 主程序以获得完整本地支持。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(16)
        .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
    }

    private func openExternal(_ raw: String) {
        guard let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else { return }
        NSWorkspace.shared.open(url)
    }
}

/// 纯原生零开销小憩倒计时器（仅在用户点击「开始小憩」运行期间启动计时任务，离开面板立即销毁归零）
private struct SelahPauseTimerCard: View {
    let theme: ThemePalette
    @State private var totalSeconds = 300
    @State private var remainingSeconds = 300
    @State private var isRunning = false
    @State private var hintText = "离开屏幕深呼吸片刻，到点温和提示，无刺耳闹铃。"
    @State private var countdownTask: Task<Void, Never>?

    private var formattedTime: String {
        let m = remainingSeconds / 60
        let s = remainingSeconds % 60
        return String(format: "%02d:%02d", m, s)
    }

    var body: some View {
        HStack(spacing: 20) {
            VStack(alignment: .leading, spacing: 6) {
                Text("内置桌面轻小憩计时器 · INSTANT PAUSE")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.mint)

                Text(formattedTime)
                    .font(.system(size: 38, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(theme.primaryText)

                Text(hintText)
                    .font(.caption)
                    .foregroundStyle(theme.secondaryText)
            }

            Spacer()

            HStack(spacing: 8) {
                ForEach([5, 15, 25], id: \.self) { mins in
                    Button("\(mins) 分钟") {
                        selectMinutes(mins)
                    }
                    .buttonStyle(.bordered)
                }

                Button {
                    toggleTimer()
                } label: {
                    Label(
                        isRunning ? "暂停" : (remainingSeconds == 0 ? "重新开始" : "开始小憩"),
                        systemImage: isRunning ? "pause.fill" : "play.fill"
                    )
                }
                .buttonStyle(.borderedProminent)
                .tint(.teal)
            }
        }
        .padding(20)
        .background(theme.cardBG, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.mint.opacity(0.28), lineWidth: 1)
        )
        .onDisappear {
            countdownTask?.cancel()
            countdownTask = nil
            isRunning = false
        }
    }

    private func selectMinutes(_ mins: Int) {
        countdownTask?.cancel()
        countdownTask = nil
        isRunning = false
        totalSeconds = mins * 60
        remainingSeconds = totalSeconds
        hintText = "已设为 \(mins) 分钟安静小憩。"
    }

    private func toggleTimer() {
        if isRunning {
            countdownTask?.cancel()
            countdownTask = nil
            isRunning = false
            hintText = "已暂停，随时继续。"
            return
        }
        if remainingSeconds <= 0 {
            remainingSeconds = totalSeconds
        }
        isRunning = true
        hintText = "放慢呼吸，让眼睛和大脑安静休息一会儿…"
        countdownTask = Task {
            while !Task.isCancelled && remainingSeconds > 0 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { break }
                remainingSeconds = max(0, remainingSeconds - 1)
            }
            if !Task.isCancelled && remainingSeconds == 0 {
                isRunning = false
                hintText = "小憩结束，精神饱满地回到手头的事吧。"
            }
        }
    }
}
