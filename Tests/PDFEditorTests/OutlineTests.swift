import AppKit
import PDFKit
import SwiftUI
import XCTest
@testable import PDFEditor

/// 목차 보기와 편집, 저장
@MainActor
final class OutlineTests: XCTestCase {
    private var model = PDFEditorModel()

    override func setUp() async throws { model = PDFEditorModel() }
    override func tearDown() async throws { model.clearRecoveryAfterDiscard() }

    // MARK: - 편집과 저장

    /// PDFKit은 목차만 바꾼 문서를 저장하면 변경을 버린다.
    func testEditsSurviveSaving() throws {
        let url = try open(pages: 4)
        XCTAssertTrue(model.outlineRows.isEmpty)
        add("가", page: 1)
        let second = add("나", page: 3)
        XCTAssertTrue(model.isEdited)
        try save(to: url)
        XCTAssertEqual(try saved(url), ["가→1", "나→3"])

        // 한 번 저장한 뒤의 변경도 저장된다.
        model.renameOutline(second, to: "다")
        select(page: 4)
        model.retargetOutline(second)
        model.moveOutline(second, .indent)
        try save(to: url)
        XCTAssertEqual(try saved(url), ["가→1", "  다→4"])
    }

    func testExistingOutlineCanBeCleared() throws {
        let url = try open(pages: 3, outline: ["가": 1, "나": 2])
        XCTAssertEqual(labels, ["가→1", "나→2"])
        for row in model.outlineRows { model.deleteOutline(row.item) }
        try save(to: url)
        XCTAssertEqual(try saved(url), [])
    }

    func testUntouchedOutlineIsKept() throws {
        let url = try open(pages: 3, outline: ["가": 1, "나": 2])
        model.rotateRight(model.entries[0])
        try save(to: url)
        XCTAssertEqual(try saved(url), ["가→1", "나→2"])
    }

    func testMovesAndUndo() throws {
        _ = try open(pages: 4)
        let items = (1...4).map { add("p\($0)", page: $0) }
        var history = [labels]
        func step(_ item: PDFOutline, _ move: OutlineMove) { model.moveOutline(item, move); history.append(labels) }
        step(items[1], .indent)
        XCTAssertEqual(labels, ["p1→1", "  p2→2", "p3→3", "p4→4"])
        step(items[2], .indent)
        step(items[2], .indent)
        XCTAssertEqual(labels, ["p1→1", "  p2→2", "    p3→3", "p4→4"])
        step(items[1], .outdent)
        XCTAssertEqual(labels, ["p1→1", "p2→2", "  p3→3", "p4→4"])
        step(items[3], .up)
        XCTAssertEqual(labels, ["p1→1", "p4→4", "p2→2", "  p3→3"])
        step(items[0], .down)
        XCTAssertEqual(labels, ["p4→4", "p1→1", "p2→2", "  p3→3"])
        model.deleteOutline(items[1])
        history.append(labels)
        XCTAssertEqual(labels, ["p4→4", "p1→1"])

        for expected in history.dropLast().reversed() {
            model.undo()
            XCTAssertEqual(labels, expected)
        }
        for expected in history.dropFirst() {
            model.redo()
            XCTAssertEqual(labels, expected)
        }
        XCTAssertFalse(items[3].canMove(.up))
        XCTAssertFalse(items[3].canMove(.indent))
        XCTAssertFalse(items[3].canMove(.outdent))
    }

    func testUndoingEverythingLeavesNoOutline() throws {
        let url = try open(pages: 2)
        add("가", page: 1)
        model.undo()
        XCTAssertFalse(model.isEdited)
        XCTAssertTrue(model.outlineRows.isEmpty)
        model.rotateRight(model.entries[0])
        try save(to: url)
        XCTAssertEqual(try saved(url), [])
    }

    // MARK: - 페이지가 바뀔 때

    /// 지운 페이지를 가리키던 항목이 저장한 뒤 첫 페이지로 연결되지 않아야 한다.
    func testDeletedPageLeavesItemWithoutTarget() throws {
        let url = try open(pages: 4, outline: ["가": 1, "나": 3, "다": 4])
        answerAlert("삭제") { model.delete(model.entries[2]) }
        XCTAssertEqual(model.entries.count, 3)
        XCTAssertEqual(labels, ["가→1", "나→없음", "다→3"])
        try save(to: url)
        XCTAssertEqual(try saved(url), ["가→1", "나→없음", "다→3"])
        // 저장한 뒤에도 페이지를 되살리면 다시 연결된다.
        model.undo()
        XCTAssertEqual(labels, ["가→1", "나→3", "다→4"])
        try save(to: url)
        XCTAssertEqual(try saved(url), ["가→1", "나→3", "다→4"])
    }

