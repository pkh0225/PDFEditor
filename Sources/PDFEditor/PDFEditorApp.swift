import AppKit
import SwiftUI

/// 문서 화면과 창 제목을 연결한다.
private struct DocumentWindowContent: View {
    /// 화면과 기능에서 사용하는 PDF 편집 상태다.
    let model: PDFEditorModel
    let onTitle: (String) -> Void

    var body: some View {
        ContentView(model: model)
            .onChange(of: model.title, initial: true) { _, title in onTitle(title) }
    }
}

/// 창 어디에든 끌어다 놓은 PDF 파일을 받는다.
/// 안쪽 뷰가 받지 않는 드래그는 AppKit이 상위 뷰로 넘기므로, 창의 가장 바깥 뷰에서 처리한다.
final class FileDropHostingView<Content: View>: NSHostingView<Content> {
    var onDropPDFs: (([URL]) -> Void)?

    required init(rootView: Content) {
        super.init(rootView: rootView)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { nil }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        canDrop(sender) ? .copy : super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        canDrop(sender) ? .copy : super.draggingUpdated(sender)
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        canDrop(sender) || super.prepareForDragOperation(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard canDrop(sender) else { return super.performDragOperation(sender) }
        let urls = pdfURLs(in: sender)
        // 암호 창이 떠 있는 동안 파일을 끌어온 앱이 멈추지 않도록 드롭을 끝낸 뒤에 연다.
        Task { [weak self] in
            self?.onDropPDFs?(urls)
        }
        return true
    }

    /// 설정 창이나 알림창이 떠 있는 동안에는 받지 않는다.
    private func canDrop(_ sender: any NSDraggingInfo) -> Bool {
        window?.attachedSheet == nil && NSApp.modalWindow == nil && !pdfURLs(in: sender).isEmpty
    }

    private func pdfURLs(in sender: any NSDraggingInfo) -> [URL] {
        let objects = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        return (objects as? [URL] ?? []).filter { $0.pathExtension.lowercased() == "pdf" }
    }
}

@MainActor
/// 독립 편집 모델을 문서 창에 연결한다.
private final class DocumentWindowController: NSWindowController {
    /// 화면과 기능에서 사용하는 PDF 편집 상태다.
    let model = PDFEditorModel()

    init(delegate: DocumentCoordinator) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 760),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        super.init(window: window)
        window.title = model.title
        window.minSize = NSSize(width: ContentView.minWidth, height: 420)
        window.tabbingIdentifier = "PDFEditorDocument"
        window.tabbingMode = .preferred
        window.isReleasedWhenClosed = false
        window.delegate = delegate
        let content = FileDropHostingView(rootView: DocumentWindowContent(model: model, onTitle: { [weak window] title in
            window?.title = title
        }))
        content.onDropPDFs = { [weak delegate, weak window] urls in
            NSApp.activate(ignoringOtherApps: true)
            delegate?.open(urls, in: window)
        }
        window.contentView = content
        if let saved = UserDefaults.standard.string(forKey: "PDFEditorWindowFrame") {
            window.setFrame(NSRectFromString(saved), display: false)
            // 연결된 화면 밖에 저장된 창은 화면 가운데로 옮긴다.
            if !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(window.frame) }) { window.center() }
        }
        else {
            window.center()
        }
        model.onNewRequested = { [weak delegate, weak window] in delegate?.newDocument(in: window) }
        model.onOpenRequested = { [weak delegate, weak window] url in delegate?.open(url, in: window) }
        model.isOpenInAnotherTab = { [weak delegate, weak window] url in
            delegate?.controller(for: url, excluding: window) != nil
        }
    }

    required init?(coder: NSCoder) { nil }
}

/// 앱 메뉴에서 실행할 동작을 보관한다.
private final class MenuAction: NSObject {
    let run: @MainActor () -> Void
    init(_ run: @escaping @MainActor () -> Void) { self.run = run }
}

/// 글자를 입력하는 칸에 커서가 있을 때의 실행 취소. 문서 편집 대신 입력한 글자를 되돌린다.
@MainActor
enum TextUndo {
    /// 지금 글자를 입력 중인 편집기. 없으면 nil.
    static func editor(in window: NSWindow?) -> NSTextView? {
        guard let editor = window?.firstResponder as? NSTextView, editor.isEditable else { return nil }
        return editor
    }

    /// 글자 칸이 처리했으면 true. 되돌릴 글자가 없어도 문서 편집이 취소되지 않도록 true를 돌려준다.
    static func undo(in window: NSWindow?) -> Bool {
        guard let editor = editor(in: window) else { return false }
        editor.breakUndoCoalescing()
        if let manager = editor.undoManager, manager.canUndo { manager.undo() }
        return true
    }

