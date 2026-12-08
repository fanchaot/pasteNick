import XCTest
@testable import pasteNick

final class PanelNavigationTests: XCTestCase {
    @MainActor
    func testCopyWaitsForTheMatchingBackgroundSearch() async throws {
        let navigation = PanelNavigation()
        var history = History()
        history.record("可搜索的测试文本")
        history.record("Another fixture")
        navigation.updateSearch("测试")
        let query = navigation.query(revision: 1)
        XCTAssertNil(navigation.results(in: history, for: query))
        XCTAssertTrue(navigation.deferCopy(.copy, for: query))
        let entry = await navigation.search(history, for: query)
        XCTAssertEqual(entry?.text, "可搜索的测试文本")
        XCTAssertEqual(navigation.results(in: history, for: query)?.map(\.text), ["可搜索的测试文本"])

        navigation.updateSearch("Another")
        let update = navigation.query(revision: 1)
        XCTAssertTrue(navigation.deferCopy(.copy, for: update))
        navigation.updateSearch("不存在的内容")
        let discarded = await navigation.search(history, for: update)
        XCTAssertNil(discarded)
        XCTAssertNil(navigation.results(in: history, for: navigation.query(revision: 1)))
    }

    @MainActor
    func testSelectionAndNumberedCopyUseTheCurrentResults() {
        let navigation = PanelNavigation()
        let entries = (1...10).map { ClipboardEntry(text: "Fixture \($0)", copiedAt: .now) }

        XCTAssertEqual(navigation.handle(.copy, entries: entries), .copy(entries[0]))
        XCTAssertEqual(navigation.handle(.move(-1), entries: entries), .handled)
        XCTAssertEqual(navigation.selected(in: entries), entries[0])
        XCTAssertEqual(navigation.handle(.move(1), entries: entries), .handled)
        XCTAssertEqual(navigation.handle(.copy, entries: entries), .copy(entries[1]))
        XCTAssertEqual(navigation.handle(.numberedCopy(9), entries: entries), .copy(entries[9]))
        XCTAssertEqual(navigation.handle(.numberedCopy(9), entries: Array(entries.prefix(2))), .handled)
        XCTAssertEqual(navigation.handle(.copy, entries: entries, isRepeat: true), .handled)
    }

    @MainActor
    func testPreviewAndEscapeLeaveSearchTextEditable() {
        let navigation = PanelNavigation()
        let entries = [ClipboardEntry(text: "Hello world", copiedAt: .now)]
        navigation.updateSearch("Hello")
        XCTAssertEqual(navigation.handle(.preview, entries: entries), .passThrough)
        navigation.updateSearch("Hello world")
        XCTAssertEqual(navigation.handle(.move(1), entries: entries), .handled)
        XCTAssertEqual(navigation.handle(.preview, entries: entries), .handled)
        XCTAssertEqual(navigation.preview?.text, "Hello world")
        XCTAssertEqual(navigation.handle(.preview, entries: entries, isRepeat: true), .handled)
        XCTAssertNotNil(navigation.preview)
        XCTAssertEqual(navigation.handle(.escape, entries: entries), .handled)
        XCTAssertNil(navigation.preview)
        XCTAssertEqual(navigation.search, "Hello world")
        XCTAssertEqual(navigation.handle(.escape, entries: entries), .dismiss)
        XCTAssertEqual(navigation.search, "Hello world")
        XCTAssertEqual(navigation.handle(.reset, entries: entries), .handled)
        XCTAssertEqual(navigation.search, "")
    }

    @MainActor
    func testReopenRemembersStateUntilAnotherItemIsCaptured() {
        let navigation = PanelNavigation()
        let entry = ClipboardEntry(text: "Saved fixture", copiedAt: .now)
        navigation.opened(captureRevision: 2)
        navigation.selectList(favorites: true)
        navigation.updateSearch("fixture")
        _ = navigation.handle(.move(1), entries: [entry])
        navigation.topVisibleID = entry.id

        navigation.opened(captureRevision: 2)
        XCTAssertEqual(navigation.search, "fixture")
        XCTAssertEqual(navigation.selectedID, entry.id)
        XCTAssertEqual(navigation.topVisibleID, entry.id)

        navigation.opened(captureRevision: 3)
        XCTAssertTrue(navigation.favoritesOnly)
        XCTAssertTrue(navigation.search.isEmpty)
        XCTAssertNil(navigation.selectedID)
        XCTAssertNil(navigation.topVisibleID)
    }
}
