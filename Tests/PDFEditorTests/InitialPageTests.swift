import AppKit
import PDFKit
import SwiftUI
import XCTest
@testable import PDFEditor

/// 문서를 열었을 때의 첫 화면
@MainActor
final class InitialPageTests: XCTestCase {
    /// 창에 맞춘 배율에서 여러 쪽이 보이는 크기라도 1쪽의 맨 위부터 보여야 한다.
    func testDocumentOpensAtTopOfFirstPage() throws {
        for size in [CGSize(width: 300, height: 300), CGSize(width: 400, height: 150), CGSize(width: 595, height: 842), CGSize(width: 842, height: 595)] {
            for openFirst in [true, false] {
                let name = "\(size) \(openFirst)"
                let document = PDFDocument()
                for index in 0..<4 { document.insert(try XCTUnwrap(ImagePageFactory.makeBlankPage(size: size)), at: index) }
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("PDFEditorTests-\(UUID().uuidString).pdf")
                try XCTUnwrap(document.dataRepresentation()).write(to: url)
                defer { try? FileManager.default.removeItem(at: url) }

                let model = PDFEditorModel()
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1320, height: 1180), styleMask: [.titled, .resizable],
                                      backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                defer { window.close() }
                // 파일을 연 뒤 창을 띄우는 경우와, 빈 창에서 파일을 여는 경우
                if openFirst { model.open(url: url) }
                window.contentView = NSHostingView(rootView: ContentView(model: model))
                window.orderFront(nil)
                if !openFirst {
                    settle(0.3)
                    model.open(url: url)
                }
                settle(0.8)
                XCTAssertEqual(model.selectedIndex, 0, name)
                let view = model.pdfView
                let top = view.convert(view.convert(model.entries[0].page.bounds(for: .cropBox), from: model.entries[0].page), to: nil).maxY
                let visibleTop = view.convert(view.bounds, to: nil).maxY
                XCTAssertEqual(top, visibleTop, accuracy: 40, name)
            }
        }
    }

    /// 다른 페이지를 보던 중에 창 크기를 바꾸면 첫 페이지로 돌아가지 않아야 한다.
    func testResizingKeepsLaterPage() throws {
        let document = PDFDocument()
        for index in 0..<4 { document.insert(try XCTUnwrap(ImagePageFactory.makeBlankPage()), at: index) }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("PDFEditorTests-\(UUID().uuidString).pdf")
        try XCTUnwrap(document.dataRepresentation()).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let model = PDFEditorModel()
        model.open(url: url)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled, .resizable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: ContentView(model: model))
        window.orderFront(nil)
        settle(0.5)
        model.goToPage(number: 3)
        settle(0.5)
        window.setContentSize(NSSize(width: 1200, height: 800))
        settle(0.5)
        XCTAssertEqual(model.selectedIndex, 2)
        XCTAssertTrue(model.pdfView.currentPage === model.entries[2].page)
    }

    private func settle(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
}
