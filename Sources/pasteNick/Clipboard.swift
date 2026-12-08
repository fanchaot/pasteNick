import AppKit
import Combine

@MainActor
final class Clipboard: NSObject, ObservableObject {
    static let retentionDayOptions = [0, 7, 30, 90]
    private static let retentionKey = "historyRetentionDays"

    @Published private(set) var history = History()
    @Published private(set) var isPaused: Bool
    @Published private(set) var accessDenied = false
    @Published private(set) var storageError: String?
    @Published private(set) var writeFailed = false
    @Published private(set) var retentionDays: Int
    private(set) var captureRevision = 0
    private(set) var historyRevision = 0
    private(set) var storageFileURL: URL?

    private let pasteboard: NSPasteboard
    private let defaults: UserDefaults
    private let thumbnails = ClipboardThumbnails()
    private var store: HistoryStore?
    private var writer: HistoryWriter?
    private var timer: Timer?
    private var retentionTimer: Timer?
    private var lastChange: Int
    private var needsSave = false
    private var saveGeneration = 0
    private var knownPayloads: Set<String> = []

    init(pasteboard: NSPasteboard = .general, defaults: UserDefaults = .standard,
         store suppliedStore: HistoryStore? = nil) {
        self.pasteboard = pasteboard
        self.defaults = defaults
        self.lastChange = pasteboard.changeCount
        self.isPaused = defaults.bool(forKey: "recordingPaused")
        let savedRetention = defaults.integer(forKey: Self.retentionKey)
        self.retentionDays = Self.retentionDayOptions.contains(savedRetention) ? savedRetention : 0
        super.init()

        do {
            let store = try suppliedStore ?? HistoryStore.local()
            storageFileURL = store.file
            history = try store.load()
            self.store = store
            writer = HistoryWriter(store: store, persisted: history)
            knownPayloads = payloadIDs(in: history)
            store.collectPayloads(keeping: knownPayloads)
        } catch {
            storageError = "本地历史读取失败。本次运行中的新记录仅保存在内存。"
        }
        refreshAccess()
        pruneExpiredHistory()
    }

