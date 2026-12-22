import AppKit
import PDFKit
import SwiftUI
import XCTest
@testable import PDFEditor

/// 열려 있는 문서 사이에서 페이지 복사와 이동
@MainActor
final class PageTransferTests: XCTestCase {
    private let documents = OpenDocuments()
    private var urls: [URL] = []

    override func tearDown() async throws {
        documents.models.forEach { $0.clearRecoveryAfterDiscard() }
        documents.models = []
        for url in urls { try? FileManager.default.removeItem(at: url) }
    }

    // MARK: - 복사와 이동

    func testCopyKeepsSourceAndUndoes() throws {
        let source = try open(["a", "b", "c"]), target = try open(["x", "y"])
        target.dropPages(references(source, [0, 2]), at: 1, moving: false)
        XCTAssertEqual(texts(target), ["x", "a", "c", "y"])
        XCTAssertEqual(texts(source), ["a", "b", "c"])
        XCTAssertFalse(source.isEdited)
        XCTAssertEqual(target.selectedIDs, Set(target.entries[1...2].map(\.id)))
        target.undo()
        XCTAssertEqual(texts(target), ["x", "y"])
        target.redo()
        XCTAssertEqual(texts(target), ["x", "a", "c", "y"])
    }

    func testMoveUndoesSeparately() throws {
        let source = try open(["a", "b", "c"]), target = try open(["x"])
        source.send([source.entries[0], source.entries[1]], to: target, moving: true)
        XCTAssertEqual(texts(target), ["x", "a", "b"])
        XCTAssertEqual(texts(source), ["c"])
        source.undo()
        XCTAssertEqual(texts(source), ["a", "b", "c"])
        XCTAssertEqual(texts(target), ["x", "a", "b"])
        target.undo()
        XCTAssertEqual(texts(target), ["x"])
    }

    func testCannotMoveEveryPage() throws {
        let source = try open(["a", "b"]), target = try open(["x"])
        answer("확인", "OK") { source.send(source.entries, to: target, moving: true) }
        XCTAssertEqual(texts(source), ["a", "b"])
        XCTAssertEqual(texts(target), ["x"])
        source.send(source.entries, to: target, moving: false)
        XCTAssertEqual(texts(target), ["x", "a", "b"])
    }

    /// 주석과 회전이 따라가고, 원래 문서를 닫은 뒤 저장해도 내용이 남는다.
    func testContentsSurviveSavingAfterSourceCloses() throws {
        var source: PDFEditorModel? = try open(["a", "b"])
        let target = try open(["x"])
        let note = PDFAnnotation(bounds: CGRect(x: 20, y: 20, width: 80, height: 30), forType: .freeText, withProperties: nil)
        note.contents = "메모"
        source?.entries[1].page.addAnnotation(note)
        source?.rotateRight(try XCTUnwrap(source?.entries[1]))
        target.dropPages(references(try XCTUnwrap(source), [1]), at: 1, moving: false)
        source?.clearRecoveryAfterDiscard()
        documents.models.removeAll { $0 === source }
        source = nil
        let url = try XCTUnwrap(target.fileURL)
        answer("원본에 덮어쓰기") { target.save() }
        let saved = try XCTUnwrap(PDFDocument(url: url))
        XCTAssertEqual(saved.pageCount, 2)
        let page = try XCTUnwrap(saved.page(at: 1))
        XCTAssertEqual(page.string?.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("b"), true)
        XCTAssertEqual(page.rotation, 90)
        XCTAssertEqual(page.annotations.compactMap(\.contents), ["메모"])
    }

    func testDropInSameDocumentReorders() throws {
        let model = try open(["a", "b", "c", "d"])
        model.dropPages(references(model, [0, 2]), at: 4, moving: false)
        XCTAssertEqual(texts(model), ["b", "d", "a", "c"])
        model.undo()
        XCTAssertEqual(texts(model), ["a", "b", "c", "d"])
    }

