import Foundation
import SQLite3
import Darwin

struct HistoryStore: Sendable {
    let file: URL
    private var directory: URL { file.deletingLastPathComponent() }
    private var payloadDirectory: URL { directory.appendingPathComponent("Payloads", isDirectory: true) }
    private var legacyFile: URL { directory.appendingPathComponent("history.json") }
    private var backupDirectory: URL { directory.appendingPathComponent("MigrationBackup", isDirectory: true) }

    static func local() throws -> Self {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                  appropriateFor: nil, create: true)
        return Self(file: support.appendingPathComponent("pasteNick", isDirectory: true)
            .appendingPathComponent("history.sqlite"))
    }

    func load() throws -> History {
        try createPrivateDirectory(directory)
        // Create the SQLite file with private permissions before opening it.
        let descriptor = open(file.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        if descriptor >= 0 { close(descriptor) }
        else if errno != EEXIST { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let database = try SQLiteDatabase(file)
        if try schemaVersion(in: database) == 0 { try initialize(database) }
        guard try schemaVersion(in: database) == 1 else { throw CorruptHistory.unsupportedSchema }
        return History(entries: try readEntries(from: database))
    }

    func save(_ history: History, replacing previous: History? = nil) throws {
        let previous = try previous ?? load()
        let database = try SQLiteDatabase(file)
        guard try schemaVersion(in: database) == 1 else { throw CorruptHistory.unsupportedSchema }
        try database.transaction {
            try writeChanges(history, replacing: previous, in: database)
        }
    }

    private func schemaVersion(in database: SQLiteDatabase) throws -> Int {
        let statement = try database.statement("PRAGMA user_version")
        guard try statement.next() else { throw CorruptHistory.unsupportedSchema }
        return Int(statement.integer(0))
    }

    private func initialize(_ database: SQLiteDatabase) throws {
        try database.execute("PRAGMA journal_mode = WAL")
        try database.transaction {
            guard try schemaVersion(in: database) == 0 else { return }
            try database.execute("""
                CREATE TABLE history (
                    id TEXT NOT NULL PRIMARY KEY,
                    position INTEGER NOT NULL UNIQUE,
                    text TEXT NOT NULL,
                    copied_at REAL NOT NULL,
                    favorite INTEGER NOT NULL,
                    payload BLOB,
                    source BLOB
                )
                """)

            if let legacy = try readLegacyData() {
                let entries = try JSONDecoder().decode([ClipboardEntry].self, from: legacy)
                let history = History(entries: entries)
                try writeChanges(history, replacing: History(), in: database)
                guard try readEntries(from: database) == history.entries else {
                    throw CorruptHistory.migrationMismatch
                }
                try backUpLegacyHistory(legacy, entries: entries)
            }
            try database.execute("PRAGMA user_version = 1")
        }
    }

    private func readLegacyData() throws -> Data? {
        do {
            return try Data(contentsOf: legacyFile)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        }
    }

    private func backUpLegacyHistory(_ legacy: Data, entries: [ClipboardEntry]) throws {
        let manager = FileManager.default
        // A previous attempt may have completed the backup before its transaction committed.
        var destinationDirectory = backupDirectory
        if manager.fileExists(atPath: backupDirectory.path) {
            if try Data(contentsOf: backupDirectory.appendingPathComponent("history.json")) == legacy { return }
            destinationDirectory = directory.appendingPathComponent("MigrationBackup-\(UUID())", isDirectory: true)
        }
        let temporary = directory.appendingPathComponent(".migration-\(UUID())", isDirectory: true)
        try createPrivateDirectory(temporary)
        defer { try? manager.removeItem(at: temporary) }
        let backupIndex = temporary.appendingPathComponent("history.json")
        try legacy.write(to: backupIndex, options: .withoutOverwriting)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backupIndex.path)
        let backupPayloads = temporary.appendingPathComponent("Payloads", isDirectory: true)
        try createPrivateDirectory(backupPayloads)
        for digest in Set(entries.compactMap { $0.payload?.digest }) {
            guard let source = payloadURL(digest), manager.fileExists(atPath: source.path) else { continue }
            let destination = backupPayloads.appendingPathComponent(source.lastPathComponent)
            // Payload files are immutable and are unlinked when the live entry is deleted.
            do { try manager.linkItem(at: source, to: destination) }
            catch { try manager.copyItem(at: source, to: destination) }
        }
        try manager.moveItem(at: temporary, to: destinationDirectory)
    }

    private func readEntries(from database: SQLiteDatabase) throws -> [ClipboardEntry] {
        let statement = try database.statement("""
            SELECT id, text, copied_at, favorite, payload, source
            FROM history ORDER BY position DESC
            """)
        let decoder = JSONDecoder()
        var entries: [ClipboardEntry] = []
        while try statement.next() {
            guard let id = UUID(uuidString: statement.text(0)) else { throw CorruptHistory.invalidID }
            entries.append(ClipboardEntry(
                id: id, text: statement.text(1), copiedAt: Date(timeIntervalSinceReferenceDate: statement.double(2)),
                payload: try statement.data(4).map { try decoder.decode(ClipboardPayloadReference.self, from: $0) },
                source: try statement.data(5).map { try decoder.decode(ClipboardSource.self, from: $0) },
                isFavorite: statement.integer(3) != 0
            ))
        }
        return entries
    }

    private func writeChanges(_ history: History, replacing previous: History, in database: SQLiteDatabase) throws {
        let oldByID = Dictionary(uniqueKeysWithValues: previous.entries.enumerated().map { ($0.element.id, $0.offset) })
        let liveIDs = Set(history.entries.map(\.id))
        let removed = oldByID.keys.filter { !liveIDs.contains($0) }
        if !removed.isEmpty {
            let delete = try database.statement("DELETE FROM history WHERE id = ?")
            for id in removed {
                try delete.bind(id.uuidString, at: 1)
                try delete.run()
            }
        }

        // Keep the suffix that already has the right relative order. Only its changed rows
        // and the rows moved ahead of it need to be written.
        var suffixStart = history.entries.endIndex
        var oldBoundary = previous.entries.endIndex
        for index in history.entries.indices.reversed() {
            guard let oldIndex = oldByID[history.entries[index].id], oldIndex < oldBoundary else { break }
            suffixStart = index
            oldBoundary = oldIndex
        }
        let upsert = try database.statement("""
            INSERT INTO history (id, text, copied_at, favorite, payload, source, position)
            VALUES (?, ?, ?, ?, ?, ?, (SELECT COALESCE(MAX(position), 0) + 1 FROM history))
            ON CONFLICT(id) DO UPDATE SET text = excluded.text, copied_at = excluded.copied_at,
                favorite = excluded.favorite, payload = excluded.payload, source = excluded.source,
                position = CASE WHEN ? THEN excluded.position ELSE history.position END
            """)
        let encoder = JSONEncoder()
        for index in history.entries.indices.reversed() {
            let entry = history.entries[index]
            let promote = index < suffixStart
            if !promote, let oldIndex = oldByID[entry.id], entry == previous.entries[oldIndex] { continue }
            try upsert.bind(entry.id.uuidString, at: 1)
            try upsert.bind(entry.text, at: 2)
            try upsert.bind(entry.copiedAt.timeIntervalSinceReferenceDate, at: 3)
            try upsert.bind(entry.isFavorite, at: 4)
            try upsert.bind(entry.payload.map(encoder.encode), at: 5)
            try upsert.bind(entry.source.map(encoder.encode), at: 6)
            try upsert.bind(promote, at: 7)
            try upsert.run()
        }
    }

    private func createPrivateDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }

    func storePayload(_ payload: ClipboardPayload) throws -> ClipboardPayloadReference {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let data = try encoder.encode(payload)
        let digest = payload.digest
        let url = payloadDirectory.appendingPathComponent(digest).appendingPathExtension("pasteboard")
        let manager = FileManager.default
        if !manager.fileExists(atPath: url.path) {
            try manager.createDirectory(at: payloadDirectory, withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
            try data.write(to: url, options: .atomic)
            try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? data.count
        return ClipboardPayloadReference(digest: digest, kind: payload.kind, byteCount: size,
                                         hasThumbnail: payload.hasThumbnail)
    }

    func loadPayload(_ reference: ClipboardPayloadReference) throws -> ClipboardPayload {
        guard let url = payloadURL(reference.digest),
              let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size == reference.byteCount, size <= ClipboardPayload.maxBytes + 1024 * 1024 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let payload = try PropertyListDecoder().decode(ClipboardPayload.self, from: Data(contentsOf: url))
        guard payload.digest == reference.digest else { throw CocoaError(.fileReadCorruptFile) }
        return payload
    }

    func collectPayloads(keeping digests: Set<String>) {
        let manager = FileManager.default
        guard let files = try? manager.contentsOfDirectory(at: payloadDirectory, includingPropertiesForKeys: nil) else { return }
        for url in files where url.pathExtension == "pasteboard" {
            let digest = url.deletingPathExtension().lastPathComponent
            if !digests.contains(digest) { removePayload(digest) }
        }
    }

    func removePayload(_ digest: String) {
        if let url = payloadURL(digest) { try? FileManager.default.removeItem(at: url) }
    }

    private func payloadURL(_ digest: String) -> URL? {
        guard digest.utf8.count == 64,
              digest.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
        return payloadDirectory.appendingPathComponent(digest).appendingPathExtension("pasteboard")
    }
}

private enum CorruptHistory: Error {
    case unsupportedSchema, invalidID, migrationMismatch
}

private struct SQLiteHistoryError: Error {
    let code: Int32
    let message: String
}

private final class SQLiteDatabase {
    let handle: OpaquePointer

    init(_ file: URL) throws {
        var handle: OpaquePointer?
        let code = sqlite3_open_v2(file.path, &handle, SQLITE_OPEN_READWRITE, nil)
        guard code == SQLITE_OK, let handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? String(cString: sqlite3_errstr(code))
            sqlite3_close(handle)
            throw SQLiteHistoryError(code: code, message: message)
        }
        self.handle = handle
        sqlite3_busy_timeout(handle, 1500)
        try execute("PRAGMA secure_delete = ON")
    }

    deinit { sqlite3_close(handle) }

    func statement(_ sql: String) throws -> SQLiteStatement {
        try SQLiteStatement(sql, database: self)
    }

    func execute(_ sql: String) throws {
        try check(sqlite3_exec(handle, sql, nil, nil, nil))
    }

    func transaction(_ work: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try work()
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    func check(_ code: Int32) throws {
        guard code == SQLITE_OK else {
            throw SQLiteHistoryError(code: code, message: String(cString: sqlite3_errmsg(handle)))
        }
    }
}

private final class SQLiteStatement {
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    private let handle: OpaquePointer
    private let database: SQLiteDatabase

    init(_ sql: String, database: SQLiteDatabase) throws {
        var handle: OpaquePointer?
        try database.check(sqlite3_prepare_v2(database.handle, sql, -1, &handle, nil))
        guard let handle else { throw CorruptHistory.unsupportedSchema }
        self.handle = handle
        self.database = database
    }

    deinit { sqlite3_finalize(handle) }

    func bind(_ value: String, at index: Int32) throws {
        try value.utf8CString.withUnsafeBufferPointer { bytes in
            try database.check(sqlite3_bind_text64(handle, index, bytes.baseAddress, UInt64(bytes.count - 1),
                                                   Self.transient, UInt8(SQLITE_UTF8)))
        }
    }

    func bind(_ value: Data?, at index: Int32) throws {
        guard let value else {
            try database.check(sqlite3_bind_null(handle, index))
            return
        }
        try value.withUnsafeBytes {
            try database.check(sqlite3_bind_blob64(handle, index, $0.baseAddress, UInt64($0.count), Self.transient))
        }
    }

    func bind(_ value: Bool, at index: Int32) throws { try database.check(sqlite3_bind_int(handle, index, value ? 1 : 0)) }
    func bind(_ value: Double, at index: Int32) throws { try database.check(sqlite3_bind_double(handle, index, value)) }

    func next() throws -> Bool {
        let code = sqlite3_step(handle)
        if code == SQLITE_ROW { return true }
        if code == SQLITE_DONE { return false }
        try database.check(code)
        return false
    }

    func run() throws {
        _ = try next()
        try database.check(sqlite3_reset(handle))
        try database.check(sqlite3_clear_bindings(handle))
    }

    func text(_ column: Int32) -> String {
        let pointer = sqlite3_column_text(handle, column)
        let count = Int(sqlite3_column_bytes(handle, column))
        return String(decoding: UnsafeBufferPointer(start: pointer, count: count), as: UTF8.self)
    }

    func data(_ column: Int32) -> Data? {
        guard let bytes = sqlite3_column_blob(handle, column) else { return nil }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(handle, column)))
    }

    func integer(_ column: Int32) -> Int32 { sqlite3_column_int(handle, column) }
    func double(_ column: Int32) -> Double { sqlite3_column_double(handle, column) }
}