    func testReplacedAndMovedPagesStayConnected() throws {
        let url = try open(pages: 4, outline: ["가": 1, "나": 3, "다": 4])
        select(page: 3)
        model.presentPageResize()
        model.resizePages(to: CGSize(width: 842, height: 595), fittingContent: true)
        XCTAssertEqual(labels, ["가→1", "나→3", "다→4"])
        model.moveToFirst(model.entries[2])
        XCTAssertEqual(labels, ["가→2", "나→1", "다→4"])
        try save(to: url)
        XCTAssertEqual(try saved(url), ["가→2", "나→1", "다→4"])
        model.undo()
        model.undo()
        XCTAssertEqual(labels, ["가→1", "나→3", "다→4"])
        try save(to: url)
        XCTAssertEqual(try saved(url), ["가→1", "나→3", "다→4"])
    }

    func testOpeningItemNavigates() throws {
        _ = try open(pages: 5, outline: ["가": 4])
        model.openOutline(try XCTUnwrap(model.outlineRows.first).item)
        XCTAssertEqual(model.selectedIndex, 3)
        XCTAssertTrue(model.pdfView.currentPage === model.entries[3].page)
    }

    // MARK: - 암호, 용량 줄이기, 복구

    func testOutlineIsSavedWithPassword() throws {
        let url = try open(pages: 3)
        add("비밀", page: 2)
        model.changePassword(.set("secret"))
        try save(to: url)
        XCTAssertEqual(try saved(url, password: "secret"), ["비밀→2"])
        add("추가", page: 3)
        try save(to: url)
        XCTAssertEqual(try saved(url, password: "secret"), ["비밀→2", "추가→3"])
        model.changePassword(.remove)
        try save(to: url)
        XCTAssertEqual(try saved(url), ["비밀→2", "추가→3"])
    }

    func testRecoveryCopyHasOutline() throws {
        let known = Set(RecoveryStore.availableIDs())
        _ = try open(pages: 3)
        add("가", page: 2)
        model.saveRecovery()
        let id = try XCTUnwrap(RecoveryStore.availableIDs().first { !known.contains($0) })
        let copy = try XCTUnwrap(PDFDocument(data: XCTUnwrap(RecoveryStore.read(id)).data))
        XCTAssertEqual(describe(copy), ["가→2"])
        XCTAssertEqual(copy.pageCount, 3)
    }

    /// 저장 준비로 빈 페이지를 넣었다 빼도 보던 위치와 페이지 목록은 그대로다.
    func testSavingKeepsPosition() throws {
        let window = try show(size: NSSize(width: 900, height: 600), pages: 5)
        defer { window.close() }
        model.userSelected(model.entries[4].id)
        settle()
        add("끝", page: 5)
        func position() throws -> CGFloat { try XCTUnwrap(model.pdfView.documentView?.enclosingScrollView?.contentView.bounds.minY) }
        let before = try position()
        XCTAssertGreaterThan(before, 100)
        model.saveRecovery()
        settle()
        XCTAssertEqual(try position(), before, accuracy: 0.5)
        XCTAssertEqual(model.document?.pageCount, 5)
        XCTAssertEqual(model.entries.count, 5)
        XCTAssertEqual(model.selectedIndex, 4)
    }

    // MARK: - 화면

    /// 목록의 행을 고르면 그 페이지로 이동한다.
    func testSelectingRowNavigates() throws {
        let window = try show(size: NSSize(width: 900, height: 600), pages: 5)
        defer { window.close() }
        for page in [2, 5, 3] { add("p\(page)", page: page) }
        model.showsOutline = true
        settle()
        let table = try XCTUnwrap(Self.views(in: window.contentView).compactMap { $0 as? NSTableView }.first)
        XCTAssertEqual(table.numberOfRows, 3)
        for (row, page) in [(1, 5), (0, 2), (2, 3)] {
            table.selectRowIndexes([row], byExtendingSelection: false)
            settle()
            XCTAssertEqual(model.selectedIndex, page - 1)
            XCTAssertTrue(model.pdfView.currentPage === model.entries[page - 1].page, "\(page)")
        }
    }

