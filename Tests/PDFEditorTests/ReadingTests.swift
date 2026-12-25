import AppKit
import PDFKit
import SwiftUI
import XCTest
@testable import PDFEditor

/// 맞춤, 두 쪽 보기, 키 이동, 찾기처럼 문서를 읽을 때 쓰는 기능
@MainActor
final class ReadingTests: XCTestCase {
    private let a4 = CGSize(width: 595, height: 842)
    private let wide = CGSize(width: 960, height: 540)
    private var window: NSWindow!
    private var model: PDFEditorModel!

    override func tearDown() async throws {
        window?.close()
        model?.clearRecoveryAfterDiscard()
        window = nil
        model = nil
    }

    // MARK: - 키 이동

    /// 문서를 연 직후와 번호를 입력한 뒤에도 본문을 누르지 않고 키로 움직일 수 있어야 한다.
    func testDocumentHasKeyboardFocusAfterOpening() throws {
        try show(Array(repeating: a4, count: 5))
        XCTAssertTrue(window.firstResponder === model.pdfView)
        let before = offset.y
        press(.pageDown)
        XCTAssertGreaterThan(offset.y, before + 100)

        for field in try fields() {
            XCTAssertTrue(window.makeFirstResponder(field))
            let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
            editor.insertNewline(nil)
            settle()
            XCTAssertTrue(window.firstResponder === model.pdfView)
        }
    }

    func testSideArrowsTurnPagesUnlessZoomedIn() throws {
        try show(Array(repeating: a4, count: 4))
        press(.right)
        XCTAssertEqual(model.selectedIndex, 1)
        press(.right)
        XCTAssertEqual(model.selectedIndex, 2)
        XCTAssertTrue(model.pdfView.currentPage === model.entries[2].page)
        press(.left)
        XCTAssertEqual(model.selectedIndex, 1)
        press(.left)
        press(.left)
        XCTAssertEqual(model.selectedIndex, 0)

        // 확대해서 옆으로 벗어나면 좌우로 스크롤한다.
        model.setZoomPercent(400)
        settle()
        let before = offset.x
        for _ in 0..<5 { press(.right, wait: 0.1) }
        XCTAssertGreaterThan(offset.x, before)
        XCTAssertEqual(model.selectedIndex, 0)
    }

    // MARK: - 맞춤

    /// 가로와 세로 페이지가 섞여 있어도 넘길 때 배율이 바뀌지 않고, 가장 넓은 페이지가 창에 들어와야 한다.
    func testFitWidthUsesOneScaleForEveryPage() throws {
        try show([a4, wide, a4])
        let scale = model.scaleFactor
        for number in [2, 3, 1] {
            model.goToPage(number: number)
            settle(0.5)
            XCTAssertEqual(model.scaleFactor, scale, accuracy: 0.001, "\(number)")
        }
        let view = model.pdfView
        let shown = view.convert(model.entries[1].page.bounds(for: .cropBox), from: model.entries[1].page).width
        XCTAssertLessThanOrEqual(shown, view.bounds.width)
        XCTAssertGreaterThan(shown, view.bounds.width - 50)

        // 가장 넓은 페이지를 지우면 남은 페이지에 다시 맞춘다.
        model.rotate([model.entries[1]], left: false)
        settle()
        XCTAssertGreaterThan(model.scaleFactor, scale * 1.4)
    }

    func testFitPageShowsWholePageAndTurnsWithPageKeys() throws {
        try show([a4, a4, wide, a4])
        model.toggleFit()
        settle()
        XCTAssertEqual(model.fit, .page)
        XCTAssertFalse(model.isNextFitPage)
        try assertFullyVisible(0)
        let scale = model.scaleFactor
        press(.pageDown)
        XCTAssertEqual(model.selectedIndex, 1)
        try assertFullyVisible(1)
        press(.pageDown)
        XCTAssertEqual(model.selectedIndex, 2)
        press(.pageUp)
        XCTAssertEqual(model.selectedIndex, 1)
        XCTAssertEqual(model.scaleFactor, scale, accuracy: 0.001)

        // 창 크기를 바꾸면 보던 페이지에 다시 맞춘다.
        window.setContentSize(NSSize(width: 1000, height: 500))
        settle(0.6)
        XCTAssertLessThan(model.scaleFactor, scale)
        XCTAssertEqual(model.selectedIndex, 1)
        try assertFullyVisible(1)

        model.toggleFit()
        settle()
        XCTAssertTrue(model.isFitToWindow)
        // 직접 확대해도 다음 차례는 그대로다.
        model.zoomIn()
        XCTAssertEqual(model.fit, .none)
        XCTAssertTrue(model.isNextFitPage)
    }

