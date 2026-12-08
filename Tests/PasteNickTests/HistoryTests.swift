import AppKit
import XCTest
@testable import pasteNick

final class HistoryTests: XCTestCase {
    func testPanelShowsFileNamesWhileHistoryRetainsFullPaths() {
        let payload = ClipboardPayloadReference(digest: "fixture", kind: .file, byteCount: 20)
        let path = "/Fixtures/Reports/Quarterly summary.pdf"
        let single = ClipboardEntry(text: path, copiedAt: .now, payload: payload)
        let paths = path + "\n/Fixtures/Reports/Appendix.pdf"
        let group = ClipboardEntry(text: paths, copiedAt: .now, payload: payload)

        XCTAssertEqual(single.panelTitle, "Quarterly summary.pdf")
        XCTAssertEqual(group.panelTitle, "Quarterly summary.pdf 等 2 项")
        XCTAssertEqual(group.text, paths)
        XCTAssertEqual(ClipboardEntry(text: path, copiedAt: .now).panelTitle, path)
    }

    func testDeduplicationKeepsFavoriteAndPreservesOriginalText() throws {
        var history = History()
        let text = "  Café\n第二行  "
        history.record(text)
        let original = try XCTUnwrap(history.entries.first)
        history.toggleFavorite(original.id)
        history.record("something else")
        let date = Date(timeIntervalSince1970: 100)
        history.record(text, at: date)

        XCTAssertEqual(history.entries.map(\.text), [text, "something else"])
        XCTAssertEqual(history.entries.first?.id, original.id)
        XCTAssertEqual(history.entries.first?.copiedAt, date)
        XCTAssertEqual(history.matching("CAFE", favoritesOnly: true).map(\.id), [original.id])
        XCTAssertEqual(history.matching("第二行", favoritesOnly: false).map(\.id), [original.id])
        XCTAssertTrue(history.matching("something", favoritesOnly: true).isEmpty)

        history.delete(original.id)
        XCTAssertEqual(history.entries.map(\.text), ["something else"])
    }

    func testOrdinaryLimitAndEvictionKeepOlderFavorites() throws {
        var history = History()
        history.record("favorite")
        let id = try XCTUnwrap(history.entries.first?.id)
        history.toggleFavorite(id)

        for index in 0...500 { history.record("entry \(index)") }

        XCTAssertEqual(history.entries.count, 501)
        XCTAssertEqual(history.entries.first?.text, "entry 500")
        XCTAssertEqual(history.entries.last?.id, id)
        XCTAssertFalse(history.entries.contains { $0.text == "entry 0" })

        history.toggleFavorite(id)
        XCTAssertEqual(history.entries.count, 500)
        XCTAssertFalse(history.entries.contains { $0.id == id })
    }

    func testStoreRoundTripAndMissingFile() throws {
        let store = makeTemporaryStore()
        defer { try? FileManager.default.removeItem(at: store.file.deletingLastPathComponent()) }
        XCTAssertEqual(try store.load(), History())

        var history = History()
        history.record("https://example.com/pastenick?q=swift")
        history.record("  multi\nline 🧪  ")
        history.toggleFavorite(try XCTUnwrap(history.entries.last?.id))

        try store.save(history)
        XCTAssertEqual(try store.load(), history)
    }