    /// 썸네일 행 높이와 스크롤 막대가 맞물려 앱이 종료된 적이 있어, 실제 화면에서 크기를 바꿔 본다.
    func testSidebarSurvivesResizing() throws {
        for pages in [2, 5] {
            let window = try show(size: NSSize(width: 1000, height: 700), pages: pages)
            for index in 0..<30 { add("아주 긴 목차 이름을 가진 항목 \(index)", page: index % pages + 1) }
            for outline in [false, true, false] {
                model.showsOutline = outline
                settle(0.1)
                let split = try XCTUnwrap(splitView(in: window.contentView))
                for height in stride(from: 420.0, through: 900.0, by: 120) {
                    window.setContentSize(NSSize(width: 1000, height: height))
                    for width in [120.0, 180, 300, 420] {
                        split.setPosition(width, ofDividerAt: 0)
                        settle(0.02)
                    }
                }
            }
            window.close()
            model.clearRecoveryAfterDiscard()
            model = PDFEditorModel()
        }
    }

    /// 왼쪽 목록이 최대 너비로 펼쳐졌다가 줄어든 적이 있어, 첫 배치부터 기본 너비인지 확인한다.
    func testSidebarStartsAtDefaultWidth() throws {
        for width in [900.0, 1800] {
            _ = try open(pages: 5)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 700),
                                  styleMask: [.titled, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.contentView = NSHostingView(rootView: ContentView(model: model))
            window.orderFront(nil)
            window.contentView?.layoutSubtreeIfNeeded()
            let split = try XCTUnwrap(splitView(in: window.contentView))
            let sidebar = try XCTUnwrap(split.arrangedSubviews.first)
            for _ in 0..<80 {
                XCTAssertEqual(sidebar.frame.width, 180, accuracy: 1)
                settle(0.005)
            }
            // 처음 배치가 끝나면 구분선으로 기본 너비보다 넓힐 수 있다.
            split.setPosition(300, ofDividerAt: 0)
            settle()
            XCTAssertEqual(sidebar.frame.width, 300, accuracy: 1)
            model.clearRecoveryAfterDiscard()
            model = PDFEditorModel()
        }
    }

    /// 창 크기를 바꿔도 왼쪽 목록은 사용자가 정한 너비를 지키고, 끝까지 넓혀도 툴바가 잘리지 않아야 한다.
    func testSidebarKeepsWidthAndLeavesRoomForToolbar() throws {
        let window = try show(size: NSSize(width: 1100, height: 700), pages: 3)
        defer { window.close() }
        settle(0.3)
        let split = try XCTUnwrap(splitView(in: window.contentView))
        func widths() -> [CGFloat] { split.arrangedSubviews.map(\.frame.width) }
        func resize(_ width: CGFloat) {
            window.setContentSize(NSSize(width: width, height: 700))
            settle(0.2)
        }

        split.setPosition(250, ofDividerAt: 0)
        settle(0.1)
        for width in [1400.0, 900, 1100] {
            resize(width)
            XCTAssertEqual(widths()[0], 250, accuracy: 1, "\(width)")
        }

        resize(ContentView.minWidth)
        split.setPosition(420, ofDividerAt: 0)
        settle(0.1)
        XCTAssertGreaterThanOrEqual(widths()[0], 180)
        XCTAssertGreaterThanOrEqual(widths()[1], DetailToolbar.minWidth)

        // 좁은 창에서 주석 목록을 열면 창이 넓어지고, 닫으면 다시 좁힐 수 있다.
        model.showsAnnotations = true
        settle(0.4)
        XCTAssertGreaterThanOrEqual(window.contentLayoutRect.width, 902)
        XCTAssertGreaterThanOrEqual(widths()[1], DetailToolbar.minWidth)
        XCTAssertLessThanOrEqual(split.frame.width, window.contentLayoutRect.width + 1)
        model.showsAnnotations = false
        settle(0.4)
        resize(ContentView.minWidth)
        XCTAssertEqual(window.contentLayoutRect.width, ContentView.minWidth, accuracy: 1)
        XCTAssertLessThanOrEqual(split.frame.width, ContentView.minWidth + 1)
        XCTAssertGreaterThanOrEqual(widths()[1], DetailToolbar.minWidth)
    }

