import Foundation

struct HistoryQuery: Equatable, Sendable {
    let revision: Int
    let text: String
    let favoritesOnly: Bool
    var kind: ClipboardKind? = nil

    var isUnfilteredByText: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func immediateResults(in history: History) -> [ClipboardEntry]? {
        guard isUnfilteredByText, kind == nil else { return nil }
        return favoritesOnly ? history.entries.filter(\.isFavorite) : history.entries
    }

    func search(_ history: History) async -> HistorySearchResult? {
        let task = Task.detached(priority: .userInitiated) {
            history.matching(text, favoritesOnly: favoritesOnly, kind: kind, isCancelled: { Task.isCancelled })
        }
        let entries = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        return Task.isCancelled ? nil : HistorySearchResult(query: self, entries: entries)
    }
}

struct HistorySearchResult: Sendable {
    let query: HistoryQuery
    let entries: [ClipboardEntry]
}
