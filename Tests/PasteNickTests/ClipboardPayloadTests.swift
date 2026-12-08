import AppKit
import XCTest
@testable import pasteNick

final class ClipboardPayloadTests: XCTestCase {
    func testLargeOrdinaryPayloadsEvictOlderOnesAndKeepFavorites() throws {
        var history = History()
        for index in 0..<18 {
            let reference = ClipboardPayloadReference(digest: String(index), kind: .image,
                                                       byteCount: ClipboardPayload.maxBytes)
            history.record("Screenshot \(index)", payload: reference)
            if index == 0 { history.toggleFavorite(try XCTUnwrap(history.entries.first?.id)) }
        }
        history.record("Still room for ordinary text")
        XCTAssertEqual(history.entries.first?.text, "Still room for ordinary text")
        XCTAssertEqual(history.entries.last?.text, "Screenshot 0")
        XCTAssertEqual(history.entries.filter { !$0.isFavorite }.compactMap(\.payload).count, 16)
        XCTAssertFalse(history.entries.contains { $0.text == "Screenshot 1" })
    }

    @MainActor
    func testRichTextRestoresAllInteroperableRepresentations() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let text = "Bold example"
        let rtf = Data(#"{\rtf1\ansi \b Bold example\b0}"#.utf8)
        let html = Data("<b>Bold example</b>".utf8)
        let privateType = NSPasteboard.PasteboardType("com.example.private")
        let item = NSPasteboardItem()
        XCTAssertTrue(item.setString(text, forType: .string))
        XCTAssertTrue(item.setData(rtf, forType: .rtf))
        XCTAssertTrue(item.setData(html, forType: .html))
        XCTAssertTrue(item.setString("private representation", forType: privateType))
        XCTAssertTrue(board.writeObjects([item]))

        let payload = try XCTUnwrap(ClipboardPayload.capture(from: board))
        XCTAssertEqual(payload.kind, .richText)
        XCTAssertEqual(payload.summary, text)
        XCTAssertTrue(payload.write(to: board))
        XCTAssertEqual(board.string(forType: .string), text)
        XCTAssertEqual(board.data(forType: .rtf), rtf)
        XCTAssertEqual(board.data(forType: .html), html)
        XCTAssertNil(board.data(forType: privateType))
    }

    @MainActor
    func testFileGroupRestoresOrderedFileURLs() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let urls = [URL(fileURLWithPath: "/tmp/pasteNick first.txt"), URL(fileURLWithPath: "/tmp/pasteNick-second.pdf")]
        XCTAssertTrue(board.writeObjects(urls.map { $0 as NSURL }))