    /// 툴바에 버튼을 추가하고 최소 너비를 늘리지 않으면 실패한다.
    func testToolbarFitsMinimumWidth() throws {
        _ = try open(pages: 1)
        for _ in 0..<2 {
            let size = NSHostingController(rootView: DetailToolbar(model: model)).sizeThatFits(in: CGSize(width: 0, height: 200))
            XCTAssertLessThanOrEqual(size.width, DetailToolbar.minWidth, "주석 도구 \(model.showsAnnotationTools)")
            model.toggleAnnotationTools()
        }
    }

    /// 하단 확대/축소 바는 창을 가장 좁혀도 슬라이더까지 모두 들어가야 한다.
    func testZoomBarFitsMinimumWidth() throws {
        _ = try open(pages: 1)
        for showsSidebar in [true, false] {
            model.setSidebar(showsSidebar)
            let size = NSHostingController(rootView: ZoomBar(model: model)).sizeThatFits(in: CGSize(width: 0, height: 200))
            XCTAssertGreaterThan(size.width, 0)
            XCTAssertLessThanOrEqual(size.width, DetailToolbar.minWidth)
        }
    }

    // MARK: - 도우미

    private var labels: [String] {
        model.outlineRows.map { String(repeating: "  ", count: $0.depth) + "\($0.label)→\($0.pageNumber.map(String.init) ?? "없음")" }
    }

    private func select(page: Int) { model.userSelected(model.entries[page - 1].id) }

    @discardableResult
    private func add(_ label: String, page: Int) -> PDFOutline {
        select(page: page)
        return model.addOutline(label) ?? PDFOutline()
    }

    private func document(pages: Int) throws -> PDFDocument {
        let document = PDFDocument()
        for index in 0..<pages { document.insert(try XCTUnwrap(ImagePageFactory.makeBlankPage()), at: index) }
        return document
    }

    private func open(pages: Int, outline: KeyValuePairs<String, Int> = [:]) throws -> URL {
        let document = try document(pages: pages)
        let root = PDFOutline()
        for (label, page) in outline {
            let item = PDFOutline()
            item.label = label
            item.destination = PDFDestination(page: try XCTUnwrap(document.page(at: page - 1)), at: CGPoint(x: 0, y: 800))
            root.insertChild(item, at: root.numberOfChildren)
        }
        document.outlineRoot = root
        document.insert(PDFPage(), at: pages)
        document.removePage(at: pages)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("PDFEditorTests-\(UUID().uuidString).pdf")
        try XCTUnwrap(document.dataRepresentation()).write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        model.open(url: url)
        XCTAssertEqual(model.entries.count, pages)
        return url
    }

    private func save(to url: URL) throws {
        answerAlert("원본에 덮어쓰기") { model.save() }
        XCTAssertFalse(model.isEdited)
    }

    private func saved(_ url: URL, password: String? = nil) throws -> [String] {
        let document = try XCTUnwrap(PDFDocument(url: url))
        XCTAssertEqual(document.isLocked, password != nil)
        if let password { XCTAssertTrue(document.unlock(withPassword: password)) }
        return describe(document)
    }

    private func describe(_ document: PDFDocument) -> [String] {
        func lines(_ parent: PDFOutline, _ depth: Int) -> [String] {
            parent.children.flatMap { item -> [String] in
                let page = item.destination?.page.map { "\(document.index(for: $0) + 1)" } ?? "없음"
                return [String(repeating: "  ", count: depth) + "\(item.label ?? "")→\(page)"] + lines(item, depth + 1)
            }
        }
        return document.outlineRoot.map { lines($0, 0) } ?? []
    }

    private func answerAlert(_ title: String, _ action: () -> Void) {
        var answered = false
        let timer = Timer(timeInterval: 0.02, repeats: true) { _ in
            MainActor.assumeIsolated {
                guard !answered, let window = NSApp.modalWindow else { return }
                answered = true
                guard let button = Self.views(in: window.contentView).compactMap({ $0 as? NSButton }).first(where: { $0.title == title }) else {
                    XCTFail("\(title) 단추 없음")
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

    private func splitView(in view: NSView?) -> NSSplitView? {
        Self.views(in: view).compactMap { $0 as? NSSplitView }.first
    }

    private func show(size: NSSize, pages: Int) throws -> NSWindow {
        _ = try open(pages: pages)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ContentView(model: model))
        window.orderFront(nil)
        settle(0.4)
        return window
    }

    private func settle(_ seconds: TimeInterval = 0.4) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
}
