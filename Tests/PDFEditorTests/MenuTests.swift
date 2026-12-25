import AppKit
import PDFKit
import XCTest
@testable import PDFEditor

/// 최근 파일 메뉴와 보기 메뉴의 단축키
@MainActor
final class MenuTests: XCTestCase {
    private var coordinator = DocumentCoordinator()
    private var previousMenu: NSMenu?

    override func setUp() async throws {
        previousMenu = NSApplication.shared.mainMenu
        coordinator = DocumentCoordinator()
        coordinator.installMenu()
    }

    override func tearDown() async throws {
        windows.forEach { $0.close() }
        NSApp.mainMenu = previousMenu
    }

    func testZoomShortcuts() throws {
        coordinator.newDocument(in: nil)
        let model = try XCTUnwrap(coordinator.activeModel)
        try press("0")
        XCTAssertEqual(model.zoomPercent, 100)
        XCTAssertFalse(model.isFitToWindow)
        try press("+", shift: true)
        XCTAssertEqual(model.zoomPercent, 125)
        try press("=")
        XCTAssertEqual(model.zoomPercent, 150)
        try press("-")
        XCTAssertEqual(model.zoomPercent, 125)
        try press("9")
        XCTAssertTrue(model.isFitToWindow)
        XCTAssertEqual(try viewItem("창 너비에 맞추기").state, .on)
        try press("\\")
        XCTAssertEqual(model.fit, .page)
        XCTAssertEqual(try viewItem("창 너비에 맞추기").state, .off)
        XCTAssertEqual(try viewItem("페이지 전체를 창에 맞추기").state, .on)
        try press("\\")
        XCTAssertTrue(model.isFitToWindow)
    }

    func testZoomStopsAtLimits() throws {
        coordinator.newDocument(in: nil)
        let model = try XCTUnwrap(coordinator.activeModel)
        for _ in 0..<15 { try press("=") }
        XCTAssertEqual(model.zoomPercent, 800)
        for _ in 0..<15 { try press("-") }
        XCTAssertEqual(model.zoomPercent, 10)
    }

    func testZoomSliderChangesScale() throws {
        coordinator.newDocument(in: nil)
        let model = try XCTUnwrap(coordinator.activeModel)
        model.fitToWindow()
        model.zoomSliderPosition = 0
        XCTAssertEqual(model.zoomPercent, 10)
        XCTAssertFalse(model.isFitToWindow)
        model.zoomSliderPosition = 1
        XCTAssertEqual(model.zoomPercent, 800)
        model.zoomSliderPosition = 2
        XCTAssertEqual(model.zoomPercent, 800)
        model.zoomSliderPosition = -1
        XCTAssertEqual(model.zoomPercent, 10)
    }

    func testZoomSliderFollowsScaleAndSnapsToActualSize() throws {
        coordinator.newDocument(in: nil)
        let model = try XCTUnwrap(coordinator.activeModel)
        model.setZoomPercent(100)
        let actualSize = model.zoomSliderPosition
        XCTAssertEqual(actualSize, 0.525, accuracy: 0.01)
        model.zoomSliderPosition = actualSize + 0.005
        XCTAssertEqual(model.scaleFactor, 1)
        try press("=")
        XCTAssertGreaterThan(model.zoomSliderPosition, actualSize)
        model.setZoomPercent(10)
        XCTAssertEqual(model.zoomSliderPosition, 0, accuracy: 0.001)
    }

    func testViewMenuIsDisabledWithoutDocument() throws {
        coordinator.newTab(in: nil)
        for title in ["확대", "축소", "실제 크기", "창 너비에 맞추기", "페이지 전체를 창에 맞추기", "맞춤 방식 바꾸기", "두 쪽 보기", "왼쪽 패널 보기"] { XCTAssertFalse(try viewItem(title).isEnabled, title) }
        coordinator.newDocument(in: windows.first)
        for title in ["확대", "축소", "실제 크기", "창 너비에 맞추기", "페이지 전체를 창에 맞추기", "맞춤 방식 바꾸기", "두 쪽 보기", "왼쪽 패널 보기"] { XCTAssertTrue(try viewItem(title).isEnabled, title) }
    }

    func testRecentMenuOpensFiles() throws {
        let first = try file(in: "one", named: "same.pdf")
        let second = try file(in: "two", named: "same.pdf")
        let third = try file(in: "two", named: "other.pdf")
        coordinator.recentURLs = { [first, second, third] }
        let menu = try recentMenu()
        XCTAssertEqual(menu.items.map(\.title), ["same.pdf — one", "same.pdf — two", "other.pdf", "", "메뉴 지우기"])
        XCTAssertEqual(menu.items[1].toolTip, second.path)
        XCTAssertTrue(menu.items.last?.isEnabled == true)

        menu.performActionForItem(at: 2)
        XCTAssertEqual(windows.count, 1)
        XCTAssertEqual(coordinator.activeModel?.fileURL, third)
        try recentMenu().performActionForItem(at: 0)
        XCTAssertEqual(windows.count, 2)
        // 이미 열린 파일은 새 탭을 만들지 않는다.
        try recentMenu().performActionForItem(at: 2)
        XCTAssertEqual(windows.count, 2)
    }

    func testEmptyRecentMenu() throws {
        coordinator.recentURLs = { [] }
        let menu = try recentMenu()
        XCTAssertEqual(menu.items.map(\.title), ["메뉴 지우기"])
        XCTAssertFalse(menu.items[0].isEnabled)
    }

    // MARK: - 도우미

    private var windows: [NSWindow] { NSApp.windows.filter { $0.delegate === coordinator && $0.isVisible } }

    private func submenu(_ title: String) throws -> NSMenu {
        try XCTUnwrap(NSApp.mainMenu?.items.first { $0.title == title }?.submenu)
    }

    private func viewItem(_ title: String) throws -> NSMenuItem {
        let menu = try submenu("보기")
        menu.update()
        return try XCTUnwrap(menu.items.first { $0.title == title })
    }

    private func recentMenu() throws -> NSMenu {
        let menu = try XCTUnwrap(submenu("파일").items.first { $0.title == "최근 파일 열기" }?.submenu)
        coordinator.menuNeedsUpdate(menu)
        menu.update()
        return menu
    }

    private func press(_ key: String, shift: Bool = false) throws {
        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: shift ? [.command, .shift] : .command, timestamp: 0,
            windowNumber: 0, context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: 0))
        XCTAssertTrue(try submenu("보기").performKeyEquivalent(with: event), key)
    }

    private func file(in folder: String, named name: String) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PDFEditorTests-\(UUID().uuidString)")
        let directory = root.appendingPathComponent(folder)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let document = PDFDocument()
        document.insert(try XCTUnwrap(ImagePageFactory.makeBlankPage()), at: 0)
        let url = directory.appendingPathComponent(name)
        try XCTUnwrap(document.dataRepresentation()).write(to: url)
        return url
    }
}
