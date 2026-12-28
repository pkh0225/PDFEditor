import AppKit
import PDFKit
import XCTest
@testable import PDFEditor

/// 글자 정보가 없는 스캔 페이지의 글자 선택, 형광펜, 밑줄
@MainActor
final class ScanTests: XCTestCase {
    private let pageSize = CGSize(width: 400, height: 600)
    private var model: PDFEditorModel!
    private var window: NSWindow!

    override func tearDown() {
        window?.contentView = nil
        window?.close()
        window = nil
        model = nil
        super.tearDown()
    }

    // MARK: - 낱말 고르기

    /// 글자마다 폭 10, 높이 20인 줄들
    private func text(_ lines: [(String, CGPoint)]) -> ScannedText {
        var result = RecognizedText()
        for (line, origin) in lines {
            for (index, character) in line.enumerated() {
                result.text.append(character)
                result.boxes.append(character == " " ? nil : CGRect(
                    x: (origin.x + CGFloat(index) * 10) / 400, y: origin.y / 600, width: 10.0 / 400, height: 20.0 / 600))
            }
            result.text.append("\n")
            result.boxes.append(nil)
        }
        return ScannedText(result, size: pageSize)
    }

    func testSelectionPicksWordsInReadingOrder() throws {
        // 읽은 순서가 뒤섞여도 보이는 순서로 고른다.
        let text = text([("dd ee ff", CGPoint(x: 50, y: 400)), ("aa bb cc", CGPoint(x: 50, y: 450)), ("gg hh", CGPoint(x: 50, y: 350))])
        func pick(_ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat) -> String? {
            text.selection(from: CGPoint(x: x1, y: y1), to: CGPoint(x: x2, y: y2))?.text
        }
        XCTAssertEqual(pick(85, 460, 95, 460), "bb")
        XCTAssertEqual(pick(95, 460, 55, 460), "aa bb")
        XCTAssertEqual(pick(85, 460, 60, 360), "bb cc\ndd ee ff\ngg")
        XCTAssertEqual(pick(60, 360, 85, 460), "bb cc\ndd ee ff\ngg")
        XCTAssertEqual(pick(85, 460, 60, 100), "bb cc\ndd ee ff\ngg hh")
        let selection = try XCTUnwrap(text.selection(from: CGPoint(x: 85, y: 460), to: CGPoint(x: 60, y: 360)))
        XCTAssertEqual(selection.areas.count, 3)
        XCTAssertEqual(selection.areas[0].minX, 80, accuracy: 0.01)
        XCTAssertEqual(selection.areas[0].width, 50, accuracy: 0.01)
        XCTAssertNil(ScannedText(RecognizedText(), size: pageSize).selection(from: .zero, to: CGPoint(x: 10, y: 10)))
    }

    func testSelectionStaysInColumnAndJoinsSplitRow() {
        let columns = text([("aa", CGPoint(x: 20, y: 450)), ("xx", CGPoint(x: 220, y: 450)), ("bb", CGPoint(x: 20, y: 400)),
                            ("yy", CGPoint(x: 220, y: 400)), ("cc", CGPoint(x: 20, y: 350)), ("zz", CGPoint(x: 220, y: 350))])
        XCTAssertEqual(columns.selection(from: CGPoint(x: 25, y: 460), to: CGPoint(x: 35, y: 360))?.text, "aa\nbb\ncc")
        XCTAssertEqual(columns.selection(from: CGPoint(x: 225, y: 460), to: CGPoint(x: 235, y: 360))?.text, "xx\nyy\nzz")
        // 한 줄이 둘로 나뉘어 읽혀도 한 줄로 칠한다.
        let split = text([("bb", CGPoint(x: 100, y: 452)), ("aa", CGPoint(x: 50, y: 450))])
        let row = split.selection(from: CGPoint(x: 55, y: 460), to: CGPoint(x: 115, y: 460))
        XCTAssertEqual(row?.text, "aa bb")
        XCTAssertEqual(row?.areas.count, 1)
    }

