import AppKit
import PDFKit
import SwiftUI
import XCTest
@testable import PDFEditor

@MainActor
final class RegressionTests: XCTestCase {
    private let pageSize = CGSize(width: 400, height: 600)

    // MARK: - 페이지 복사

    func testCopiedPageKeepsImageAndShapes() throws {
        let makers: [(String, (PDFPage) throws -> PDFAnnotation)] = [
            ("image", { AnnotationFactory.makeStamp(image: self.redImage(), topLeft: CGPoint(x: 100, y: 400), in: $0, maxWidth: 200) }),
            ("rectangle", { _ in try self.shape(.rectangle) }),
            ("ellipse", { _ in try self.shape(.ellipse) }),
            ("arrow", { _ in try self.shape(.arrow) }),
        ]
        for (name, make) in makers {
            let page = try blankPage()
            let annotation = try make(page)
            if let transformable = annotation as? TransformableAnnotation {
                transformable.rotation = 0.3
                transformable.place(around: transformable.center, on: page)
            }
            page.addAnnotation(annotation)
            let expected = try darkPixels(page)
            XCTAssertGreaterThan(expected, 0, name)

            let copied = try XCTUnwrap(page.copy() as? PDFPage)
            let output = PDFDocument()
            output.insert(copied, at: 0)
            let saved = try XCTUnwrap(PDFDocument(data: XCTUnwrap(output.dataRepresentation())))
            XCTAssertEqual(try darkPixels(XCTUnwrap(saved.page(at: 0))), expected, accuracy: expected / 50 + 5, name)
        }
    }

    func testDuplicateInModelKeepsShape() throws {
        let model = PDFEditorModel()
        model.newBlankDocument()
        let entry = try XCTUnwrap(model.entries.first)
        entry.page.addAnnotation(try shape(.rectangle))
        AnnotationFactory.hideScreenDrawing(on: entry.page)
        model.duplicate([entry])

        let document = try XCTUnwrap(model.document)
        let data = AnnotationFactory.withScreenDrawingVisible(in: document) { document.dataRepresentation() }
        let saved = try XCTUnwrap(PDFDocument(data: XCTUnwrap(data)))
        XCTAssertEqual(saved.pageCount, 2)
        let original = try darkPixels(XCTUnwrap(saved.page(at: 0)))
        XCTAssertGreaterThan(original, 0)
        XCTAssertEqual(try darkPixels(XCTUnwrap(saved.page(at: 1))), original)
    }

    // MARK: - 페이지 다시 그리기

    func testRedrawKeepsCroppedAndRotatedContent() throws {
        for rotation in [0, 90, 180, 270] {
            for crop in [CGRect(origin: .zero, size: pageSize), CGRect(x: 100, y: 300, width: 300, height: 300)] {
                let label = "rotation \(rotation), crop \(crop)"
                let page = try markedPage()
                page.rotation = rotation
                page.setBounds(crop, for: .cropBox)
                let displayed = rotation % 180 == 0 ? crop.size : CGSize(width: crop.height, height: crop.width)
                let expected = try darkCenter(page)

                let fitted = try XCTUnwrap(ImagePageFactory.fittingContent(of: page, to: displayed), label)
                let straightened = try XCTUnwrap(PageDeskew.page(from: page, degrees: 0.0001), label)
                for result in [fitted, straightened] {
                    XCTAssertEqual(result.bounds(for: .cropBox).width, displayed.width, accuracy: 1, label)
                    let center = try darkCenter(result)
                    XCTAssertEqual(center.x, expected.x, accuracy: 0.01, label)
                    XCTAssertEqual(center.y, expected.y, accuracy: 0.01, label)
                }
            }
        }
    }

    func testRedrawDrawsHighlightOnceEvenWhenHiddenOnScreen() throws {
        let page = try blankPage()
        page.addAnnotation(try XCTUnwrap(AnnotationFactory.makeStraightStroke(
            from: CGPoint(x: 100, y: 300), to: CGPoint(x: 300, y: 300), underline: false, color: .red)))
        let expected = try darkest(page)
        AnnotationFactory.hideScreenDrawing(on: page)
        for result in [ImagePageFactory.fittingContent(of: page, to: pageSize), PageDeskew.page(from: page, degrees: 0.0001)] {
            XCTAssertEqual(try darkest(XCTUnwrap(result)), expected, accuracy: 25)
        }
    }

    // MARK: - 글자를 따라가는 형광펜·밑줄

