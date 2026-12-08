import Foundation

struct ClipboardEntry: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let text: String
    let payload: ClipboardPayloadReference?
    var source: ClipboardSource?
    var copiedAt: Date
    var isFavorite: Bool

    init(id: UUID = UUID(), text: String, copiedAt: Date, payload: ClipboardPayloadReference? = nil,
         source: ClipboardSource? = nil, isFavorite: Bool = false) {
        self.id = id
        self.text = text
        self.payload = payload
        self.source = source
        self.copiedAt = copiedAt
        self.isFavorite = isFavorite
    }

    var webURL: URL? {
        Self.webURL(in: text)
    }

    var kind: ClipboardKind {
        if let payload { return payload.kind }
        if webURL != nil { return .link }
        return ClipboardPayload.color(fromHex: text) == nil ? .text : .color
    }

    var panelTitle: String {
        if payload?.kind == .file {
            let paths = text.split(separator: "\n")
            if let first = paths.first, first.hasPrefix("/") {
                let name = URL(fileURLWithPath: String(first)).lastPathComponent
                if !name.isEmpty { return paths.count == 1 ? name : "\(name) 等 \(paths.count) 项" }
            }
        }
        return text.prefix(240).split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
    }

    static func webURL(in text: String) -> URL? {
        let candidate = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !candidate.contains(where: \.isWhitespace),
              let url = URL(string: candidate),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty else { return nil }
        return url
    }
}

struct History: Equatable, Sendable {
    static let ordinaryLimit = 500
    static let ordinaryPayloadLimit = 512 * 1_024 * 1_024

    private(set) var entries: [ClipboardEntry]

    init(entries: [ClipboardEntry] = []) {
        self.entries = entries
        trim()
    }

    mutating func record(_ text: String, at date: Date = .now, payload: ClipboardPayloadReference? = nil,
                         source: ClipboardSource? = nil) {
        guard text.contains(where: { !$0.isWhitespace }) else { return }
        if let index = entries.firstIndex(where: { entry in
            if let payload { return entry.payload?.digest == payload.digest }
            return entry.payload == nil && entry.text.utf8.elementsEqual(text.utf8)
        }) {
            var entry = entries.remove(at: index)
            entry.copiedAt = date
            entry.source = source
            entries.insert(entry, at: 0)
        } else {
            entries.insert(ClipboardEntry(text: text, copiedAt: date, payload: payload, source: source), at: 0)
        }
        trim()
    }

    mutating func toggleFavorite(_ id: UUID) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].isFavorite.toggle()
        trim()
    }

    mutating func delete(_ id: UUID) {
        entries.removeAll { $0.id == id }
    }

    func ordinaryCount(before cutoff: Date) -> Int {
        entries.reduce(into: 0) { count, entry in
            if !entry.isFavorite && entry.copiedAt < cutoff { count += 1 }
        }
    }

    @discardableResult
    mutating func removeOrdinary(before cutoff: Date) -> Int {
        let previousCount = entries.count
        entries.removeAll { !$0.isFavorite && $0.copiedAt < cutoff }
        return previousCount - entries.count
    }

    func matching(_ search: String, favoritesOnly: Bool, kind: ClipboardKind? = nil,
                  isCancelled: () -> Bool = { false }) -> [ClipboardEntry] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        var matches: [ClipboardEntry] = []
        for entry in entries {
            if isCancelled() { return [] }
            guard !favoritesOnly || entry.isFavorite else { continue }
            guard query.isEmpty || entry.text.localizedStandardRange(of: query) != nil ||
                    entry.source?.name.localizedStandardRange(of: query) != nil else { continue }
            if let kind, entry.kind != kind { continue }
            matches.append(entry)
        }
        return matches
    }

    private mutating func trim() {
        var ordinaryCount = 0
        var ordinaryBytes = 0
        entries.removeAll { entry in
            guard !entry.isFavorite else { return false }
            let payloadBytes = min(max(entry.payload?.byteCount ?? 0, 0), ClipboardPayload.maxBytes)
            guard ordinaryCount < Self.ordinaryLimit, ordinaryBytes + payloadBytes <= Self.ordinaryPayloadLimit else {
                return true
            }
            ordinaryCount += 1
            ordinaryBytes += payloadBytes
            return false
        }
    }
}