    func testStartAcceptsPointsJustOutsideLine() {
        let text = text([("aa bb", CGPoint(x: 100, y: 450))])
        func start(_ x: CGFloat, _ y: CGFloat) -> CGPoint? { text.start(near: CGPoint(x: x, y: y), reach: 12...30) }
        XCTAssertEqual(start(110, 460), CGPoint(x: 110, y: 460))
        XCTAssertEqual(start(82, 460), CGPoint(x: 100, y: 460))
        XCTAssertEqual(start(168, 460), CGPoint(x: 150, y: 460))
        XCTAssertNil(start(75, 460))
        XCTAssertNil(start(110, 440))
    }

    func testPageCoordinatesRoundTripOnRotatedCroppedPage() throws {
        let page = try XCTUnwrap(ImagePageFactory.makeBlankPage(size: pageSize))
        page.setBounds(CGRect(x: 50, y: 80, width: 300, height: 400), for: .cropBox)
        for rotation in [0, 90, 180, 270] {
            page.rotation = rotation
            let rect = CGRect(x: 30, y: 60, width: 100, height: 20)
            let area = page.pageRect(displayed: rect)
            let center = page.displayedPoint(CGPoint(x: area.midX, y: area.midY))
            XCTAssertEqual(center.x, rect.midX, accuracy: 0.01)
            XCTAssertEqual(center.y, rect.midY, accuracy: 0.01)
        }
    }

    // MARK: - 화면에서 쓰기

    func testHighlightAsksOnceReadsAndCoversWordsAtEveryRotation() throws {
        for rotation in [0, 90, 180, 270] {
            let label = "rotation \(rotation)"
            let (page, point) = try scan(rotation: rotation)
            try show([page])
            let target = model.entries[0].page
            model.toggleTool(.highlight)

            let questions = answering("확인") { drag(on: target, from: point(150, 508), to: point(100, 428)) }
            XCTAssertEqual(questions.count, 1, label)
            XCTAssertTrue(questions.first?.contains("1쪽") == true, "\(questions)")
            let annotation = try XCTUnwrap(target.annotations.first, label)
            XCTAssertTrue(AnnotationFactory.isHighlight(annotation), label)
            XCTAssertEqual(annotation.quadrilateralPoints?.count, 12, label)
            // 그린 글자의 자리(세 줄, 가로 50~187, 세로 420~524)와 맞는가
            let corners = [CGPoint(x: annotation.bounds.minX, y: annotation.bounds.minY),
                           CGPoint(x: annotation.bounds.maxX, y: annotation.bounds.maxY)].map { target.displayedPoint($0) }
            XCTAssertEqual(min(corners[0].x, corners[1].x), 50, accuracy: 6, label)
            XCTAssertEqual(max(corners[0].x, corners[1].x), 187, accuracy: 6, label)
            XCTAssertEqual(min(corners[0].y, corners[1].y), 424, accuracy: 8, label)
            XCTAssertEqual(max(corners[0].y, corners[1].y), 520, accuracy: 8, label)

            // 두 번째부터는 묻지 않고, 끄는 동안에도 보인다.
            model.setTool(.underline)
            XCTAssertTrue(answering("확인") { drag(on: target, from: point(40, 508), to: point(80, 508)) }.isEmpty, label)
            XCTAssertEqual(target.annotations.count, 2, label)
            XCTAssertTrue(AnnotationFactory.isUnderline(try XCTUnwrap(target.annotations.last)), label)
            // 빈 곳에서는 직선이다.
            drag(on: target, from: point(100, 200), to: point(300, 200))
            XCTAssertTrue(AnnotationFactory.isInk(try XCTUnwrap(target.annotations.last)), label)

            let saved = try XCTUnwrap(PDFDocument(data: XCTUnwrap(model.document?.dataRepresentation())))
            XCTAssertEqual(saved.page(at: 0)?.annotations.filter(AnnotationFactory.isMarkup).count, 2, label)
            for _ in 0..<3 { model.undo() }
            XCTAssertTrue(target.annotations.isEmpty, label)
            tearDown()
        }
    }