    /// 보이는 방향으로 세 줄이 있는 페이지. `point`는 보이는 좌표를 페이지 좌표로 옮긴다.
    private func linesPage(rotation: Int) throws -> (page: PDFPage, point: (CGFloat, CGFloat) -> CGPoint) {
        let size = rotation % 180 == 0 ? pageSize : CGSize(width: pageSize.height, height: pageSize.width)
        let transform: CGAffineTransform
        switch rotation {
        case 90: transform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: size.width, ty: 0)
        case 180: transform = CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: size.width, ty: size.height)
        case 270: transform = CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: size.height)
        default: transform = .identity
        }
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: size)
        let context = try XCTUnwrap(CGContext(consumer: XCTUnwrap(CGDataConsumer(data: data)), mediaBox: &box, nil))
        context.beginPDFPage(nil)
        context.concatenate(transform)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        for (index, text) in ["Hello world first", "둘째 줄 한글 문장", "third line text"].enumerated() {
            NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 20)])
                .draw(at: CGPoint(x: 50, y: 500 - CGFloat(index) * 40))
        }
        NSGraphicsContext.restoreGraphicsState()
        context.endPDFPage()
        context.closePDF()
        let page = try XCTUnwrap(PDFDocument(data: data as Data)?.page(at: 0)?.copy() as? PDFPage)
        page.rotation = rotation
        return (page, { CGPoint(x: $0, y: $1).applying(transform) })
    }

    func testTextIsDetectedOnlyUnderGlyphLines() throws {
        for rotation in [0, 90, 180, 270] {
            let (page, point) = try linesPage(rotation: rotation)
            let document = PDFDocument()
            document.insert(page, at: 0)
            for (x, y) in [(80, 508), (99, 508), (80, 502), (80, 523)] as [(CGFloat, CGFloat)] {
                XCTAssertEqual(AnnotationFactory.textStart(near: point(x, y), on: page), point(x, y), "\(rotation) \(x),\(y)")
            }
            for (x, y) in [(300, 508), (215, 508), (22, 508), (80, 492), (200, 100)] as [(CGFloat, CGFloat)] {
                XCTAssertNil(AnnotationFactory.textStart(near: point(x, y), on: page), "\(rotation) \(x),\(y)")
            }
        }
    }

    /// 줄 앞에서 시작하면 첫 글자부터, 줄 뒤에서 거꾸로 끌면 마지막 글자까지 칠한다.
    func testMarkupStartsSlightlyOutsideLine() throws {
        for rotation in [0, 90, 180, 270] {
            let (page, point) = try linesPage(rotation: rotation)
            let document = PDFDocument()
            document.insert(page, at: 0)
            for (from, to, expected) in [(30, 97, "Hello"), (45, 97, "Hello"), (190, 154, "first"), (207, 154, "first")] as [(CGFloat, CGFloat, String)] {
                let label = "\(rotation) \(from)"
                let start = try XCTUnwrap(AnnotationFactory.textStart(near: point(from, 508), on: page), label)
                let text = page.selection(from: start, to: point(to, 508))?.string
                XCTAssertEqual(text?.trimmingCharacters(in: .whitespaces), expected, label)
            }
        }
    }

    func testTextMarkupCoversLinesAndSurvivesSaving() throws {
        for rotation in [0, 90, 180, 270] {
            for underline in [false, true] {
                let label = "rotation \(rotation), underline \(underline)"
                let (page, point) = try linesPage(rotation: rotation)
                let document = PDFDocument()
                document.insert(page, at: 0)
                func make(_ start: CGPoint, _ end: CGPoint) -> PDFAnnotation? {
                    AnnotationFactory.makeTextMarkup(on: page, from: start, to: end, underline: underline, color: .red)
                }
                XCTAssertNil(make(point(200, 100), point(300, 100)), label)
                XCTAssertEqual(make(point(70, 508), point(140, 508))?.quadrilateralPoints?.count, 4, label)

                let annotation = try XCTUnwrap(make(point(100, 508), point(90, 428)), label)
                XCTAssertEqual(annotation.quadrilateralPoints?.count, 12, label)
                XCTAssertEqual(make(point(90, 428), point(100, 508))?.bounds, annotation.bounds, label)
                // 첫 줄 앞부분과 줄 사이는 칠하지 않았으므로 잡히지 않는다.
                XCTAssertTrue(AnnotationFactory.isHit(annotation, at: point(150, 508)), label)
                XCTAssertFalse(AnnotationFactory.isHit(annotation, at: point(65, 508)), label)

                page.addAnnotation(annotation)
                let center = try coloredCenter(page)
                let savedDocument = try XCTUnwrap(PDFDocument(data: XCTUnwrap(document.dataRepresentation())))
                let saved = try XCTUnwrap(savedDocument.page(at: 0))
                let reopened = try XCTUnwrap(saved.annotations.first)
                XCTAssertTrue(underline ? AnnotationFactory.isUnderline(reopened) : AnnotationFactory.isHighlight(reopened), label)
                XCTAssertEqual(reopened.quadrilateralPoints?.count, 12, label)
                XCTAssertTrue(AnnotationFactory.isSame(reopened.color, annotation.color), label)
                let savedCenter = try coloredCenter(saved)
                XCTAssertEqual(savedCenter.x, center.x, accuracy: 0.01, label)
                XCTAssertEqual(savedCenter.y, center.y, accuracy: 0.01, label)

                // 어느 방향으로 돌려도 똑바로 놓인 페이지와 같은 자리에 보인다. (밑줄은 글자 아래)
                let (upright, uprightPoint) = try linesPage(rotation: 0)
                let uprightDocument = PDFDocument()
                uprightDocument.insert(upright, at: 0)
                upright.addAnnotation(try XCTUnwrap(AnnotationFactory.makeTextMarkup(
                    on: upright, from: uprightPoint(100, 508), to: uprightPoint(90, 428), underline: underline, color: .red)))
                let expected = try coloredCenter(upright)
                XCTAssertEqual(center.x, expected.x, accuracy: 0.01, label)
                XCTAssertEqual(center.y, expected.y, accuracy: 0.01, label)
            }
        }
    }

    func testTextHighlightColorRoundTrips() {
        for color in [AnnotationFactory.defaultMarkupColor, .yellow, .black] {
            let base = AnnotationFactory.baseColor(ofTextHighlight: AnnotationFactory.textHighlightColor(color))
            XCTAssertTrue(AnnotationFactory.isSame(base, color))
        }
    }

    func testDraggingMarkupFollowsTextOrDrawsStraightLineAndUndoes() throws {
        for (tool, isText) in [(EditTool.highlight, true), (.underline, true), (.highlight, false), (.underline, false)] {
            let (page, point) = try linesPage(rotation: 0)
            let document = PDFDocument()
            document.insert(page, at: 0)
            let model = PDFEditorModel()
            model.open(url: try write(document))
            let target = try XCTUnwrap(model.entries.first).page
            let view = model.pdfView
            view.frame = CGRect(x: 0, y: 0, width: 700, height: 900)
            let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = view
            view.layoutDocumentView()
            view.layoutSubtreeIfNeeded()
            model.toggleTool(tool)

            func mouse(_ type: NSEvent.EventType, _ pagePoint: CGPoint) throws -> NSEvent {
                try XCTUnwrap(NSEvent.mouseEvent(
                    with: type, location: view.convert(view.convert(pagePoint, from: target), to: nil), modifierFlags: [],
                    timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            }
            // 빈 곳에서 시작하면 글자 위에서 끝나도 직선이다.
            let start = isText ? point(100, 508) : point(300, 508), end = point(90, 428)
            view.mouseDown(with: try mouse(.leftMouseDown, start))
            view.mouseDragged(with: try mouse(.leftMouseDragged, point(150, 470)))
            view.mouseDragged(with: try mouse(.leftMouseDragged, end))
            XCTAssertEqual(target.annotations.count, 1)
            view.mouseUp(with: try mouse(.leftMouseUp, end))

            let annotation = try XCTUnwrap(target.annotations.first)
            XCTAssertEqual(target.annotations.count, 1)
            XCTAssertEqual(AnnotationFactory.isMarkup(annotation), isText)
            XCTAssertEqual(AnnotationFactory.isInk(annotation), !isText)
            model.undo()
            XCTAssertTrue(target.annotations.isEmpty)
            model.redo()
            XCTAssertEqual(target.annotations.count, 1)
            window.contentView = nil
            window.close()
        }
    }

    func testContextMenuMarksSelectedTextOnEveryPage() throws {
        let document = PDFDocument()
        for index in 0..<2 { document.insert(try linesPage(rotation: 0).page, at: index) }
        let model = PDFEditorModel()
        model.open(url: try write(document))
        let view = model.pdfView
        view.frame = CGRect(x: 0, y: 0, width: 700, height: 900)
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer {
            window.contentView = nil
            window.close()
        }
        view.layoutDocumentView()
        view.layoutSubtreeIfNeeded()
        let pages = model.entries.map(\.page)
        let titles = ["형광펜 칠하기", "밑줄 칠하기"]

        func menu() throws -> NSMenu {
            let event = try XCTUnwrap(NSEvent.mouseEvent(
                with: .rightMouseDown, location: view.convert(view.convert(CGPoint(x: 80, y: 508), from: pages[0]), to: nil),
                modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            return view.menu(for: event) ?? NSMenu()
        }
        func select(_ lastPage: Int) throws {
            view.setCurrentSelection(try XCTUnwrap(model.document?.selection(
                from: pages[0], at: CGPoint(x: 51, y: 508), to: pages[lastPage], at: CGPoint(x: 90, y: 428))), animate: false)
        }

        for (index, title) in titles.enumerated() {
            for lastPage in [0, 1] {
                try select(lastPage)
                let menu = try menu()
                XCTAssertEqual(menu.items.prefix(2).map(\.title), titles)
                menu.performActionForItem(at: try XCTUnwrap(menu.items.firstIndex { $0.title == title }))

                let counts = lastPage == 0 ? [1, 0] : [1, 1]
                XCTAssertEqual(pages.map(\.annotations.count), counts, title)
                for annotation in pages.flatMap(\.annotations) {
                    XCTAssertEqual(AnnotationFactory.isUnderline(annotation), index == 1)
                    XCTAssertEqual(AnnotationFactory.isHighlight(annotation), index == 0)
                    XCTAssertEqual(annotation.quadrilateralPoints?.count, 12)
                }
                XCTAssertTrue(view.currentSelection?.string?.isEmpty ?? true)
                model.undo()
                XCTAssertEqual(pages.map(\.annotations.count), [0, 0], title)
                model.redo()
                XCTAssertEqual(pages.map(\.annotations.count), counts, title)
                model.undo()
            }
        }

        // 주석을 넣을 수 없는 문서에는 나오지 않는다.
        try select(0)
        view.allowsAnnotationEditing = false
        XCTAssertFalse(try menu().items.contains { titles.contains($0.title) })
        view.allowsAnnotationEditing = true
        view.clearSelection()
        // 선택 없이 우클릭하면 PDFKit이 낱말을 고를 수 있으므로, 선택이 있을 때만 나오는지 본다.
        let shown = try menu().items.contains { titles.contains($0.title) }
        XCTAssertEqual(shown, view.currentSelection?.string?.isEmpty == false)
    }

    func testContextMenuFindsSelectedTextFromSelectedPlace() throws {
        let document = PDFDocument()
        for index in 0..<3 { document.insert(try linesPage(rotation: 0).page, at: index) }
        let model = PDFEditorModel()
        model.open(url: try write(document))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 800), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ContentView(model: model))
        window.orderFront(nil)
        defer { window.close() }
        let view = model.pdfView
        let pages = model.entries.map(\.page)
        func wait(until condition: () -> Bool) {
            let limit = Date().addingTimeInterval(5)
            repeat { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) } while !condition() && Date() < limit
        }
        func fields(in root: NSView?) -> [NSTextField] {
            guard let root else { return [] }
            return ((root as? NSTextField).map { [$0] } ?? []) + root.subviews.flatMap { fields(in: $0) }
        }
        func findItem() throws -> (menu: NSMenu, index: Int)? {
            let event = try XCTUnwrap(NSEvent.mouseEvent(
                with: .rightMouseDown, location: view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil),
                modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            let menu = try XCTUnwrap(view.menu(for: event))
            return menu.items.firstIndex { $0.title.hasPrefix("문서에서 “") }.map { (menu, $0) }
        }
        func find(page: Int, from: CGPoint, to: CGPoint, title: String) throws {
            view.setCurrentSelection(pages[page].selection(from: from, to: to), animate: false)
            let item = try XCTUnwrap(try findItem())
            XCTAssertEqual(item.menu.items[item.index].title, title)
            item.menu.performActionForItem(at: item.index)
            wait { !model.isSearching }
        }
        wait { view.window != nil }

        // 찾기 막대가 닫혀 있을 때: 두 번째 페이지에서 고르면 그 자리가 현재 결과다.
        try find(page: 1, from: CGPoint(x: 51, y: 508), to: CGPoint(x: 97, y: 508), title: "문서에서 “Hello” 찾기")
        XCTAssertTrue(model.isFindPresented)
        XCTAssertEqual(model.findQuery, "Hello")
        XCTAssertEqual(model.findMatchCount, 3)
        XCTAssertEqual(model.findMatchPosition, 1)
        XCTAssertTrue(view.currentSelection?.pages.first === pages[1])
        wait { fields(in: window.contentView).contains { $0.stringValue == "Hello" } }
        XCTAssertTrue(fields(in: window.contentView).contains { $0.stringValue == "Hello" })
        model.findNext()
        XCTAssertEqual(model.findMatchPosition, 2)

        // 열려 있을 때: 검색 칸의 글자도 바뀌고, 여러 줄은 한 줄로, 메뉴의 긴 글자는 줄여 보인다.
        try find(page: 2, from: CGPoint(x: 51, y: 508), to: CGPoint(x: 184, y: 468), title: "문서에서 “Hello world first 둘째…” 찾기")
        XCTAssertEqual(model.findQuery, "Hello world first 둘째 줄 한글 문장")
        XCTAssertEqual(model.findMatchCount, 3)
        XCTAssertEqual(model.findMatchPosition, 2)
        wait { fields(in: window.contentView).contains { $0.stringValue == model.findQuery } }
        XCTAssertTrue(fields(in: window.contentView).contains { $0.stringValue == model.findQuery })

        // 같은 글자를 다른 자리에서 다시 찾아도 그 자리에서 시작한다.
        try find(page: 0, from: CGPoint(x: 51, y: 508), to: CGPoint(x: 184, y: 468), title: "문서에서 “Hello world first 둘째…” 찾기")
        XCTAssertEqual(model.findMatchPosition, 0)

        // 찾기는 문서를 바꾸지 않으므로 주석이 제한돼도 나오고, 여러 페이지에 걸친 선택에는 나오지 않는다.
        view.allowsAnnotationEditing = false
        XCTAssertNotNil(try findItem())
        view.setCurrentSelection(try XCTUnwrap(model.document?.selection(
            from: pages[0], at: CGPoint(x: 51, y: 508), to: pages[1], at: CGPoint(x: 90, y: 428))), animate: false)
        XCTAssertNil(try findItem())
    }

    /// 주석이 있을 때와 없을 때 달라진 부분의 중심. 좌표는 0~1이다.
    private func coloredCenter(_ page: PDFPage) throws -> CGPoint {
        var painted: [Int] = []
        try scan(page) { _, _, value in painted.append(value) }
        let annotations = page.annotations
        annotations.forEach { page.removeAnnotation($0) }
        defer { annotations.forEach { page.addAnnotation($0) } }

        var x = 0.0, y = 0.0, count = 0.0, index = 0
        try scan(page) { px, py, value in
            // 얇은 선의 흐린 가장자리가 결과를 좌우하지 않게, 달라진 정도만큼 센다.
            let weight = Double(abs(value - painted[index]))
            x += px * weight
            y += py * weight
            count += weight
            index += 1
        }
        XCTAssertGreaterThan(count, 0)
        return CGPoint(x: x / max(count, 1), y: y / max(count, 1))
    }

    // MARK: - 지나치게 큰 스캔

    func testOversizedScanIsDetected() throws {
        let portrait = CGSize(width: 1240, height: 1754)
        let landscape = CGSize(width: 1754, height: 1240)
        for (size, rotation, isLandscape) in [(portrait, 0, false), (landscape, 0, true), (portrait, 90, true)] {
            let page = try scannedPage(size, pixels: size)
            page.rotation = rotation
            XCTAssertTrue(OversizedPage.isOversized(page))
            // 다른 문서에 추가하는 페이지는 복사본이다.
            XCTAssertTrue(OversizedPage.isOversized(try XCTUnwrap(page.copy() as? PDFPage)))
            let a4 = OversizedPage.a4Size(for: page)
            XCTAssertEqual(a4.width, isLandscape ? 841.9 : 595.3, accuracy: 0.1)
            XCTAssertEqual(a4.height, isLandscape ? 595.3 : 841.9, accuracy: 0.1)
        }
    }

    func testOrdinaryAndTrulyLargePagesAreNotDetected() throws {
        let pixels = CGSize(width: 1240, height: 1754)
        // 해상도가 올바른 A4 스캔, 해상도가 올바른 포스터, 이미지가 없는 큰 도면
        XCTAssertFalse(OversizedPage.isOversized(try scannedPage(CGSize(width: 595, height: 842), pixels: pixels)))
        XCTAssertFalse(OversizedPage.isOversized(try scannedPage(CGSize(width: 2384, height: 3370), pixels: pixels)))
        XCTAssertFalse(OversizedPage.isOversized(try XCTUnwrap(
            ImagePageFactory.makeBlankPage(size: CGSize(width: 2480, height: 3507)))))
    }

    func testOpeningOversizedScanOffersPaperFit() throws {
        let pixels = CGSize(width: 1240, height: 1754)
        let document = PDFDocument()
        document.insert(try blankPage(), at: 0)
        document.insert(try scannedPage(pixels, pixels: pixels), at: 1)
        let url = try write(document)

        let kept = PDFEditorModel()
        answerPaperFit("그대로 두기") { kept.open(url: url) }
        XCTAssertFalse(kept.isEdited)
        XCTAssertEqual(kept.entries[1].page.bounds(for: .mediaBox).width, 1240, accuracy: 1)

        let model = PDFEditorModel()
        answerPaperFit("A4로 맞추기") { model.open(url: url) }
        XCTAssertTrue(model.isEdited)
        XCTAssertEqual(model.selectedIndex, 0)
        XCTAssertEqual(model.entries[0].page.bounds(for: .mediaBox).size, pageSize)
        let fitted = model.entries[1].page
        XCTAssertEqual(fitted.bounds(for: .mediaBox).width, 595.3, accuracy: 0.1)
        XCTAssertEqual(fitted.bounds(for: .mediaBox).height, 841.9, accuracy: 0.1)
        XCTAssertGreaterThan(try darkPixels(fitted), 0)
        XCTAssertFalse(OversizedPage.isOversized(fitted))

        model.undo()
        XCTAssertFalse(model.isEdited)
        XCTAssertEqual(model.entries[1].page.bounds(for: .mediaBox).width, 1240, accuracy: 1)
        model.clearRecoveryAfterDiscard()
    }

    /// `pixels` 크기의 이미지 한 장으로 채운 페이지
    private func scannedPage(_ size: CGSize, pixels: CGSize) throws -> PDFPage {
        let bitmap = try XCTUnwrap(CGContext(
            data: nil, width: Int(pixels.width), height: Int(pixels.height), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        bitmap.setFillColor(CGColor(gray: 1, alpha: 1))
        bitmap.fill(CGRect(origin: .zero, size: pixels))
        bitmap.setFillColor(CGColor(gray: 0, alpha: 1))
        bitmap.fill(CGRect(x: 200, y: 300, width: 400, height: 200))
        let image = try XCTUnwrap(bitmap.makeImage())

        var box = CGRect(origin: .zero, size: size)
        let data = NSMutableData()
        let consumer = try XCTUnwrap(CGDataConsumer(data: data as CFMutableData))
        let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        context.draw(image, in: box)
        context.endPDFPage()
        context.closePDF()
        let document = try XCTUnwrap(PDFDocument(data: data as Data))
        return try XCTUnwrap(document.page(at: 0)?.copy() as? PDFPage)
    }

    private func answerPaperFit(_ title: String, _ action: () -> Void) {
        var answered = false
        let timer = Timer(timeInterval: 0.02, repeats: true) { _ in
            MainActor.assumeIsolated {
                guard !answered, let window = NSApp.modalWindow else { return }
                answered = true
                var views = [window.contentView].compactMap { $0 }
                var button: NSButton?
                while let view = views.popLast(), button == nil {
                    if let found = view as? NSButton, found.title == title { button = found }
                    views += view.subviews
                }
                guard let button else {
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

    // MARK: - 양식

    func testFormInputMarksDocumentEditedUntilReverted() throws {
        let model = PDFEditorModel()
        model.open(url: try write(formDocument()))
        XCTAssertFalse(model.isEdited)
        let widgets = try XCTUnwrap(model.entries.first).page.annotations

        let text = try XCTUnwrap(widgets.first { $0.widgetFieldType == .text })
        let original = text.widgetStringValue
        text.widgetStringValue = "입력"
        model.refreshFormEdited()
        XCTAssertTrue(model.isEdited)
        XCTAssertTrue(model.canSave)
        text.widgetStringValue = original ?? ""
        text.widgetStringValue = original
        model.refreshFormEdited()
        XCTAssertFalse(model.isEdited)
        model.clearRecoveryAfterDiscard()
    }

    /// PDFKit이 양식 입력 때 보내는 알림이 모델까지 전달되는지 확인한다.
    func testFormNotificationsMarkDocumentEdited() async throws {
        for typesText in [true, false] {
            let model = PDFEditorModel()
            model.open(url: try write(formDocument()))
            // 알림을 기다리는 Task가 시작될 시간을 준다.
            try await Task.sleep(for: .milliseconds(100))
            let widgets = try XCTUnwrap(model.entries.first).page.annotations
            if typesText {
                let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 50, height: 20))
                try XCTUnwrap(widgets.first { $0.widgetFieldType == .text }).widgetStringValue = "입력"
                NotificationCenter.default.post(name: NSText.didChangeNotification, object: editor)
                try await Task.sleep(for: .milliseconds(200))
                XCTAssertFalse(model.isEdited, "다른 입력 칸의 알림에는 반응하지 않아야 한다.")
                model.pdfView.addSubview(editor)
                NotificationCenter.default.post(name: NSText.didChangeNotification, object: editor)
            }
            else {
                try XCTUnwrap(widgets.first { $0.widgetFieldType == .button }).buttonWidgetState = .onState
                NotificationCenter.default.post(name: .PDFViewAnnotationHit, object: model.pdfView)
            }
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertTrue(model.isEdited, typesText ? "text" : "checkbox")
            model.clearRecoveryAfterDiscard()
        }
    }

    // MARK: - 편집 권한

    func testRestrictedDocumentIsReported() throws {
        let document = PDFDocument()
        document.insert(try blankPage(), at: 0)
        let noPermissions = try XCTUnwrap(PDFAccessPermissions(rawValue: 0))
        let data = try XCTUnwrap(document.dataRepresentation(options: [
            PDFDocumentWriteOption.ownerPasswordOption: "owner",
            PDFDocumentWriteOption.userPasswordOption: "",
            PDFDocumentWriteOption.accessPermissionsOption: NSNumber(value: noPermissions.rawValue),
        ]))
        let model = PDFEditorModel()
        model.open(url: try write(XCTUnwrap(PDFDocument(data: data)), raw: data))
        XCTAssertTrue(model.isEditingRestricted)
        XCTAssertFalse(model.pdfView.allowsAnnotationEditing)

        // 막힌 편집은 안내 창을 띄우고 기록을 남기지 않아야 한다.
        let entry = try XCTUnwrap(model.entries.first)
        for action in [{ model.rotateRight(entry) }, { model.duplicate([entry]) },
                       { model.addBlankPage(relativeTo: entry, below: true) }, { model.setTool(.text) },
                       { model.addPageDecoration(.number, text: "", size: 12, opacity: 1, start: 1, allPages: true) }] {
            var alerts = 0
            let timer = Timer(timeInterval: 0.05, repeats: true) { _ in
                MainActor.assumeIsolated {
                    if NSApp.modalWindow != nil {
                        alerts += 1
                        NSApp.abortModal()
                    }
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            action()
            timer.invalidate()
            XCTAssertGreaterThan(alerts, 0)
        }
        XCTAssertFalse(model.isEdited)
        XCTAssertFalse(model.canUndo)
        XCTAssertEqual(model.entries.count, 1)
        XCTAssertEqual(model.tool, .select)
    }

    func testOrdinaryDocumentIsNotRestricted() throws {
        let model = PDFEditorModel()
        model.newBlankDocument()
        XCTAssertFalse(model.isEditingRestricted)
        model.rotateRight(try XCTUnwrap(model.entries.first))
        XCTAssertTrue(model.isEdited)
        model.clearRecoveryAfterDiscard()
    }

    // MARK: - 용량 줄이기

    func testCompressionShrinksImagesAndKeepsEverythingElse() throws {
        for (type, properties) in [(NSBitmapImageRep.FileType.jpeg, [NSBitmapImageRep.PropertyKey.compressionFactor: 0.95]), (.png, [:])] {
            let document = PDFDocument()
            document.insert(try photoPage(type, properties: properties), at: 0)
            document.insert(try textPage("compress me"), at: 1)
            let link = PDFAnnotation(bounds: CGRect(x: 10, y: 10, width: 80, height: 20), forType: .link, withProperties: nil)
            link.url = URL(string: "https://example.com")
            try XCTUnwrap(document.page(at: 1)).addAnnotation(link)
            let data = try XCTUnwrap(document.dataRepresentation())

            var previous = data.count
            for strength in CompressionStrength.allCases {
                let compressed = PDFCompressor.compressedData(from: data, strength: strength)
                XCTAssertLessThan(compressed.count, previous, "\(type.rawValue) \(strength)")
                previous = compressed.count
                let reopened = try XCTUnwrap(PDFDocument(data: compressed))
                XCTAssertEqual(reopened.pageCount, 2)
                let page = try XCTUnwrap(reopened.page(at: 1))
                XCTAssertTrue(page.string?.contains("compress me") == true)
                XCTAssertEqual(page.annotations.first?.url, link.url)
                XCTAssertLessThan(try difference(XCTUnwrap(reopened.page(at: 0)), XCTUnwrap(document.page(at: 0))), 12)
            }
            // 압축된 목차(xref stream)를 쓴 결과 파일도 다시 읽을 수 있어야 한다.
            let low = PDFCompressor.compressedData(from: data, strength: .low)
            XCTAssertLessThan(PDFCompressor.compressedData(from: low, strength: .high).count, low.count)
        }
    }

    func testCompressionLeavesUnsupportedDataUntouched() throws {
        let document = PDFDocument()
        document.insert(try textPage("no images"), at: 0)
        let data = try XCTUnwrap(document.dataRepresentation())
        XCTAssertEqual(PDFCompressor.compressedData(from: data, strength: .high), data)
        let garbage = Data("%PDF-1.4 broken startxref 99999".utf8)
        XCTAssertEqual(PDFCompressor.compressedData(from: garbage, strength: .high), garbage)
        let truncated = data.prefix(data.count / 2)
        XCTAssertEqual(PDFCompressor.compressedData(from: Data(truncated), strength: .high), Data(truncated))
    }

    func testCompressionReportsProgressUpToCompletion() throws {
        let document = PDFDocument()
        for index in 0..<3 { document.insert(try photoPage(.jpeg, properties: [.compressionFactor: 0.95], seed: UInt32(index + 1)), at: index) }
        let data = try XCTUnwrap(document.dataRepresentation())
        let lock = NSLock()
        var reports: [Double] = []
        let compressed = PDFCompressor.compressedData(from: data, strength: .medium) { value in
            lock.withLock { reports.append(value) }
        }
        XCTAssertLessThan(compressed.count, data.count)
        XCTAssertEqual(reports.count, 3)
        XCTAssertEqual(try XCTUnwrap(reports.max()), 0.95, accuracy: 0.001)
        XCTAssertTrue(reports.allSatisfy { $0 > 0 && $0 < 1 })
    }

    /// 오래 걸리는 작업 중에도 메인 스레드가 움직이고, 창에 퍼센트가 표시되어야 한다.
    func testProgressPanelShowsPercentWhileMainThreadStaysAlive() throws {
        _ = NSApplication.shared
        var texts: Set<String> = []
        var workedOnMain = true
        var snapshot: Data?
        let timer = Timer(timeInterval: 0.05, repeats: true) { _ in
            MainActor.assumeIsolated {
                guard let view = NSApp.modalWindow?.contentView else { return }
                for case let label as NSTextField in view.subviews { texts.insert(label.stringValue) }
                if snapshot == nil, texts.count > 2, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                    view.cacheDisplay(in: view.bounds, to: rep)
                    snapshot = rep.representation(using: .png, properties: [:])
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        defer { timer.invalidate() }
        let result = ProgressPanel.run("작업 중…", over: nil) { report -> Int in
            workedOnMain = Thread.isMainThread
            for step in 1...10 {
                Thread.sleep(forTimeInterval: 0.12)
                report(Double(step) / 10)
                report(0) // 늦게 도착한 작은 값은 무시한다.
            }
            return 42
        }
        XCTAssertEqual(result, 42)
        XCTAssertFalse(workedOnMain)
        XCTAssertGreaterThanOrEqual(texts.count, 4, "\(texts)")
        XCTAssertTrue(texts.contains("작업 중… 50%"), "\(texts)")
        XCTAssertFalse(texts.contains("작업 중… 0%"))
        XCTAssertNil(NSApp.modalWindow)
        if let path = ProcessInfo.processInfo.environment["PROGRESS_SNAPSHOT"] {
            try snapshot?.write(to: URL(fileURLWithPath: path))
        }
    }

    func testProgressPanelIsSkippedForQuickWork() {
        _ = NSApplication.shared
        XCTAssertEqual(ProgressPanel.run("작업 중…", over: nil) { _ in 7 }, 7)
        XCTAssertNil(NSApp.modalWindow)
    }

    // MARK: - 워터마크 / 페이지 번호

    func testWatermarkOpacityIsAppliedAndSurvivesSaving() throws {
        let model = PDFEditorModel()
        model.newBlankDocument()
        model.addPageDecoration(.watermark, text: "MMM", size: 80, opacity: 0.1, start: 1, allPages: true)
        let page = try XCTUnwrap(model.entries.first).page
        XCTAssertEqual(try darkest(page), 230, accuracy: 6)

        // 저장본을 앱이 아닌 뷰어처럼 그대로 그려도, 앱에서 다시 열어도 같아야 한다.
        let saved = try XCTUnwrap(PDFDocument(data: XCTUnwrap(model.document?.dataRepresentation())))
        XCTAssertEqual(try darkest(XCTUnwrap(saved.page(at: 0))), 230, accuracy: 6)
        AnnotationFactory.prepareScreenDrawing(in: saved)
        let label = try XCTUnwrap(saved.page(at: 0)?.annotations.first as? PageLabelAnnotation)
        XCTAssertEqual(label.contents, "MMM")
        XCTAssertEqual(label.fontSize, 80)
        XCTAssertEqual(label.opacity, 0.1, accuracy: 0.001)
        XCTAssertEqual(try darkest(XCTUnwrap(saved.page(at: 0))), 230, accuracy: 6)
        XCTAssertEqual(saved.page(at: 0)?.annotations.count, 1)

        // 페이지를 복제해도 투명도가 유지된다.
        let copied = try XCTUnwrap(page.copy() as? PDFPage)
        let holder = PDFDocument()
        holder.insert(copied, at: 0)
        XCTAssertEqual(try darkest(copied), 230, accuracy: 6)
        model.clearRecoveryAfterDiscard()
    }

    func testPageNumberIsUprightAtBottomCenterOnRotatedPages() throws {
        var reference: Int?
        for rotation in [0, 90, 180, 270] {
            let document = PDFDocument()
            let page = try blankPage()
            page.rotation = rotation
            page.setBounds(CGRect(x: 50, y: 100, width: 320, height: 450), for: .cropBox)
            document.insert(page, at: 0)
            let model = PDFEditorModel()
            model.open(url: try write(document))
            model.addPageDecoration(.number, text: "", size: 30, opacity: 1, start: 1_234_567, allPages: true)

            let saved = try XCTUnwrap(PDFDocument(data: XCTUnwrap(model.document?.dataRepresentation())))
            for result in [try XCTUnwrap(model.entries.first).page, try XCTUnwrap(saved.page(at: 0))] {
                var box = (left: 1.0, right: 0.0, bottom: 1.0, top: 0.0)
                var count = 0
                // scan의 y는 위쪽이 0이다.
                try scan(result) { x, y, value in
                    guard value < 128 else { return }
                    box = (min(box.left, x), max(box.right, x), min(box.bottom, 1 - y), max(box.top, 1 - y))
                    count += 1
                }
                let size = result.displayedSize
                XCTAssertEqual((box.left + box.right) / 2, 0.5, accuracy: 0.02, "rotation \(rotation)")
                XCTAssertEqual((box.bottom + box.top) / 2 * size.height, 46, accuracy: 8, "rotation \(rotation)")
                XCTAssertGreaterThan((box.right - box.left) * size.width, (box.top - box.bottom) * size.height * 3, "rotation \(rotation)")
                if let reference { XCTAssertEqual(count, reference, accuracy: reference / 10) }
                else { reference = count }
            }
            model.clearRecoveryAfterDiscard()
        }
    }

    /// 자르거나 회전한 페이지에서 바로 그린 결과와 저장본의 위치가 같아야 한다.
    func testStampsAndShapesKeepPositionOnCroppedRotatedPages() throws {
        for rotation in [0, 90, 180, 270] {
            for usesImage in [true, false] {
                let page = try blankPage()
                page.rotation = rotation
                page.setBounds(CGRect(x: 50, y: 100, width: 320, height: 450), for: .cropBox)
                let annotation = try usesImage
                    ? AnnotationFactory.makeStamp(image: redImage(), topLeft: CGPoint(x: 80, y: 300), in: page, maxWidth: 100)
                    : XCTUnwrap(AnnotationFactory.makeShape(.rectangle, from: CGPoint(x: 80, y: 240), to: CGPoint(x: 180, y: 300),
                                                            color: .black, width: 2, fill: .black))
                page.addAnnotation(annotation)
                let document = PDFDocument()
                document.insert(page, at: 0)
                let saved = try XCTUnwrap(PDFDocument(data: XCTUnwrap(document.dataRepresentation())))
                let live = try darkCenter(page)
                let stored = try darkCenter(XCTUnwrap(saved.page(at: 0)))
                XCTAssertEqual(live.x, stored.x, accuracy: 0.01, "rotation \(rotation)")
                XCTAssertEqual(live.y, stored.y, accuracy: 0.01, "rotation \(rotation)")
            }
        }
    }

    /// 객체 스트림 안의 값을 참조하는 PDF 1.5 형식도 읽을 수 있어야 한다.
    func testCompressionReadsObjectStreams() throws {
        let side = 400
        var pixels = Data(capacity: side * side * 3)
        for y in 0..<side { for x in 0..<side { pixels.append(contentsOf: [UInt8(x * 255 / side), UInt8(y * 255 / side), 128]) } }
        var file = Data("%PDF-1.5\n".utf8)
        var offsets: [Int: Int] = [:]
        func add(_ number: Int, _ dictionary: String, _ stream: Data? = nil) {
            offsets[number] = file.count
            file.append(Data("\(number) 0 obj\n\(dictionary)\n".utf8))
            if let stream { file.append(Data("stream\n".utf8) + stream + Data("\nendstream\n".utf8)) }
            file.append(Data("endobj\n".utf8))
        }
        add(3, "<</Type/Page/Parent 7 0 R/MediaBox[0 0 200 200]/Contents 4 0 R/Resources<</XObject<</I 5 0 R>>>>>>")
        let content = Data("200 0 0 200 0 0 cm /I Do".utf8)
        add(4, "<</Length \(content.count)>>", content)
        // 너비, 색 공간, 길이가 모두 객체 스트림(2번) 안에 있다.
        add(5, "<</Type/XObject/Subtype/Image/Width 8 0 R/Height \(side)/BitsPerComponent 8/ColorSpace 9 0 R/Length 10 0 R>>", pixels)
        let values = ["<</Type/Catalog/Pages 7 0 R>>", "<</Type/Pages/Count 1/Kids[3 0 R]>>", "\(side)", "/DeviceRGB", "\(pixels.count)"]
        var header = "", body = ""
        for (index, value) in values.enumerated() {
            header += "\(index + 6) \(body.utf8.count) "
            body += value + " "
        }
        add(2, "<</Type/ObjStm/N 5/First \(header.utf8.count)/Length \((header + body).utf8.count)>>", Data((header + body).utf8))
        let start = file.count
        var table: [UInt8] = []
        for number in 0...11 {
            let entry: (Int, Int, Int)
            if let offset = offsets[number] { entry = (1, offset, 0) }
            else if (6...10).contains(number) { entry = (2, 2, number - 6) }
            else if number == 11 { entry = (1, start, 0) }
            else { entry = (0, 0, 0) }
            table += [UInt8(entry.0), UInt8(entry.1 >> 16 & 255), UInt8(entry.1 >> 8 & 255), UInt8(entry.1 & 255), UInt8(entry.2)]
        }
        offsets[11] = start
        file.append(Data("11 0 obj\n<</Type/XRef/Size 12/W[1 3 1]/Root 6 0 R/Length \(table.count)>>\nstream\n".utf8))
        file.append(contentsOf: table)
        file.append(Data("\nendstream\nendobj\nstartxref\n\(start)\n%%EOF\n".utf8))

        let original = try XCTUnwrap(PDFDocument(data: file))
        let compressed = PDFCompressor.compressedData(from: file, strength: .medium)
        XCTAssertLessThan(compressed.count, file.count / 4)
        let reopened = try XCTUnwrap(PDFDocument(data: compressed))
        XCTAssertLessThan(try difference(XCTUnwrap(reopened.page(at: 0)), XCTUnwrap(original.page(at: 0))), 6)
    }

    func testPageLabelCanBeEditedAndUndone() throws {
        let label = PageLabelAnnotation(text: "초안", center: CGPoint(x: 200, y: 300), color: .black, fontSize: 40, opacity: 0.3, angle: 90)
        let before = AnnotationFactory.snapshot(of: label)
        var after = before
        after.contents = "최종본"
        after.size = 60
        after.bounds = label.bounds(for: "최종본", fontSize: 60)
        AnnotationFactory.apply(after, to: label)
        XCTAssertEqual(label.contents, "최종본")
        XCTAssertEqual(label.fontSize, 60)
        XCTAssertEqual(label.bounds.midX, 200, accuracy: 0.5)
        XCTAssertGreaterThan(label.bounds.height, label.bounds.width)
        AnnotationFactory.apply(before, to: label)
        XCTAssertEqual(label.contents, "초안")
        XCTAssertEqual(label.fontSize, 40)
        XCTAssertEqual(label.bounds, before.bounds)
    }

    // MARK: - 메모리

    /// 앱의 알림 작업이 뷰를 붙잡지 않는지 확인한다.
    /// macOS 27.2의 PDFKit은 문서를 연 뷰의 배율을 바꾸거나 이동하면 스스로 뷰를 해제하지 않으므로, 문서 없이 검사한다.
    func testNotificationTasksDoNotRetainView() async throws {
        weak var model: PDFEditorModel?
        weak var view: AnnotatingPDFView?
        var holder: PDFEditorModel? = PDFEditorModel()
        autoreleasepool {
            holder?.pdfView.prepareScreenStrokes()
            model = holder
            view = holder?.pdfView
        }
        // 알림을 기다리는 작업이 모두 시작된 뒤에 놓는다.
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertNotNil(view)
        autoreleasepool { holder = nil }
        for _ in 0..<30 where view != nil { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertNil(model)
        XCTAssertNil(view)
    }

    // MARK: - 같은 파일 / 글자 칸 실행 취소 / 썸네일

    func testSameFileIsRecognizedThroughLinks() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("PDFEditorTests-\(UUID().uuidString)")
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: folder) }
        let file = folder.appendingPathComponent("a.pdf")
        let other = folder.appendingPathComponent("b.pdf")
        let link = folder.appendingPathComponent("link.pdf")
        let hard = folder.appendingPathComponent("hard.pdf")
        try Data("same".utf8).write(to: file)
        try Data("same".utf8).write(to: other)
        try manager.createSymbolicLink(at: link, withDestinationURL: file)
        try manager.linkItem(at: file, to: hard)
        XCTAssertTrue(file.isSameFile(as: file))
        XCTAssertTrue(file.isSameFile(as: link))
        XCTAssertTrue(file.isSameFile(as: hard))
        XCTAssertFalse(file.isSameFile(as: other))
        // 아직 없는 파일(새 이름으로 저장할 위치)도 비교할 수 있어야 한다.
        XCTAssertFalse(file.isSameFile(as: folder.appendingPathComponent("new.pdf")))
    }

    func testOpeningSameFileTwiceKeepsOneTab() throws {
        _ = NSApplication.shared
        let coordinator = DocumentCoordinator()
        func windows() -> [NSWindow] { NSApp.windows.filter { $0.delegate === coordinator && $0.isVisible } }
        defer { windows().forEach { $0.close() } }
        let first = PDFDocument()
        first.insert(try blankPage(), at: 0)
        let second = PDFDocument()
        second.insert(try blankPage(), at: 0)
        let firstURL = try write(first)
        let secondURL = try write(second)

        coordinator.open(firstURL, in: nil)
        XCTAssertEqual(windows().count, 1)
        coordinator.open(secondURL, in: nil)
        XCTAssertEqual(windows().count, 2)
        coordinator.open(firstURL, in: nil)
        XCTAssertEqual(windows().count, 2)
    }

    func testUndoInTextFieldRevertsTypingOnly() throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        // 찾기 칸과 같은 SwiftUI TextField로 확인한다.
        window.contentView = NSHostingView(rootView: TypingField())
        window.orderFrontRegardless()
        defer { window.close() }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        func field(in view: NSView?) -> NSTextField? {
            guard let view else { return nil }
            return (view as? NSTextField) ?? view.subviews.lazy.compactMap { field(in: $0) }.first
        }
        window.makeFirstResponder(try XCTUnwrap(field(in: window.contentView)))
        let editor = try XCTUnwrap(TextUndo.editor(in: window))
        editor.insertText("hello", replacementRange: editor.selectedRange())
        XCTAssertEqual(editor.string, "hello")
        // 한 번의 이벤트가 끝나야 실행 취소 묶음이 닫힌다.
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
        XCTAssertTrue(TextUndo.undo(in: window))
        XCTAssertEqual(editor.string, "")
        XCTAssertTrue(TextUndo.redo(in: window))
        XCTAssertEqual(editor.string, "hello")
        XCTAssertTrue(TextUndo.undo(in: window))
        // 되돌릴 글자가 없어도 문서 편집으로 넘어가지 않는다.
        XCTAssertTrue(TextUndo.undo(in: window))

        // 글자 칸을 벗어나면 문서 편집이 취소되어야 한다.
        window.makeFirstResponder(nil)
        XCTAssertFalse(TextUndo.undo(in: window))
        XCTAssertFalse(TextUndo.redo(in: window))
    }

    func testListThumbnailsAreSmallAndFollowPageChanges() throws {
        for (rotation, size) in [(0, CGSize(width: 595, height: 842)), (90, CGSize(width: 595, height: 842)), (0, CGSize(width: 3000, height: 200))] {
            let document = PDFDocument()
            let page = try XCTUnwrap(ImagePageFactory.makeBlankPage(size: size))
            page.rotation = rotation
            document.insert(page, at: 0)
            let entry = PageEntry(page: page)
            let image = PageThumbnails.image(for: entry)
            let shown = page.displayedSize
            XCTAssertLessThanOrEqual(image.size.width, PageThumbnails.rowSize.width + 10)
            XCTAssertLessThanOrEqual(image.size.height, PageThumbnails.rowSize.height + 10)
            XCTAssertEqual(image.size.width > image.size.height, shown.width > shown.height)
            let bytes = image.representations.reduce(0) { $0 + $1.pixelsWide * $1.pixelsHigh * 4 }
            XCTAssertLessThan(bytes, 1_500_000)
            // 같은 상태면 다시 그리지 않고, 페이지가 바뀌면 새로 그린다.
            XCTAssertTrue(PageThumbnails.image(for: entry) === image)
            entry.revision += 1
            XCTAssertNil(PageThumbnails.cachedImage(for: entry))
            XCTAssertFalse(PageThumbnails.image(for: entry) === image)
        }
    }

    /// 목록을 넓혀 썸네일이 커지면 이미지도 그만큼 큰 해상도로 그려야 한다.
    func testThumbnailImageSizeFollowsRowHeight() throws {
        XCTAssertEqual(PageThumbnails.imageHeight(forRowHeight: 100), 180)
        XCTAssertEqual(PageThumbnails.imageHeight(forRowHeight: 188), 180)
        XCTAssertEqual(PageThumbnails.imageHeight(forRowHeight: 250), 360)
        XCTAssertEqual(PageThumbnails.imageHeight(forRowHeight: 528), 540)
        XCTAssertEqual(PageThumbnails.imageHeight(forRowHeight: 540), 540)

        let entry = PageEntry(page: try blankPage())
        let small = PageThumbnails.image(for: entry)
        let large = PageThumbnails.image(for: entry, height: 540)
        XCTAssertGreaterThan(large.size.height, small.size.height * 2.5)
        // 큰 이미지를 그려도 내보내기 창 등에서 쓰는 작은 이미지는 그대로여야 한다.
        XCTAssertTrue(PageThumbnails.image(for: entry) === small)
        XCTAssertTrue(PageThumbnails.cachedImage(for: entry) === large)
        entry.revision += 1
        XCTAssertNil(PageThumbnails.cachedImage(for: entry))
    }

    /// 목록을 넓히면 최대 너비까지 썸네일이 계속 커지고, 좁히면 행 높이도 줄어 썸네일 사이가 벌어지지 않아야 한다.
    /// 회전하면 세로와 가로 페이지 모두 행 높이가 새 방향을 따라야 한다.
    func testThumbnailRowHeightFollowsListWidth() throws {
        _ = NSApplication.shared
        let document = PDFDocument()
        for (index, size) in [CGSize(width: 595, height: 842), CGSize(width: 960, height: 540)].enumerated() {
            document.insert(try XCTUnwrap(ImagePageFactory.makeBlankPage(size: size)), at: index)
        }
        let model = PDFEditorModel()
        model.open(url: try write(document))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ThumbnailSidebar(model: model))
        window.orderFrontRegardless()
        defer {
            window.close()
            model.clearRecoveryAfterDiscard()
        }
        func table(in view: NSView?) -> NSTableView? {
            guard let view else { return nil }
            return (view as? NSTableView) ?? view.subviews.lazy.compactMap { table(in: $0) }.first
        }
        func heights(width: CGFloat) throws -> [CGFloat] {
            window.setContentSize(NSSize(width: width, height: 600))
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.5))
            let list = try XCTUnwrap(table(in: window.contentView))
            return (0..<list.numberOfRows).map { list.rect(ofRow: $0).height }
        }
        let wide = try heights(width: 420)
        let medium = try heights(width: 300)
        XCTAssertGreaterThan(wide[0], medium[0] + 100)
        XCTAssertGreaterThan(wide[1], medium[1] + 50)
        // 본문처럼 같은 배율로 줄여, 높이의 차이가 페이지 크기의 차이를 따른다. (행마다 번호와 여백의 높이는 같다)
        let scale = (wide[0] - wide[1]) / (842 - 540)
        XCTAssertEqual(scale, (420 - 47) / 960, accuracy: 0.02)
        let narrow = try heights(width: 120)
        XCTAssertLessThan(narrow[0], wide[0] - 50)
        XCTAssertLessThan(narrow[1], narrow[0] - 15)

        model.rotate(model.entries, left: false)
        let rotated = try heights(width: 420)
        XCTAssertLessThan(rotated[0], wide[0] - 50)
        XCTAssertGreaterThan(rotated[1], wide[1] + 150)

        model.rotate(model.entries, left: true)
        let restored = try heights(width: 420)
        XCTAssertEqual(restored[0], wide[0], accuracy: 1)
        XCTAssertEqual(restored[1], wide[1], accuracy: 1)
    }

    /// 목록 높이가 창 높이와 비슷하면 스크롤 막대가 생겼다 사라지기를 반복할 수 있다.
    /// 그때 행 높이까지 바뀌면 배치가 끝나지 않아 앱이 종료된다. 행 높이는 스크롤 막대와 무관해야 한다.
    func testThumbnailRowHeightIgnoresScroller() throws {
        _ = NSApplication.shared
        let document = PDFDocument()
        for index in 0..<4 { document.insert(try blankPage(), at: index) }
        let model = PDFEditorModel()
        model.open(url: try write(document))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 120, height: 900), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ThumbnailSidebar(model: model))
        window.orderFrontRegardless()
        defer { window.close() }
        func list(in view: NSView?) -> NSTableView? {
            guard let view else { return nil }
            return (view as? NSTableView) ?? view.subviews.lazy.compactMap { list(in: $0) }.first
        }
        var heights: Set<CGFloat> = []
        var widths: Set<CGFloat> = []
        for height in [900, 300] {
            window.setContentSize(NSSize(width: 120, height: height))
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.4))
            let table = try XCTUnwrap(list(in: window.contentView))
            let scroll = try XCTUnwrap(table.enclosingScrollView)
            // 시스템 설정과 관계없이 자리를 차지하는 스크롤 막대로 확인한다.
            scroll.scrollerStyle = .legacy
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.4))
            heights.insert(table.rect(ofRow: 0).height)
            widths.insert(scroll.contentView.bounds.width)
        }
        XCTAssertEqual(widths.count, 2, "스크롤 막대가 있을 때와 없을 때를 모두 확인해야 한다")
        XCTAssertEqual(heights.count, 1, "\(heights)")
    }

    // MARK: - 업데이트 확인

    func testAppVersionComparison() throws {
        func version(_ string: String) throws -> AppVersion { try XCTUnwrap(AppVersion(string: string), string) }
        XCTAssertLessThan(try version("1.4.9"), try version("1.4.10"))
        XCTAssertLessThan(try version("1.4"), try version("1.4.1"))
        XCTAssertLessThan(try version("1.9.9"), try version("2.0"))
        XCTAssertEqual(try version("v1.4.1"), try version("1.4.1"))
        XCTAssertEqual(try version("1.4"), try version("1.4.0"))
        for invalid in ["", "v", "latest", "1..2", "1.x"] { XCTAssertNil(AppVersion(string: invalid), invalid) }
    }

    func testUpdateCompareUsesReleaseTag() throws {
        let base = "https://github.com/pkh0225/PDFEditor/releases"
        let release = try XCTUnwrap(URL(string: "\(base)/tag/1.5.0"))
        XCTAssertEqual(AppUpdateChecker.compare(local: "1.4.1", releaseURL: release),
                       .updateAvailable(local: "1.4.1", remote: "1.5.0", pageURL: release))
        XCTAssertEqual(AppUpdateChecker.compare(local: "1.5.0", releaseURL: release), .upToDate(local: "1.5.0", remote: "1.5.0"))
        XCTAssertEqual(AppUpdateChecker.compare(local: "1.6.0", releaseURL: release), .upToDate(local: "1.6.0", remote: "1.5.0"))
        // 릴리즈가 하나도 없으면 태그 없는 목록 주소로 이동한다.
        XCTAssertEqual(AppUpdateChecker.compare(local: "1.5.0", releaseURL: try XCTUnwrap(URL(string: base))), .unavailable)
    }

    func testUpdatePreferences() throws {
        let suite = "PDFEditorTests.update.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = AppUpdatePreferences(defaults: defaults)

        XCTAssertTrue(preferences.checkOnLaunch)
        preferences.checkOnLaunch = false
        XCTAssertFalse(preferences.checkOnLaunch)

        let now = Date()
        XCTAssertFalse(preferences.isSnoozed(at: now))
        preferences.snooze(forDays: 7, from: now)
        XCTAssertTrue(preferences.isSnoozed(at: now.addingTimeInterval(7 * 86_400 - 1)))
        XCTAssertFalse(preferences.isSnoozed(at: now.addingTimeInterval(7 * 86_400)))
    }

    // MARK: - 도우미

    private func photoPage(_ type: NSBitmapImageRep.FileType, properties: [NSBitmapImageRep.PropertyKey: Any], seed: UInt32 = 1) throws -> PDFPage {
        let width = 1800, height = 2400
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let pixels = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        var seed = seed
        for y in 0..<height {
            for x in 0..<width {
                seed = seed &* 1_664_525 &+ 1_013_904_223
                let noise = Int(seed >> 28)
                let offset = (y * width + x) * 4
                pixels[offset] = UInt8(x * 230 / width + noise)
                pixels[offset + 1] = UInt8(y * 230 / height + noise)
                pixels[offset + 2] = UInt8(120 + noise)
            }
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("PDFEditorTests-\(UUID().uuidString)")
        let image = NSBitmapImageRep(cgImage: try XCTUnwrap(context.makeImage()))
        try XCTUnwrap(image.representation(using: type, properties: properties)).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        return try XCTUnwrap(ImagePageFactory.makePage(from: url, width: 595))
    }

    private func textPage(_ text: String) throws -> PDFPage {
        var box = CGRect(origin: .zero, size: pageSize)
        let data = NSMutableData()
        let consumer = try XCTUnwrap(CGDataConsumer(data: data as CFMutableData))
        let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        (text as NSString).draw(at: CGPoint(x: 40, y: 500), withAttributes: [.font: NSFont.systemFont(ofSize: 24)])
        NSGraphicsContext.restoreGraphicsState()
        context.endPDFPage()
        context.closePDF()
        let document = try XCTUnwrap(PDFDocument(data: data as Data))
        return try XCTUnwrap(document.page(at: 0)?.copy() as? PDFPage)
    }

    /// 두 페이지의 픽셀 차이 평균(0~255).
    private func difference(_ first: PDFPage, _ second: PDFPage) throws -> Double {
        var values: [Int] = []
        try scan(first) { _, _, value in values.append(value) }
        var total = 0, index = 0
        try scan(second) { _, _, value in
            total += abs(values[index] - value)
            index += 1
        }
        return Double(total) / Double(max(index, 1))
    }

    private func blankPage() throws -> PDFPage {
        try XCTUnwrap(ImagePageFactory.makeBlankPage(size: pageSize))
    }

    /// 자른 영역 안에서 한쪽으로 치우친 사각형이 있는 페이지. 방향이 틀리면 중심이 달라진다.
    private func markedPage() throws -> PDFPage {
        var box = CGRect(origin: .zero, size: pageSize)
        let data = NSMutableData()
        let consumer = try XCTUnwrap(CGDataConsumer(data: data as CFMutableData))
        let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        context.fill(CGRect(x: 120, y: 500, width: 120, height: 40))
        context.endPDFPage()
        context.closePDF()
        let document = try XCTUnwrap(PDFDocument(data: data as Data))
        return try XCTUnwrap(document.page(at: 0)?.copy() as? PDFPage)
    }

    private func shape(_ kind: DrawnShape) throws -> PDFAnnotation {
        try XCTUnwrap(AnnotationFactory.makeShape(
            kind, from: CGPoint(x: 100, y: 200), to: CGPoint(x: 300, y: 400), color: .blue, width: 4, fill: .red))
    }

    private func redImage() -> NSImage {
        NSImage(size: CGSize(width: 100, height: 60), flipped: false) { rect in
            NSColor.red.setFill()
            rect.fill()
            return true
        }
    }

    private func formDocument() throws -> PDFDocument {
        let page = try blankPage()
        let text = PDFAnnotation(bounds: CGRect(x: 50, y: 500, width: 200, height: 30), forType: .widget, withProperties: nil)
        text.widgetFieldType = .text
        text.fieldName = "text"
        page.addAnnotation(text)
        let check = PDFAnnotation(bounds: CGRect(x: 50, y: 400, width: 30, height: 30), forType: .widget, withProperties: nil)
        check.widgetFieldType = .button
        check.widgetControlType = .checkBoxControl
        check.fieldName = "check"
        check.buttonWidgetStateString = "Yes"
        page.addAnnotation(check)
        let document = PDFDocument()
        document.insert(page, at: 0)
        return document
    }

    private func write(_ document: PDFDocument, raw: Data? = nil) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("PDFEditorTests-\(UUID().uuidString).pdf")
        try XCTUnwrap(raw ?? document.dataRepresentation()).write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    /// 보이는 방향 그대로 그린 페이지의 각 픽셀에서 가장 어두운 채널 값을 넘긴다. 좌표는 0~1이다.
    private func scan(_ page: PDFPage, _ visit: (Double, Double, Int) -> Void) throws {
        let box = page.bounds(for: .cropBox)
        let size = page.rotation % 180 == 0 ? box.size : CGSize(width: box.height, height: box.width)
        let width = Int(size.width.rounded()), height = Int(size.height.rounded())
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        AnnotationFactory.withScreenDrawingVisible(on: page) { page.draw(with: .cropBox, to: context) }
        let pixels = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        for y in 0..<height {
            for x in 0..<width {
                let offset = (y * width + x) * 4
                let value = min(pixels[offset], pixels[offset + 1], pixels[offset + 2])
                visit(Double(x) / Double(width), Double(y) / Double(height), Int(value))
            }
        }
    }

    private func darkPixels(_ page: PDFPage) throws -> Int {
        var count = 0
        try scan(page) { _, _, value in if value < 200 { count += 1 } }
        return count
    }

    private func darkest(_ page: PDFPage) throws -> Int {
        var result = 255
        try scan(page) { _, _, value in result = min(result, value) }
        return result
    }

    private func darkCenter(_ page: PDFPage) throws -> CGPoint {
        var x = 0.0, y = 0.0, count = 0.0
        try scan(page) { px, py, value in
            if value < 128 {
                x += px
                y += py
                count += 1
            }
        }
        XCTAssertGreaterThan(count, 0)
        return CGPoint(x: x / max(count, 1), y: y / max(count, 1))
    }
}

private struct TypingField: View {
    @State private var text = ""

    var body: some View {
        TextField("찾기", text: $text)
    }
}
