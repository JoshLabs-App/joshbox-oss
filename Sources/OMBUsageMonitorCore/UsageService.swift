import Foundation

/// 零轮询刷新：目录 DispatchSource 事件 → 惰性门控 → 增量追平。绝不使用任何 Timer。
public final class UsageService: @unchecked Sendable {
    public let store: UsageStore
    /// 在后台队列回调；UI 层自行切回主线程。
    public var onChange: (@Sendable () -> Void)?

    private let queue = DispatchQueue(label: "joshbox.omb.usage", qos: .utility)
    private let lock = NSLock()
    private var sources: [String: DispatchSourceFileSystemObject] = [:]
    private var _needsCatchUp = true
    private var _popoverOpen = false
    private var _liveBrief = false
    private var _lastDayKey: Int = 0
    private var pending: DispatchWorkItem?
    private let debounce: TimeInterval

    public init(store: UsageStore, debounce: TimeInterval = 2.0) {
        self.store = store
        self.debounce = debounce
    }

    public var needsCatchUp: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _needsCatchUp
    }

    public var liveBrief: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _liveBrief
        }
        set {
            lock.lock()
            let wasLive = _liveBrief
            _liveBrief = newValue
            let shouldCatchUp = !wasLive && newValue && _needsCatchUp
            lock.unlock()
            if shouldCatchUp {
                queue.async { [self] in catchUpNow(forceNotify: false) }
            }
        }
    }

    public func start() {
        queue.async { [self] in
            rewatch()
            catchUpNow(forceNotify: true)
        }
    }

    public func stop() {
        queue.async { [self] in
            pending?.cancel()
            pending = nil
            for s in sources.values { s.cancel() }
            sources.removeAll()
        }
    }

    public func popoverChanged(open: Bool) {
        let currentDay = store.currentDayKey()
        lock.lock()
        _popoverOpen = open
        let needCatchUp = _needsCatchUp
        let dayChanged = _lastDayKey != 0 && _lastDayKey != currentDay
        lock.unlock()

        if open {
            if needCatchUp {
                queue.async { [self] in catchUpNow(forceNotify: dayChanged) }
            } else if dayChanged {
                lock.lock()
                _lastDayKey = currentDay
                lock.unlock()
                queue.async { [self] in onChange?() }
            }
        }
    }

    /// 手动刷新 / 跨天 / 睡眠唤醒：立即追平并刷新视图。
    public func refresh() {
        queue.async { [self] in
            rewatch()
            catchUpNow(forceNotify: true)
        }
    }

    func catchUpNow(forceNotify: Bool) {
        let currentDay = store.currentDayKey()
        lock.lock()
        _needsCatchUp = false
        let dayChanged = _lastDayKey != currentDay
        _lastDayKey = currentDay
        lock.unlock()

        let changed = store.catchUp()
        if changed || dayChanged || forceNotify {
            onChange?()
        }
    }

    func handleEvent() {
        rewatch()
        lock.lock()
        let live = _liveBrief || _popoverOpen
        if !live { _needsCatchUp = true }
        lock.unlock()

        guard live else { return }
        pending?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.catchUpNow(forceNotify: false)
        }
        pending = item
        queue.asyncAfter(deadline: .now() + debounce, execute: item)
    }

    private func dropSource(for path: String) {
        if let existing = sources.removeValue(forKey: path) {
            existing.cancel()
        }
    }

    /// 监听数据根目录与 usage/（groups.json 原子 rename 会让文件 fd 失效，故监听目录）。
    private func rewatch() {
        let root = store.dataDir
        for dir in [root, root.appendingPathComponent("usage")] {
            let path = dir.path
            if sources[path] != nil { continue }
            let fd = open(path, O_EVTONLY)
            if fd < 0 { continue }
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd,
                eventMask: [.write, .rename, .extend, .delete],
                queue: queue
            )
            source.setEventHandler { [weak self, weak source] in
                guard let self, let source else { return }
                let flags = source.data
                if flags.contains(.delete) || flags.contains(.rename) {
                    self.dropSource(for: path)
                }
                self.handleEvent()
            }
            source.setCancelHandler { close(fd) }
            source.resume()
            sources[path] = source
        }
    }
}
