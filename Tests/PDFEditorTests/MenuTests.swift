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

    // MARK: - 파일 드롭

    func testDropOpensEachPDFInItsOwnTab() async throws {
        coordinator.newDocument(in: nil)
        let window = try XCTUnwrap(windows.first)
        let urls = try ["1.pdf", "2.PDF", "3.pdf"].map { try file(in: "drop", named: $0) }
        let note = urls[0].deletingLastPathComponent().appendingPathComponent("memo.txt")
        let accepted = try await drop([urls[0], note, urls[1], urls[2]], on: window)
        XCTAssertTrue(accepted)
        XCTAssertEqual(window.tabbedWindows?.map(\.title), [window.title, "1.pdf", "2.PDF", "3.pdf"])
        XCTAssertEqual(coordinator.activeModel?.fileURL, urls[2])

        // 이미 열린 파일은 새 탭을 만들지 않는다.
        let acceptedAgain = try await drop([urls[0]], on: window)
        XCTAssertTrue(acceptedAgain)
        XCTAssertEqual(window.tabbedWindows?.count, 4)
    }

    func testDropFillsEmptyTabFirst() async throws {
        coordinator.newTab(in: nil)
        let window = try XCTUnwrap(windows.first)
        let urls = try ["1.pdf", "2.pdf"].map { try file(in: "drop", named: $0) }
        let accepted = try await drop(urls, on: window)
        XCTAssertTrue(accepted)
        XCTAssertEqual(window.tabbedWindows?.map(\.title), ["1.pdf", "2.pdf"])
    }

    func testDropIgnoresOtherFiles() async throws {
        coordinator.newDocument(in: nil)
        let window = try XCTUnwrap(windows.first)
        let accepted = try await drop([URL(fileURLWithPath: "/tmp/memo.txt")], on: window)
        XCTAssertFalse(accepted)
        XCTAssertNil(window.tabbedWindows)
    }

    /// 본문이나 썸네일 목록이 파일 드래그를 등록하면 창 전체의 드롭 처리까지 오지 않는다.
    func testInnerViewsLeaveFileDropsToWindow() async throws {
        coordinator.newDocument(in: nil)
        let content = try XCTUnwrap(windows.first?.contentView)
        try await Task.sleep(for: .milliseconds(300))
        let fileTypes: Set<String> = ["public.file-url", "NSFilenamesPboardType", "public.url", "public.data", "public.item"]
        func receivers(in view: NSView) -> [NSView] {
            view.subviews.flatMap { child in
                (child.registeredDraggedTypes.contains { fileTypes.contains($0.rawValue) } ? [child] : []) + receivers(in: child)
            }
        }
        XCTAssertTrue(content.registeredDraggedTypes.contains(.fileURL))
        XCTAssertEqual(receivers(in: content), [])
        XCTAssertTrue(try XCTUnwrap(coordinator.activeModel).pdfView.isDescendant(of: content))
    }

    // MARK: - PDF 기본 앱

    func testDefaultAppMenuShowsStateAndChangesOnlyWhenNeeded() async throws {
        let app = coordinator.defaultPDFApp
        var isDefault = false
        var changes = 0
        app.isDefault = { isDefault }
        app.makeDefault = {
            changes += 1
            isDefault = true
        }
        let menu = try submenu("PDF 편집기")
        let index = menu.indexOfItem(withTitle: DefaultPDFApp.menuTitle)
        let item = try XCTUnwrap(menu.item(at: index))
        menu.update()
        XCTAssertEqual(item.state, .off)

        menu.performActionForItem(at: index)
        try await Task.sleep(for: .milliseconds(100))
        menu.update()
        XCTAssertEqual(changes, 1)
        XCTAssertEqual(item.state, .on)
        XCTAssertTrue(item.isEnabled)

        // 이미 기본 앱이면 눌러도 체크된 채로 둔다.
        menu.performActionForItem(at: index)
        try await Task.sleep(for: .milliseconds(100))
        menu.update()
        XCTAssertEqual(changes, 1)
        XCTAssertEqual(item.state, .on)
    }

    func testDefaultAppPromptOnLaunch() async throws {
        let suite = "PDFEditorTests-\(UUID().uuidString)"
        let app = DefaultPDFApp()
        app.defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { app.defaults.removePersistentDomain(forName: suite) }
        var isDefault = true
        var prompts = 0
        var changes = 0
        var answer = DefaultPDFApp.Answer(accepts: false, hidesNextTime: false)
        app.isDefault = { isDefault }
        app.makeDefault = { changes += 1 }
        app.ask = {
            prompts += 1
            return answer
        }

        await app.promptOnLaunch()
        XCTAssertEqual(prompts, 0, "이미 기본 앱이면 묻지 않는다")

        isDefault = false
        await app.promptOnLaunch()
        XCTAssertEqual([prompts, changes], [1, 0])

        answer.accepts = true
        await app.promptOnLaunch()
        XCTAssertEqual([prompts, changes], [2, 1])

        answer = .init(accepts: false, hidesNextTime: true)
        await app.promptOnLaunch()
        await app.promptOnLaunch()
        XCTAssertEqual([prompts, changes], [3, 1], "다시 보지 않기를 고르면 더 묻지 않는다")

        // 안내를 숨겨도 메뉴에서는 바꿀 수 있다.
        await app.use()
        XCTAssertEqual(changes, 2)
    }

    func testDefaultAppReportsFailureButNotCancellation() async {
        let app = DefaultPDFApp()
        var failures = 0
        app.isDefault = { false }
        app.showFailure = { _ in failures += 1 }
        app.makeDefault = { throw CocoaError(.userCancelled) }
        await app.use()
        XCTAssertEqual(failures, 0)
        app.makeDefault = { throw CocoaError(.fileNoSuchFile) }
        await app.use()
        XCTAssertEqual(failures, 1)
    }

    func testDefaultAppPromptExplainsMenu() {
        let alert = DefaultPDFApp.promptAlert()
        XCTAssertTrue(alert.informativeText.contains(DefaultPDFApp.menuTitle))
        XCTAssertEqual(alert.buttons.map(\.title), ["기본 앱으로 사용", "나중에"])
        XCTAssertEqual(alert.suppressionButton?.title, "다시 보지 않기")
        XCTAssertEqual(alert.suppressionButton?.state, .off)
    }

    // MARK: - 도우미

    /// 창에 파일을 끌어다 놓고, 받았으면 다 열릴 때까지 기다린다.
    private func drop(_ urls: [URL], on window: NSWindow) async throws -> Bool {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.writeObjects(urls as [NSURL])
        let content = try XCTUnwrap(window.contentView)
        let info = DropInfo(pasteboard: pasteboard, window: window)
        guard content.draggingEntered(info) == .copy, content.prepareForDragOperation(info),
              content.performDragOperation(info) else { return false }
        try await Task.sleep(for: .milliseconds(300))
        return true
    }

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

/// 마우스 없이 드롭을 흉내 낸다.
private final class DropInfo: NSObject, NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    let draggingDestinationWindow: NSWindow?
    let draggingSourceOperationMask: NSDragOperation = [.copy, .generic, .link]
    let draggingLocation = NSPoint(x: 600, y: 300)
    let draggedImageLocation = NSPoint(x: 600, y: 300)
    let draggedImage: NSImage? = nil
    let draggingSource: Any? = nil
    let draggingSequenceNumber = 1
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    let springLoadingHighlight: NSSpringLoadingHighlight = .none

    init(pasteboard: NSPasteboard, window: NSWindow) {
        draggingPasteboard = pasteboard
        draggingDestinationWindow = window
    }

    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
                                searchOptions: [NSPasteboard.ReadingOptionKey: Any],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}
