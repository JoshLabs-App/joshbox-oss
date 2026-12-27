import AppKit
import Foundation

@MainActor
final class CloudClipboardService: ObservableObject {
    nonisolated static let maxRecentItems = ClipboardPayloadUtils.maxRecentItems

    @Published var items: [CloudClipboardItem] = []
    @Published var favorites: [ClipboardFavorite] = []
    @Published var isLoading = false
    @Published var isUploading = false
    @Published var busyItemIDs: Set<String> = []
    @Published var statusMessage: String?
    @Published var errorMessage: String?
    /// 仅缓存 440px 降采样缩略图（单张 ~300KB，较原图解码省 95%+ 物理内存）
    @Published var thumbnailCache: [String: NSImage] = [:]
    @Published var recentlyCopiedID: String?

    @Published var autoCaptureEnabled: Bool {
        didSet {
            UserDefaults.standard.set(autoCaptureEnabled, forKey: Self.autoCaptureKey)
            if autoCaptureEnabled {
                lastObservedChangeCount = NSPasteboard.general.changeCount
            }
        }
    }

    private static let autoCaptureKey = "joshbox.clipboard.autoCapture"

    private let cacheFileURL: URL
    private weak var syncRef: SyncClient?
    private var monitorTimer: Timer?
    private var lastObservedChangeCount: Int
    private var lastInternalWriteChangeCount: Int = -1
    private var lastAutoCapturedHash: String?
    private var clearCopiedTask: Task<Void, Never>?

    private lazy var blobDiskCacheDir: URL = ClipboardFavoritesMutator.defaultBlobDiskCacheDir()
    private lazy var urlSession: URLSession = ClipboardRemoteAPI.makeEphemeralSession()

    init() {
        self.cacheFileURL = ClipboardFavoritesMutator.defaultCacheFileURL()
        if UserDefaults.standard.object(forKey: Self.autoCaptureKey) == nil {
            self.autoCaptureEnabled = true
        } else {
            self.autoCaptureEnabled = UserDefaults.standard.bool(forKey: Self.autoCaptureKey)
        }
        self.lastObservedChangeCount = NSPasteboard.general.changeCount
        if let cached = ClipboardFavoritesMutator.loadLocalCache(from: cacheFileURL, maxItems: Self.maxRecentItems) {
            self.items = cached.items
            self.favorites = cached.favorites
        }
    }

    deinit { monitorTimer?.invalidate() }

    func startAutoCaptureIfNeeded(using sync: SyncClient) { attach(sync: sync) }