    /// 썸네일 목록에 초점이 있어도 PageDown은 본문을 넘기고, 목차에서는 목록이 쓴다.
    func testPageKeysWorkFromThumbnailList() throws {
        try show(Array(repeating: a4, count: 4))
        model.fitToPage()
        settle()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        settle(0.5)
        let list = try XCTUnwrap(views().compactMap { $0 as? NSTableView }.first)
        XCTAssertTrue(model.thumbnailTable === list)
        XCTAssertEqual(model.pdfView.usesPageKeys?(list), false)
        XCTAssertEqual(model.pdfView.usesPageKeys?(NSTableView()), true)
        try XCTSkipUnless(window.isKeyWindow, "다른 앱이 앞에 있어 키 입력을 보낼 수 없음")
        window.makeFirstResponder(list)
        NSApp.sendEvent(event(.pageDown))
        settle()
        XCTAssertEqual(model.selectedIndex, 1)
    }

    // MARK: - 두 쪽 보기

    func testTwoPageViewPlacesPairsSideBySide() throws {
        try show(Array(repeating: a4, count: 5))
        let single = model.scaleFactor
        model.goToPage(number: 4)
        settle(0.5)
        model.setTwoPage(true)
        settle(0.6)
        XCTAssertEqual(model.selectedIndex, 3)
        let frames = model.entries.map { model.pdfView.convert($0.page.bounds(for: .cropBox), from: $0.page) }
        for left in [0, 2] {
            XCTAssertEqual(frames[left].midY, frames[left + 1].midY, accuracy: 1)
            XCTAssertLessThan(frames[left].maxX, frames[left + 1].minX + 1)
        }
        XCTAssertNotEqual(frames[1].midY, frames[2].midY, accuracy: 10)
        // 두 쪽이 모두 창 너비에 들어온다.
        XCTAssertLessThan(model.scaleFactor, single * 0.55)
        XCTAssertGreaterThanOrEqual(frames[2].minX, 0)
        XCTAssertLessThanOrEqual(frames[3].maxX, model.pdfView.bounds.width)

        press(.left)
        XCTAssertEqual(model.selectedIndex, 0)
        press(.right)
        XCTAssertEqual(model.selectedIndex, 2)
        press(.right)
        XCTAssertEqual(model.selectedIndex, 4)
        press(.right)
        XCTAssertEqual(model.selectedIndex, 4)

        model.setTwoPage(false)
        settle(0.6)
        XCTAssertEqual(model.scaleFactor, single, accuracy: 0.01)
        XCTAssertEqual(model.selectedIndex, 4)
    }

    // MARK: - 왼쪽 패널

    func testSidebarReopensAtPreviousWidth() throws {
        try show([a4, a4])
        let split = try XCTUnwrap(views().compactMap { $0 as? NSSplitView }.first)
        split.setPosition(280, ofDividerAt: 0)
        settle()
        let narrow = model.pdfView.bounds.width
        XCTAssertEqual(try fields().count, 2)

        model.setSidebar(false)
        settle(0.5)
        XCTAssertGreaterThan(model.pdfView.bounds.width, narrow + 250)
        // 페이지 번호 칸은 아래쪽 바로 옮겨 간다.
        XCTAssertEqual(try fields().count, 2)

        model.setSidebar(true)
        settle(0.6)
        XCTAssertEqual(split.arrangedSubviews[0].frame.width, 280, accuracy: 1)
        XCTAssertEqual(try fields().count, 2)

        // 닫은 동안 창을 가장 좁게 줄여도, 다시 열 때 본문이 잘리지 않는다.
        model.setSidebar(false)
        settle(0.5)
        window.setContentSize(NSSize(width: ContentView.minWidth, height: 700))
        settle(0.3)
        model.setSidebar(true)
        settle(0.6)
        XCTAssertGreaterThanOrEqual(split.arrangedSubviews[1].frame.width, DetailToolbar.minWidth)
        XCTAssertLessThanOrEqual(split.frame.width, ContentView.minWidth + 1)
    }