    static func redo(in window: NSWindow?) -> Bool {
        guard let editor = editor(in: window) else { return false }
        if let manager = editor.undoManager, manager.canRedo { manager.redo() }
        return true
    }
}

extension URL {
    /// 경로 표기가 달라도(심볼릭 링크, 대소문자, 하드 링크) 같은 파일인지 확인한다.
    func isSameFile(as other: URL) -> Bool {
        guard isFileURL, other.isFileURL else { return false }
        // URL에 남아 있는 예전 파일 정보를 쓰지 않도록 새로 만든다.
        let first = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        let second = URL(fileURLWithPath: other.path).resolvingSymlinksInPath()
        if first.path == second.path { return true }
        guard let firstID = try? first.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier,
              let secondID = try? second.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier else { return false }
        return firstID.isEqual(secondID)
    }
}

@MainActor
/// 문서 창과 탭의 생성, 전환, 종료를 관리한다.
final class DocumentCoordinator: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation, NSMenuDelegate {
    /// 열려 있는 문서 창의 관리 객체 목록이다.
    private var controllers: [DocumentWindowController] = [] {
        didSet { openDocuments.models = controllers.map(\.model) }
    }
    private let openDocuments = OpenDocuments()
    /// 문서 창을 한 번이라도 띄웠는가.
    private var hasShownDocument = false
    private var aboutWindow: NSWindow?
    private let updateChecker = AppUpdateChecker()
    let defaultPDFApp = DefaultPDFApp()
    private let recentMenu = NSMenu(title: "최근 파일 열기")
    /// 최근 연 파일 목록. 시스템이 관리하며 앱을 다시 켜도 유지된다.
    var recentURLs: () -> [URL] = { NSDocumentController.shared.recentDocumentURLs }