    func testDecliningDrawsStraightLineAndMenuStartsAgain() throws {
        let (page, point) = try scan()
        try show([page])
        let target = model.entries[0].page
        model.toggleTool(.highlight)
        XCTAssertEqual(answering("취소") { drag(on: target, from: point(60, 508), to: point(180, 508)) }.count, 1)
        XCTAssertTrue(AnnotationFactory.isInk(try XCTUnwrap(target.annotations.first)))
        // 다시 묻지 않는다.
        XCTAssertTrue(answering("취소") { drag(on: target, from: point(60, 468), to: point(180, 468)) }.isEmpty)
        XCTAssertEqual(target.annotations.count, 2)

        XCTAssertEqual(answering("확인") { model.readAllScans() }.count, 1)
        drag(on: target, from: point(60, 508), to: point(180, 508))
        XCTAssertTrue(AnnotationFactory.isHighlight(try XCTUnwrap(target.annotations.last)))
        XCTAssertTrue(answering("확인") { model.readAllScans() }.first?.contains("더 읽을") == true)
    }

    func testSelectToolSelectsCopiesMarksAndFindsScannedText() throws {
        let (first, point) = try scan()
        let (second, _) = try scan()
        try show([first, second])
        let page = model.entries[1].page
        let view = model.pdfView
        view.go(to: page)

        // 누르기만 하면 묻지 않는다.
        XCTAssertTrue(answering("확인") { drag(on: page, from: point(60, 508), to: point(60, 508)) }.isEmpty)
        XCTAssertTrue(answering("확인") { drag(on: page, from: point(45, 508), to: point(80, 508)) }.first?.contains("2쪽") == true)
        XCTAssertEqual(view.scanSelection?.text, "Hello")

        let copy = NSMenuItem(title: "복사", action: #selector(NSText.copy(_:)), keyEquivalent: "")
        XCTAssertTrue(view.validateMenuItem(copy))
        let menu = NSMenu()
        for item in try contextMenu(on: page, at: point(70, 508)).items {
            item.menu?.removeItem(item)
            menu.addItem(item)
        }
        menu.update()
        XCTAssertEqual(menu.items.prefix(4).map(\.title), ["형광펜 칠하기", "밑줄 칠하기", "문서에서 “Hello” 찾기", "복사"])
        XCTAssertTrue(menu.items.prefix(4).allSatisfy(\.isEnabled))

        // 두 번째 페이지에서 골랐으므로 두 번째 결과에서 시작한다.
        menu.performActionForItem(at: 2)
        settle { !self.model.isSearching }
        XCTAssertEqual(model.findQuery, "Hello")
        XCTAssertEqual(model.findMatchCount, 2)
        XCTAssertEqual(model.findMatchPosition, 1)
        XCTAssertNil(view.scanSelection)
        model.closeFind()

        drag(on: page, from: point(45, 508), to: point(80, 508))
        try contextMenu(on: page, at: point(70, 508)).performActionForItem(at: 1)
        XCTAssertTrue(AnnotationFactory.isUnderline(try XCTUnwrap(page.annotations.first)))
        XCTAssertNil(view.scanSelection)
        model.undo()
        XCTAssertTrue(page.annotations.isEmpty)
    }

    func testBlankAndTextPagesNeverAsk() throws {
        try show([try XCTUnwrap(ImagePageFactory.makeBlankPage(size: pageSize)), try textPage()])
        model.toggleTool(.highlight)
        let questions = answering("확인") {
            for entry in model.entries {
                model.pdfView.go(to: entry.page)
                drag(on: entry.page, from: CGPoint(x: 60, y: 508), to: CGPoint(x: 180, y: 508))
            }
            model.readAllScans()
        }
        XCTAssertEqual(questions.count, 1)
        XCTAssertTrue(questions.first?.contains("더 읽을 스캔 페이지가 없습니다") == true)
        XCTAssertTrue(AnnotationFactory.isInk(try XCTUnwrap(model.entries[0].page.annotations.first)))
        XCTAssertTrue(AnnotationFactory.isHighlight(try XCTUnwrap(model.entries[1].page.annotations.first)))
    }

    /// macOS가 먼저 읽은 스캔 페이지는 묻지 않고 바로 칠하고, 직접 읽은 뒤에는 그 결과를 쓴다.
    func testPageReadBySystemIsUsedWithoutAsking() throws {
        let (page, point) = try scan()
        try show([page], isVisible: true)
        let target = model.entries[0].page
        let limit = Date().addingTimeInterval(4)
        while target.string?.isEmpty != false, Date() < limit { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
        guard target.string?.isEmpty == false else { throw XCTSkip("macOS가 스캔 글자를 스스로 읽지 않음") }
        model.toggleTool(.highlight)
        XCTAssertTrue(answering("확인") { drag(on: target, from: point(45, 508), to: point(180, 508)) }.isEmpty)
        XCTAssertTrue(AnnotationFactory.isHighlight(try XCTUnwrap(target.annotations.first)))
    }

    /// 선택한 글자의 우클릭 메뉴 항목이 회색으로 꺼지지 않아야 한다.
    func testContextMenuItemsAreEnabledOnTextPage() throws {
        try show([try textPage()])
        let page = model.entries[0].page
        model.pdfView.setCurrentSelection(page.selection(from: CGPoint(x: 51, y: 508), to: CGPoint(x: 97, y: 508)), animate: false)
        let menu = try contextMenu(on: page, at: CGPoint(x: 70, y: 508))
        menu.update()
        XCTAssertEqual(menu.items.prefix(3).map(\.isEnabled), [true, true, true], "\(menu.items.prefix(3).map(\.title))")
    }

    func testProgressCanBeStopped() {
        _ = NSApplication.shared
        var labels: Set<String> = []
        var finished: [Int] = []
        let timer = Timer(timeInterval: 0.05, repeats: true) { _ in
            MainActor.assumeIsolated {
                guard let views = NSApp.modalWindow?.contentView?.subviews else { return }
                let texts = views.compactMap { ($0 as? NSTextField)?.stringValue }
                labels.formUnion(texts)
                if texts.contains("읽는 중 3/5") { views.compactMap { $0 as? NSButton }.first?.performClick(nil) }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        defer { timer.invalidate() }
        let isFinished = ProgressPanel.runEach("읽는 중", count: 5, over: nil) { index in
            Task.detached {
                try? await Task.sleep(for: .milliseconds(200))
                return index * 10
            }
        } finish: { index, value in
            XCTAssertEqual(value, index * 10)
            finished.append(index)
        }
        XCTAssertFalse(isFinished)
        XCTAssertEqual(finished, [0, 1])
        XCTAssertTrue(labels.isSuperset(of: ["읽는 중 1/5", "읽는 중 2/5", "읽는 중 3/5"]), "\(labels)")
        XCTAssertNil(NSApp.modalWindow)
    }

    // MARK: - 도우미

    /// 나타나는 확인 창마다 `title` 단추를 누르고, 창의 제목을 돌려준다. 진행률 창은 그대로 둔다.
    private func answering(_ title: String, _ action: () -> Void) -> [String] {
        var questions: [String] = []
        let timer = Timer(timeInterval: 0.05, repeats: true) { _ in
            MainActor.assumeIsolated {
                func all(_ view: NSView?) -> [NSView] {
                    guard let view else { return [] }
                    return [view] + view.subviews.flatMap { all($0) }
                }
                let views = all(NSApp.modalWindow?.contentView)
                let buttons = views.compactMap { $0 as? NSButton }
                guard !buttons.contains(where: { $0.title == "멈추기" }),
                      let button = buttons.first(where: { $0.title == title }) else { return }
                questions.append(views.compactMap { ($0 as? NSTextField)?.stringValue }.joined(separator: "\n"))
                button.performClick(nil)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        action()
        timer.invalidate()
        return questions
    }

    private func settle(until condition: () -> Bool = { false }) {
        let limit = Date().addingTimeInterval(condition() ? 0 : 10)
        while !condition(), Date() < limit { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    }

    private func event(_ type: NSEvent.EventType, on page: PDFPage, at point: CGPoint) -> NSEvent {
        let view = model.pdfView
        return NSEvent.mouseEvent(
            with: type, location: view.convert(view.convert(point, from: page), to: nil), modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) ?? NSEvent()
    }

    private func drag(on page: PDFPage, from start: CGPoint, to end: CGPoint) {
        let view = model.pdfView
        view.mouseDown(with: event(.leftMouseDown, on: page, at: start))
        view.mouseDragged(with: event(.leftMouseDragged, on: page, at: CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)))
        view.mouseDragged(with: event(.leftMouseDragged, on: page, at: end))
        view.mouseUp(with: event(.leftMouseUp, on: page, at: end))
    }

    private func contextMenu(on page: PDFPage, at point: CGPoint) throws -> NSMenu {
        try XCTUnwrap(model.pdfView.menu(for: event(.rightMouseDown, on: page, at: point)))
    }

    /// 문서를 보여 주고 시간이 지나면 macOS가 스캔 글자를 스스로 읽기도 하므로, 기다리지 않고 바로 돌아간다.
    private func show(_ pages: [PDFPage], isVisible: Bool = false) throws {
        _ = NSApplication.shared
        let document = PDFDocument()
        for (index, page) in pages.enumerated() { document.insert(page, at: index) }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("PDFEditorTests-\(UUID().uuidString).pdf")
        try XCTUnwrap(document.dataRepresentation()).write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        model = PDFEditorModel()
        model.open(url: url)
        window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 700, height: 900), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = model.pdfView
        if isVisible { window.orderFront(nil) }
        model.pdfView.layoutDocumentView()
        model.pdfView.layoutSubtreeIfNeeded()
    }

    /// 세 줄을 그린다. 화면 방향 좌표로 y가 500, 460, 420인 곳에 놓인다.
    private func drawLines(in context: CGContext) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        for (index, text) in ["Hello world first", "둘째 줄 한글 문장", "third line text"].enumerated() {
            NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 20), .foregroundColor: NSColor.black])
                .draw(at: CGPoint(x: 50, y: 500 - CGFloat(index) * 40))
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    private func page(size: CGSize, rotation: Int = 0, draw: (CGContext) throws -> Void) throws -> PDFPage {
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: size)
        let context = try XCTUnwrap(CGContext(consumer: XCTUnwrap(CGDataConsumer(data: data)), mediaBox: &box, nil))
        context.beginPDFPage(nil)
        try draw(context)
        context.endPDFPage()
        context.closePDF()
        let page = try XCTUnwrap(PDFDocument(data: data as Data)?.page(at: 0)?.copy() as? PDFPage)
        page.rotation = rotation
        return page
    }

    private func textPage() throws -> PDFPage { try page(size: pageSize) { drawLines(in: $0) } }

    /// 글자를 그림으로만 담은 페이지. `point`는 보이는 좌표를 페이지 좌표로 옮긴다.
    private func scan(rotation: Int = 0) throws -> (page: PDFPage, point: (CGFloat, CGFloat) -> CGPoint) {
        let bitmap = try XCTUnwrap(CGContext(
            data: nil, width: 1200, height: 1800, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        bitmap.setFillColor(CGColor(gray: 1, alpha: 1))
        bitmap.fill(CGRect(x: 0, y: 0, width: 1200, height: 1800))
        bitmap.scaleBy(x: 3, y: 3)
        drawLines(in: bitmap)
        let image = try XCTUnwrap(bitmap.makeImage())

        let size = rotation % 180 == 0 ? pageSize : CGSize(width: pageSize.height, height: pageSize.width)
        let transform: CGAffineTransform
        switch rotation {
        case 90: transform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: size.width, ty: 0)
        case 180: transform = CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: size.width, ty: size.height)
        case 270: transform = CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: size.height)
        default: transform = .identity
        }
        let result = try page(size: size, rotation: rotation) {
            $0.concatenate(transform)
            $0.draw(image, in: CGRect(origin: .zero, size: self.pageSize))
        }
        return (result, { CGPoint(x: $0, y: $1).applying(transform) })
    }
}
