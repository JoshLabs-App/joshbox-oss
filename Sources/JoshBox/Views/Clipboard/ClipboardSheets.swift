import AppKit
import SwiftUI

// MARK: - Favorite Editor Sheet (新建 / 修改常用调用句)

struct FavoriteEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    let isEditing: Bool
    let onSave: (String, String, Bool) -> Void

    @State private var draftTitle: String
    @State private var draftContent: String
    @State private var draftPinned: Bool
    @FocusState private var isContentFocused: Bool

    private var theme: ThemePalette { ThemePalette(colorScheme) }

    init(
        isEditing: Bool,
        initialTitle: String,
        initialContent: String,
        initialPinned: Bool,
        onSave: @escaping (String, String, Bool) -> Void
    ) {
        self.isEditing = isEditing
        self.onSave = onSave
        _draftTitle = State(initialValue: initialTitle)
        _draftContent = State(initialValue: initialContent)
        _draftPinned = State(initialValue: initialPinned)
    }

    private var canSave: Bool {
        !draftContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                HStack(spacing: 7) {
                    Image(systemName: isEditing ? "pencil.circle.fill" : "star.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.orange)
                    Text(isEditing ? "修改常用调用句" : "新建常用调用句")
                        .font(.headline)
                }
                Spacer()
                Button("关闭") { dismiss() }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            Divider()

            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("备注名称（选填）")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    TextField("例如：报价说明、收件地址、常用回复…（留空则直接展示句子本身）", text: $draftTitle)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 13))
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text("调用句内容（点击左侧卡片时将完整复制以下文字）")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    TextEditor(text: $draftContent)
                        .font(.system(size: 13))
                        .focused($isContentFocused)
                        .scrollContentBackground(.hidden)
                        .padding(8)
                        .frame(minHeight: 140)
                        .background(theme.inputBG, in: RoundedRectangle(cornerRadius: 8))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .strokeBorder(theme.inputBorder, lineWidth: 1)
                        )
                }

                HStack {
                    Toggle("置顶此条调用句", isOn: $draftPinned)
                        .toggleStyle(.checkbox)
                        .font(.system(size: 12.5))

                    Spacer()

                    Button("取消") {
                        dismiss()
                    }
                    .keyboardShortcut(.cancelAction)

                    Button(isEditing ? "保存修改" : "添加到常用调用句") {
                        onSave(draftTitle, draftContent, draftPinned)
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSave)
                }
            }
            .padding(20)
        }
        .frame(width: 480, height: 360)
        .onAppear {
            isContentFocused = true
        }
    }
}

// MARK: - On-Demand Full Image Lightbox

struct ImageLightboxSheet: View {
    @Environment(\.dismiss) private var dismiss
    let item: CloudClipboardItem
    let thumbnailImage: NSImage?
    let loadFullImage: () async -> NSImage?
    let onCopy: () -> Void
    let onSave: () -> Void

    @State private var fullImage: NSImage?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(item.title)
                    .font(.headline)
                    .lineLimit(1)
                Spacer()
                Button("复制图片") { onCopy() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                Button("另存为…") { onSave() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                Button("关闭") { dismiss() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            ZStack {
                Color.black.opacity(0.55)
                if let image = fullImage ?? thumbnailImage {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .padding(16)
                } else {
                    ProgressView("加载原图中…")
                }
            }
        }
        .frame(minWidth: 640, minHeight: 460)
        .task {
            fullImage = await loadFullImage()
        }
        .onDisappear {
            fullImage = nil
        }
    }
}