    func testSQLiteImportsLegacyHistoryOnceAndKeepsItsPayloadBackup() throws {
        let store = makeTemporaryStore()
        let directory = store.file.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: directory) }
        let payload = ClipboardPayload(items: [[.init(.rtf, data: Data("{\\rtf1 fixture}".utf8))]])
        let reference = try store.storePayload(payload)
        let time = Date(timeIntervalSinceReferenceDate: 123)
        let source = ClipboardSource(bundleIdentifier: "com.apple.TextEdit", name: "TextEdit", attribution: .inferred)
        let first = ClipboardEntry(text: "Café\0 sample", copiedAt: time, source: source, isFavorite: true)
        let second = ClipboardEntry(text: "Rich fixture", copiedAt: time, payload: reference)
        let legacy = directory.appendingPathComponent("history.json")
        let legacyData = try JSONEncoder().encode([first, second])
        try legacyData.write(to: legacy)

        let imported = try store.load()
        XCTAssertEqual(imported.entries, [first, second])
        XCTAssertEqual(try store.loadPayload(reference), payload)

        var updated = imported
        updated.record(second.text, at: time, payload: second.payload, source: source)
        try store.save(updated, replacing: imported)
        XCTAssertEqual(try store.load().entries.map(\.id), [second.id, first.id])
        let reordered = updated
        updated.delete(second.id)
        try store.save(updated, replacing: reordered)
        store.removePayload(reference.digest)
        XCTAssertEqual(try store.load().entries, [first])

        let backup = directory.appendingPathComponent("MigrationBackup", isDirectory: true)
        XCTAssertEqual(try Data(contentsOf: backup.appendingPathComponent("history.json")), legacyData)
        let backupStore = HistoryStore(file: backup.appendingPathComponent("unused.sqlite"))
        XCTAssertEqual(try backupStore.loadPayload(reference), payload)
    }

    func testSQLiteRetriesFailedLegacyMigrationWithoutTreatingItAsEmpty() throws {
        let store = makeTemporaryStore()
        let directory = store.file.deletingLastPathComponent()
        let legacy = directory.appendingPathComponent("history.json")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let invalid = Data("invalid fixture".utf8)
        try invalid.write(to: legacy)
        XCTAssertThrowsError(try store.load())
        XCTAssertEqual(try Data(contentsOf: legacy), invalid)

        let entry = ClipboardEntry(text: "Recovered fixture", copiedAt: .now)
        try JSONEncoder().encode([entry]).write(to: legacy, options: .atomic)
        XCTAssertEqual(try store.load().entries, [entry])
    }

    @MainActor
    func testNewClipboardEntryCommitsInTheBackgroundWithoutFlushing() async throws {
        let store = makeTemporaryStore()
        let pasteboard = NSPasteboard.withUniqueName()
        let suite = "pasteNick.background-write-tests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            pasteboard.releaseGlobally()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: store.file.deletingLastPathComponent())
        }
        let clipboard = Clipboard(pasteboard: pasteboard, defaults: defaults, store: store)
        put("background fixture", on: pasteboard)
        clipboard.poll()
        XCTAssertEqual(clipboard.history.entries.first?.text, "background fixture")

        let deadline = ContinuousClock.now + .seconds(3)
        var saved = try store.load()
        while saved != clipboard.history, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
            saved = try store.load()
        }
        XCTAssertEqual(saved, clipboard.history)
    }

    @MainActor
    func testPasteboardStartupPauseResumeAndExactRecall() throws {
        let store = makeTemporaryStore()
        let pasteboard = NSPasteboard.withUniqueName()
        let suite = "pasteNick.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            pasteboard.releaseGlobally()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: store.file.deletingLastPathComponent())
        }

        put("existed before launch", on: pasteboard)
        let clipboard = Clipboard(pasteboard: pasteboard, defaults: defaults, store: store)
        clipboard.poll()
        XCTAssertTrue(clipboard.history.entries.isEmpty)

        let original = "  pasteNick\n🧪  "
        pasteboard.declareTypes([.string, ClipboardSource.sourceType], owner: nil)
        XCTAssertTrue(pasteboard.setString(original, forType: .string))
        XCTAssertTrue(pasteboard.setString("com.apple.TextEdit", forType: ClipboardSource.sourceType))
        clipboard.poll()
        let entry = try XCTUnwrap(clipboard.history.entries.first)
        XCTAssertEqual(entry.text, original)
        let source = try XCTUnwrap(entry.source)
        XCTAssertEqual(source.bundleIdentifier, "com.apple.TextEdit")
        XCTAssertEqual(source.attribution, .declared)
        XCTAssertEqual(clipboard.history.matching(source.name, favoritesOnly: false), [entry])

        clipboard.togglePaused()
        put("discarded during pause", on: pasteboard)
        clipboard.poll()
        XCTAssertEqual(clipboard.history.entries, [entry])
        put("also discarded even before the next poll", on: pasteboard)
        clipboard.togglePaused()
        clipboard.poll()
        XCTAssertEqual(clipboard.history.entries, [entry])

        put("resumed", on: pasteboard)
        clipboard.poll()
        XCTAssertTrue(clipboard.copy(entry))
        XCTAssertEqual(pasteboard.string(forType: .string), original)
        clipboard.poll()
        XCTAssertEqual(clipboard.history.entries.map(\.text), [original, "resumed"])
        XCTAssertEqual(clipboard.history.entries.first?.source, source)
        XCTAssertNil(clipboard.history.entries.last?.source)

        clipboard.saveIfNeeded()
        let relaunched = Clipboard(pasteboard: pasteboard, defaults: defaults, store: store)
        XCTAssertEqual(relaunched.history, clipboard.history)

        relaunched.toggleFavorite(entry.id)
        pasteboard.declareTypes([.string, ClipboardSource.sourceType], owner: nil)
        XCTAssertTrue(pasteboard.setString(original, forType: .string))
        XCTAssertTrue(pasteboard.setString("com.apple.finder", forType: ClipboardSource.sourceType))
        relaunched.poll()
        XCTAssertEqual(relaunched.history.entries.count, 2)
        XCTAssertEqual(relaunched.history.entries.first?.id, entry.id)
        XCTAssertEqual(relaunched.history.entries.first?.isFavorite, true)
        XCTAssertEqual(relaunched.history.entries.first?.source?.bundleIdentifier, "com.apple.finder")
        relaunched.saveIfNeeded()
        XCTAssertEqual(try store.load(), relaunched.history)
    }

    @MainActor
    func testSourceFallbackOnlyAppliesToUnmarkedLocalCopies() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let fallback = ClipboardSource(bundleIdentifier: "com.apple.finder", name: "Finder", attribution: .inferred)

        put("fixture", on: pasteboard)
        XCTAssertEqual(ClipboardSource.capture(from: pasteboard, fallback: fallback), fallback)

        for invalidIdentifier in ["", "invalid/identifier"] {
            pasteboard.declareTypes([.string, ClipboardSource.sourceType], owner: nil)
            XCTAssertTrue(pasteboard.setString("fixture", forType: .string))
            XCTAssertTrue(pasteboard.setString(invalidIdentifier, forType: ClipboardSource.sourceType))
            XCTAssertNil(ClipboardSource.capture(from: pasteboard, fallback: fallback))
        }

        pasteboard.declareTypes([.string, ClipboardSource.remoteType], owner: nil)
        XCTAssertTrue(pasteboard.setString("fixture", forType: .string))
        XCTAssertTrue(pasteboard.setData(Data(), forType: ClipboardSource.remoteType))
        XCTAssertNil(ClipboardSource.capture(from: pasteboard, fallback: fallback))
    }

    @MainActor
    func testTypedWebLinksAndIgnoredPrivateTypes() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.declareTypes([.URL], owner: nil)
        let link = "https://example.com/pastenick?q=one%20two"
        XCTAssertTrue(pasteboard.setString(link, forType: .URL))
        XCTAssertEqual(ClipboardPayload.capture(from: pasteboard)?.summary, link)

        for type in [NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"), .init("org.nspasteboard.TransientType")] {
            pasteboard.declareTypes([.string, type], owner: nil)
            XCTAssertTrue(pasteboard.setString("placeholder", forType: .string))
            XCTAssertTrue(pasteboard.setString("file:///example", forType: type))
            XCTAssertNil(ClipboardPayload.capture(from: pasteboard))
        }
    }

    private func makeTemporaryStore() -> HistoryStore {
        HistoryStore(file: FileManager.default.temporaryDirectory
            .appendingPathComponent("pasteNick-tests-\(UUID())", isDirectory: true)
            .appendingPathComponent("history.sqlite"))
    }

    private func put(_ text: String, on pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.setString(text, forType: .string))
    }
}