        let captured = try XCTUnwrap(ClipboardPayload.capture(from: board))
        XCTAssertEqual(captured.kind, .file)
        XCTAssertEqual(captured.fileURLs, urls)
        XCTAssertTrue(captured.write(to: board))
        XCTAssertEqual(board.pasteboardItems?.compactMap { $0.string(forType: .fileURL) }, urls.map(\.absoluteString))
    }

    @MainActor
    func testTiffAndFinderImageGetCrossApplicationBitmapRepresentations() throws {
        let board = NSPasteboard.withUniqueName()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: folder)
        }
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 2,
                                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        bitmap.setColor(NSColor(deviceRed: 0.9, green: 0.1, blue: 0.3, alpha: 1), atX: 0, y: 0)
        let tiff = try XCTUnwrap(bitmap.representation(using: .tiff, properties: [:]))
        board.declareTypes([.tiff], owner: nil)
        XCTAssertTrue(board.setData(tiff, forType: .tiff))
        let image = try XCTUnwrap(ClipboardPayload.capture(from: board))
        XCTAssertEqual(image.thumbnail(maxPixels: 2)?.width, 2)
        XCTAssertTrue(image.write(to: board))
        XCTAssertEqual(board.data(forType: .tiff), tiff)
        let png = try XCTUnwrap(board.data(forType: .png))
        XCTAssertEqual(NSBitmapImageRep(data: png)?.pixelsWide, 4)
        XCTAssertNotNil(NSImage(pasteboard: board))

        let url = folder.appendingPathComponent("Fixture image.png")
        try png.write(to: url)
        board.clearContents()
        XCTAssertTrue(board.writeObjects([url as NSURL]))
        let file = try XCTUnwrap(ClipboardPayload.capture(from: board))
        XCTAssertEqual(file.kind, .file)
        XCTAssertTrue(file.hasThumbnail)
        XCTAssertNotNil(file.thumbnail(maxPixels: 2))
        XCTAssertTrue(file.write(to: board))
        XCTAssertEqual(board.string(forType: .fileURL), url.absoluteString)
        XCTAssertNotNil(board.data(forType: .png))
        XCTAssertNotNil(board.data(forType: .tiff))
    }

    @MainActor
    func testImageHistorySurvivesRelaunchAndRemovesItsSidecarAfterDeletion() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = HistoryStore(file: directory.appendingPathComponent("history.sqlite"))
        let suite = "pasteNick.payload-fixture.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let board = NSPasteboard.withUniqueName()
        defer {
            board.releaseGlobally()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }

        let clipboard = Clipboard(pasteboard: board, defaults: defaults, store: store)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1, pixelsHigh: 1,
                                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        bitmap.setColor(NSColor(deviceRed: 1, green: 0, blue: 0, alpha: 1), atX: 0, y: 0)
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        board.declareTypes([.png, ClipboardSource.sourceType], owner: nil)
        XCTAssertTrue(board.setData(png, forType: .png))
        XCTAssertTrue(board.setString("com.apple.Preview", forType: ClipboardSource.sourceType))
        clipboard.poll()
        let entry = try XCTUnwrap(clipboard.history.entries.first)
        XCTAssertEqual(entry.source?.bundleIdentifier, "com.apple.Preview")
        XCTAssertEqual(entry.kind, .image)
        let reference = try XCTUnwrap(entry.payload)
        XCTAssertNotNil(try store.loadPayload(reference).previewImage())

        clipboard.saveIfNeeded()
        let relaunched = Clipboard(pasteboard: board, defaults: defaults, store: store)
        XCTAssertEqual(relaunched.history.entries, [entry])
        XCTAssertTrue(relaunched.copy(entry))
        XCTAssertEqual(board.data(forType: .png), png)
        relaunched.poll()
        XCTAssertEqual(relaunched.history.entries.map(\.id), [entry.id])
        XCTAssertEqual(relaunched.history.entries.first?.source, entry.source)
        relaunched.delete(entry.id)
        relaunched.saveIfNeeded()
        XCTAssertThrowsError(try store.loadPayload(reference))
    }

    func testHexColorAndLegacyTextEntryStillLoad() throws {
        let id = UUID()
        let data = Data(##"[{"id":"\##(id.uuidString)","text":"#ABCD","copiedAt":10,"isFavorite":true}]"##.utf8)
        let entry = try XCTUnwrap(JSONDecoder().decode([ClipboardEntry].self, from: data).first)
        XCTAssertEqual(entry.kind, .color)
        XCTAssertNil(entry.payload)
        XCTAssertNil(entry.source)
        XCTAssertEqual(entry.text, "#ABCD")
        XCTAssertTrue(entry.isFavorite)
        XCTAssertEqual(try XCTUnwrap(ClipboardPayload.color(fromHex: entry.text)).alphaComponent, 221.0 / 255, accuracy: 0.0001)
    }

    @MainActor
    func testNativeColorAndPDFRepresentationsSurviveRecall() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.declareTypes([.color], owner: nil)
        NSColor(srgbRed: 0.2, green: 0.4, blue: 0.6, alpha: 1).write(to: board)
        let color = try XCTUnwrap(ClipboardPayload.capture(from: board))
        XCTAssertEqual(color.kind, .color)
        XCTAssertEqual(color.summary, "#336699")
        XCTAssertTrue(color.write(to: board))
        XCTAssertNotNil(NSColor(from: board))

        let data = try XCTUnwrap(CFDataCreateMutable(nil, 0))
        let consumer = try XCTUnwrap(CGDataConsumer(data: data))
        var bounds = CGRect(x: 0, y: 0, width: 40, height: 30)
        let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &bounds, nil))
        context.beginPDFPage(nil)
        context.fill(bounds)
        context.endPDFPage()
        context.closePDF()
        let pdf = data as Data
        board.declareTypes([.pdf], owner: nil)
        XCTAssertTrue(board.setData(pdf, forType: .pdf))
        let document = try XCTUnwrap(ClipboardPayload.capture(from: board))
        XCTAssertEqual(document.kind, .pdf)
        XCTAssertNotNil(document.previewImage())
        XCTAssertTrue(document.write(to: board))
        XCTAssertEqual(board.data(forType: .pdf), pdf)
    }

    @MainActor
    func testPrivateMarkerInSecondItemSkipsTheWholeSnapshot() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let first = NSPasteboardItem()
        XCTAssertTrue(first.setString("first item", forType: .string))
        let second = NSPasteboardItem()
        XCTAssertTrue(second.setString("private fixture", forType: .string))
        XCTAssertTrue(second.setString("", forType: .init("org.nspasteboard.ConcealedType")))
        XCTAssertTrue(board.writeObjects([first, second]))
        XCTAssertNil(ClipboardPayload.capture(from: board))
    }
}
