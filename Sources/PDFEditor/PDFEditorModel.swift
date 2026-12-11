import AppKit
import Observation
import PDFKit
import UniformTypeIdentifiers

/// 문서 안의 페이지 하나(썸네일 목록의 행 하나)에 대응한다.
@MainActor @Observable
final class PageEntry: Identifiable {
    let id = UUID()
    let page: PDFPage
    /// 회전 등으로 썸네일을 다시 그려야 할 때 증가한다.
    var revision = 0

    init(page: PDFPage) {
        self.page = page
    }
}

/// 되돌리기/다시 실행이 가능한 편집 동작.
enum PageEdit {
    case insert(entries: [PageEntry], at: Int)
    case remove(entries: [PageEntry], at: Int)
    case rotate(entry: PageEntry, degrees: Int)
    /// `from` 위치의 페이지를 `to`(이동 후 최종 인덱스)로 옮긴다.
    case move(entry: PageEntry, from: Int, to: Int)

    var inverse: PageEdit {
        switch self {
        case let .insert(entries, at): return .remove(entries: entries, at: at)
        case let .remove(entries, at): return .insert(entries: entries, at: at)
        case let .rotate(entry, degrees): return .rotate(entry: entry, degrees: -degrees)
        case let .move(entry, from, to): return .move(entry: entry, from: to, to: from)
        }
    }
}

struct EditRecord {
    let id = UUID()
    let edit: PageEdit
}

@MainActor @Observable
final class PDFEditorModel {
    static let shared = PDFEditorModel()

    // MARK: - 상태

    let pdfView = PDFView()

    private(set) var document: PDFDocument?
    private(set) var fileURL: URL?
    private(set) var entries: [PageEntry] = []
    var selectedID: PageEntry.ID?

    private(set) var undoStack: [EditRecord] = []
    private(set) var redoStack: [EditRecord] = []
    /// 마지막으로 저장(또는 열기)했을 때 undo 스택 맨 위 기록의 id.
    private var savedTopID: UUID?

    @ObservationIgnored private var ignorePageChangesUntil: ContinuousClock.Instant = .now
    @ObservationIgnored private var pageChangeTask: Task<Void, Never>?

    var isEdited: Bool { document != nil && undoStack.last?.id != savedTopID }
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    var selectedIndex: Int? {
        guard let selectedID else { return nil }
        return entries.firstIndex { $0.id == selectedID }
    }

    /// 아직 파일로 저장된 적 없는 새 문서인가
    var isUntitled: Bool { document != nil && fileURL == nil }
    /// 저장 메뉴/버튼 활성화 조건: 새 문서이거나 편집된 문서
    var canSave: Bool { document != nil && (fileURL == nil || isEdited) }

    var title: String {
        guard document != nil else { return "PDF 편집기" }
        let name = fileURL?.lastPathComponent ?? "제목 없음.pdf"
        return name + (isEdited ? " — 편집됨" : "")
    }

    // MARK: - 초기화

