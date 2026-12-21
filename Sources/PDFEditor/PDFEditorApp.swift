import AppKit
import SwiftUI


struct PDFEditorApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    private let model = PDFEditorModel.shared

    var body: some Scene {
        Window("PDF 편집기", id: "main") {
            ContentView(model: model)
        }
        .defaultSize(width: 1100, height: 760)
        .commands {
            AboutCommands()
            CommandGroup(replacing: .newItem) {
                Button("새 PDF 만들기") { model.newBlankDocument() }
                    .keyboardShortcut("n")
                Button("열기…") { model.presentOpenPanel() }
                    .keyboardShortcut("o")
            }
            CommandGroup(replacing: .saveItem) {
                Button("저장") { model.save() }
                    .keyboardShortcut("s")
                    .disabled(!model.canSave)
                Button("새 이름으로 저장…") { model.saveAs() }
                    .keyboardShortcut("s", modifiers: [.command, .shift])
                    .disabled(model.document == nil)
                Button("페이지를 이미지로 저장…") { model.exportPagesAsImages() }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                    .disabled(model.document == nil)
                Button("선택한 페이지를 PDF로 저장…") { model.exportPagesAsPDF() }
                    .keyboardShortcut("e")
                    .disabled(model.document == nil)
                Button("PDF 자동 분할…") {
                    NotificationCenter.default.post(name: .showPDFSplit, object: nil)
                }
                .disabled(model.document == nil)
                Button("용량 줄여 저장…") { model.saveCompressed() }
                    .disabled(model.document == nil)
            }
            CommandGroup(after: .pasteboard) {
                Button("텍스트 복사") { model.copySelectedText() }
                    .disabled(model.document == nil)
                Button("찾기…") { model.presentFind() }
                    .keyboardShortcut("f")
                    .disabled(model.document == nil)
                Button("다음 찾기") { model.findNext() }
                    .keyboardShortcut("g")
                    .disabled(model.document == nil)
                Button("이전 찾기") { model.findPrevious() }
                    .keyboardShortcut("g", modifiers: [.command, .shift])
                    .disabled(model.document == nil)
            }
            CommandGroup(replacing: .printItem) {
                Button("인쇄…") { model.printDocument() }
                    .keyboardShortcut("p")
                    .disabled(model.document == nil)
            }
            CommandGroup(replacing: .undoRedo) {
                Button("실행 취소") { model.undo() }
                    .keyboardShortcut("z")
                    .disabled(!model.canUndo)
                Button("다시 실행") { model.redo() }
                    .keyboardShortcut("z", modifiers: [.command, .shift])
                    .disabled(!model.canRedo)
            }
        }

        Window("PDFEditor 정보", id: "about") {
            AboutView()
        }
        .windowResizability(.contentSize)
    }
}

private struct AboutCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("PDFEditor 정보") {
                openWindow(id: "about")
            }
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(500))
            PDFEditorModel.shared.offerRecovery()
        }
    }

    // Finder에서 PDF를 더블클릭/드롭해 열 때
    func application(_ application: NSApplication, open urls: [URL]) {
        if let url = urls.first(where: { $0.pathExtension.lowercased() == "pdf" }) {
            PDFEditorModel.shared.open(url: url)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let model = PDFEditorModel.shared
        guard model.confirmDiscardIfNeeded() else { return .terminateCancel }
        if model.isEdited { model.clearRecoveryAfterDiscard() }
        return .terminateNow
    }
}