    func testClosingAnnotationToolsStopsDrawing() throws {
        try show([a4])
        model.toggleAnnotationTools()
        model.toggleTool(.draw)
        XCTAssertEqual(model.tool, .draw)
        model.toggleAnnotationTools()
        XCTAssertEqual(model.tool, .select)
    }

    // MARK: - 찾기 / 복사

    /// 찾기가 끝나기 전에 Return을 눌러도 끝난 뒤 첫 결과를 보여 줘야 한다.
    func testReturnDuringSearchRevealsFirstMatch() throws {
        try show(try (1...4).map { try textPage($0 == 3 ? "사과 apple" : "다른 글") })
        model.presentFind()
        model.updateFindQuery("apple")
        model.findNext()
        settle(1)
        XCTAssertEqual(model.findMatchCount, 1)
        XCTAssertEqual(model.pdfView.currentSelection?.string, "apple")
        XCTAssertEqual(model.selectedIndex, 2)
        model.closeFind()
        settle()
        XCTAssertTrue(window.firstResponder === model.pdfView)
    }

    /// 글자 정보가 없는 스캔 페이지도 찾는다. 회전한 페이지에서도 자리가 맞고, 문서는 바뀌지 않아야 한다.
    func testScannedPageIsSearchable() throws {
        try show([try textPage("첫 페이지 본문"), try scannedPage(), try scannedPage(rotation: 90)])
        XCTAssertTrue((model.entries[1].page.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        model.presentFind()
        model.updateFindQuery("계약서")
        model.findNext()
        // 이 Mac에서 처음 인식할 때는 시스템이 인식 모델을 준비하느라 30초 넘게 걸린다.
        let limit = Date(timeIntervalSinceNow: 150)
        while model.isSearching, Date() < limit { settle(0.1) }
        settle()
        XCTAssertEqual(model.findMatchCount, 2)
        XCTAssertEqual(model.selectedIndex, 1)
        XCTAssertNil(model.searchProgress)
        XCTAssertFalse(model.isEdited)
        let matches = model.pdfView.recognizedMatches
        XCTAssertEqual(matches.count, 2)
        // 글자는 화면에 보이는 방향으로 (100, 600)부터 40pt 크기로 썼다.
        for match in matches {
            let page = match.page
            let first = page.pagePoint(displayedUnit: CGPoint(x: 100.0 / 595, y: 595.0 / 842))
            let second = page.pagePoint(displayedUnit: CGPoint(x: 230.0 / 595, y: 650.0 / 842))
            let expected = CGRect(x: min(first.x, second.x), y: min(first.y, second.y), width: abs(first.x - second.x), height: abs(first.y - second.y))
            XCTAssertTrue(expected.insetBy(dx: -15, dy: -15).contains(match.area), "\(page.rotation) \(match.area) \(expected)")
            XCTAssertGreaterThan(match.area.width * match.area.height, 1500)
        }
        model.closeFind()
        XCTAssertTrue(model.pdfView.recognizedMatches.isEmpty)
    }

    func testCopyRestrictionIsRespected() throws {
        for allowed in [false, true] {
            let view = AnnotatingPDFView(frame: NSRect(x: 0, y: 0, width: 600, height: 800))
            view.document = try textDocument("secret", info: [kCGPDFContextOwnerPassword: "owner", kCGPDFContextAllowsCopying: allowed])
            view.setCurrentSelection(view.document?.page(at: 0)?.selection(for: NSRange(location: 0, length: 6)), animate: false)
            XCTAssertEqual(view.currentSelection?.string, "secret")
            var isBlocked = false
            view.onCopyRestricted = { isBlocked = true }
            guard !allowed else {
                XCTAssertEqual(view.document?.allowsCopying, true)
                continue
            }
            let count = NSPasteboard.general.changeCount
            view.copy(nil)
            XCTAssertTrue(isBlocked)
            XCTAssertEqual(NSPasteboard.general.changeCount, count)
        }
    }

    // MARK: - 도우미

    private enum Key: UInt16 {
        case left = 123, right = 124, pageUp = 116, pageDown = 121

        var character: Int {
            switch self {
            case .left: return NSLeftArrowFunctionKey
            case .right: return NSRightArrowFunctionKey
            case .pageUp: return NSPageUpFunctionKey
            case .pageDown: return NSPageDownFunctionKey
            }
        }
    }

    private func event(_ key: Key) -> NSEvent {
        let characters = UnicodeScalar(key.character).map { String($0) } ?? ""
        return NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.function, .numericPad], timestamp: 0,
                                windowNumber: window.windowNumber, context: nil, characters: characters,
                                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: key.rawValue) ?? NSEvent()
    }

