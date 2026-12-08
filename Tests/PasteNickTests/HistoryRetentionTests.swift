import AppKit
import XCTest
@testable import pasteNick

final class HistoryRetentionTests: XCTestCase {
    @MainActor
    func testManualCleanupUsesStartOfDayAndPreservesFavorites() throws {
        try withTemporaryStore { store, pasteboard, defaults in
            let start = Calendar.autoupdatingCurrent.startOfDay(for: .now)
            let old = start.addingTimeInterval(-1)
            var history = History()
            history.record("Old ordinary entry", at: old)
            history.record("Old favorite", at: old)
            history.toggleFavorite(try XCTUnwrap(history.entries.first?.id))
            history.record("Entry at midnight", at: start)
            try store.save(history)

            let clipboard = Clipboard(pasteboard: pasteboard, defaults: defaults, store: store)
            XCTAssertEqual(clipboard.storageFileURL, store.file)
            XCTAssertEqual(clipboard.ordinaryCount(before: start.addingTimeInterval(60)), 1)
            XCTAssertEqual(clipboard.removeOrdinary(before: start.addingTimeInterval(60)), 1)
            XCTAssertEqual(clipboard.history.entries.map(\.text), ["Entry at midnight", "Old favorite"])
            XCTAssertEqual(try store.load(), clipboard.history)
        }
    }

    @MainActor
    func testAutomaticPolicyPersistsAndPrunesDuringStartup() throws {
        try withTemporaryStore { store, pasteboard, defaults in
            let now = Date.now
            let outdated = try XCTUnwrap(Calendar.autoupdatingCurrent.date(byAdding: .day, value: -9, to: now))
            var history = History()
            history.record("Old ordinary entry", at: outdated)
            history.record("Old favorite", at: outdated)
            history.toggleFavorite(try XCTUnwrap(history.entries.first?.id))
            history.record("Recent ordinary entry", at: now)
            try store.save(history)

            let clipboard = Clipboard(pasteboard: pasteboard, defaults: defaults, store: store)
            XCTAssertEqual(clipboard.retentionDays, 0)
            XCTAssertEqual(clipboard.history.entries.count, 3)
            XCTAssertEqual(clipboard.ordinaryCount(expiringAfter: 7), 1)
            clipboard.setRetentionDays(11)
            XCTAssertEqual(clipboard.retentionDays, 0)
            clipboard.setRetentionDays(7)
            XCTAssertEqual(clipboard.history.entries.map(\.text), ["Recent ordinary entry", "Old favorite"])

            var onDisk = try store.load()
            onDisk.record("Should be dropped at startup", at: outdated)
            try store.save(onDisk)
            let relaunched = Clipboard(pasteboard: pasteboard, defaults: defaults, store: store)
            XCTAssertEqual(relaunched.retentionDays, 7)
            XCTAssertEqual(relaunched.history.entries.map(\.text), ["Recent ordinary entry", "Old favorite"])
            XCTAssertEqual(try store.load(), relaunched.history)
        }
    }

    @MainActor
    func testCleanupKeepsHistoryWhenReplacementFails() throws {
        try withTemporaryStore { store, pasteboard, defaults in
            let start = Calendar.autoupdatingCurrent.startOfDay(for: .now)
            var history = History()
            history.record("Old ordinary entry", at: start.addingTimeInterval(-1))
            try store.save(history)
            let clipboard = Clipboard(pasteboard: pasteboard, defaults: defaults, store: store)

            let manager = FileManager.default
            let backup = store.file.deletingLastPathComponent().appendingPathComponent("held-history.sqlite")
            try manager.moveItem(at: store.file, to: backup)
            try manager.createDirectory(at: store.file, withIntermediateDirectories: false)
            XCTAssertEqual(clipboard.removeOrdinary(before: start), 0)
            XCTAssertEqual(clipboard.history, history)
            XCTAssertNotNil(clipboard.storageError)
            XCTAssertEqual(try HistoryStore(file: backup).load(), history)

            try manager.removeItem(at: store.file)
            try manager.moveItem(at: backup, to: store.file)
            XCTAssertEqual(clipboard.removeOrdinary(before: start), 1)
            XCTAssertEqual(try store.load(), History())
            XCTAssertNil(clipboard.storageError)
        }
    }

    @MainActor
    private func withTemporaryStore(_ body: (HistoryStore, NSPasteboard, UserDefaults) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("pasteNick-retention-\(UUID())", isDirectory: true)
        let store = HistoryStore(file: directory.appendingPathComponent("history.sqlite"))
        let pasteboard = NSPasteboard.withUniqueName()
        let suite = "pasteNick.retention-tests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            pasteboard.releaseGlobally()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        try body(store, pasteboard, defaults)
    }
}