    func testDestinationsFollowOpenDocuments() throws {
        let first = try open(["a"]), second = try open(["b"])
        documents.models.append(PDFEditorModel())
        XCTAssertEqual(first.transferDestinations.map(\.id), [second.id])
        // 닫힌 문서의 페이지는 놓아도 아무 일이 없다.
        let stale = references(second, [0])
        documents.models.removeAll { $0 === second }
        first.dropPages(stale, at: 0, moving: false)
        XCTAssertEqual(texts(first), ["a"])
    }

    // MARK: - 보호된 문서

    func testLeavingPasswordAsksFirst() throws {
        let source = try open(["a", "b"], owner: "secret", user: "secret"), target = try open(["x"])
        answer("취소") { source.send([source.entries[0]], to: target, moving: true) }
        XCTAssertEqual(texts(target), ["x"])
        XCTAssertEqual(source.entries.count, 2)
        answer("계속") { source.send([source.entries[0]], to: target, moving: false) }
        XCTAssertEqual(texts(target), ["x", "a"])
        // 받는 문서에도 암호가 있으면 묻지 않는다.
        target.changePassword(.set("other"))
        source.send([source.entries[1]], to: target, moving: false)
        XCTAssertEqual(texts(target), ["x", "a", "b"])
    }

    func testRestrictedDocumentIsBlocked() throws {
        let restricted = try open(["a", "b"], owner: "owner", user: ""), plain = try open(["x"])
        answer("확인", "OK") { restricted.send([restricted.entries[0]], to: plain, moving: false) }
        XCTAssertEqual(texts(plain), ["x"])
        answer("확인", "OK") { plain.send([plain.entries[0]], to: restricted, moving: false) }
        XCTAssertEqual(restricted.entries.count, 2)
    }

    // MARK: - 실제 목록

    /// 썸네일 목록이 내보내고 받는 드래그가 서로 맞아야 놓을 수 있다.
    func testThumbnailListsExchangePages() throws {
        let source = try open(["a", "b", "c"]), target = try open(["x", "y"])
        let windows = [show(source), show(target)]
        defer { windows.forEach { $0.close() } }
        settle(0.5)
        let from = try list(in: windows[0]), to = try list(in: windows[1])

        try drop([0, 2], from: from, to: to, at: 1)
        XCTAssertEqual(texts(target), ["x", "a", "c", "y"])
        XCTAssertEqual(texts(source), ["a", "b", "c"])
        // 내용이 바뀐 뒤에도 드래그 설정이 유지된다.
        try drop([1], from: to, to: from, at: 0)
        XCTAssertEqual(texts(source), ["a", "a", "b", "c"])
        try drop([0], from: from, to: from, at: 4)
        XCTAssertEqual(source.entries.count, 4)
        XCTAssertEqual(texts(source), ["a", "b", "c", "a"])
    }

    // MARK: - 도우미

