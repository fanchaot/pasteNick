import AppKit
import Carbon

enum PanelKey: Equatable {
    case move(Int), copy, numberedCopy(Int), preview, escape, search, reset, settings, list(favorites: Bool)

    init?(event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let key = Int(event.keyCode)
        switch modifiers {
        case []:
            switch key {
            case kVK_UpArrow: self = .move(-1)
            case kVK_DownArrow: self = .move(1)
            case kVK_Return, kVK_ANSI_KeypadEnter: self = .copy
            case kVK_Space: self = .preview
            case kVK_Escape: self = .escape
            default: return nil
            }
        case .control:
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "p": self = .move(-1)
            case "n": self = .move(1)
            default: return nil
            }
        case .command:
            guard let character = event.charactersIgnoringModifiers?.lowercased() else { return nil }
            if character == "f" { self = .search }
            else if character == "r" { self = .reset }
            else if character == "," { self = .settings }
            else if character.count == 1, let number = Int(character), (0...9).contains(number) {
                self = .numberedCopy(number == 0 ? 9 : number - 1)
            } else { return nil }
        case [.command, .shift]:
            switch key {
            case kVK_ANSI_LeftBracket: self = .list(favorites: false)
            case kVK_ANSI_RightBracket: self = .list(favorites: true)
            default: return nil
            }
        default: return nil
        }
    }
}

@MainActor
final class PanelNavigation: ObservableObject {
    enum Action: Equatable {
        case passThrough, handled, copy(ClipboardEntry), dismiss, settings
    }

    @Published private(set) var search = ""
    @Published private(set) var favoritesOnly = false
    @Published private(set) var selectedID: UUID?
    @Published private(set) var preview: ClipboardEntry?
    @Published private(set) var focusRequest = 0
    @Published private(set) var scrollRequest = 0
    @Published private var searchResult: HistorySearchResult?
    @Published var topVisibleID: UUID?

    private var lastCaptureAtOpening: Int?
    private var pendingCopy: (query: HistoryQuery, key: PanelKey)?

    func opened(captureRevision: Int) {
        if lastCaptureAtOpening != captureRevision { resetSearch() }
        lastCaptureAtOpening = captureRevision
    }

    func closed() {
        pendingCopy = nil
        closePreview()
    }

    func selected(in entries: [ClipboardEntry]) -> ClipboardEntry? {
        entries.first { $0.id == selectedID } ?? entries.first
    }

    func query(revision: Int) -> HistoryQuery {
        HistoryQuery(revision: revision, text: search, favoritesOnly: favoritesOnly)
    }

    func results(in history: History, for query: HistoryQuery) -> [ClipboardEntry]? {
        if let immediate = query.immediateResults(in: history) { return immediate }
        guard searchResult?.query == query else { return nil }
        return searchResult?.entries
    }

    func search(_ history: History, for query: HistoryQuery) async -> ClipboardEntry? {
        guard !Task.isCancelled else { return nil }
        if query.isUnfilteredByText {
            searchResult = nil
            return nil
        }
        guard searchResult?.query != query, let result = await query.search(history), !Task.isCancelled,
              query.text == search, query.favoritesOnly == favoritesOnly else { return nil }
        searchResult = result
        if let pendingCopy, pendingCopy.query == query {
            self.pendingCopy = nil
            if case let .copy(entry) = handle(pendingCopy.key, entries: result.entries) { return entry }
        }
        return nil
    }

    func deferCopy(_ key: PanelKey, for query: HistoryQuery) -> Bool {
        switch key {
        case .copy, .numberedCopy:
            pendingCopy = (query, key)
            return true
        default:
            return false
        }
    }

    func updateSearch(_ query: String) {
        guard search != query else { return }
        search = query
        resetSelection()
    }

    func selectList(favorites: Bool) {
        guard favorites != favoritesOnly else { return }
        favoritesOnly = favorites
        resetSelection()
        focusSearch()
    }

    func showPreview(_ entry: ClipboardEntry) {
        selectedID = entry.id
        preview = entry
    }

    func closePreview() {
        preview = nil
    }

    func focusSearch() {
        beginTyping()
        focusRequest += 1
    }

    func beginTyping() {
        if !search.isEmpty { selectedID = nil }
    }

    func handle(_ key: PanelKey, entries: [ClipboardEntry], isRepeat: Bool = false) -> Action {
        if isRepeat {
            switch key {
            case .move, .preview: break
            default: return .handled
            }
        }

        switch key {
        case let .move(offset):
            guard !entries.isEmpty else { return .passThrough }
            let current = entries.firstIndex { $0.id == selectedID } ?? 0
            let index = min(max(current + offset, 0), entries.count - 1)
            selectedID = entries[index].id
            if preview != nil { preview = entries[index] }
            scrollRequest += 1
        case .copy:
            return (preview ?? selected(in: entries)).map(Action.copy) ?? .handled
        case let .numberedCopy(index):
            return entries.indices.contains(index) ? .copy(entries[index]) : .handled
        case .preview:
            let entry = selected(in: entries)
            guard preview != nil || (entry != nil && (search.isEmpty || selectedID != nil)) else {
                return .passThrough
            }
            if isRepeat { return .handled }
            if preview != nil {
                closePreview()
            } else if let entry {
                showPreview(entry)
            }
        case .escape:
            if preview != nil {
                closePreview()
            } else {
                return .dismiss
            }
        case .search:
            closePreview()
            focusSearch()
        case .reset:
            resetSearch()
            focusSearch()
        case .settings:
            return .settings
        case let .list(favorites):
            selectList(favorites: favorites)
        }
        return .handled
    }

    private func resetSearch() {
        search = ""
        resetSelection()
    }

    private func resetSelection() {
        pendingCopy = nil
        selectedID = nil
        preview = nil
        topVisibleID = nil
        scrollRequest += 1
    }
}
