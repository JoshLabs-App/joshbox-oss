import SwiftUI

struct AccountSyncSheet: View {
    @EnvironmentObject private var store: ToolStore
    @EnvironmentObject private var sync: SyncClient
    @Environment(\.dismiss) private var dismiss

    @State private var emailInput = ""
    @State private var codeInput = ""
    @State private var codeSent = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                HStack(spacing: 8) {
                    Image(systemName: sync.isSignedIn ? "icloud.fill" : "person.crop.circle")
                        .foregroundStyle(sync.isSignedIn ? .green : .secondary)
                    Text(sync.isSignedIn ? "账号与多机同步" : "邮箱登录")
                        .font(.headline)
                }
                Spacer()
                Button("完成") { dismiss() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let err = sync.errorMessage {
                        Label(err, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                    }

                    if let info = sync.infoMessage {
                        Label(info, systemImage: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.green)
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.green.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
                    }

                    if sync.isSignedIn {
                        signedInBody
                    } else {
                        loginBody
                    }
                }
                .padding(20)
            }
        }
        .frame(width: 460, height: 420)
        .onDisappear { sync.stopLinkPolling() }
        .task {
            if sync.isSignedIn {
                await sync.refreshDevices()
            }
        }
    }

    private var loginBody: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("不用设密码，在邮件里点确认就能登录。支持多台 Mac 同时登录，自动同步已安装模块与配置参数。")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 6) {
                Text("邮箱地址")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    TextField("name@example.com", text: $emailInput)
                        .textFieldStyle(.roundedBorder)
                    Button(codeSent ? "重新发送" : "发送登录邮件") {
                        Task {
                            if await sync.requestCode(email: emailInput, store: store) {
                                codeSent = true
                            }
                        }
                    }
                    .disabled(sync.isBusy || emailInput.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }

            if codeSent, let pair = sync.pairNumber {
                VStack(spacing: 6) {
                    Text("\(pair)")
                        .font(.system(size: 48, weight: .bold, design: .rounded))
                        .monospacedDigit()
                    Text("在邮件里点「确认登录」，再点这个数字")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    ProgressView().controlSize(.small)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            }

            if codeSent {
                VStack(alignment: .leading, spacing: 6) {
                    Text("或者输入邮件里的 6 位验证码")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        TextField("输入 6 位数字", text: $codeInput)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 15, design: .monospaced))
                        Button {
                            Task {
                                _ = await sync.verifyCode(email: emailInput, code: codeInput, store: store)
                            }
                        } label: {
                            if sync.isBusy {
                                ProgressView().controlSize(.small)
                            } else {
                                Text("登录并同步")
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(sync.isBusy || codeInput.trimmingCharacters(in: .whitespaces).count != 6)
                    }
                }
            }

            Divider().padding(.top, 6)

            VStack(alignment: .leading, spacing: 6) {
                Text("同步服务地址（Cloudflare Worker）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("https://joshbox-sync.example.com", text: $sync.syncServerURL)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption.monospaced())
            }
        }
    }

    private var signedInBody: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(sync.email ?? "")
                        .font(.title3.weight(.semibold))
                    Text("当前设备：\(sync.deviceName)\(sync.lastSyncText.map { " · 上次同步 \($0)" } ?? "")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    Task { await sync.syncNow(store: store) }
                } label: {
                    if sync.isSyncing {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("立即同步", systemImage: "arrow.triangle.2.circlepath")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(sync.isSyncing)
            }
            .padding(14)
            .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("已登录设备（支持多台电脑同时在线）")
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Text("\(sync.devices.count) 台")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if sync.devices.isEmpty {
                    Text("正在加载设备列表…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(sync.devices) { device in
                        HStack {
                            Image(systemName: "laptopcomputer")
                                .foregroundStyle(device.isCurrent ? .green : .secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(device.deviceName)
                                        .font(.subheadline)
                                    if device.isCurrent {
                                        Text("本机")
                                            .font(.caption2)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 1)
                                            .background(Color.green.opacity(0.2), in: Capsule())
                                            .foregroundStyle(.green)
                                    }
                                }
                                Text(device.platform)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if !device.isCurrent {
                                Button("下线", role: .destructive) {
                                    Task { await sync.revokeDevice(device.deviceId) }
                                }
                                .buttonStyle(.borderless)
                                .font(.caption)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }

            Divider()

            HStack {
                Text("同步范围：已安装模块清单 + 各模块参数配置")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("退出当前设备", role: .destructive) {
                    Task { await sync.logoutCurrentDevice() }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }
}