    func attach(sync: SyncClient) {
        self.syncRef = sync
        guard monitorTimer == nil else { return }
        lastObservedChangeCount = NSPasteboard.general.changeCount
        monitorTimer = Timer.scheduledTimer(withTimeInterval: 0.9, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.checkSystemPasteboardIfNeeded()
            }
        }
    }

    func releaseMemory() {
        thumbnailCache.removeAll()
        busyItemIDs.removeAll()
    }

    private func saveLocalCache() {
        let snapshot = LocalClipboardCache(items: Array(items.prefix(Self.maxRecentItems)), favorites: favorites)
        try? AtomicFileStore.writeJSON(snapshot, to: cacheFileURL)
    }

    private func markRecentlyCopied(_ id: String) {
        recentlyCopiedID = id
        clearCopiedTask?.cancel()
        clearCopiedTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            guard !Task.isCancelled else { return }
            if self?.recentlyCopiedID == id { self?.recentlyCopiedID = nil }
        }
    }

    private func checkSystemPasteboardIfNeeded() async {
        let pb = NSPasteboard.general
        let currentCount = pb.changeCount
        guard currentCount != lastObservedChangeCount else { return }
        lastObservedChangeCount = currentCount
        guard autoCaptureEnabled, currentCount != lastInternalWriteChangeCount else { return }

        switch ClipboardPasteboardHelper.extractAutoCapturePayload(from: pb) {
        case .none:
            return
        case let .text(text, hash):
            if items.first?.kind == .text && items.first?.textContent == text {
                lastAutoCapturedHash = hash
                return
            }
            lastAutoCapturedHash = hash
            await captureOrUploadText(text, using: syncRef, silent: true)
        case let .image(rawPNG, hash):
            guard hash != lastAutoCapturedHash else { return }
            lastAutoCapturedHash = hash
            if let sync = syncRef, sync.isSignedIn {
                let (payload, mime, ext) = ClipboardPayloadUtils.prepareImagePayload(rawData: rawPNG)
                let stamp = ClipboardPayloadUtils.timestampFilename(prefix: "剪贴板图片", ext: ext)
                await uploadBinary(kind: .image, title: stamp, mimeType: mime, data: payload, using: sync, silent: true)
            }
        }
    }

    // MARK: - Fetch & Upload

    func fetchItems(using sync: SyncClient, limit: Int = CloudClipboardService.maxRecentItems) async {
        guard let creds = sync.currentAuthCredentials() else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            for localFav in favorites where localFav.id.hasPrefix("local-") {
                _ = try? await ClipboardRemoteAPI.pushFavoriteToCloud(localFav, creds: creds, urlSession: urlSession)
            }
            let effectiveLimit = min(max(limit, 1), Self.maxRecentItems)
            let remote = try await ClipboardRemoteAPI.fetchClipboardList(creds: creds, effectiveLimit: effectiveLimit, urlSession: urlSession)
            self.items = Array(remote.items.prefix(Self.maxRecentItems))
            if let cloudFavs = remote.favorites {
                self.favorites = ClipboardPayloadUtils.sortedFavorites(cloudFavs)
            }
            saveLocalCache()
        } catch {
            errorMessage = "拉取云剪贴板失败：\(error.localizedDescription)"
        }
    }

    func uploadFromSystemPasteboard(using sync: SyncClient) async {
        let pb = NSPasteboard.general
        lastObservedChangeCount = pb.changeCount

        switch ClipboardPasteboardHelper.extractManualUploadPayload(from: pb) {
        case let .fileURL(firstFile):
            await uploadFileURL(firstFile, using: sync)
        case let .image(rawPNG):
            let (payload, mime, ext) = ClipboardPayloadUtils.prepareImagePayload(rawData: rawPNG)
            let stamp = ClipboardPayloadUtils.timestampFilename(prefix: "剪贴板图片", ext: ext)
            await uploadBinary(kind: .image, title: stamp, mimeType: mime, data: payload, using: sync, silent: false)
        case let .text(text):
            await uploadText(text, using: sync)
        case .empty:
            errorMessage = "当前本机剪贴板为空，或暂不支持该格式。"
        }
    }

    func uploadText(_ rawText: String, using sync: SyncClient) async {
        await captureOrUploadText(rawText, using: sync, silent: false)
    }

    private func captureOrUploadText(_ rawText: String, using sync: SyncClient?, silent: Bool) async {
        guard !rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let built = ClipboardFavoritesMutator.makeLocalTextClipboardItem(
            rawText: rawText,
            existingItems: items,
            deviceId: sync?.deviceId ?? "local",
            deviceName: sync?.deviceName ?? "Mac"
        )
        upsertTopItem(built.item, matchingText: rawText, replaceTempID: nil)

        guard let creds = sync?.currentAuthCredentials() else {
            if !silent { statusMessage = "已存入本机剪贴板历史（保留前 \(Self.maxRecentItems) 条）" }
            return
        }

        if !silent { isUploading = true; errorMessage = nil; statusMessage = nil }
        defer { if !silent { isUploading = false } }

        do {
            let sha = ClipboardPayloadUtils.sha256Hex(Data(rawText.utf8))
            let remoteItem = try await ClipboardRemoteAPI.uploadTextItem(
                creds: creds, title: built.title, rawText: rawText, sha256: sha, urlSession: urlSession
            )
            upsertTopItem(remoteItem, matchingText: rawText, replaceTempID: built.tempID)
            if !silent { statusMessage = "已存入云剪贴板（保留最新 \(Self.maxRecentItems) 条）" }
        } catch {
            if !silent { errorMessage = "上传文字失败：\(error.localizedDescription)" }
        }
    }

    func uploadFileURL(_ fileURL: URL, using sync: SyncClient) async {
        do {
            switch try ClipboardPasteboardHelper.validateLocalFileForUpload(fileURL) {
            case let .validationError(msg):
                errorMessage = msg
            case let .ready(kind, title, mimeType, data):
                await uploadBinary(kind: kind, title: title, mimeType: mimeType, data: data, using: sync, silent: false)
            }
        } catch {
            errorMessage = "读取文件失败：\(error.localizedDescription)"
        }
    }

    func uploadBinary(
        kind: ClipboardItemKind,
        title: String,
        mimeType: String,
        data: Data,
        using sync: SyncClient,
        silent: Bool = false
    ) async {
        guard let creds = sync.currentAuthCredentials() else {
            if !silent { errorMessage = "请先登录账号后再同步图片或文件到云剪贴板" }
            return
        }
        guard data.count <= ClipboardPayloadUtils.maxBlobBytes else {
            if !silent { errorMessage = "内容超出 12 MB 限制" }
            return
        }

        if !silent { isUploading = true; errorMessage = nil; statusMessage = nil }
        defer { if !silent { isUploading = false } }

        do {
            let uploaded = try await ClipboardRemoteAPI.uploadOrDedupBinary(
                creds: creds, kind: kind, title: title, mimeType: mimeType, data: data, urlSession: urlSession
            )
            cacheBlobAndThumbnail(itemID: uploaded.item.id, kind: kind, data: data)
            upsertTopItem(uploaded.item, matchingText: nil, replaceTempID: nil)
            if !silent {
                statusMessage = uploaded.wasInstantDedup
                    ? "秒传成功「\(uploaded.item.title)」"
                    : "已上传「\(uploaded.item.title)」，另一台设备刷新即可获取"
            }
        } catch {
            if !silent { errorMessage = "上传失败：\(error.localizedDescription)" }
        }
    }

    func loadThumbnailIfNeeded(for item: CloudClipboardItem, using sync: SyncClient) async {
        guard item.kind == .image, thumbnailCache[item.id] == nil, !busyItemIDs.contains(item.id) else { return }
        busyItemIDs.insert(item.id)
        defer { busyItemIDs.remove(item.id) }

        if let data = try? await ClipboardRemoteAPI.fetchBlob(itemID: item.id, blobDiskCacheDir: blobDiskCacheDir, creds: sync.currentAuthCredentials(), urlSession: urlSession),
           let thumb = ClipboardPayloadUtils.makeDownsampledThumbnail(from: data, maxPixelSize: 440) {
            thumbnailCache[item.id] = thumb
        }
    }

    func loadFullImage(for item: CloudClipboardItem, using sync: SyncClient) async -> NSImage? {
        guard let data = try? await ClipboardRemoteAPI.fetchBlob(itemID: item.id, blobDiskCacheDir: blobDiskCacheDir, creds: sync.currentAuthCredentials(), urlSession: urlSession) else {
            return nil
        }
        return NSImage(data: data)
    }

    // MARK: - Pasteboard Writeback, Favorites & Cleanup

    func copyFavoriteToPasteboard(_ fav: ClipboardFavorite) {
        errorMessage = nil
        recordInternalPasteboardWrite(ClipboardPasteboardHelper.writeTextToSystemPasteboard(fav.textContent), copiedID: fav.id)
    }

    func copyToSystemPasteboard(_ item: CloudClipboardItem, using sync: SyncClient) async {
        errorMessage = nil
        switch item.kind {
        case .text:
            guard let text = item.textContent else { return }
            recordInternalPasteboardWrite(ClipboardPasteboardHelper.writeTextToSystemPasteboard(text), copiedID: item.id)
        case .image:
            busyItemIDs.insert(item.id)
            defer { busyItemIDs.remove(item.id) }
            do {
                let data = try await ClipboardRemoteAPI.fetchBlob(itemID: item.id, blobDiskCacheDir: blobDiskCacheDir, creds: sync.currentAuthCredentials(), urlSession: urlSession)
                guard let image = NSImage(data: data) else { errorMessage = "图片数据解析失败"; return }
                if thumbnailCache[item.id] == nil {
                    thumbnailCache[item.id] = ClipboardPayloadUtils.makeDownsampledThumbnail(from: data, maxPixelSize: 440)
                }
                recordInternalPasteboardWrite(
                    ClipboardPasteboardHelper.writeImageToSystemPasteboard(image: image, rawData: data, mimeType: item.mimeType),
                    copiedID: item.id
                )
                statusMessage = "已复制图片到本机剪贴板，可直接 ⌘V 粘贴"
            } catch {
                errorMessage = "获取图片失败：\(error.localizedDescription)"
            }
        case .file, .unknown:
            busyItemIDs.insert(item.id)
            defer { busyItemIDs.remove(item.id) }
            do {
                let data = try await ClipboardRemoteAPI.fetchBlob(itemID: item.id, blobDiskCacheDir: blobDiskCacheDir, creds: sync.currentAuthCredentials(), urlSession: urlSession)
                let written = try ClipboardPasteboardHelper.writeFileDataToSystemPasteboard(data: data, itemTitle: item.title)
                recordInternalPasteboardWrite(written.changeCount, copiedID: item.id)
                statusMessage = "已复制文件「\(written.fileName)」到本机剪贴板，可直接 ⌘V 粘贴"
            } catch {
                errorMessage = "下载文件失败：\(error.localizedDescription)"
            }
        }
    }

    private func recordInternalPasteboardWrite(_ changeCount: Int, copiedID: String) {
        lastInternalWriteChangeCount = changeCount
        lastObservedChangeCount = changeCount
        markRecentlyCopied(copiedID)
    }

    func matchingFavorite(for item: CloudClipboardItem) -> ClipboardFavorite? {
        guard item.kind == .text, let text = item.textContent else { return nil }
        return favorites.first { $0.textContent == text }
    }

    func toggleFavorite(for item: CloudClipboardItem, using sync: SyncClient) async {
        guard item.kind == .text, let text = item.textContent, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if let existing = matchingFavorite(for: item) {
            await deleteFavorite(existing, using: sync)
        } else {
            await saveFavorite(editingID: nil, title: "", textContent: text, isPinned: false, using: sync)
        }
    }

    func saveFavorite(editingID: String?, title rawTitle: String, textContent rawText: String, isPinned: Bool, using sync: SyncClient) async {
        switch ClipboardFavoritesMutator.applyLocalSave(currentFavorites: favorites, editingID: editingID, rawTitle: rawTitle, rawText: rawText, isPinned: isPinned) {
        case let .validationError(msg):
            errorMessage = msg
        case let .edited(updated, targetID, nextFavs):
            favorites = nextFavs; saveLocalCache()
            guard let creds = sync.currentAuthCredentials() else { return }
            do {
                let cloudFav = targetID.hasPrefix("local-")
                    ? try await ClipboardRemoteAPI.pushFavoriteToCloud(updated, creds: creds, urlSession: urlSession)
                    : try await ClipboardRemoteAPI.updateFavoriteInCloud(updated, creds: creds, urlSession: urlSession)
                replaceFavoriteByID(targetID, with: cloudFav)
            } catch { errorMessage = "同步常用调用句修改失败：\(error.localizedDescription)" }
        case let .deduplicated(existing, nextFavs):
            favorites = nextFavs; saveLocalCache()
            if let creds = sync.currentAuthCredentials() {
                _ = try? await ClipboardRemoteAPI.pushFavoriteToCloud(existing, creds: creds, urlSession: urlSession)
            }
        case let .created(newFav, tempID, nextFavs):
            favorites = nextFavs; saveLocalCache()
            guard let creds = sync.currentAuthCredentials() else { return }
            do {
                let cloudFav = try await ClipboardRemoteAPI.pushFavoriteToCloud(newFav, creds: creds, urlSession: urlSession)
                replaceFavoriteByID(tempID, with: cloudFav)
            } catch { errorMessage = "同步收藏到云端失败：\(error.localizedDescription)" }
        }
    }

    private func replaceFavoriteByID(_ oldID: String, with cloudFav: ClipboardFavorite) {
        if let idx = favorites.firstIndex(where: { $0.id == oldID }) {
            favorites[idx] = cloudFav
            favorites = ClipboardPayloadUtils.sortedFavorites(favorites)
            saveLocalCache()
        }
    }

    func togglePinFavorite(_ fav: ClipboardFavorite, using sync: SyncClient) async {
        await saveFavorite(editingID: fav.id, title: fav.hasCustomTitle ? fav.title : "", textContent: fav.textContent, isPinned: !fav.isPinned, using: sync)
    }

    func deleteFavorite(_ fav: ClipboardFavorite, using sync: SyncClient) async {
        favorites.removeAll { $0.id == fav.id }
        saveLocalCache()
        guard !fav.id.hasPrefix("local-"), let creds = sync.currentAuthCredentials() else { return }
        do {
            try await ClipboardRemoteAPI.deleteFavoriteFromCloud(favID: fav.id, creds: creds, urlSession: urlSession)
        } catch { errorMessage = "删除云端常用调用句失败：\(error.localizedDescription)" }
    }

    func saveToDisk(_ item: CloudClipboardItem, using sync: SyncClient) async {
        guard item.kind != .text else { return }
        busyItemIDs.insert(item.id)
        defer { busyItemIDs.remove(item.id) }
        do {
            let data = try await ClipboardRemoteAPI.fetchBlob(itemID: item.id, blobDiskCacheDir: blobDiskCacheDir, creds: sync.currentAuthCredentials(), urlSession: urlSession)
            if let savedName = try ClipboardPasteboardHelper.saveBlobViaSavePanel(data: data, defaultTitle: item.title) {
                statusMessage = "已保存到 \(savedName)"
            }
        } catch { errorMessage = "保存失败：\(error.localizedDescription)" }
    }

    func deleteItem(_ item: CloudClipboardItem, using sync: SyncClient) async {
        items.removeAll { $0.id == item.id }
        thumbnailCache.removeValue(forKey: item.id)
        try? FileManager.default.removeItem(at: blobDiskCacheDir.appendingPathComponent(item.id))
        saveLocalCache()

        guard !item.id.hasPrefix("local-"), let creds = sync.currentAuthCredentials() else { return }
        busyItemIDs.insert(item.id)
        defer { busyItemIDs.remove(item.id) }
        do {
            try await ClipboardRemoteAPI.deleteItemFromCloud(itemID: item.id, creds: creds, urlSession: urlSession)
        } catch { errorMessage = "删除失败：\(error.localizedDescription)" }
    }

    func clearAll(using sync: SyncClient) async {
        items.removeAll()
        thumbnailCache.removeAll()
        try? FileManager.default.removeItem(at: blobDiskCacheDir)
        saveLocalCache()

        guard let creds = sync.currentAuthCredentials() else {
            statusMessage = "已清空最近剪贴板历史（常用调用句已保留）"
            return
        }
        isLoading = true
        defer { isLoading = false }
        do {
            try await ClipboardRemoteAPI.clearAllItemsFromCloud(creds: creds, urlSession: urlSession)
            statusMessage = "已清空最近剪贴板历史（常用调用句已保留）"
        } catch { errorMessage = "清空失败：\(error.localizedDescription)" }
    }

    private func upsertTopItem(_ item: CloudClipboardItem, matchingText: String?, replaceTempID: String?) {
        let updated = ClipboardFavoritesMutator.upsertTopItemList(
            current: items, newItem: item, matchingText: matchingText, replaceTempID: replaceTempID,
            maxItems: Self.maxRecentItems, blobDiskCacheDir: blobDiskCacheDir
        )
        items = updated.items
        for droppedID in updated.droppedIDs { thumbnailCache.removeValue(forKey: droppedID) }
        saveLocalCache()
    }

    private func cacheBlobAndThumbnail(itemID: String, kind: ClipboardItemKind, data: Data) {
        try? AtomicFileStore.write(data, to: blobDiskCacheDir.appendingPathComponent(itemID))
        if kind == .image, let thumb = ClipboardPayloadUtils.makeDownsampledThumbnail(from: data, maxPixelSize: 440) {
            thumbnailCache[itemID] = thumb
        }
    }
}