    func start() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 0.2, target: self, selector: #selector(poll), userInfo: nil, repeats: true)
        timer.tolerance = 0.03
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        scheduleRetention()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        retentionTimer?.invalidate()
        retentionTimer = nil
        saveIfNeeded()
    }

    func togglePaused() {
        lastChange = pasteboard.changeCount
        isPaused.toggle()
        defaults.set(isPaused, forKey: "recordingPaused")
    }

    func copy(_ entry: ClipboardEntry, asPlainText: Bool = false) -> Bool {
        let copied: Bool
        if let reference = entry.payload {
            guard let payload = payload(for: reference) else {
                writeFailed = true
                return false
            }
            if asPlainText {
                let text = payload.summary
                guard text != entry.kind.title else {
                    writeFailed = true
                    return false
                }
                copied = writePlainText(text)
            } else {
                copied = payload.write(to: pasteboard)
            }
        } else {
            copied = writePlainText(entry.text)
        }
        lastChange = pasteboard.changeCount
        writeFailed = !copied
        if copied && !isPaused {
            history.record(entry.text, payload: entry.payload, source: entry.source)
            persist()
        }
        return copied
    }

    private func writePlainText(_ text: String) -> Bool {
        pasteboard.prepareForNewContents(with: .currentHostOnly)
        return pasteboard.setString(text, forType: .string)
    }

    func payload(for reference: ClipboardPayloadReference) -> ClipboardPayload? {
        try? store?.loadPayload(reference)
    }

    func thumbnail(for entry: ClipboardEntry) async -> CGImage? {
        guard let reference = entry.payload, reference.hasThumbnail != false, let store else { return nil }
        return await thumbnails.image(reference, in: store)
    }

    func toggleFavorite(_ id: UUID) {
        guard history.entries.contains(where: { $0.id == id }) else { return }
        history.toggleFavorite(id)
        persist()
    }

    func delete(_ id: UUID) {
        guard history.entries.contains(where: { $0.id == id }) else { return }
        history.delete(id)
        persist()
    }

    func setRetentionDays(_ days: Int) {
        guard Self.retentionDayOptions.contains(days), retentionDays != days else { return }
        retentionDays = days
        defaults.set(days, forKey: Self.retentionKey)
        pruneExpiredHistory()
        scheduleRetention()
    }

    func ordinaryCount(before day: Date) -> Int {
        history.ordinaryCount(before: Calendar.autoupdatingCurrent.startOfDay(for: day))
    }

    func ordinaryCount(expiringAfter days: Int) -> Int {
        guard let cutoff = retentionCutoff(days: days) else { return 0 }
        return history.ordinaryCount(before: cutoff)
    }

    @discardableResult
    func removeOrdinary(before day: Date) -> Int {
        pruneOrdinary(before: Calendar.autoupdatingCurrent.startOfDay(for: day))
    }

    private func scheduleRetention() {
        retentionTimer?.invalidate()
        retentionTimer = nil
        guard timer != nil, retentionDays > 0 else { return }

        let timer = Timer(timeInterval: 3600, target: self, selector: #selector(pruneExpiredHistory),
                          userInfo: nil, repeats: true)
        timer.tolerance = 60
        RunLoop.main.add(timer, forMode: .common)
        retentionTimer = timer
    }

    private func retentionCutoff(days: Int) -> Date? {
        guard days > 0, Self.retentionDayOptions.contains(days) else { return nil }
        return Calendar.autoupdatingCurrent.date(byAdding: .day, value: -days, to: .now)
    }

    @objc private func pruneExpiredHistory() {
        guard let cutoff = retentionCutoff(days: retentionDays) else { return }
        pruneOrdinary(before: cutoff)
    }

    @discardableResult
    private func pruneOrdinary(before cutoff: Date) -> Int {
        var updated = history
        let removedCount = updated.removeOrdinary(before: cutoff)
        guard removedCount > 0, saveSynchronously(updated) else { return 0 }
        historyRevision += 1
        history = updated
        return removedCount
    }

    private func refreshAccess() {
        if #available(macOS 15.4, *) {
            let denied = pasteboard.accessBehavior == .alwaysDeny
            if denied != accessDenied { accessDenied = denied }
        }
    }

    @objc func poll() {
        refreshAccess()
        let change = pasteboard.changeCount
        guard change != lastChange else { return }
        lastChange = change
        guard !isPaused, !accessDenied else { return }
        let frontmost = pasteboard.name == .general ? NSWorkspace.shared.frontmostApplication : nil
        guard let content = ClipboardPayload.capture(from: pasteboard) else { return }
        let source = ClipboardSource.capture(from: pasteboard, fallback: inferredSource(ifStillFrontmost: frontmost))
        guard pasteboard.changeCount == change else { return }
        if content.isSinglePlainString && (content.items.first?.first?.data.count ?? 0) <= ClipboardPayload.inlineTextLimit {
            history.record(content.plainText, source: source)
        } else {
            guard let store else { return }
            do {
                let payload = try store.storePayload(content)
                knownPayloads.insert(payload.digest)
                history.record(content.indexedSummary, payload: payload, source: source)
            } catch {
                storageError = "这条内容无法保存。请检查可用空间和目录权限。"
                return
            }
        }
        captureRevision += 1
        persist()
    }

    private func inferredSource(ifStillFrontmost application: NSRunningApplication?) -> ClipboardSource? {
        guard let application,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == application.processIdentifier else { return nil }
        return ClipboardSource.infer(from: application)
    }

    private func persist() {
        historyRevision += 1
        needsSave = true
        guard let writer else { return }
        saveGeneration += 1
        let generation = saveGeneration
        let snapshot = history
        writer.enqueue(snapshot) { [weak self] succeeded in
            Task { @MainActor in
                guard let self, generation == self.saveGeneration else { return }
                self.finishSave(snapshot, succeeded: succeeded)
            }
        }
    }

    func saveIfNeeded() {
        if needsSave { saveSynchronously(history) }
    }

    @discardableResult
    private func saveSynchronously(_ snapshot: History) -> Bool {
        guard let writer else { return false }
        saveGeneration += 1
        let succeeded = writer.flush(snapshot)
        finishSave(snapshot, succeeded: succeeded)
        return succeeded
    }

    private func finishSave(_ snapshot: History, succeeded: Bool) {
        guard succeeded else {
            storageError = "本地历史写入失败。请检查可用空间和目录权限。"
            return
        }
        // Cleanup only after the latest snapshot commits. Queued writes may still refer to files
        // removed from a previous snapshot, and new captures can reuse the same digest.
        let currentPayloads = payloadIDs(in: snapshot)
        for digest in knownPayloads.subtracting(currentPayloads) { store?.removePayload(digest) }
        knownPayloads = currentPayloads
        needsSave = false
        storageError = nil
    }

    private func payloadIDs(in history: History) -> Set<String> {
        Set(history.entries.compactMap { $0.payload?.digest })
    }
}

final class HistoryWriter: @unchecked Sendable {
    private let store: HistoryStore
    private let queue = DispatchQueue(label: "pasteNick.history-write", qos: .utility)
    // Accessed exclusively on queue.
    private var persisted: History

    init(store: HistoryStore, persisted: History) {
        self.store = store
        self.persisted = persisted
    }

    func enqueue(_ history: History, completion: @escaping @Sendable (Bool) -> Void) {
        queue.async { completion(self.write(history)) }
    }

    func flush(_ history: History) -> Bool {
        queue.sync { write(history) }
    }

    private func write(_ history: History) -> Bool {
        guard history != persisted else { return true }
        do {
            try store.save(history, replacing: persisted)
            persisted = history
            return true
        } catch {
            return false
        }
    }
}