    private func press(_ key: Key, wait: TimeInterval = 0.5) {
        window.sendEvent(event(key))
        settle(wait)
    }

    private var offset: CGPoint { model.pdfView.documentView?.visibleRect.origin ?? .zero }

    private func assertFullyVisible(_ index: Int) throws {
        let page = model.entries[index].page
        let frame = model.pdfView.convert(page.bounds(for: .cropBox), from: page)
        XCTAssertTrue(model.pdfView.bounds.insetBy(dx: -1, dy: -1).contains(frame), "\(index) \(frame) \(model.pdfView.bounds)")
        XCTAssertGreaterThan(frame.height, model.pdfView.bounds.height * 0.9)
    }

    private func views() -> [NSView] {
        func all(_ view: NSView?) -> [NSView] {
            guard let view else { return [] }
            return [view] + view.subviews.flatMap { all($0) }
        }
        return all(window.contentView)
    }

    private func fields() throws -> [NSTextField] { views().compactMap { $0 as? NSTextField }.filter(\.isEditable) }

    private func show(_ sizes: [CGSize]) throws {
        try show(try sizes.map { try XCTUnwrap(ImagePageFactory.makeBlankPage(size: $0)) })
    }

    private func show(_ pages: [PDFPage]) throws {
        _ = NSApplication.shared
        let document = PDFDocument()
        for (index, page) in pages.enumerated() { document.insert(page, at: index) }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("PDFEditorTests-\(UUID().uuidString).pdf")
        try XCTUnwrap(document.dataRepresentation()).write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        model = PDFEditorModel()
        model.open(url: url)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ContentView(model: model))
        window.makeKeyAndOrderFront(nil)
        settle(0.8)
    }

    private func textDocument(_ text: String, info: [CFString: Any] = [:]) throws -> PDFDocument {
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: a4)
        let context = try XCTUnwrap(CGContext(consumer: XCTUnwrap(CGDataConsumer(data: data)), mediaBox: &box, info as CFDictionary))
        context.beginPDFPage(nil)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        (text as NSString).draw(at: CGPoint(x: 100, y: 600), withAttributes: [.font: NSFont.systemFont(ofSize: 40), .foregroundColor: NSColor.black])
        NSGraphicsContext.current = nil
        context.endPDFPage()
        context.closePDF()
        return try XCTUnwrap(PDFDocument(data: data as Data))
    }

    private func textPage(_ text: String) throws -> PDFPage { try XCTUnwrap(textDocument(text).page(at: 0)) }

    /// 글자를 그림으로만 담은 페이지. 회전해도 화면에서는 글자가 똑바로 보이지 않으므로, 미리 돌려 그린다.
    private func scannedPage(rotation: Int = 0) throws -> PDFPage {
        // 페이지를 그리는 동안 문서가 살아 있어야 한다.
        let source = try textDocument("계약서 확인")
        let image = try withExtendedLifetime(source) { try XCTUnwrap(PageDeskew.render(XCTUnwrap(source.page(at: 0)), scale: 2)) }
        let turned = rotation == 90
        var box = CGRect(origin: .zero, size: turned ? CGSize(width: a4.height, height: a4.width) : a4)
        let data = NSMutableData()
        let context = try XCTUnwrap(CGContext(consumer: XCTUnwrap(CGDataConsumer(data: data)), mediaBox: &box, nil))
        context.beginPDFPage(nil)
        if turned {
            // 시계 방향으로 90° 돌려 보일 것이므로 반시계 방향으로 눕혀 그린다.
            context.translateBy(x: a4.height, y: 0)
            context.rotate(by: .pi / 2)
        }
        context.draw(image, in: CGRect(origin: .zero, size: a4))
        context.endPDFPage()
        context.closePDF()
        let document = try XCTUnwrap(PDFDocument(data: data as Data))
        let page = try XCTUnwrap(document.page(at: 0))
        page.rotation = rotation
        return page
    }

    private func settle(_ seconds: TimeInterval = 0.4) { RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds)) }
}