    private func open(_ pages: [String], owner: String? = nil, user: String? = nil) throws -> PDFEditorModel {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 300, height: 400)
        let context = try XCTUnwrap(CGContext(consumer: XCTUnwrap(CGDataConsumer(data: data)), mediaBox: &box, nil))
        for text in pages {
            context.beginPDFPage(nil)
            context.textPosition = CGPoint(x: 100, y: 200)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 40)])), context)
            context.endPDFPage()
        }
        context.closePDF()
        let document = try XCTUnwrap(PDFDocument(data: data as Data))
        var options: [AnyHashable: Any] = [:]
        if let owner, let user {
            options = [PDFDocumentWriteOption.ownerPasswordOption: owner, PDFDocumentWriteOption.userPasswordOption: user]
            if user.isEmpty { options[PDFDocumentWriteOption.accessPermissionsOption] = NSNumber(value: PDFAccessPermissions.allowsLowQualityPrinting.rawValue) }
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("PDFEditorTests-\(UUID().uuidString).pdf")
        try XCTUnwrap(document.dataRepresentation(options: options)).write(to: url)
        urls.append(url)
        let model = PDFEditorModel()
        if let user, !user.isEmpty { answer("열기", text: user) { model.open(url: url) } }
        else { model.open(url: url) }
        XCTAssertEqual(model.entries.count, pages.count)
        model.openDocuments = documents
        documents.models.append(model)
        return model
    }

    private func texts(_ model: PDFEditorModel) -> [String] {
        XCTAssertEqual(model.document?.pageCount, model.entries.count)
        return model.entries.map { $0.page.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
    }

    private func references(_ model: PDFEditorModel, _ indices: [Int]) -> [PageReference] {
        indices.map { PageReference(document: model.id, page: model.entries[$0].id) }
    }

    private func answer(_ titles: String..., text: String? = nil, _ action: () -> Void) {
        var answered = false
        let timer = Timer(timeInterval: 0.02, repeats: true) { _ in
            MainActor.assumeIsolated {
                guard !answered, let window = NSApp.modalWindow else { return }
                answered = true
                let views = Self.views(in: window.contentView)
                if let text { views.compactMap { $0 as? NSSecureTextField }.first?.stringValue = text }
                guard let button = views.compactMap({ $0 as? NSButton }).first(where: { titles.contains($0.title) }) else {
                    XCTFail("\(titles) 단추 없음")
                    return NSApp.abortModal()
                }
                button.performClick(nil)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        action()
        timer.invalidate()
        XCTAssertTrue(answered, "창이 뜨지 않음")
    }

    private static func views(in view: NSView?) -> [NSView] {
        guard let view else { return [] }
        return [view] + view.subviews.flatMap { views(in: $0) }
    }

    private func show(_ model: PDFEditorModel) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ContentView(model: model))
        window.orderFront(nil)
        return window
    }

    private func settle(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    private func list(in window: NSWindow) throws -> NSOutlineView {
        try XCTUnwrap(Self.views(in: window.contentView).compactMap { $0 as? NSOutlineView }.first)
    }

    /// 마우스 대신 목록의 드래그 처리를 직접 부른다. AppKit처럼 양쪽이 허용하는 방식이 겹칠 때만 놓는다.
    private func drop(_ rows: [Int], from: NSOutlineView, to: NSOutlineView, at row: Int) throws {
        let source = try XCTUnwrap(from.dataSource), target = try XCTUnwrap(to.dataSource)
        let writers = try rows.map { try XCTUnwrap(source.outlineView?(from, pasteboardWriterForItem: XCTUnwrap(from.item(atRow: $0)))) }
        let pasteboard = NSPasteboard(name: .init("PDFEditorTests-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.writeObjects(writers))
        typealias Mask = @convention(c) (AnyObject, Selector, AnyObject?, Int) -> UInt
        let selector = NSSelectorFromString("draggingSession:sourceOperationMaskForDraggingContext:")
        let mask = unsafeBitCast(from.method(for: selector), to: Mask.self)(from, selector, nil, NSDraggingContext.withinApplication.rawValue)
        let y = row < to.numberOfRows ? to.rect(ofRow: row).minY + 1 : to.rect(ofRow: to.numberOfRows - 1).maxY - 1
        let info = DraggingInfo(pasteboard: pasteboard, source: from, mask: NSDragOperation(rawValue: mask),
                                location: to.convert(NSPoint(x: 20, y: y), to: nil), window: to.window)
        let operation = try XCTUnwrap(target.outlineView?(to, validateDrop: info, proposedItem: nil, proposedChildIndex: row))
        XCTAssertFalse(operation.intersection(info.draggingSourceOperationMask).isEmpty, "놓을 수 없음")
        XCTAssertEqual(target.outlineView?(to, acceptDrop: info, item: nil, childIndex: row), true)
        settle(0.4)
    }
}

private final class DraggingInfo: NSObject, NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    let draggingSource: Any?
    let draggingSourceOperationMask: NSDragOperation
    let draggingLocation: NSPoint
    let draggingDestinationWindow: NSWindow?
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
    let draggingSequenceNumber = 1
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    let springLoadingHighlight: NSSpringLoadingHighlight = .none

    init(pasteboard: NSPasteboard, source: Any?, mask: NSDragOperation, location: NSPoint, window: NSWindow?) {
        draggingPasteboard = pasteboard
        draggingSource = source
        draggingSourceOperationMask = mask
        draggingLocation = location
        draggingDestinationWindow = window
    }

    func slideDraggedImage(to screenPoint: NSPoint) {}
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
                                searchOptions: [NSPasteboard.ReadingOptionKey: Any],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    func resetSpringLoading() {}
}