    init() {
        pdfView.autoScales = true
        pdfView.displayMode = .singlePageContinuous
        pdfView.displayDirection = .vertical
        pdfView.displaysPageBreaks = true
        pdfView.backgroundColor = .underPageBackgroundColor

        // 상세 화면을 스크롤해서 현재 페이지가 바뀌면 썸네일 선택을 맞춰준다.
        let pdfView = self.pdfView
        pageChangeTask = Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(named: .PDFViewPageChanged, object: pdfView) {
                self?.pdfPageChanged()
            }
        }
    }

    // MARK: - 열기

    func presentOpenPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = "열 PDF 파일을 선택하세요"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        open(url: url)
    }

    func open(url: URL) {
        guard url.pathExtension.lowercased() == "pdf" else {
            showError("PDF 파일만 열 수 있습니다.")
            return
        }
        guard confirmDiscardIfNeeded() else { return }

        // 파일 핸들을 잡고 있지 않도록 Data로 읽어 들인다(원본 덮어쓰기 안전).
        guard let data = try? Data(contentsOf: url), let doc = PDFDocument(data: data) else {
            showError("PDF 파일을 열 수 없습니다.")
            return
        }
        if doc.isLocked && !doc.unlock(withPassword: "") {
            showError("암호로 보호된 PDF는 아직 지원하지 않습니다.")
            return
        }
        guard doc.pageCount > 0 else {
            showError("페이지가 없는 PDF입니다.")
            return
        }

        load(doc, url: url)
        NSDocumentController.shared.noteNewRecentDocumentURL(url)
    }

    /// 빈 페이지 한 장짜리 새 PDF를 만든다. (저장 전까지는 파일 경로가 없다)
    func newBlankDocument() {
        guard confirmDiscardIfNeeded() else { return }
        guard let page = ImagePageFactory.makeBlankPage() else {
            showError("새 PDF를 만들 수 없습니다.")
            return
        }
        let doc = PDFDocument()
        doc.insert(page, at: 0)
        load(doc, url: nil)
    }

    private func load(_ doc: PDFDocument, url: URL?) {
        document = doc
        fileURL = url
        entries = (0..<doc.pageCount).compactMap { doc.page(at: $0) }.map(PageEntry.init)
        undoStack = []
        redoStack = []
        savedTopID = nil
        pdfView.document = doc
        if let first = entries.first {
            selectedID = first.id
            navigate(to: first)
        }
    }

    // MARK: - 선택 / 이동

    /// 사용자가 썸네일을 눌렀을 때.
    func userSelected(_ id: PageEntry.ID?) {
        guard let id, let entry = entries.first(where: { $0.id == id }) else { return }
        selectedID = id
        navigate(to: entry)
    }

    private func navigate(to entry: PageEntry) {
        // 곧바로 도착하는 PageChanged 알림이 선택 상태를 덮어쓰지 않도록 잠시 무시한다.
        ignorePageChangesUntil = .now + .milliseconds(400)
        if pdfView.currentPage !== entry.page {
            pdfView.go(to: entry.page)
        }
    }

    private func pdfPageChanged() {
        guard .now >= ignorePageChangesUntil else { return }
        guard let page = pdfView.currentPage,
              let entry = entries.first(where: { $0.page === page }) else { return }
        if selectedID != entry.id {
            selectedID = entry.id
        }
    }

    // MARK: - 편집

    func rotateRight(_ entry: PageEntry) {
        perform(.rotate(entry: entry, degrees: 90))
    }

    func rotateLeft(_ entry: PageEntry) {
        perform(.rotate(entry: entry, degrees: -90))
    }

    /// 페이지를 `destination`(이동 후 최종 인덱스)으로 옮긴다.
    func move(_ entry: PageEntry, to destination: Int) {
        guard let from = entries.firstIndex(where: { $0 === entry }) else { return }
        let to = min(max(destination, 0), entries.count - 1)
        guard from != to else { return }
        perform(.move(entry: entry, from: from, to: to))
    }

    func moveUp(_ entry: PageEntry) {
        guard let index = entries.firstIndex(where: { $0 === entry }) else { return }
        move(entry, to: index - 1)
    }

    func moveDown(_ entry: PageEntry) {
        guard let index = entries.firstIndex(where: { $0 === entry }) else { return }
        move(entry, to: index + 1)
    }

    func moveToFirst(_ entry: PageEntry) { move(entry, to: 0) }

    func moveToLast(_ entry: PageEntry) { move(entry, to: entries.count - 1) }

    /// 썸네일 드래그로 순서를 바꿀 때(SwiftUI onMove 규약: destination은 이동 전 기준).
    func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        guard let from = source.first, entries.indices.contains(from) else { return }
        move(entries[from], to: destination > from ? destination - 1 : destination)
    }

    func delete(_ entry: PageEntry) {
        guard entries.count > 1 else {
            showError("마지막 한 페이지는 삭제할 수 없습니다.")
            return
        }
        guard let index = entries.firstIndex(where: { $0 === entry }) else { return }
        perform(.remove(entries: [entry], at: index))
    }

    /// 파일 탐색기를 열어 이미지/PDF를 고르고, 기준 페이지의 위/아래에 페이지로 추가한다.
    /// 이미지는 한 장당 한 페이지, PDF는 모든 페이지가 순서대로 들어간다.
    func addFiles(relativeTo entry: PageEntry, below: Bool) {
        guard let index = entries.firstIndex(where: { $0 === entry }) else { return }

        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image, .pdf]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.message = below ? "아래에 추가할 이미지/PDF를 선택하세요" : "위에 추가할 이미지/PDF를 선택하세요"
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }

        // 이미지 페이지의 가로 길이는 기준 페이지(회전 반영)에 맞춘다.
        let bounds = entry.page.bounds(for: .cropBox)
        let isSideways = entry.page.rotation % 180 != 0
        let width = isSideways ? bounds.height : bounds.width

        var newEntries: [PageEntry] = []
        var failed: [String] = []
        for url in panel.urls {
            if url.pathExtension.lowercased() == "pdf" {
                if let pages = Self.pages(fromPDF: url) {
                    newEntries += pages.map(PageEntry.init)
                } else {
                    failed.append(url.lastPathComponent)
                }
            } else if let page = ImagePageFactory.makePage(from: url, width: max(width, 100)) {
                newEntries.append(PageEntry(page: page))
            } else {
                failed.append(url.lastPathComponent)
            }
        }
        if !failed.isEmpty {
            showError("다음 파일을 추가하지 못했습니다:\n" + failed.joined(separator: "\n"))
        }
        guard !newEntries.isEmpty else { return }
        perform(.insert(entries: newEntries, at: below ? index + 1 : index))
    }

    /// PDF 파일의 모든 페이지를 복사해 돌려준다. 열 수 없거나 암호가 걸려 있으면 nil.
    private static func pages(fromPDF url: URL) -> [PDFPage]? {
        guard let data = try? Data(contentsOf: url), let doc = PDFDocument(data: data) else { return nil }
        if doc.isLocked && !doc.unlock(withPassword: "") { return nil }
        let pages = (0..<doc.pageCount).compactMap { doc.page(at: $0)?.copy() as? PDFPage }
        return pages.isEmpty ? nil : pages
    }

    private func perform(_ edit: PageEdit) {
        apply(edit)
        undoStack.append(EditRecord(edit: edit))
        redoStack.removeAll()
    }

    func undo() {
        guard let record = undoStack.popLast() else { return }
        apply(record.edit.inverse)
        redoStack.append(record)
    }

    func redo() {
        guard let record = redoStack.popLast() else { return }
        apply(record.edit)
        undoStack.append(record)
    }

    /// 문서·목록에 편집을 실제로 반영하고, 선택/화면을 갱신한다.
    private func apply(_ edit: PageEdit) {
        guard let document else { return }
        var focus: PageEntry?

        switch edit {
        case let .insert(newEntries, at):
            for (offset, entry) in newEntries.enumerated() {
                document.insert(entry.page, at: at + offset)
                entries.insert(entry, at: at + offset)
            }
            focus = newEntries.first

        case let .remove(removed, at):
            for _ in removed { document.removePage(at: at) }
            entries.removeSubrange(at..<(at + removed.count))
            focus = entries.isEmpty ? nil : entries[min(at, entries.count - 1)]

        case let .rotate(entry, degrees):
            entry.page.rotation = ((entry.page.rotation + degrees) % 360 + 360) % 360
            entry.revision += 1
            focus = entry

        case let .move(entry, from, to):
            document.removePage(at: from)
            document.insert(entry.page, at: to)
            entries.remove(at: from)
            entries.insert(entry, at: to)
            focus = entry
        }

        pdfView.layoutDocumentView()
        if let focus {
            selectedID = focus.id
            navigate(to: focus)
        }
    }

    // MARK: - 저장

    /// ⌘S: 편집된 상태라면 새 이름으로 저장하도록 유도하는 팝업을 띄운다.
    func save() {
        guard canSave else { return }
        // 아직 파일이 없는 새 문서는 바로 저장 위치를 고르게 한다.
        guard let fileURL else {
            saveAs()
            return
        }

        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "편집된 내용이 있습니다"
        alert.informativeText = "원본 파일을 보존하려면 새 이름으로 저장하세요.\n“\(fileURL.lastPathComponent)”"
        alert.addButton(withTitle: "새 이름으로 저장…")
        alert.addButton(withTitle: "원본에 덮어쓰기")
        alert.addButton(withTitle: "취소")

        switch alert.runModal() {
        case .alertFirstButtonReturn: _ = saveAs()
        case .alertSecondButtonReturn: _ = write(to: fileURL)
        default: break
        }
    }

    /// 새 이름으로 저장. 저장이 완료되면 true.
    @discardableResult
    func saveAs() -> Bool {
        guard document != nil else { return false }

        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.canCreateDirectories = true
        if let fileURL {
            panel.directoryURL = fileURL.deletingLastPathComponent()
            panel.nameFieldStringValue = fileURL.deletingPathExtension().lastPathComponent + "_편집.pdf"
        } else {
            panel.directoryURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            panel.nameFieldStringValue = "제목 없음.pdf"
        }
        panel.message = "편집한 PDF를 저장할 이름을 입력하세요"
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        return write(to: url)
    }

    private func write(to url: URL) -> Bool {
        guard let document, let data = document.dataRepresentation() else {
            showError("PDF 데이터를 만들 수 없습니다.")
            return false
        }
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            showError("저장하지 못했습니다.\n\(error.localizedDescription)")
            return false
        }
        fileURL = url
        savedTopID = undoStack.last?.id
        NSDocumentController.shared.noteNewRecentDocumentURL(url)
        return true
    }

    // MARK: - 알림창

    /// 저장하지 않은 편집이 있으면 확인을 받는다. 계속 진행해도 되면 true.
    func confirmDiscardIfNeeded() -> Bool {
        guard isEdited else { return true }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "저장하지 않은 편집 내용이 있습니다"
        alert.informativeText = "저장하지 않고 계속하면 편집한 내용이 사라집니다."
        alert.addButton(withTitle: "새 이름으로 저장…")
        alert.addButton(withTitle: "저장 안 함")
        alert.addButton(withTitle: "취소")

        switch alert.runModal() {
        case .alertFirstButtonReturn: return saveAs()
        case .alertSecondButtonReturn: return true
        default: return false
        }
    }

    private func showError(_ message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = message
        alert.addButton(withTitle: "확인")
        alert.runModal()
    }
}