    private var active: DocumentWindowController? {
        controllers.first { $0.window === NSApp.keyWindow }
            ?? controllers.first { $0.window === NSApp.mainWindow }
            ?? controllers.last
    }
    /// 지금 메뉴 명령을 받는 문서
    var activeModel: PDFEditorModel? { active?.model }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        installMenu()
        NSApp.activate(ignoringOtherApps: true)
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(500))
            for id in RecoveryStore.availableIDs() {
                let controller = DocumentWindowController(delegate: self)
                controller.model.offerRecovery(id)
                if controller.model.document != nil { show(controller, in: active?.window) }
            }
            if controllers.isEmpty { newTab(in: nil) }
            // 복구 안내와 겹치지 않도록 복구 처리가 끝난 뒤 차례로 확인한다.
            await defaultPDFApp.promptOnLaunch()
            updateChecker.checkOnLaunch()
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.pathExtension.lowercased() == "pdf" { open(url, in: active?.window) }
    }

    private func show(_ controller: DocumentWindowController, in anchor: NSWindow?) {
        guard let window = controller.window else { return }
        controller.model.openDocuments = openDocuments
        controller.model.onShowRequested = { [weak window] in
            if window?.isMiniaturized == true { window?.deminiaturize(nil) }
            window?.makeKeyAndOrderFront(nil)
        }
        controllers.append(controller)
        hasShownDocument = true
        if let anchor, controllers.contains(where: { $0.window === anchor }), anchor !== window {
            anchor.addTabbedWindow(window, ordered: .above)
        }
        controller.showWindow(nil)
        window.makeKeyAndOrderFront(nil)
        refreshFitAfterShowing(window)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        if let window = notification.object as? NSWindow { refreshFitAfterShowing(window) }
    }

    /// 창이 표시된 뒤 초기 화면 맞춤을 적용한다.
    private func refreshFitAfterShowing(_ window: NSWindow) {
        Task { @MainActor [weak self, weak window] in
            await Task.yield()
            guard let self, let window,
                  let controller = self.controllers.first(where: { $0.window === window }),
                  controller.model.fit != .none else { return }
            window.contentView?.layoutSubtreeIfNeeded()
            controller.model.prepareInitialDisplay()
        }
    }

    /// 지정한 창 그룹에 새 문서 탭을 연다.
    func newTab(in anchor: NSWindow?) {
        show(DocumentWindowController(delegate: self), in: anchor)
    }

    /// 새 빈 PDF 문서를 탭으로 연다.
    func newDocument(in anchor: NSWindow?) {
        if let existing = controllers.first(where: { $0.window === anchor }), existing.model.document == nil {
            existing.model.newBlankDocument()
            existing.window?.makeKeyAndOrderFront(nil)
            return
        }
        let controller = DocumentWindowController(delegate: self)
        controller.model.newBlankDocument()
        if controller.model.document != nil { show(controller, in: anchor) }
    }

    /// 지정한 파일을 이미 열어 둔 문서 창. `excluding` 창은 빼고 찾는다.
    fileprivate func controller(for url: URL, excluding window: NSWindow? = nil) -> DocumentWindowController? {
        controllers.first { controller in
            guard let opened = controller.model.fileURL, controller.window !== window else { return false }
            return opened.isSameFile(as: url)
        }
    }

    /// 파일에서 PDF를 읽어 현재 편집 모델에 연다. 이미 열려 있으면 그 탭을 앞으로 가져온다.
    func open(_ url: URL, in anchor: NSWindow?) {
        // 같은 파일을 두 탭에서 편집하면 나중에 저장한 쪽이 먼저 저장한 내용을 덮어쓴다.
        if let window = controller(for: url)?.window {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
            return
        }
        if let existing = controllers.first(where: { $0.window === anchor }), existing.model.document == nil {
            existing.model.open(url: url)
            existing.window?.makeKeyAndOrderFront(nil)
            return
        }
        let controller = DocumentWindowController(delegate: self)
        controller.model.open(url: url)
        if controller.model.document != nil { show(controller, in: anchor) }
    }

    /// 여러 파일을 순서대로 탭에 연다.
    func open(_ urls: [URL], in anchor: NSWindow?) {
        var anchor = anchor
        for url in urls {
            let wasOpen = controller(for: url) != nil
            open(url, in: anchor)
            // 다음 파일의 탭이 방금 연 탭 뒤에 오게 한다. 이미 열려 있던 탭은 다른 창에 있을 수 있어 기준으로 삼지 않는다.
            if !wasOpen, let opened = controller(for: url)?.window { anchor = opened }
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard let controller = controllers.first(where: { $0.window === sender }) else { return true }
        return controller.model.confirmDiscardIfNeeded()
    }

    func windowDidResize(_ notification: Notification) { rememberFrame(notification) }
    func windowDidMove(_ notification: Notification) { rememberFrame(notification) }

    /// 문서 창의 크기와 위치를 다음 실행을 위해 저장한다.
    private func rememberFrame(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              controllers.contains(where: { $0.window === window }) else { return }
        UserDefaults.standard.set(NSStringFromRect(window.frame), forKey: "PDFEditorWindowFrame")
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              let controller = controllers.first(where: { $0.window === window }) else { return }
        if controller.model.isEdited { controller.model.clearRecoveryAfterDiscard() }
        controllers.removeAll { $0 === controller }
    }

    /// 앱을 켜면서 연 PDF의 암호 입력을 취소했을 때, 알림창이 마지막 창으로 여겨져 앱이 꺼지지 않게 한다.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        hasShownDocument && controllers.isEmpty
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        for controller in controllers {
            guard controller.model.confirmDiscardIfNeeded() else { return .terminateCancel }
        }
        for controller in controllers where controller.model.isEdited { controller.model.clearRecoveryAfterDiscard() }
        return .terminateNow
    }

    @objc private func invoke(_ item: NSMenuItem) {
        (item.representedObject as? MenuAction)?.run()
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.title {
        case "실행 시 업데이트 확인":
            menuItem.state = updateChecker.preferences.checkOnLaunch ? .on : .off
            return true
        case DefaultPDFApp.menuTitle:
            menuItem.state = defaultPDFApp.isDefault() ? .on : .off
            return true
        case "저장": return active?.model.canSave == true
        case "실행 취소":
            if let editor = TextUndo.editor(in: NSApp.keyWindow) { return editor.undoManager?.canUndo == true }
            return active?.model.canUndo == true
        case "다시 실행":
            if let editor = TextUndo.editor(in: NSApp.keyWindow) { return editor.undoManager?.canRedo == true }
            return active?.model.canRedo == true
        case "새 이름으로 저장…", "페이지를 이미지로 저장…", "선택한 페이지를 PDF로 저장…",
             "PDF 자동 분할…", "용량 줄여 저장…", "암호 설정…", "인쇄…", "찾기…", "다음 찾기", "이전 찾기", "스캔 글자 읽기…",
             "확대", "축소", "실제 크기", "맞춤 방식 바꾸기":
            return active?.model.document != nil
        case "창 너비에 맞추기":
            let model = active?.model
            menuItem.state = model?.document != nil && model?.isFitToWindow == true ? .on : .off
            return model?.document != nil
        case "페이지 전체를 창에 맞추기":
            let model = active?.model
            menuItem.state = model?.document != nil && model?.fit == .page ? .on : .off
            return model?.document != nil
        case "두 쪽 보기":
            menuItem.state = active?.model.isTwoPage == true ? .on : .off
            return active?.model.document != nil
        case "왼쪽 패널 보기":
            let model = active?.model
            menuItem.state = model?.document != nil && model?.showsSidebar == true ? .on : .off
            return model?.document != nil
        case "메뉴 지우기": return !recentURLs().isEmpty
        default: return true
        }
    }

    private func item(_ title: String, key: String = "", modifiers: NSEvent.ModifierFlags = [.command],
                      action: @escaping @MainActor () -> Void) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(invoke(_:)), keyEquivalent: key)
        item.target = self
        item.keyEquivalentModifierMask = modifiers
        item.representedObject = MenuAction(action)
        return item
    }

    /// 최근 파일 메뉴를 열 때마다 목록을 새로 채운다.
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === recentMenu else { return }
        menu.removeAllItems()
        let urls = recentURLs()
        for url in urls {
            // 이름이 같은 파일은 폴더 이름으로 구분한다.
            let name = url.lastPathComponent
            let isDuplicated = urls.filter { $0.lastPathComponent == name }.count > 1
            let title = isDuplicated ? "\(name) — \(url.deletingLastPathComponent().lastPathComponent)" : name
            let entry = item(title) { [weak self] in self?.open(url, in: self?.active?.window) }
            entry.toolTip = url.path
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            icon.size = NSSize(width: 16, height: 16)
            entry.image = icon
            menu.addItem(entry)
        }
        if !urls.isEmpty { menu.addItem(.separator()) }
        menu.addItem(item("메뉴 지우기") { NSDocumentController.shared.clearRecentDocuments(nil) })
    }

    func installMenu() {
        let main = NSMenu()
        func menu(_ title: String) -> NSMenu {
            let root = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let submenu = NSMenu(title: title)
            root.submenu = submenu
            main.addItem(root)
            return submenu
        }
        let app = menu("PDF 편집기")
        app.addItem(item("PDFEditor 정보") { [weak self] in self?.showAbout() })
        app.addItem(.separator())
        app.addItem(item("업데이트 확인…") { [weak self] in self?.updateChecker.checkManually() })
        app.addItem(item("실행 시 업데이트 확인") { [weak self] in
            guard let preferences = self?.updateChecker.preferences else { return }
            preferences.checkOnLaunch.toggle()
        })
        app.addItem(item(DefaultPDFApp.menuTitle) { [weak self] in
            Task { [weak self] in
                await self?.defaultPDFApp.use()
            }
        })
        app.addItem(.separator())
        app.addItem(item("PDF 편집기 종료", key: "q") { NSApp.terminate(nil) })
        let file = menu("파일")
        file.addItem(item("새 PDF 만들기", key: "n") { [weak self] in self?.newDocument(in: self?.active?.window) })
        file.addItem(item("새 탭", key: "t") { [weak self] in self?.newTab(in: self?.active?.window) })
        file.addItem(item("새 창", key: "n", modifiers: [.command, .shift]) { [weak self] in self?.newTab(in: nil) })
        file.addItem(item("열기…", key: "o") { [weak self] in self?.active?.model.presentOpenPanel() })
        let recent = NSMenuItem(title: recentMenu.title, action: nil, keyEquivalent: "")
        recentMenu.delegate = self
        recent.submenu = recentMenu
        file.addItem(recent)
        file.addItem(item("탭 닫기", key: "w") { [weak self] in self?.active?.window?.performClose(nil) })
        file.addItem(.separator())
        file.addItem(item("저장", key: "s") { [weak self] in self?.active?.model.save() })
        file.addItem(item("새 이름으로 저장…", key: "s", modifiers: [.command, .shift]) { [weak self] in self?.active?.model.saveAs() })
        file.addItem(item("페이지를 이미지로 저장…", key: "e", modifiers: [.command, .shift]) { [weak self] in self?.active?.model.exportPagesAsImages() })
        file.addItem(item("선택한 페이지를 PDF로 저장…", key: "e") { [weak self] in self?.active?.model.exportPagesAsPDF() })
        file.addItem(item("PDF 자동 분할…") { [weak self] in
            if let model = self?.active?.model { NotificationCenter.default.post(name: .showPDFSplit, object: model) }
        })
        file.addItem(item("용량 줄여 저장…") { [weak self] in self?.active?.model.saveCompressed() })
        file.addItem(item("암호 설정…") { [weak self] in self?.active?.model.presentPasswordSettings() })
        file.addItem(item("인쇄…", key: "p") { [weak self] in self?.active?.model.printDocument() })
        let edit = menu("편집")
        edit.addItem(item("실행 취소", key: "z") { [weak self] in
            if !TextUndo.undo(in: NSApp.keyWindow) { self?.active?.model.undo() }
        })
        edit.addItem(item("다시 실행", key: "z", modifiers: [.command, .shift]) { [weak self] in
            if !TextUndo.redo(in: NSApp.keyWindow) { self?.active?.model.redo() }
        })
        edit.addItem(.separator())
        for (title, selector, key) in [("오려두기", "cut:", "x"), ("복사", "copy:", "c"), ("붙여넣기", "paste:", "v"), ("전체 선택", "selectAll:", "a")] {
            let item = NSMenuItem(title: title, action: NSSelectorFromString(selector), keyEquivalent: key)
            edit.addItem(item)
        }
        edit.addItem(item("찾기…", key: "f") { [weak self] in self?.active?.model.presentFind() })
        edit.addItem(item("다음 찾기", key: "g") { [weak self] in self?.active?.model.findNext() })
        edit.addItem(item("이전 찾기", key: "g", modifiers: [.command, .shift]) { [weak self] in self?.active?.model.findPrevious() })
        edit.addItem(item("스캔 글자 읽기…") { [weak self] in self?.active?.model.readAllScans() })
        let view = menu("보기")
        view.addItem(item("확대", key: "+") { [weak self] in self?.active?.model.zoomIn() })
        // Shift 없이 누르는 ⌘=도 확대로 받는다.
        let zoomIn = item("확대", key: "=") { [weak self] in self?.active?.model.zoomIn() }
        zoomIn.isHidden = true
        zoomIn.allowsKeyEquivalentWhenHidden = true
        view.addItem(zoomIn)
        view.addItem(item("축소", key: "-") { [weak self] in self?.active?.model.zoomOut() })
        view.addItem(item("실제 크기", key: "0") { [weak self] in self?.active?.model.setZoomPercent(100) })
        view.addItem(item("창 너비에 맞추기", key: "9") { [weak self] in self?.active?.model.fitToWindow() })
        view.addItem(item("페이지 전체를 창에 맞추기") { [weak self] in self?.active?.model.fitToPage() })
        view.addItem(item("맞춤 방식 바꾸기", key: "\\") { [weak self] in self?.active?.model.toggleFit() })
        // 한글 자판에서는 같은 글쇠가 ₩를 입력한다.
        let toggleFit = item("맞춤 방식 바꾸기", key: "₩") { [weak self] in self?.active?.model.toggleFit() }
        toggleFit.isHidden = true
        toggleFit.allowsKeyEquivalentWhenHidden = true
        view.addItem(toggleFit)
        view.addItem(.separator())
        view.addItem(item("두 쪽 보기") { [weak self] in
            guard let model = self?.active?.model else { return }
            model.setTwoPage(!model.isTwoPage)
        })
        view.addItem(item("왼쪽 패널 보기") { [weak self] in
            guard let model = self?.active?.model else { return }
            model.setSidebar(!model.showsSidebar)
        })
        let windows = menu("윈도우")
        windows.addItem(item("다음 탭", key: "]", modifiers: [.command, .shift]) { [weak self] in self?.cycleTab(1) })
        windows.addItem(item("이전 탭", key: "[", modifiers: [.command, .shift]) { [weak self] in self?.cycleTab(-1) })
        windows.addItem(item("탭을 새 창으로 이동") { [weak self] in self?.detachTab() })
        windows.addItem(item("탭 막대 표시/숨기기") { [weak self] in self?.active?.window?.toggleTabBar(nil) })
        NSApp.mainMenu = main
        NSApp.windowsMenu = windows
    }

    /// 같은 창 그룹의 다음 또는 이전 탭을 활성화한다.
    private func cycleTab(_ direction: Int) {
        guard let window = active?.window, let tabs = window.tabbedWindows,
              let index = tabs.firstIndex(where: { $0 === window }), tabs.count > 1 else { return }
        tabs[(index + direction + tabs.count) % tabs.count].makeKeyAndOrderFront(nil)
    }

    /// 현재 탭을 독립된 문서 창으로 분리한다.
    private func detachTab() {
        guard let window = active?.window, let group = window.tabGroup, group.windows.count > 1 else { return }
        group.removeWindow(window)
        window.makeKeyAndOrderFront(nil)
    }

    private func showAbout() {
        if aboutWindow == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: AboutView()))
            window.title = "PDFEditor 정보"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.center()
            aboutWindow = window
        }
        aboutWindow?.makeKeyAndOrderFront(nil)
    }
}
