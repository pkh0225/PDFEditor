import AppKit
import Observation
import PDFKit
import UniformTypeIdentifiers

/// 문서 안의 페이지 하나(썸네일 목록의 행 하나)에 대응한다.
@MainActor @Observable
/// 문서 페이지와 썸네일 갱신 상태를 묶는다.
final class PageEntry: Identifiable {
    let id = UUID()
    var page: PDFPage
    /// 회전 등으로 썸네일을 다시 그려야 할 때 증가한다.
    var revision = 0

    init(page: PDFPage) {
        self.page = page
    }
}

/// 주석이 놓인 페이지와 영역
struct AnnotationLocation {
    let entry: PageEntry
    let bounds: CGRect
}

/// 되돌리기/다시 실행이 가능한 편집 동작.
enum PageEdit {
    case insert(entries: [PageEntry], at: Int)
    case remove(entries: [PageEntry], at: Int)
    case rotate(entry: PageEntry, degrees: Int)
    case crop(entry: PageEntry, from: CGRect, to: CGRect)
    case resize(entry: PageEntry, from: PageBoxes, to: PageBoxes)
    /// 기울기를 맞춘 페이지로 바꾼다. 실행 취소하면 원래 페이지로 되돌린다.
    case replacePage(entry: PageEntry, from: PDFPage, to: PDFPage)
    /// `from` 위치의 페이지를 `to`(이동 후 최종 인덱스)로 옮긴다.
    case move(entry: PageEntry, from: Int, to: Int)
    /// 페이지 순서를 통째로 바꾼다. 여러 장을 함께 옮길 때 쓴다.
    case reorder(from: [PageEntry], to: [PageEntry])
    /// 페이지에 주석(텍스트/손글씨)을 추가/삭제/수정한다.
    case addAnnotation(annotation: PDFAnnotation, entry: PageEntry)
    case removeAnnotation(annotation: PDFAnnotation, entry: PageEntry)
    case modifyAnnotation(annotation: PDFAnnotation, entry: PageEntry, from: AnnotationSnapshot, to: AnnotationSnapshot)
    /// 주석을 다른 페이지로 옮긴다.
    case relocateAnnotation(annotation: PDFAnnotation, from: AnnotationLocation, to: AnnotationLocation)
    /// 목차 전체를 바꾼다.
    case outline(from: [OutlineState], to: [OutlineState])
    /// 여러 편집을 한 번의 실행 취소로 묶는다. (여러 페이지에 걸친 형광펜 등)
    case batch([PageEdit])

    var inverse: PageEdit {
        switch self {
        case let .insert(entries, at): return .remove(entries: entries, at: at)
        case let .remove(entries, at): return .insert(entries: entries, at: at)
        case let .rotate(entry, degrees): return .rotate(entry: entry, degrees: -degrees)
        case let .crop(entry, from, to): return .crop(entry: entry, from: to, to: from)
        case let .resize(entry, from, to): return .resize(entry: entry, from: to, to: from)
        case let .replacePage(entry, from, to): return .replacePage(entry: entry, from: to, to: from)
        case let .move(entry, from, to): return .move(entry: entry, from: to, to: from)
        case let .reorder(from, to): return .reorder(from: to, to: from)
        case let .addAnnotation(a, entry): return .removeAnnotation(annotation: a, entry: entry)
        case let .removeAnnotation(a, entry): return .addAnnotation(annotation: a, entry: entry)
        case let .modifyAnnotation(a, entry, from, to): return .modifyAnnotation(annotation: a, entry: entry, from: to, to: from)
        case let .relocateAnnotation(a, from, to): return .relocateAnnotation(annotation: a, from: to, to: from)
        case let .outline(from, to): return .outline(from: to, to: from)
        case let .batch(edits): return .batch(edits.reversed().map(\.inverse))
        }
    }
}

/// 용지 영역과 표시 영역을 크기 변경 전후에 보관한다.
struct PageBoxes {
    let media: CGRect
    let crop: CGRect
}

/// 페이지를 옮길 위치
enum PagePlacement {
    case up, down, first, last
}

/// 창 크기에 맞춰 배율을 자동으로 정하는 방식
enum PageFit {
    /// 사용자가 정한 배율을 그대로 쓴다.
    case none
    /// 가장 넓은 페이지가 창 너비를 채운다.
    case width
    /// 페이지 전체가 창 안에 보인다.
    case page
}

/// 편집 동작과 고유 기록 번호를 보관한다.
struct EditRecord {
    let id = UUID()
    let edit: PageEdit
}

@MainActor @Observable
/// 문서별 페이지, 주석, 저장 상태와 편집 기록을 관리한다.
final class PDFEditorModel {
    /// 문서별 복구 사본을 구분하는 식별자다.
    private var recoveryID = UUID()
    var onOpenRequested: ((URL) -> Void)?
    var onNewRequested: (() -> Void)?
    /// 이 문서의 탭을 앞으로 가져온다.
    var onShowRequested: (() -> Void)?
    /// 열려 있는 문서 목록. 다른 문서로 페이지를 보낼 때 쓴다.
    @ObservationIgnored weak var openDocuments: OpenDocuments?
    /// 페이지를 끌 때 어느 문서의 페이지인지 구분하는 식별자다.
    let id = UUID()
    /// 지정한 파일이 다른 탭이나 창에 열려 있는지 확인한다.
    var isOpenInAnotherTab: ((URL) -> Bool)?

    func requestNewDocument() { onNewRequested?() }

    func requestOpen(_ url: URL) {
        if let onOpenRequested { onOpenRequested(url) }
        else { open(url: url) }
    }

    // MARK: - 상태

    let pdfView = AnnotatingPDFView()

    private(set) var document: PDFDocument?
    private(set) var fileURL: URL?
    private(set) var entries: [PageEntry] = []
    var selectedID: PageEntry.ID?
    var cropTarget: PageEntry?
    /// 용지 크기를 변경할 페이지 목록이다.
    var resizeTargets: [PageEntry] = []
    var isResizePresented = false
    var decorationMode: PageDecorationMode?
    /// 주석 목록 패널의 표시 여부다.
    var showsAnnotations = false

    /// 주석이 있는 페이지와 위치로 이동한다.
    func focusAnnotation(_ annotation: PDFAnnotation, on entry: PageEntry) {
        guard entries.contains(where: { $0 === entry }) else { return }
        setTool(.select)
        selectedIDs = [entry.id]
        selectedID = entry.id
        navigate(to: entry)
        pdfView.select(annotation, on: entry.page)
        pdfView.go(to: annotation.bounds, on: entry.page)
    }

    func editListedAnnotation(_ annotation: PDFAnnotation, on entry: PageEntry) {
        guard requireAnnotationEditing() else { return }
        focusAnnotation(annotation, on: entry)
        pdfView.onEditAnnotation?(annotation, entry.page)
    }

    func deleteListedAnnotation(_ annotation: PDFAnnotation, on entry: PageEntry) {
        guard entries.contains(where: { $0 === entry }), entry.page.annotations.contains(where: { $0 === annotation }) else { return }
        perform(.removeAnnotation(annotation: annotation, entry: entry))
    }

    /// 선택 범위에 워터마크 또는 페이지 번호를 추가한다.
    func addPageDecoration(_ mode: PageDecorationMode, text: String, size: CGFloat, opacity: Double,
                           start: Int, allPages: Bool) {
        let targets = allPages ? entries : selectedEntries
        guard !targets.isEmpty, size > 0 else { return }
        let edits: [PageEdit] = targets.enumerated().compactMap { offset, entry in
            let label = mode == .number ? String(start + offset) : text
            guard !label.isEmpty else { return nil }
            let page = entry.page
            // 회전한 페이지에서도 화면에 보이는 방향을 기준으로 놓는다.
            let displayed = page.displayedSize
            guard displayed.width > 0, displayed.height > 0 else { return nil }
            let height = AnnotationFactory.textBounds(for: label, topLeft: .zero, fontSize: size).height
            let y = mode == .watermark ? 0.5 : min((24 + height / 2) / displayed.height, 0.5)
            let annotation = PageLabelAnnotation(
                text: label, center: page.pagePoint(displayedUnit: CGPoint(x: 0.5, y: y)), color: .black,
                fontSize: size, opacity: opacity, angle: (page.rotation % 360 + 360) % 360)
            return .addAnnotation(annotation: annotation, entry: entry)
        }
        if !edits.isEmpty { perform(.batch(edits)) }
    }
    // MARK: - 목차 상태

    /// 왼쪽 패널에 목차를 보여 주는가. 아니면 썸네일을 보여 준다.
    var showsOutline = false
    /// 펼친 목차 항목
    private var expandedOutline: Set<ObjectIdentifier> = []
    /// 목차 객체는 관찰되지 않으므로 바뀔 때마다 증가시켜 화면을 갱신한다.
    private var outlineRevision = 0
    /// 문서를 연 뒤 목차를 편집했는가.
    @ObservationIgnored private var outlineEdited = false
    /// PDFKit이 목차 변경을 저장하도록 준비를 마쳤는가.
    @ObservationIgnored private var savesOutlineChanges = false
    /// 목차가 가리키는 위치와 그 페이지. PDFKit은 페이지를 지우거나 교체하면 연결을 잃으므로 따로 기억한다.
    @ObservationIgnored private let outlineTargets = NSMapTable<PDFDestination, PageEntry>(
        keyOptions: [.strongMemory, .objectPointerPersonality], valueOptions: .strongMemory)

    /// 썸네일 목록에서 고른 페이지들. 여러 장이면 삭제·회전·이동이 이 페이지들에 적용된다.
    private(set) var selectedIDs: Set<PageEntry.ID> = []

    /// 현재 선택된 도구 (텍스트 추가 / 손글씨 / 기본)
    private(set) var tool: EditTool = .select
    /// 새로 만들 때 쓰는 기본 스타일 (이미 만든 주석과는 연결되지 않는다)
    private(set) var textColor = AnnotationFactory.defaultTextColor
    private(set) var textSize = AnnotationFactory.defaultTextSize
    private(set) var inkColor = AnnotationFactory.defaultInkColor
    private(set) var inkWidth = AnnotationFactory.defaultInkWidth
    private(set) var markupColor = AnnotationFactory.defaultMarkupColor
    /// 사각형·원·타원·화살표를 새로 그릴 때 안쪽 색. nil이면 테두리만 그린다.
    private(set) var shapeFillColor: NSColor?
    /// 서명/이미지 도구로 올려 둘 그림
    @ObservationIgnored private var stampImage: NSImage?
    @ObservationIgnored private var stampMaxWidth: CGFloat = 200

    // MARK: - 찾기

    private(set) var isFindPresented = false
    private(set) var findQuery = ""
    /// 찾기 칸에 다시 포커스를 줄 때 증가한다.
    private(set) var findFocusToken = 0
    private(set) var findMatchCount = 0
    private(set) var isSearching = false
    @ObservationIgnored private var findTask: Task<Void, Never>?
    /// 0부터 시작하는 현재 일치 위치. 일치가 없으면 0.
    private(set) var findMatchPosition = 0
    @ObservationIgnored private var findMatches: [FindMatch] = []
    /// 글자 정보가 없는 페이지를 읽는 동안 찾기 막대에 보여 줄 문구
    private(set) var searchProgress: String?
    /// 찾는 중에 다음/이전 찾기를 눌렀는가. 찾기가 끝나면 첫 결과를 바로 보여 준다.
    @ObservationIgnored private var revealsWhenFound = false
    /// 문자 인식으로 읽은 페이지. 다시 읽는 데 오래 걸리므로 문서가 열려 있는 동안 남겨 둔다.
    @ObservationIgnored private var recognizedPages: [PageEntry.ID: RecognizedPage] = [:]

    /// 찾은 자리. 글자 정보가 있는 페이지는 `selection`, 문자 인식으로 읽은 페이지는 `areas`(페이지 좌표)를 쓴다.
    private struct FindMatch {
        let page: PDFPage
        var selection: PDFSelection?
        var areas: [CGRect] = []
    }

    /// 페이지의 인식 결과와 그때의 페이지 상태
    private final class RecognizedPage {
        weak var page: PDFPage?
        let rotation: Int
        let crop: CGRect
        let task: Task<RecognizedText, Never>
        /// 다 읽은 뒤에 채워진다. 마우스를 끄는 동안 기다리지 않고 쓰기 위한 값이다.
        private(set) var text: ScannedText?

        init(page: PDFPage, task: Task<RecognizedText, Never>) {
            self.page = page
            rotation = page.rotation
            crop = page.bounds(for: .cropBox)
            self.task = task
        }

        func finish(_ recognized: RecognizedText) {
            guard text == nil, let page else { return }
            text = ScannedText(recognized, size: page.displayedSize)
        }
    }

    /// 스캔한 글자를 읽을지에 대한 답. 문서를 새로 열면 다시 묻는다.
    private enum ScanAnswer {
        case none
        case accepted
        case declined
        /// 읽다가 멈췄다. 그 뒤로는 쓰려는 페이지만 읽는다.
        case stopped
    }
    @ObservationIgnored private var scanAnswer = ScanAnswer.none
    /// 현재 일치를 화면에 보여 준 뒤인가. 입력 중에는 아직 아니다.
    @ObservationIgnored private var findDidReveal = false
    /// 선택한 글자로 찾을 때, 첫 결과로 삼을 자리.
    @ObservationIgnored private var findAnchor: FindAnchor?

    private enum FindAnchor {
        case text(page: PDFPage, location: Int)
        case scan(page: PDFPage, area: CGRect)
    }
    /// PDFView의 현재 배율 (1.0 = 100%)
    private(set) var scaleFactor: CGFloat = 1
    /// 창에 맞추는 방식. 문서를 열면 너비 맞춤으로 시작한다.
    private(set) var fit = PageFit.width
    /// 창 너비에 맞춰 자동으로 채우는 보기 중인가
    var isFitToWindow: Bool { fit == .width }
    /// 맞춤 단추를 다음에 누르면 페이지 맞춤이 되는가. 직접 확대해도 마지막에 고른 맞춤의 다음 차례를 지킨다.
    private(set) var isNextFitPage = true
    /// 두 페이지를 나란히 보여 주는가
    private(set) var isTwoPage = false
    @ObservationIgnored private var lastFitViewSize = CGSize.zero
    @ObservationIgnored private var fitScale: CGFloat = 0
    @ObservationIgnored private var needsInitialFit = false

    /// 왼쪽 패널을 보여 주는가
    private(set) var showsSidebar = true
    /// 주석 도구 막대를 펼쳤는가
    private(set) var showsAnnotationTools = false

    /// 뷰가 창에 연결되면 첫 페이지를 화면에 맞춘다.
    func prepareInitialDisplay() {
        guard needsInitialFit, pdfView.window != nil, pdfView.bounds.width > 20,
              let first = entries.first else { return }
        needsInitialFit = false
        pdfView.layoutDocumentView()
        pdfView.go(to: first.page)
        applyFitScale(force: true)
        // 본문을 누르지 않아도 방향키와 PageUp·PageDown이 바로 듣게 한다.
        focusDocument()
    }

    /// 키 입력을 본문이 받게 한다.
    func focusDocument() {
        guard document != nil else { return }
        pdfView.window?.makeFirstResponder(pdfView)
    }
    /// 글자 기울기를 맞추는 중인가. 그동안 같은 버튼을 다시 누르지 못하게 한다.
    private(set) var isStraightening = false
    /// 기울기를 맞추는 동안 화면에 보여줄 문구.
    private(set) var straighteningLabel = "기울기를 맞추는 중…"

    private(set) var undoStack: [EditRecord] = []
    private(set) var redoStack: [EditRecord] = []
    /// 마지막으로 저장(또는 열기)했을 때 undo 스택 맨 위 기록의 id.
    private var savedTopID: UUID?
    @ObservationIgnored private var recoveryTask: Task<Void, Never>?
    private var recoveredDirty = false

    /// 열린 문서가 지켜야 할 암호와 편집 제한. 없으면 nil.
    private(set) var protection: PDFProtection?
    /// 다음 저장 때 적용할 암호 변경. 실행 취소 기록에는 남지 않는다.
    private(set) var passwordChange: PDFProtection.Change?
    /// 다음에 저장할 파일의 보호 상태
    private var targetProtection: PDFProtection? {
        switch passwordChange {
        case let .set(password): return PDFProtection(password: password)
        case .remove: return nil
        case nil: return protection
        }
    }
    /// 발췌·분할한 PDF에 걸 보호 상태
    var derivedProtection: PDFProtection? { targetProtection?.forDerivedFile }

    /// 양식 칸 하나의 입력 상태.
    private struct FormValue: Equatable {
        let text: String?
        let state: Int

        init(_ widget: PDFAnnotation) {
            text = widget.widgetStringValue
            state = widget.buttonWidgetState.rawValue
        }
    }
    /// 마지막으로 열거나 저장했을 때의 양식 값. 양식 입력은 PDFKit이 직접 처리해 실행 취소 기록에 남지 않는다.
    @ObservationIgnored private var formBaseline: [(widget: PDFAnnotation, value: FormValue)] = []
    /// 양식 값이 마지막 저장 상태와 다른가.
    private var formEdited = false
    @ObservationIgnored private var formTasks: [Task<Void, Never>] = []

    @ObservationIgnored private var ignorePageChangesUntil: ContinuousClock.Instant = .now
    @ObservationIgnored private var pageChangeTask: Task<Void, Never>?
    @ObservationIgnored private var scaleChangeTask: Task<Void, Never>?
    @ObservationIgnored private var frameChangeTask: Task<Void, Never>?
    /// 맞춤 배율을 우리가 적용하는 중인지. 이 동안의 배율 알림은 맞춤 모드를 끄지 않는다.
    @ObservationIgnored private var applyingFit = false

    var isEdited: Bool { document != nil && (recoveredDirty || formEdited || passwordChange != nil || undoStack.last?.id != savedTopID) }
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    var zoomPercent: Int { Int((scaleFactor * 100).rounded()) }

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
        return name + (isEditingRestricted ? " — 편집 제한됨" : "") + (isEdited ? " — 편집됨" : "")
    }

    // MARK: - 초기화

    deinit {
        // 알림을 기다리는 작업이 pdfView와 문서를 붙잡고 있으므로 탭을 닫을 때 끝낸다.
        for task in [pageChangeTask, scaleChangeTask, frameChangeTask, findTask, recoveryTask] { task?.cancel() }
        for task in formTasks { task.cancel() }
    }

    init() {
        pdfView.autoScales = false
        pdfView.displayMode = .singlePageContinuous
        pdfView.displayDirection = .vertical
        pdfView.displaysPageBreaks = true
        pdfView.backgroundColor = .underPageBackgroundColor
        // 고해상도 스캔(수천 pt)도 창에 맞출 수 있게 최소 배율을 낮춘다.
        pdfView.minScaleFactor = 0.001
        pdfView.maxScaleFactor = 8
        pdfView.postsFrameChangedNotifications = true
        configureAnnotationCallbacks()
        observeFormEditing()
        pdfView.onBoundsLayout = { [weak self] in
            guard let self, self.fit != .none, !self.applyingFit else { return }
            self.prepareInitialDisplay()
            self.applyFitScale()
        }

        // 상세 화면을 스크롤해서 현재 페이지가 바뀌면 썸네일 선택을 맞춰준다.
        let pdfView = self.pdfView
        pageChangeTask = Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(named: .PDFViewPageChanged, object: pdfView) {
                self?.pdfPageChanged()
            }
        }
        // 확대/축소(휠, 핀치, 화면 맞춤 포함)가 바뀌면 배율 표시를 맞춘다.
        scaleChangeTask = Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(named: .PDFViewScaleChanged, object: pdfView) {
                self?.pdfScaleChanged()
            }
        }
        // 창·스플릿 크기가 바뀌면 보고 있는 페이지에 다시 맞춘다.
        frameChangeTask = Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(named: NSView.frameDidChangeNotification, object: pdfView) {
                guard let self, self.fit != .none, !self.applyingFit else { continue }
                self.applyFitScale()
            }
        }
    }

    // MARK: - 양식 입력

    /// PDFKit이 처리하는 양식 입력을 감지한다. 문서 창보다 오래 남지 않도록 pdfView를 붙잡지 않는다.
    private func observeFormEditing() {
        formTasks.append(Task { [weak self] in
            for await note in NotificationCenter.default.notifications(named: NSText.didChangeNotification) {
                guard let self else { return }
                if let editor = note.object as? NSView, editor.isDescendant(of: self.pdfView) { self.refreshFormEdited() }
            }
        })
        formTasks.append(Task { [weak self] in
            for await note in NotificationCenter.default.notifications(named: .PDFViewAnnotationHit) {
                guard let self else { return }
                guard note.object as? PDFView === self.pdfView else { continue }
                // 체크박스 값은 클릭 알림이 온 뒤에 바뀔 수 있다.
                try? await Task.sleep(for: .milliseconds(100))
                self.refreshFormEdited()
            }
        })
        formTasks.append(Task { [weak self] in
            // 목록에서 고르는 칸은 메뉴가 닫힌 뒤에 값이 정해진다.
            for await _ in NotificationCenter.default.notifications(named: NSMenu.didEndTrackingNotification) {
                guard let self else { return }
                guard !self.formBaseline.isEmpty else { continue }
                try? await Task.sleep(for: .milliseconds(100))
                self.refreshFormEdited()
            }
        })
    }

    private func captureFormBaseline() {
        formBaseline = []
        entries.forEach(trackFormFields)
        formEdited = false
    }

    /// 새로 들어온 페이지의 양식 칸을 비교 대상에 더한다.
    private func trackFormFields(on entry: PageEntry) {
        for widget in entry.page.annotations where widget.type?.contains("Widget") == true {
            if !formBaseline.contains(where: { $0.widget === widget }) {
                formBaseline.append((widget, FormValue(widget)))
            }
        }
    }

    /// 양식 값을 마지막 저장 상태와 비교해 편집 여부에 반영한다.
    func refreshFormEdited() {
        guard !formBaseline.isEmpty else { return }
        let edited = formBaseline.contains { FormValue($0.widget) != $0.value }
        if edited != formEdited { formEdited = edited }
        if edited { scheduleRecovery() }
    }

    /// 입력 중인 양식 칸을 마무리해 값을 문서에 반영한다. 저장하거나 닫기 전에 부른다.
    private func commitFormEditing() {
        if let window = pdfView.window, let responder = window.firstResponder as? NSView,
           responder is NSText || responder is NSControl, responder.isDescendant(of: pdfView) {
            window.makeFirstResponder(pdfView)
        }
        refreshFormEdited()
    }

    // MARK: - 문서 권한

    /// 소유자 암호로 일부 편집이 막힌 문서인가.
    var isEditingRestricted: Bool {
        // 문서의 권한은 관찰되지 않으므로, 소유자 암호를 확인했을 때 화면이 바뀌도록 읽어 둔다.
        _ = protection
        guard let document else { return false }
        return !document.allowsDocumentAssembly || !document.allowsCommenting
    }

    /// PDFKit은 권한이 없는 편집을 오류 없이 무시하므로, 기록을 남기기 전에 확인한다.
    private func isPermitted(_ edit: PageEdit) -> Bool {
        guard let document else { return false }
        switch edit {
        case .insert, .remove, .rotate, .replacePage, .move, .reorder, .outline:
            return document.allowsDocumentAssembly
        case .crop, .resize:
            return document.allowsDocumentChanges
        case .addAnnotation, .removeAnnotation, .modifyAnnotation, .relocateAnnotation:
            return document.allowsCommenting
        case let .batch(edits):
            return edits.allSatisfy(isPermitted)
        }
    }

    private func requirePageEditing() -> Bool {
        guard document?.allowsDocumentAssembly == false else { return true }
        showRestricted()
        return false
    }

    private func requireAnnotationEditing() -> Bool {
        guard document?.allowsCommenting == false else { return true }
        showRestricted()
        return false
    }

    private func showRestricted() {
        showError("이 PDF는 작성자가 편집을 제한해 이 작업을 할 수 없습니다.")
    }

    /// 핀치·휠로 배율을 직접 바꾸면 맞춤 모드를 끈다.
    /// 맞춤 적용으로 생긴 알림(조금 늦게 도착하는 경우 포함)은 무시한다.
    private func pdfScaleChanged() {
        let newScale = pdfView.scaleFactor
        if fit != .none, !applyingFit {
            if abs(newScale - fitScale) > 0.0001, fitScale > 0 {
                // PDFKit 배치 과정에서 바뀐 배율을 다음 화면 주기에 복원한다.
                Task { @MainActor [weak self] in
                    await Task.yield()
                    self?.applyFitScale(force: true)
                }
            }
            return
        }
        scaleFactor = newScale
    }

    // MARK: - 열기

    func presentOpenPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = "열 PDF 파일을 선택하세요"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        requestOpen(url)
    }

    /// 파일에서 PDF를 읽어 현재 편집 모델에 연다.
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
        guard case let .opened(password) = PasswordPrompt.unlock(doc, name: url.lastPathComponent) else { return }
        guard doc.pageCount > 0 else {
            showError("페이지가 없는 PDF입니다.")
            return
        }

        load(doc, url: url, protection: PDFProtection(document: doc, password: password, source: data))
        NSDocumentController.shared.noteNewRecentDocumentURL(url)
        offerPaperFit(for: entries)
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

    /// 문서를 교체하고 페이지 목록과 편집 기록을 초기화한다.
    private func load(_ doc: PDFDocument, url: URL?, protection: PDFProtection? = nil, recovering: Bool = false) {
        recoveryTask?.cancel()
        recoveryTask = nil
        if !recovering, document != nil {
            RecoveryStore.clear(recoveryID)
            recoveryID = UUID()
        }
        recoveredDirty = recovering
        self.protection = protection
        passwordChange = nil
        lastFitViewSize = .zero
        fitScale = 0
        stopSearching()
        recognizedPages = [:]
        scanAnswer = .none
        pdfView.clearScanSelection()
        findMatches = []
        findMatchCount = 0
        findMatchPosition = 0
        findQuery = ""
        pdfView.showRecognizedMatches([], current: nil)
        document = doc
        needsInitialFit = true
        fileURL = url
        entries = (0..<doc.pageCount).compactMap { doc.page(at: $0) }.map(PageEntry.init)
        undoStack = []
        redoStack = []
        savedTopID = nil
        outlineTargets.removeAllObjects()
        for item in doc.outlineRoot?.descendants ?? [] {
            guard let destination = item.destination, let page = destination.page else { continue }
            let index = doc.index(for: page)
            if entries.indices.contains(index) { outlineTargets.setObject(entries[index], forKey: destination) }
        }
        savesOutlineChanges = false
        outlineEdited = false
        expandedOutline = Set((doc.outlineRoot?.descendants ?? []).filter(\.isOpen).map(ObjectIdentifier.init))
        outlineRevision += 1
        setTool(.select)
        pdfView.deselectAnnotation()
        pdfView.allowsAnnotationEditing = doc.allowsCommenting
        captureFormBaseline()
        AnnotationFactory.prepareScreenDrawing(in: doc)
        setTwoPage(false)
        showsSidebar = true
        pdfView.document = doc
        pdfView.prepareScreenStrokes()
        // 문서를 열 때는 항상 화면을 꽉 채우는 맞춤 보기로 시작한다.
        fitToWindow()
        // 뷰가 막 화면에 올라온 경우 크기가 확정된 뒤 한 번 더 맞춘다.
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            // 그 사이 사용자가 직접 배율을 바꿨다면 건드리지 않는다.
            if self?.fit == .width { self?.fitToWindow() }
        }
        if let first = entries.first {
            selectedID = first.id
            selectedIDs = [first.id]
            navigate(to: first)
        }
    }

    // MARK: - 선택 / 이동

    /// 사용자가 썸네일을 눌렀을 때. 한 장만 고른 경우다.
    func userSelected(_ id: PageEntry.ID?) {
        guard let id else { return }
        userSelected([id])
    }

    /// 사용자가 썸네일 목록에서 페이지를 골랐을 때. ⌘클릭·⇧클릭이면 여러 장이 들어온다.
    func userSelected(_ ids: Set<PageEntry.ID>) {
        let next = Set(entries.map(\.id)).intersection(ids)
        guard !next.isEmpty else { return }
        let added = next.subtracting(selectedIDs)
        selectedIDs = next

        // 새로 누른 페이지가 하나면 그 페이지를, 아니면 지금 보던 페이지가 선택에 남아 있을 때 그대로 둔다.
        let focusID: PageEntry.ID
        if added.count == 1, let only = added.first {
            focusID = only
        } else if let selectedID, next.contains(selectedID) {
            focusID = selectedID
        } else if let first = entries.first(where: { next.contains($0.id) }) {
            focusID = first.id
        } else {
            return
        }
        selectedID = focusID
        if let entry = entries.first(where: { $0.id == focusID }) {
            navigate(to: entry)
        }
    }

    /// 지금 편집할 페이지들. 여러 장을 골랐으면 그 페이지들, 아니면 보고 있는 페이지.
    private var selectedEntries: [PageEntry] {
        let picked = entries.filter { selectedIDs.contains($0.id) }
        if !picked.isEmpty { return picked }
        if let selectedID, let entry = entries.first(where: { $0.id == selectedID }) { return [entry] }
        return []
    }

    private func navigate(to entry: PageEntry) {
        // 곧바로 도착하는 PageChanged 알림이 선택 상태를 덮어쓰지 않도록 잠시 무시한다.
        ignorePageChangesUntil = .now + .milliseconds(400)
        if pdfView.currentPage !== entry.page {
            pdfView.go(to: entry.page)
        }
    }

    /// 현재 페이지 변경을 썸네일 선택과 맞춤 상태에 반영한다.
    private func pdfPageChanged() {
        guard .now >= ignorePageChangesUntil else { return }
        guard let page = pdfView.currentPage,
              let index = entries.firstIndex(where: { $0.page === page }) else { return }
        // 두 쪽 보기에서 오른쪽 쪽을 골라 보는 동안, 같은 줄의 왼쪽 쪽으로 바뀌지 않게 한다.
        if isTwoPage, let selectedIndex, selectedIndex / 2 == index / 2 { return }
        let entry = entries[index]
        // 여러 장을 고른 채 그중 한 장을 보고 있으면 선택을 유지한다.
        if selectedIDs.contains(entry.id) {
            selectedID = entry.id
            return
        }
        if selectedID != entry.id {
            selectedID = entry.id
            selectedIDs = [entry.id]
        }
    }

    // MARK: - 편집

    /// 페이지의 표시 영역을 바꾸고 실행 취소 기록에 남긴다.
    func cropPage(_ entry: PageEntry, to bounds: CGRect) {
        guard entries.contains(where: { $0 === entry }), bounds.width > 1, bounds.height > 1 else { return }
        let old = entry.page.bounds(for: .cropBox)
        guard old != bounds else { return }
        perform(.crop(entry: entry, from: old, to: bounds))
    }

    func presentPageResize() {
        resizeTargets = selectedEntries
        isResizePresented = !resizeTargets.isEmpty
    }

    /// 선택한 페이지의 용지 크기를 바꾼다.
    func resizePages(to size: CGSize, fittingContent: Bool) {
        guard size.width.isFinite, size.height.isFinite, size.width > 1, size.height > 1 else { return }
        if fittingContent {
            fitContent(of: resizeTargets) { _ in size }
            return
        }
        let edits: [PageEdit] = resizeTargets.compactMap { entry in
            guard entries.contains(where: { $0 === entry }) else { return nil }
            let page = entry.page
            let crop = page.bounds(for: .cropBox)
            let old = PageBoxes(media: page.bounds(for: .mediaBox), crop: crop)
            let unrotated = page.rotation % 180 == 0 ? size : CGSize(width: size.height, height: size.width)
            let box = CGRect(x: crop.midX - unrotated.width / 2, y: crop.midY - unrotated.height / 2,
                             width: unrotated.width, height: unrotated.height)
            guard box != old.media || box != old.crop else { return nil }
            return .resize(entry: entry, from: old, to: PageBoxes(media: box, crop: box))
        }
        if !edits.isEmpty { perform(.batch(edits)) }
    }

    /// 페이지 내용을 비율에 맞춰 새 용지에 담는다. 여러 페이지도 한 번에 실행 취소된다.
    private func fitContent(of targets: [PageEntry], to size: (PDFPage) -> CGSize) {
        var edits: [PageEdit] = []
        for entry in targets where entries.contains(where: { $0 === entry }) {
            let page = entry.page
            guard let fitted = ImagePageFactory.fittingContent(of: page, to: size(page)) else {
                pdfView.prepareScreenStrokes()
                showError("페이지 내용을 용지에 맞출 수 없습니다.")
                return
            }
            edits.append(.replacePage(entry: entry, from: page, to: fitted))
        }
        pdfView.prepareScreenStrokes()
        if !edits.isEmpty { perform(.batch(edits)) }
    }

    /// 스캔 픽셀 수가 용지 크기로 잘못 저장된 페이지가 있으면 A4로 맞출지 묻는다.
    func offerPaperFit(for candidates: [PageEntry]) {
        guard document?.allowsDocumentAssembly == true else { return }
        let targets = candidates.filter { OversizedPage.isOversized($0.page) }
        guard !targets.isEmpty, confirmPaperFit(targets) else { return }
        let shownID = selectedID
        fitContent(of: targets, to: OversizedPage.a4Size)
        // 바꾼 페이지로 화면이 옮겨 가지 않고 보던 페이지에 머물게 한다.
        userSelected(shownID)
    }

    private func confirmPaperFit(_ targets: [PageEntry]) -> Bool {
        let numbers = targets.compactMap { target in entries.firstIndex { $0 === target }.map { $0 + 1 } }
        var pages = numbers.prefix(5).map(String.init).joined(separator: ", ") + "페이지"
        if numbers.count > 5 { pages += " 외 \(numbers.count - 5)페이지" }
        var details = "스캔 해상도가 용지 크기로 잘못 저장된 것 같습니다. A4 크기로 맞출까요?"
        if targets.count == 1, let target = targets.first {
            let size = OversizedPage.displayedSize(of: target.page)
            details = String(format: "현재 크기: 약 %.0f × %.0fmm\n", size.width * 25.4 / 72, size.height * 25.4 / 72) + details
        }
        details += "\n맞춘 뒤에도 ⌘Z로 되돌릴 수 있습니다."
        if targets.contains(where: { !$0.page.annotations.isEmpty }) {
            details += "\n\n이 페이지의 주석과 링크는 페이지에 합쳐져 개별 편집이나 클릭이 안 될 수 있습니다."
        }
        let alert = NSAlert()
        alert.messageText = "\(pages)가 일반 용지보다 훨씬 큽니다"
        alert.informativeText = details
        alert.addButton(withTitle: "A4로 맞추기")
        let keep = alert.addButton(withTitle: "그대로 두기")
        keep.keyEquivalent = "\u{1b}"  // Esc
        return alert.runModal() == .alertFirstButtonReturn
    }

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
    /// 여러 장을 고른 채 끌면 고른 페이지가 함께 옮겨진다.
    func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        var order = entries
        order.move(fromOffsets: source, toOffset: destination)
        reorder(to: order)
    }

    /// 우클릭한 페이지가 여러 장 선택에 들어 있으면 선택 전체를, 아니면 그 페이지만 대상으로 한다.
    func actionTargets(for entry: PageEntry) -> [PageEntry] {
        if selectedIDs.count > 1, selectedIDs.contains(entry.id) {
            return entries.filter { selectedIDs.contains($0.id) }
        }
        return [entry]
    }

    /// 대상 페이지들을 오른쪽으로 90° 돌린다. 왼쪽이면 `left`.
    func rotate(_ targets: [PageEntry], left: Bool) {
        let edits = targets.map { PageEdit.rotate(entry: $0, degrees: left ? -90 : 90) }
        guard let first = edits.first else { return }
        perform(edits.count == 1 ? first : .batch(edits))
    }

    /// 대상 페이지들을 한 칸 위/아래, 또는 맨 앞/맨 뒤로 옮긴다. 서로의 순서는 유지한다.
    func move(_ targets: [PageEntry], _ placement: PagePlacement) {
        let ids = Set(targets.map(\.id))
        let picked = entries.filter { ids.contains($0.id) }
        let rest = entries.filter { !ids.contains($0.id) }
        guard !picked.isEmpty, !rest.isEmpty else { return }

        let order: [PageEntry]
        switch placement {
        case .up:
            guard let first = entries.firstIndex(where: { ids.contains($0.id) }),
                  let pivot = entries[..<first].last,
                  let at = rest.firstIndex(where: { $0 === pivot }) else { return }
            order = Array(rest[..<at]) + picked + Array(rest[at...])
        case .down:
            guard let last = entries.lastIndex(where: { ids.contains($0.id) }),
                  last + 1 < entries.count,
                  let at = rest.firstIndex(where: { $0 === entries[last + 1] }) else { return }
            order = Array(rest[...at]) + picked + Array(rest[(at + 1)...])
        case .first:
            order = picked + rest
        case .last:
            order = rest + picked
        }
        reorder(to: order)
        selectedIDs = ids
    }

    /// 대상 페이지들을 옮길 수 있는지. 메뉴를 흐리게 할 때 쓴다.
    func canMove(_ targets: [PageEntry], _ placement: PagePlacement) -> Bool {
        let ids = Set(targets.map(\.id))
        guard let first = entries.firstIndex(where: { ids.contains($0.id) }),
              let last = entries.lastIndex(where: { ids.contains($0.id) }),
              targets.count < entries.count else { return false }
        switch placement {
        case .up, .first: return first > 0
        case .down, .last: return last < entries.count - 1
        }
    }

    private func reorder(to order: [PageEntry]) {
        guard order.map(\.id) != entries.map(\.id) else { return }
        perform(.reorder(from: entries, to: order))
    }

    /// 페이지를 삭제한다. 삭제 전에 확인창을 띄운다.
    func delete(_ entry: PageEntry) {
        delete([entry])
    }

    /// 여러 페이지를 한 번에 삭제한다. 최소 한 페이지는 남아야 한다.
    func delete(_ targets: [PageEntry]) {
        let ids = Set(targets.map(\.id))
        let indexed = entries.enumerated().filter { ids.contains($0.element.id) }
        guard !indexed.isEmpty, requirePageEditing() else { return }
        guard indexed.count < entries.count else {
            showError("마지막 한 페이지는 삭제할 수 없습니다.")
            return
        }
        let confirmed: Bool
        if indexed.count == 1, let only = indexed.first {
            confirmed = confirmDelete(pageNumber: only.offset + 1)
        } else {
            confirmed = confirmDelete(count: indexed.count)
        }
        guard confirmed else { return }
        removePages(ids)
    }

    /// 확인 없이 페이지를 지운다. 한 번의 실행 취소로 모두 되돌아온다.
    private func removePages(_ ids: Set<PageEntry.ID>) {
        // 뒤에서부터 지워야 앞 페이지의 번호가 밀리지 않는다.
        let edits = entries.enumerated().reversed().filter { ids.contains($0.element.id) }
            .map { PageEdit.remove(entries: [$0.element], at: $0.offset) }
        guard let first = edits.first else { return }
        perform(edits.count == 1 ? first : .batch(edits))
        if let selectedID { selectedIDs = [selectedID] }
    }

    /// 현재 선택된 페이지 삭제 (Delete 키)
    func deleteSelectedPage() {
        delete(selectedEntries)
    }

    private func confirmDelete(count: Int) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "선택한 \(count)페이지를 삭제하시겠습니까?"
        alert.informativeText = "삭제한 뒤에도 ⌘Z로 되돌릴 수 있습니다."
        let delete = alert.addButton(withTitle: "삭제")
        delete.hasDestructiveAction = true
        let cancel = alert.addButton(withTitle: "취소")
        cancel.keyEquivalent = "\u{1b}"  // Esc
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func confirmDelete(pageNumber: Int) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "\(pageNumber)번 페이지를 삭제하시겠습니까?"
        alert.informativeText = "삭제한 뒤에도 ⌘Z로 되돌릴 수 있습니다."
        let delete = alert.addButton(withTitle: "삭제")
        delete.hasDestructiveAction = true
        let cancel = alert.addButton(withTitle: "취소")
        cancel.keyEquivalent = "\u{1b}"  // Esc
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// 파일 탐색기를 열어 이미지/PDF를 고르고, 기준 페이지의 위/아래에 페이지로 추가한다.
    /// 이미지는 한 장당 한 페이지, PDF는 모든 페이지가 순서대로 들어간다.
    func addFiles(relativeTo entry: PageEntry, below: Bool) {
        guard let index = entries.firstIndex(where: { $0 === entry }), requirePageEditing() else { return }

        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image, .pdf]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.message = below ? "아래에 추가할 이미지/PDF를 선택하세요" : "위에 추가할 이미지/PDF를 선택하세요"
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }

        // 이미지로 새 페이지를 만들 때만 기준 너비를 사용한다.
        let width = Self.commonDisplayWidth(of: entries.map(\.page))

        var newEntries: [PageEntry] = []
        var pdfEntries: [PageEntry] = []
        var failed: [String] = []
        for url in panel.urls {
            if url.pathExtension.lowercased() == "pdf" {
                guard let source = Self.loadPDF(at: url) else {
                    failed.append(url.lastPathComponent)
                    continue
                }
                guard case .opened = PasswordPrompt.unlock(source, name: url.lastPathComponent) else {
                    return  // 취소: 아무것도 추가하지 않는다.
                }
                guard source.pageCount > 0 else {
                    failed.append(url.lastPathComponent)
                    continue
                }
                // 여러 장짜리 PDF만 미리 보기로 보여주고 넣을 페이지를 고르게 한다. (기본: 전체 선택)
                var indices = Array(0..<source.pageCount)
                if source.pageCount > 1 {
                    guard let picked = PDFPagePicker.run(document: source, fileName: url.lastPathComponent) else {
                        return  // 취소: 아무것도 추가하지 않는다.
                    }
                    indices = picked
                }
                let pages = indices.compactMap { source.page(at: $0)?.copy() as? PDFPage }
                if pages.isEmpty {
                    failed.append(url.lastPathComponent)
                } else {
                    let added = pages.map(PageEntry.init)
                    newEntries += added
                    pdfEntries += added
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
        offerPaperFit(for: pdfEntries)
    }

    /// 기준 페이지의 위/아래에 빈 페이지를 추가한다. 크기는 기준 페이지가 화면에 보이는 크기와 같다.
    func addBlankPage(relativeTo entry: PageEntry, below: Bool) {
        guard let index = entries.firstIndex(where: { $0 === entry }) else { return }

        var size = entry.page.bounds(for: .cropBox).size
        if entry.page.rotation % 180 != 0 {
            size = CGSize(width: size.height, height: size.width)
        }
        guard size.width > 0, size.height > 0,
              let page = ImagePageFactory.makeBlankPage(size: size) else {
            showError("빈 페이지를 만들 수 없습니다.")
            return
        }
        perform(.insert(entries: [PageEntry(page: page)], at: below ? index + 1 : index))
    }

    /// 페이지를 복제한다. 주석도 함께 복사된다.
    /// 한 장이면 바로 아래에, 여러 장이면 고른 페이지 순서를 유지해 마지막 페이지 아래에 넣는다.
    func duplicate(_ targets: [PageEntry]) {
        let ids = Set(targets.map(\.id))
        let picked = entries.filter { ids.contains($0.id) }
        guard let last = entries.lastIndex(where: { ids.contains($0.id) }), requirePageEditing() else { return }
        let copies = picked.compactMap { entry in
            (entry.page.copy() as? PDFPage).map { PageEntry(page: $0) }
        }
        guard copies.count == picked.count else { return }
        perform(.insert(entries: copies, at: last + 1))
        selectedIDs = Set(copies.map(\.id))
    }

    // MARK: - 다른 문서와 페이지 주고받기

    /// 페이지를 보낼 수 있는 다른 문서들
    var transferDestinations: [PDFEditorModel] {
        openDocuments?.models.filter { $0 !== self && $0.document != nil } ?? []
    }

    /// 끌어다 놓은 페이지를 `index` 자리에 넣는다.
    func dropPages(_ references: [PageReference], at index: Int, moving: Bool) {
        guard let documentID = references.first?.document else { return }
        let ids = Set(references.filter { $0.document == documentID }.map(\.page))
        // 같은 문서 안에서 놓았으면 순서만 바꾼다.
        if documentID == id {
            move(fromOffsets: IndexSet(entries.indices.filter { ids.contains(entries[$0].id) }), toOffset: min(index, entries.count))
            return
        }
        guard let source = transferDestinations.first(where: { $0.id == documentID }) else { return }
        receive(source.entries.filter { ids.contains($0.id) }, from: source, at: index, moving: moving)
    }

    /// 고른 페이지를 다른 문서의 맨 뒤에 넣고 그 문서를 보여 준다.
    func send(_ targets: [PageEntry], to destination: PDFEditorModel, moving: Bool) {
        if destination.receive(targets, from: self, at: destination.entries.count, moving: moving) {
            destination.onShowRequested?()
        }
    }

    /// 다른 문서의 페이지를 주석과 함께 복사해 넣는다. `moving`이면 원래 문서에서는 지운다.
    /// 실행 취소 기록은 문서마다 따로 남는다.
    @discardableResult
    private func receive(_ targets: [PageEntry], from source: PDFEditorModel, at index: Int, moving: Bool) -> Bool {
        guard document != nil, let sourceDocument = source.document, !targets.isEmpty, requirePageEditing() else { return false }
        // 제한된 문서의 페이지를 옮기면 제한이 풀린 사본이 생긴다.
        guard source.targetProtection?.needsOwnerPassword != true else {
            showError("“\(source.title)”은(는) 작성자가 편집을 제한해 다른 문서로 페이지를 보낼 수 없습니다.\n파일 메뉴의 “암호 설정…”에서 소유자 암호를 입력하면 보낼 수 있습니다.")
            return false
        }
        guard !moving || targets.count < source.entries.count else {
            showError("문서의 모든 페이지를 옮길 수는 없습니다. 한 페이지 이상 남기거나 복사하세요.")
            return false
        }
        if source.targetProtection?.openPassword != nil, targetProtection?.openPassword == nil,
           !PasswordPrompt.confirmUnprotectedPages() { return false }

        source.commitFormEditing()
        let copies = AnnotationFactory.withScreenDrawingVisible(in: sourceDocument) {
            targets.compactMap { ($0.page.copy() as? PDFPage).map(PageEntry.init) }
        }
        source.pdfView.prepareScreenStrokes()
        guard copies.count == targets.count else {
            showError("페이지를 복사하지 못했습니다.")
            return false
        }
        perform(.insert(entries: copies, at: min(max(index, 0), entries.count)))
        pdfView.prepareScreenStrokes()
        selectedIDs = Set(copies.map(\.id))
        if moving { source.removePages(Set(targets.map(\.id))) }
        return true
    }

    /// PDF 파일을 읽어 문서로 돌려준다. 열 수 없으면 nil. 암호가 걸려 있으면 잠긴 채로 돌려준다.
    private static func loadPDF(at url: URL) -> PDFDocument? {
        guard let data = try? Data(contentsOf: url), let doc = PDFDocument(data: data) else { return nil }
        return doc
    }

    /// 편집을 적용하고 실행 취소 기록에 추가한다.
    private func perform(_ edit: PageEdit) {
        guard isPermitted(edit) else {
            showRestricted()
            return
        }
        apply(edit)
        undoStack.append(EditRecord(edit: edit))
        redoStack.removeAll()
        scheduleRecovery()
    }

    /// 편집 상태에 따라 복구 사본 저장을 예약한다.
    private func scheduleRecovery() {
        guard isEdited else {
            recoveryTask?.cancel()
            recoveryTask = nil
            RecoveryStore.clear(recoveryID)
            return
        }
        guard recoveryTask == nil else { return }
        recoveryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled, let self else { return }
            self.recoveryTask = nil
            self.saveRecovery()
        }
    }

    /// 현재 문서의 복구 사본을 기록한다.
    func saveRecovery() {
        guard isEdited, let document else { return }
        // 암호를 풀기로 했더라도 저장하기 전까지는 사본에 원래 암호를 유지한다.
        let target = passwordChange == .remove ? protection : targetProtection
        do {
            let output = try protectedOutput(of: document, target: target)
            try? RecoveryStore.save(output.data, source: fileURL, id: recoveryID)
        }
        catch {
            // 암호를 유지할 수 없는 사본은 디스크에 남기지 않는다.
            RecoveryStore.clear(recoveryID)
        }
    }

    /// 복구 사본을 열거나 삭제할지 사용자에게 묻는다.
    func offerRecovery(_ id: UUID) {
        guard let recovery = RecoveryStore.read(id) else { return }
        let alert = NSAlert()
        alert.messageText = "저장되지 않은 편집 사본이 있습니다"
        alert.informativeText = "\(recovery.date.formatted())에 자동 저장한 사본을 복구할까요?"
        alert.addButton(withTitle: "복구")
        alert.addButton(withTitle: "사본 삭제")
        alert.addButton(withTitle: "나중에")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            guard let doc = PDFDocument(data: recovery.data), doc.pageCount > 0 else {
                showError("복구 사본을 열 수 없습니다.")
                return
            }
            // 암호 입력을 취소하면 사본을 그대로 두고 다음에 다시 묻는다.
            let name = recovery.source?.lastPathComponent ?? "제목 없음.pdf"
            guard case let .opened(password) = PasswordPrompt.unlock(doc, name: name) else { return }
            guard confirmDiscardIfNeeded() else { return }
            recoveryID = id
            load(doc, url: recovery.source, protection: PDFProtection(document: doc, password: password, source: recovery.data),
                 recovering: true)
        case .alertSecondButtonReturn:
            RecoveryStore.clear(id)
        default:
            break
        }
    }

    func clearRecoveryAfterDiscard() {
        recoveryTask?.cancel()
        recoveryTask = nil
        RecoveryStore.clear(recoveryID)
    }

    /// 마지막 편집의 역동작을 적용한다.
    func undo() {
        guard let record = undoStack.popLast() else { return }
        apply(record.edit.inverse)
        redoStack.append(record)
        scheduleRecovery()
    }

    /// 실행 취소한 편집을 다시 적용한다.
    func redo() {
        guard let record = redoStack.popLast() else { return }
        apply(record.edit)
        undoStack.append(record)
        scheduleRecovery()
    }

    /// 문서·목록에 편집을 실제로 반영하고, 선택/화면을 갱신한다.
    private func apply(_ edit: PageEdit) {
        guard let document else { return }
        let result = mutate(edit, document: document)
        if isFindPresented, !findQuery.isEmpty {
            refreshFindMatches(resetIndex: true, reveal: false)
        }

        pdfView.layoutDocumentView()
        applyFitScale(force: true)
        // 지워진 페이지는 선택에서 빼고, 보여 줄 페이지가 선택 밖이면 그 페이지만 고른다.
        selectedIDs.formIntersection(Set(entries.map(\.id)))
        if let focus = result.focus {
            selectedID = focus.id
            if !selectedIDs.contains(focus.id) { selectedIDs = [focus.id] }
            navigate(to: focus)
        } else if let reveal = result.reveal, !pdfView.visiblePages.contains(reveal.page) {
            selectedID = reveal.id
            if !selectedIDs.contains(reveal.id) { selectedIDs = [reveal.id] }
            navigate(to: reveal)
        }
    }

    private struct EditFocus {
        var focus: PageEntry?
        var reveal: PageEntry?
    }

    /// 편집을 문서에 반영한다. 화면 이동은 `apply`가 한 번만 한다.
    private func mutate(_ edit: PageEdit, document: PDFDocument) -> EditFocus {
        var focus: PageEntry?
        var reveal: PageEntry?

        switch edit {
        case let .insert(newEntries, at):
            for (offset, entry) in newEntries.enumerated() {
                document.insert(entry.page, at: at + offset)
                entries.insert(entry, at: at + offset)
                trackFormFields(on: entry)
            }
            focus = newEntries.first

        case let .remove(removed, at):
            for _ in removed { document.removePage(at: at) }
            entries.removeSubrange(at..<(at + removed.count))
            focus = entries.isEmpty ? nil : entries[min(at, entries.count - 1)]

        case let .rotate(entry, degrees):
            // 회전 전 선택 표시가 이전 페이지 좌표를 참조하지 않게 한다.
            pdfView.deselectAnnotation()
            entry.page.rotation = ((entry.page.rotation + degrees) % 360 + 360) % 360
            entry.revision += 1
            focus = entry

        case let .crop(entry, _, to):
            pdfView.deselectAnnotation()
            entry.page.setBounds(to, for: .cropBox)
            entry.revision += 1
            focus = entry

        case let .resize(entry, _, to):
            pdfView.deselectAnnotation()
            entry.page.setBounds(to.media, for: .mediaBox)
            entry.page.setBounds(to.crop, for: .cropBox)
            entry.revision += 1
            focus = entry

        case let .replacePage(entry, from, to):
            let index = document.index(for: from)
            if index != NSNotFound {
                document.removePage(at: index)
                document.insert(to, at: index)
                entry.page = to
                entry.revision += 1
                focus = entry
            }

        case let .move(entry, from, to):
            document.removePage(at: from)
            document.insert(entry.page, at: to)
            entries.remove(at: from)
            entries.insert(entry, at: to)
            focus = entry

        case let .reorder(_, to):
            // 앞에서부터, 그 자리에 와야 할 페이지를 끌어와 놓는다.
            for (index, entry) in to.enumerated() {
                let current = document.index(for: entry.page)
                if current != index, current != NSNotFound {
                    document.removePage(at: current)
                    document.insert(entry.page, at: index)
                }
            }
            entries = to
            // 보고 있던 페이지의 자리가 바뀌었으면 화면도 따라간다.
            focus = to.first { $0.id == selectedID }

        case let .addAnnotation(annotation, entry):
            entry.page.addAnnotation(annotation)
            didChangeAnnotations(on: entry)
            reveal = entry

        case let .removeAnnotation(annotation, entry):
            pdfView.deselectIfNeeded(annotation)
            entry.page.removeAnnotation(annotation)
            didChangeAnnotations(on: entry)
            reveal = entry

        case let .modifyAnnotation(annotation, entry, _, to):
            // 제거 후 다시 붙여서 PDFKit이 모양을 새로 그리게 한다.
            entry.page.removeAnnotation(annotation)
            AnnotationFactory.apply(to, to: annotation)
            entry.page.addAnnotation(annotation)
            didChangeAnnotations(on: entry)
            pdfView.updateOverlay()
            reveal = entry

        case let .relocateAnnotation(annotation, from, to):
            // 드래그 중에 이미 새 페이지로 옮겨져 있을 수 있으므로 양쪽에서 지우고 다시 붙인다.
            from.entry.page.removeAnnotation(annotation)
            to.entry.page.removeAnnotation(annotation)
            annotation.bounds = to.bounds
            to.entry.page.addAnnotation(annotation)
            didChangeAnnotations(on: from.entry)
            if from.entry !== to.entry { didChangeAnnotations(on: to.entry) }
            if pdfView.selectedAnnotation === annotation {
                pdfView.select(annotation, on: to.entry.page)
            }
            reveal = to.entry

        case let .outline(_, to):
            let root = document.outlineRoot ?? PDFOutline()
            if document.outlineRoot == nil { document.outlineRoot = root }
            OutlineState.restore(to, in: root)
            outlineEdited = true
            outlineRevision += 1

        case let .batch(edits):
            for edit in edits {
                let nested = mutate(edit, document: document)
                if let nestedFocus = nested.focus { focus = nestedFocus }
                if let nestedReveal = nested.reveal { reveal = nestedReveal }
            }
        }

        return EditFocus(focus: focus, reveal: reveal)
    }

    private func didChangeAnnotations(on entry: PageEntry) {
        entry.revision += 1  // 썸네일 갱신
        pdfView.annotationsChanged(on: entry.page)
    }

    // MARK: - 상세 화면 툴바: 페이지 이동 / 확대·축소

    /// 1부터 시작하는 페이지 번호로 이동 (범위를 벗어나면 가까운 페이지로 보정)
    func goToPage(number: Int) {
        guard !entries.isEmpty else { return }
        let index = min(max(number, 1), entries.count) - 1
        userSelected(entries[index].id)
    }

    /// 화면에 있는 썸네일 목록
    @ObservationIgnored weak var thumbnailTable: NSTableView?

    private static let zoomSteps: [CGFloat] = [0.1, 0.25, 0.5, 0.75, 1, 1.25, 1.5, 2, 3, 4, 6, 8]

    func zoomIn() {
        let next = Self.zoomSteps.first { $0 > scaleFactor + 0.005 } ?? Self.zoomSteps.last!
        setScale(next)
    }

    func zoomOut() {
        let next = Self.zoomSteps.last { $0 < scaleFactor - 0.005 } ?? Self.zoomSteps.first!
        setScale(next)
    }

    func setZoomPercent(_ percent: Int) {
        setScale(CGFloat(percent) / 100)
    }

    /// 확대/축소 슬라이더의 위치(0~1). 배율의 로그값에 비례해 낮은 배율도 고르게 조절된다.
    /// 창 맞춤 등으로 배율이 슬라이더 범위를 벗어나면 가까운 끝에 둔다.
    var zoomSliderPosition: Double {
        get {
            let position = log(Double(scaleFactor) / Self.sliderMinScale) / Self.sliderLogRange
            return min(max(position, 0), 1)
        }
        set {
            let position = min(max(newValue, 0), 1)
            let scale = Self.sliderMinScale * exp(position * Self.sliderLogRange)
            // 100% 근처에서는 정확히 100%에 맞춘다.
            setScale(abs(scale - 1) < 0.04 ? 1 : CGFloat(scale))
        }
    }

    private static let sliderMinScale = Double(zoomSteps.first!)
    private static let sliderLogRange = log(Double(zoomSteps.last!) / sliderMinScale)

    private func setScale(_ scale: CGFloat) {
        pdfView.autoScales = false
        fit = .none
        pdfView.scaleFactor = min(max(scale, pdfView.minScaleFactor), pdfView.maxScaleFactor)
        scaleFactor = pdfView.scaleFactor
    }

    /// 가장 넓은 페이지가 창 너비를 채우도록 맞춘다. 모든 페이지가 같은 배율이라 좁은 페이지는 그만큼 좁게 보인다.
    func fitToWindow() {
        fit = .width
        isNextFitPage = true
        applyFitScale(force: true)
    }

    /// 보고 있는 페이지 전체가 창 안에 들어오게 하고, 그 페이지의 맨 위로 옮긴다.
    /// 스크롤해도 배율은 그대로이고, 창 크기가 바뀌면 그때 보던 페이지에 다시 맞춘다.
    func fitToPage() {
        fit = .page
        isNextFitPage = false
        applyFitScale(force: true)
        guard let selectedIndex else { return }
        ignorePageChangesUntil = .now + .milliseconds(400)
        pdfView.go(to: entries[selectedIndex].page)
    }

    /// 페이지 맞춤과 너비 맞춤을 번갈아 적용한다.
    func toggleFit() {
        if isNextFitPage {
            fitToPage()
        }
        else {
            fitToWindow()
        }
    }

    /// 1-2쪽, 3-4쪽처럼 두 페이지를 나란히 보여 주거나 한 쪽씩 보여 준다.
    func setTwoPage(_ isOn: Bool) {
        guard isOn != isTwoPage else { return }
        isTwoPage = isOn
        let page = selectedIndex.map { entries[$0].page }
        ignorePageChangesUntil = .now + .milliseconds(400)
        pdfView.displaysAsBook = false
        pdfView.displayMode = isOn ? .twoUpContinuous : .singlePageContinuous
        pdfView.layoutDocumentView()
        applyFitScale(force: true)
        if let page { pdfView.go(to: page) }
    }

    /// 앞(-1)이나 뒤(1)로 한 페이지 넘긴다. 두 쪽 보기에서는 한 줄씩 넘기고, 처음이나 끝이면 그대로 있는다.
    func turnPage(_ direction: Int) {
        guard let selectedIndex else { return }
        let columns = isTwoPage ? 2 : 1
        let target = (selectedIndex / columns + direction) * columns
        guard entries.indices.contains(target) else { return }
        let entry = entries[target]
        selectedID = entry.id
        selectedIDs = [entry.id]
        ignorePageChangesUntil = .now + .milliseconds(400)
        pdfView.go(to: entry.page)
    }

    /// 본문의 PageUp과 PageDown을 페이지 넘기기로 쓰는가. 아니면 한 화면씩 스크롤한다.
    var turnsPageWithPageKeys: Bool { fit == .page }

    /// 왼쪽 패널을 열거나 닫는다. 닫힌 패널에 키 입력이 남지 않도록 본문으로 돌려준다.
    func setSidebar(_ isShown: Bool) {
        showsSidebar = isShown
        if !isShown { focusDocument() }
    }

    /// 주석 도구 막대를 펼치거나 접는다. 접으면 쓰던 도구도 끈다.
    func toggleAnnotationTools() {
        showsAnnotationTools.toggle()
        if !showsAnnotationTools { setTool(.select) }
    }

    /// 가장 많은 페이지가 쓰는 가로 길이. 일반 용지보다 훨씬 큰 스캔(픽셀을 pt로 저장)은 제외한다.
    private static func commonDisplayWidth(of pages: [PDFPage]) -> CGFloat {
        let widths = pages.map { displayWidth(of: $0) }.filter { $0 > 1 }
        guard let widest = widths.max() else { return 595 }
        let paper = widths.filter { $0 <= 1300 }
        let pool = paper.isEmpty ? widths : paper
        var counts: [Int: Int] = [:]
        var bestCount = 0
        var bestWidth = pool.max() ?? widest
        for width in pool {
            let key = Int((width / 2).rounded())
            let count = counts[key, default: 0] + 1
            counts[key] = count
            if count > bestCount || (count == bestCount && width > bestWidth) {
                bestCount = count
                bestWidth = width
            }
        }
        return bestWidth
    }

    /// 화면에 보이는 페이지 너비(회전 반영).
    private static func displayWidth(of page: PDFPage) -> CGFloat {
        let box = page.bounds(for: .cropBox)
        return page.rotation % 180 != 0 ? box.height : box.width
    }

    /// 맞춤 모드일 때 창에 맞는 배율을 적용한다. 페이지마다 배율이 달라지지 않도록 가장 넓은 줄을 기준으로 삼는다.
    private func applyFitScale(force: Bool = false) {
        guard fit != .none, !applyingFit, pdfView.scaleFactor > 0 else { return }
        guard let page = selectedIndex.map({ entries[$0].page }) ?? pdfView.currentPage ?? document?.page(at: 0) else { return }
        let viewport = pdfView.bounds.size
        guard viewport.width > 20, viewport.height > 20 else { return }
        guard force || abs(viewport.width - lastFitViewSize.width) > 0.5
                || (fit == .page && abs(viewport.height - lastFitViewSize.height) > 0.5) else { return }

        // 쪽 사이 여백까지 포함한 한 줄의 크기를 100% 배율로 바꾼 값. 너비는 가장 넓은 줄의 너비다.
        let shown = pdfView.rowSize(for: page)
        let row = CGSize(width: shown.width / pdfView.scaleFactor, height: shown.height / pdfView.scaleFactor)
        let scrollerWidth = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
        let available = viewport.width - scrollerWidth - 2
        guard available > 0, row.width > 0, row.height > 0, row.width.isFinite, row.height.isFinite else { return }
        var scale = available / row.width
        if fit == .page { scale = min(scale, (viewport.height - 2) / row.height) }
        scale = min(max(scale, pdfView.minScaleFactor), pdfView.maxScaleFactor)
        lastFitViewSize = viewport
        fitScale = scale

        applyingFit = true
        defer { applyingFit = false }
        // PDFKit은 화면 가운데를 기준으로 배율을 바꿔 위쪽이 밀려난다. 첫 페이지 맨 위를 보던 중이면 그대로 둔다.
        // 여러 쪽이 함께 보이면 PDFKit의 현재 페이지는 화면 가운데 페이지이므로 고른 페이지로 판단한다.
        let staysAtTop = (selectedIndex ?? 0) == 0 && isAtTop
        let isRescaled = abs(pdfView.scaleFactor - scale) > 0.0001
        if isRescaled {
            pdfView.autoScales = false
            pdfView.scaleFactor = scale
            pdfView.layoutDocumentView()
        }
        // 주석을 넣는 것처럼 배율이 그대로인 편집에서는 보던 자리를 옮기지 않는다.
        if fit == .page, isRescaled {
            ignorePageChangesUntil = .now + .milliseconds(400)
            pdfView.go(to: page)
        }
        else if fit == .width, staysAtTop, let content = pdfView.documentView {
            let visible = content.visibleRect
            content.scroll(CGPoint(x: visible.minX, y: content.isFlipped ? 0 : content.bounds.maxY - visible.height))
        }
        scaleFactor = pdfView.scaleFactor
    }

    /// 문서의 맨 위가 보이는가. 맨 위에는 쪽 사이 여백이 조금 있다.
    private var isAtTop: Bool {
        guard let content = pdfView.documentView else { return false }
        let visible = content.visibleRect
        return content.isFlipped ? visible.minY <= 10
                                 : visible.maxY >= content.bounds.maxY - 10
    }

    /// 현재 보고 있는(선택된) 페이지를 90° 회전 (기본: 오른쪽). 썸네일에서 여러 장을 골랐으면 그 페이지들을 돌린다.
    func rotateCurrentPage(left: Bool = false) {
        rotate(selectedEntries, left: left)
    }

    /// 선택한 페이지에서 글자를 찾고, 기울어져 있으면 수평이 되게 돌린다.
    func straightenSelectedPages() {
        guard let sourceDocument = document, !isStraightening else { return }
        let targets = selectedEntries
        if targets.isEmpty || !requirePageEditing() { return }
        straighteningLabel = progressLabel(done: 1, total: targets.count)
        isStraightening = true
        Task { @MainActor in
            defer { isStraightening = false }
            // 인디케이터가 먼저 그려진 뒤에 무거운 작업을 시작한다.
            try? await Task.sleep(for: .milliseconds(80))
            guard document === sourceDocument else { return }
            await straighten(targets, in: sourceDocument)
        }
    }

    private func progressLabel(done: Int, total: Int) -> String {
        if total > 1 {
            return "기울기를 맞추는 중… (\(done)/\(total))"
        }
        return "기울기를 맞추는 중…"
    }

    private func straighten(_ targets: [PageEntry], in sourceDocument: PDFDocument) async {
        let scale: CGFloat = 2
        var corrections: [(entry: PageEntry, original: PDFPage, corrected: PDFPage)] = []
        var noText = 0
        var alreadyLevel = 0
        var tooTilted = 0
        var failed = 0

        for (index, entry) in targets.enumerated() {
            straighteningLabel = progressLabel(done: index + 1, total: targets.count)
            await Task.yield()
            guard document === sourceDocument else { return }
            if entries.contains(where: { $0 === entry }),
               let image = PageDeskew.render(entry.page, scale: scale) {
                let original = entry.page
                let hasTextLayer = entry.page.numberOfCharacters > 0
                let outcome = await Task.detached(priority: .userInitiated) {
                    PageDeskew.analyze(image, hasTextLayer: hasTextLayer)
                }.value
                guard document === sourceDocument else { return }
                switch outcome {
                case .noText:
                    noText += 1
                case .alreadyLevel:
                    alreadyLevel += 1
                case .tooTilted:
                    tooTilted += 1
                case .failed:
                    failed += 1
                case .deskewed(let degrees):
                    if entry.page === original,
                       let page = PageDeskew.page(from: original, degrees: degrees) {
                        corrections.append((entry, original, page))
                    }
                    else {
                        failed += 1
                    }
                }
            }
            else {
                failed += 1
            }
        }

        guard document === sourceDocument else { return }
        // 분석 중 삭제되거나 교체된 페이지에는 결과를 적용하지 않는다.
        let edits: [PageEdit] = corrections.compactMap { correction in
            guard entries.contains(where: { $0 === correction.entry }),
                  correction.entry.page === correction.original else {
                failed += 1
                return nil
            }
            return .replacePage(entry: correction.entry, from: correction.original, to: correction.corrected)
        }
        if edits.count == 1 {
            perform(edits[0])
        }
        else if edits.count > 1 {
            perform(.batch(edits))
        }

        if edits.isEmpty {
            if noText == targets.count {
                showError("글자를 찾지 못해 기울기를 맞출 수 없습니다.")
            }
            else if tooTilted > 0 && alreadyLevel + noText + failed == 0 {
                showError("기울기가 너무 커서 이 기능으로는 맞출 수 없습니다. 90° 회전을 사용해 주세요.")
            }
            else if alreadyLevel > 0 && noText + tooTilted + failed == 0 {
                showError("글자가 이미 수평입니다.")
            }
            else {
                showError("기울기를 맞추지 못했습니다.")
            }
        }
        else if noText + tooTilted + failed > 0 {
            showError("일부 페이지는 글자가 없거나 기울기를 맞추지 못했습니다.")
        }
    }

    // MARK: - 텍스트 / 손글씨 주석

    func setTool(_ newTool: EditTool) {
        if newTool != .select, !requireAnnotationEditing() { return }
        tool = newTool
        pdfView.tool = newTool
        if newTool != .select {
            pdfView.window?.makeFirstResponder(pdfView)
        }
    }

    /// 같은 도구를 다시 누르면 기본 도구로 돌아간다.
    func toggleTool(_ newTool: EditTool) {
        setTool(tool == newTool ? .select : newTool)
    }

    // MARK: - 색 / 크기 (새로 만들 때의 기본값)

    /// 상단 바 색 버튼에 표시할 색
    var defaultColorForCurrentTool: NSColor {
        switch tool {
        case .draw, .line, .arrow, .rectangle, .roundedRectangle, .circle, .ellipse: return inkColor
        case .highlight, .underline, .note: return markupColor
        case .select, .text, .signature, .image: return textColor
        }
    }

    /// 새로 만들 주석의 기본 색·크기를 바꾼다.
    /// 이미 만든 주석에는 영향을 주지 않는다. (기존 주석은 더블클릭으로 수정)
    func setDefaultStyle(for target: StyleTarget, color: NSColor? = nil, size: CGFloat? = nil) {
        switch target {
        case .text:
            if let color { textColor = color }
            if let size { textSize = size }
        case .ink:
            if let color { inkColor = color }
            if let size { inkWidth = size }
            pdfView.inkColor = inkColor
            pdfView.inkWidth = inkWidth
        case .markup:
            if let color { markupColor = color }
            pdfView.markupColor = markupColor
        }
    }

    /// 사각형·원·타원·화살표 안쪽 색. nil이면 채우지 않는다.
    func setShapeFill(_ color: NSColor?) {
        shapeFillColor = color
        pdfView.shapeFillColor = color
    }

    private func entry(for page: PDFPage) -> PageEntry? {
        entries.first { $0.page === page }
    }

    private func configureAnnotationCallbacks() {
        pdfView.onPlaceText = { [weak self] page, point in
            self?.placeText(on: page, at: point)
        }
        pdfView.onStroke = { [weak self] page, points in
            guard let self, let entry = self.entry(for: page) else { return }
            let annotation = AnnotationFactory.makeInk(points: points, color: self.inkColor, width: self.inkWidth)
            self.perform(.addAnnotation(annotation: annotation, entry: entry))
        }
        pdfView.markupColor = markupColor
        pdfView.shapeFillColor = shapeFillColor
        pdfView.onStraightStroke = { [weak self] page, start, end, underline in
            self?.addStraightStroke(on: page, from: start, to: end, underline: underline)
        }
        pdfView.onTextMarkup = { [weak self] page, start, end, underline in
            self?.addTextMarkup(on: page, from: start, to: end, underline: underline)
        }
        pdfView.onMarkSelection = { [weak self] selection, underline in
            self?.markSelection(selection, underline: underline)
        }
        pdfView.onFindSelection = { [weak self] query, selection in
            self?.find(query, from: selection.pages.first.map {
                .text(page: $0, location: selection.range(at: 0, on: $0).location)
            })
        }
        pdfView.onFindScanSelection = { [weak self] query, selection in
            self?.find(query, from: selection.areas.first.map { .scan(page: selection.page, area: $0) })
        }
        pdfView.onMarkAreas = { [weak self] page, areas, underline in
            self?.markAreas(areas, on: page, underline: underline)
        }
        pdfView.scanState = { [weak self] page in self?.scanState(of: page) ?? .unavailable }
        pdfView.onReadScan = { [weak self] page in self?.readScan(for: page) }
        pdfView.onShape = { [weak self] page, kind, start, end in
            self?.addShape(kind, on: page, from: start, to: end)
        }
        pdfView.onTurnPage = { [weak self] direction in
            self?.turnPage(direction)
        }
        pdfView.turnsPageWithPageKeys = { [weak self] in
            self?.turnsPageWithPageKeys == true
        }
        pdfView.usesPageKeys = { [weak self] table in
            // 썸네일 목록에서는 본문을 넘기고, 목차와 주석 목록에서는 목록을 스크롤한다.
            guard let self, let sidebar = self.thumbnailTable else { return true }
            return table !== sidebar
        }
        pdfView.onCopyRestricted = { [weak self] in
            self?.showError("이 PDF는 작성자가 내용 복사를 제한했습니다.")
        }
        pdfView.onCancelTool = { [weak self] in
            self?.setTool(.select)
        }
        pdfView.onPlaceNote = { [weak self] page, point in
            self?.placeNote(on: page, at: point)
        }
        pdfView.onPlaceStamp = { [weak self] page, point in
            self?.placeStamp(on: page, at: point)
        }
        pdfView.onCommitGeometry = { [weak self] annotation, page, from, to in
            guard let self, let entry = self.entry(for: page) else { return }
            self.perform(.modifyAnnotation(annotation: annotation, entry: entry, from: from, to: to))
        }
        pdfView.onMoveAnnotation = { [weak self] annotation, page, fromBounds, toBounds in
            guard let self, let entry = self.entry(for: page) else { return }
            var from = AnnotationFactory.snapshot(of: annotation)
            from.bounds = fromBounds
            var to = from
            to.bounds = toBounds
            self.perform(.modifyAnnotation(annotation: annotation, entry: entry, from: from, to: to))
        }
        pdfView.onRelocateAnnotation = { [weak self] annotation, fromPage, fromBounds, toPage, toBounds in
            guard let self, let fromEntry = self.entry(for: fromPage), let toEntry = self.entry(for: toPage) else { return }
            self.perform(.relocateAnnotation(
                annotation: annotation,
                from: AnnotationLocation(entry: fromEntry, bounds: fromBounds),
                to: AnnotationLocation(entry: toEntry, bounds: toBounds)))
        }
        pdfView.onEditAnnotation = { [weak self] annotation, page in
            guard let self else { return }
            if AnnotationFactory.isFreeText(annotation) || annotation is PageLabelAnnotation {
                self.editText(of: annotation, on: page)
            } else if AnnotationFactory.isNote(annotation) {
                self.editNote(of: annotation, on: page)
            } else if AnnotationFactory.isMarkup(annotation) {
                self.editMarkupColor(of: annotation, on: page)
            } else if AnnotationFactory.canFill(annotation) {
                self.editShapeStyle(of: annotation, on: page)
            } else if AnnotationFactory.isInk(annotation) {
                self.editInkStyle(of: annotation, on: page)
            }
        }
        pdfView.onDeletePage = { [weak self] in
            self?.deleteSelectedPage()
        }
        pdfView.onDeleteAnnotation = { [weak self] annotation, page in
            guard let self, let entry = self.entry(for: page) else { return }
            self.perform(.removeAnnotation(annotation: annotation, entry: entry))
        }
    }

    private func placeText(on page: PDFPage, at point: CGPoint) {
        guard let entry = entry(for: page),
              let result = TextPrompt.run(
                title: "텍스트 추가", message: "페이지에 넣을 내용과 스타일을 정하세요",
                initialText: "", initialColor: textColor, initialSize: textSize),
              !result.text.isEmpty else { return }

        let annotation = AnnotationFactory.makeText(
            result.text, topLeft: point, in: page, color: result.color, fontSize: result.size)
        perform(.addAnnotation(annotation: annotation, entry: entry))

        // 입력창에서 고른 색/크기를 다음 텍스트의 기본값으로 기억한다.
        textColor = result.color
        textSize = result.size

        // 한 번 추가하면 기본 도구로 돌아가서 바로 위치를 옮길 수 있게 한다.
        setTool(.select)
        pdfView.select(annotation, on: page)
    }

    private func editText(of annotation: PDFAnnotation, on page: PDFPage) {
        let from = AnnotationFactory.snapshot(of: annotation)
        guard let entry = entry(for: page),
              let result = TextPrompt.run(
                title: "텍스트 수정", message: "내용과 스타일을 수정하세요",
                initialText: annotation.contents ?? "",
                initialColor: from.color ?? textColor,
                initialSize: from.size ?? textSize),
              !result.text.isEmpty else { return }

        let changed = result.text != from.contents
            || !AnnotationFactory.isSame(result.color, from.color)
            || result.size != from.size
        guard changed else { return }

        var to = from
        to.contents = result.text
        to.color = result.color
        to.size = result.size
        // 워터마크·번호는 가운데, 일반 텍스트는 왼쪽 위 모서리를 유지한 채 크기만 새 내용에 맞춘다.
        to.bounds = (annotation as? PageLabelAnnotation)?.bounds(for: result.text, fontSize: result.size) ?? AnnotationFactory.textBounds(
            for: result.text,
            topLeft: CGPoint(x: from.bounds.minX, y: from.bounds.maxY),
            fontSize: result.size)
        perform(.modifyAnnotation(annotation: annotation, entry: entry, from: from, to: to))
        pdfView.select(annotation, on: page)
    }

    /// 손글씨를 더블클릭했을 때: 색과 굵기를 수정한다.
    private func editInkStyle(of annotation: PDFAnnotation, on page: PDFPage) {
        let from = AnnotationFactory.snapshot(of: annotation)
        guard let entry = entry(for: page),
              let result = TextPrompt.runInkStyle(
                title: "손글씨 수정", message: "색상과 굵기를 수정하세요",
                initialColor: from.color ?? inkColor, initialWidth: from.size ?? inkWidth) else { return }

        var to = from
        to.color = result.color
        to.size = result.size
        guard !AnnotationFactory.isSame(from.color, to.color) || from.size != to.size else { return }
        perform(.modifyAnnotation(annotation: annotation, entry: entry, from: from, to: to))
        pdfView.select(annotation, on: page)
    }

    /// 사각형·원·타원·화살표를 더블클릭했을 때: 테두리, 굵기, 안쪽 색을 수정한다.
    private func editShapeStyle(of annotation: PDFAnnotation, on page: PDFPage) {
        let from = AnnotationFactory.snapshot(of: annotation)
        if let entry = entry(for: page),
           let result = TextPrompt.runShapeStyle(
            title: "도형 수정", message: "테두리와 안쪽 색을 수정하세요",
            initialColor: from.color ?? inkColor,
            initialWidth: from.size ?? inkWidth,
            initialFill: from.fill) {
            var to = from
            to.color = result.color
            to.size = result.size
            to.fill = result.fill
            let sameStroke = AnnotationFactory.isSame(from.color, to.color) && from.size == to.size
            if sameStroke && AnnotationFactory.isSame(from.fill, to.fill) { return }
            perform(.modifyAnnotation(annotation: annotation, entry: entry, from: from, to: to))
            pdfView.select(annotation, on: page)
        }
    }

    /// 드래그 시작점과 끝점을 잇는 형광펜 또는 밑줄.
    private func addStraightStroke(on page: PDFPage, from start: CGPoint, to end: CGPoint, underline: Bool) {
        if let entry = entry(for: page),
           let annotation = AnnotationFactory.makeStraightStroke(
            from: start, to: end, underline: underline, color: markupColor) {
            perform(.addAnnotation(annotation: annotation, entry: entry))
        }
    }

    /// 드래그 시작점과 끝점 사이의 글자에 칠하는 형광펜 또는 밑줄.
    private func addTextMarkup(on page: PDFPage, from start: CGPoint, to end: CGPoint, underline: Bool) {
        if let entry = entry(for: page),
           let annotation = AnnotationFactory.makeTextMarkup(
            on: page, from: start, to: end, underline: underline, color: markupColor) {
            perform(.addAnnotation(annotation: annotation, entry: entry))
        }
    }

    /// 선택한 글자에 형광펜 또는 밑줄을 칠한다. 여러 페이지에 걸쳐도 한 번에 되돌린다.
    private func markSelection(_ selection: PDFSelection, underline: Bool) {
        guard requireAnnotationEditing() else { return }
        let edits: [PageEdit] = selection.pages.compactMap { page in
            guard let entry = entry(for: page),
                  let annotation = AnnotationFactory.makeTextMarkup(
                    on: page, selection: selection, underline: underline, color: markupColor) else { return nil }
            return .addAnnotation(annotation: annotation, entry: entry)
        }
        guard let first = edits.first else { return }
        perform(edits.count == 1 ? first : .batch(edits))
        // 선택 표시가 칠한 색을 가리지 않게 한다.
        pdfView.clearSelection()
    }

    /// 스캔 페이지에서 읽은 글자에 형광펜 또는 밑줄을 칠한다.
    private func markAreas(_ areas: [CGRect], on page: PDFPage, underline: Bool) {
        if requireAnnotationEditing(), let entry = entry(for: page),
           let annotation = AnnotationFactory.makeTextMarkup(on: page, areas: areas, underline: underline, color: markupColor) {
            perform(.addAnnotation(annotation: annotation, entry: entry))
        }
    }

    /// 드래그 시작점과 끝점으로 직선, 화살표, 사각형, 원, 타원을 넣는다.
    private func addShape(_ shape: DrawnShape, on page: PDFPage, from start: CGPoint, to end: CGPoint) {
        if let entry = entry(for: page),
           let annotation = AnnotationFactory.makeShape(
            shape, from: start, to: end, color: inkColor, width: inkWidth, fill: shapeFillColor) {
            perform(.addAnnotation(annotation: annotation, entry: entry))
        }
    }

    private func placeNote(on page: PDFPage, at point: CGPoint) {
        guard let entry = entry(for: page),
              let text = TextPrompt.runNote(
                title: "메모", message: "메모 내용을 입력하세요", initialText: ""),
              !text.isEmpty else { return }
        let annotation = AnnotationFactory.makeNote(text, topLeft: point, in: page, color: markupColor)
        perform(.addAnnotation(annotation: annotation, entry: entry))
        setTool(.select)
        pdfView.select(annotation, on: page)
    }

    private func editNote(of annotation: PDFAnnotation, on page: PDFPage) {
        let from = AnnotationFactory.snapshot(of: annotation)
        guard let entry = entry(for: page),
              let text = TextPrompt.runNote(
                title: "메모 수정", message: "메모 내용을 수정하세요",
                initialText: annotation.contents ?? ""),
              !text.isEmpty, text != from.contents else { return }
        var to = from
        to.contents = text
        perform(.modifyAnnotation(annotation: annotation, entry: entry, from: from, to: to))
        pdfView.select(annotation, on: page)
    }

    private func editMarkupColor(of annotation: PDFAnnotation, on page: PDFPage) {
        let from = AnnotationFactory.snapshot(of: annotation)
        let isHighlight = AnnotationFactory.isHighlight(annotation)
        let current = from.color.map { isHighlight ? AnnotationFactory.baseColor(ofTextHighlight: $0) : $0 } ?? markupColor
        guard let entry = entry(for: page),
              let color = TextPrompt.runColor(
                title: "색 변경", message: "형광펜/밑줄 색을 고르세요",
                initial: current),
              !AnnotationFactory.isSame(color, current) else { return }
        let painted = isHighlight ? AnnotationFactory.textHighlightColor(color) : color.withAlphaComponent(1)
        guard !AnnotationFactory.isSame(from.color, painted) else { return }
        var to = from
        to.color = painted
        markupColor = color.withAlphaComponent(1)
        perform(.modifyAnnotation(annotation: annotation, entry: entry, from: from, to: to))
        pdfView.select(annotation, on: page)
    }

    /// 저장된 서명을 클릭한 위치에 넣도록 도구를 켠다. 서명이 없으면 먼저 그린다.
    /// `fromImage`이면 그리기 창 대신 이미지 파일을 바로 고른다.
    func armSignature(redraw: Bool, fromImage: Bool = false) {
        guard requireAnnotationEditing() else { return }
        if fromImage {
            guard let image = SignaturePad.pickImage() else { return }
            SignatureStore.save(image)
            stampImage = image
        } else if redraw || SignatureStore.image() == nil {
            guard let image = SignaturePad.run() else { return }
            SignatureStore.save(image)
            stampImage = image
        } else {
            stampImage = SignatureStore.image()
        }
        stampMaxWidth = 180
        setTool(.signature)
    }

    /// 이미지 파일을 고르고, 페이지를 클릭해 올리도록 도구를 켠다.
    func beginImageStamp() {
        if tool == .image {
            setTool(.select)
            return
        }
        guard requireAnnotationEditing() else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = "페이지 위에 올릴 이미지를 선택하세요"
        guard panel.runModal() == .OK, let url = panel.url, let image = NSImage(contentsOf: url),
              image.size.width > 0, image.size.height > 0 else { return }
        stampImage = image
        stampMaxWidth = 240
        setTool(.image)
    }

    private func placeStamp(on page: PDFPage, at point: CGPoint) {
        guard let entry = entry(for: page), let image = stampImage else { return }
        let annotation = AnnotationFactory.makeStamp(
            image: image, topLeft: point, in: page, maxWidth: stampMaxWidth)
        perform(.addAnnotation(annotation: annotation, entry: entry))
        // 한 번 넣은 뒤에도 도구가 켜져 있으면 클릭할 때마다 계속 생긴다.
        setTool(.select)
        pdfView.select(annotation, on: page)
    }

    // MARK: - 찾기 / 복사

    func toggleFind() {
        if isFindPresented {
            closeFind()
        } else {
            presentFind()
        }
    }

    func presentFind() {
        guard document != nil else { return }
        isFindPresented = true
        findFocusToken += 1
        if !findQuery.isEmpty {
            refreshFindMatches(resetIndex: false, reveal: false)
        }
    }

    func closeFind() {
        stopSearching()
        isFindPresented = false
        findDidReveal = false
        pdfView.highlightedSelections = nil
        pdfView.showRecognizedMatches([], current: nil)
        focusDocument()
    }

    private func stopSearching() {
        findTask?.cancel()
        isSearching = false
        searchProgress = nil
        revealsWhenFound = false
        findAnchor = nil
    }

    /// 본문에서 선택한 글자를 찾는다. 선택한 자리를 현재 결과로 삼아 화면이 다른 페이지로 튀지 않게 한다.
    private func find(_ query: String, from anchor: FindAnchor?) {
        guard document != nil else { return }
        pdfView.clearScanSelection()
        findQuery = query
        findDidReveal = false
        findAnchor = anchor
        revealsWhenFound = true
        isFindPresented = true
        findFocusToken += 1
        refreshFindMatches(resetIndex: true, reveal: false)
    }

    func updateFindQuery(_ query: String) {
        // 찾기 막대가 열리며 같은 검색어를 다시 알려 줘도, 진행 중인 찾기와 기다리는 Return을 그대로 둔다.
        guard query != findQuery else { return }
        findQuery = query
        findDidReveal = false
        revealsWhenFound = false
        findAnchor = nil
        refreshFindMatches(resetIndex: true, reveal: false)
    }

    func findNext() {
        guard document != nil else { return }
        if !isFindPresented { presentFind() }
        if isSearching { revealsWhenFound = true }
        guard !findMatches.isEmpty else { return }
        if findDidReveal {
            findMatchPosition = (findMatchPosition + 1) % findMatches.count
        }
        revealFindMatch()
    }

    func findPrevious() {
        guard document != nil else { return }
        if !isFindPresented { presentFind() }
        if isSearching { revealsWhenFound = true }
        guard !findMatches.isEmpty else { return }
        if findDidReveal {
            findMatchPosition = (findMatchPosition - 1 + findMatches.count) % findMatches.count
        }
        revealFindMatch()
    }

    /// 선택된 본문을 복사한다. 선택 도구로 드래그한 뒤 ⌘C와 같다.
    func copySelectedText() {
        _ = pdfView.copySelectedText()
    }

    /// 입력 중에는 개수와 표시만 갱신한다. 페이지로 이동하면 검색 칸의 글자 입력이 끊긴다.
    private func refreshFindMatches(resetIndex: Bool, reveal: Bool) {
        findTask?.cancel()
        searchProgress = nil
        pdfView.showRecognizedMatches([], current: nil)
        let query = findQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let document, !query.isEmpty else {
            isSearching = false
            revealsWhenFound = false
            findMatches = []
            findMatchCount = 0
            findMatchPosition = 0
            findDidReveal = false
            pdfView.highlightedSelections = nil
            return
        }
        isSearching = true
        findMatches = []
        findMatchCount = 0
        pdfView.highlightedSelections = nil
        findTask = Task { @MainActor [weak self] in
            // 입력이 이어지면 앞선 검색은 취소한다.
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled, let self else { return }
            var matches: [FindMatch] = []
            let entries = self.entries
            for (index, entry) in entries.enumerated() {
                guard !Task.isCancelled, self.document === document else { return }
                let page = entry.page
                if Self.hasText(page) {
                    matches += PDFTextSearch.selections(on: page, query: query).map { FindMatch(page: page, selection: $0) }
                }
                else {
                    self.searchProgress = "글자 읽는 중 \(index + 1)/\(entries.count)"
                    let recognized = await self.recognizedText(of: entry)
                    guard !Task.isCancelled else { return }
                    matches += PDFTextSearch.ranges(in: recognized.text, query: query).map { range in
                        FindMatch(page: page, areas: recognized.areas(of: range).map { page.pageRect(displayedUnit: $0) })
                    }
                }
                // PDFKit 객체는 주 스레드에서 다루고 페이지 사이에 화면 갱신을 허용한다.
                await Task.yield()
            }
            guard !Task.isCancelled, self.document === document else { return }
            self.isSearching = false
            self.searchProgress = nil
            self.findMatches = matches
            self.publishFindMatches(resetIndex: resetIndex, reveal: reveal || self.revealsWhenFound)
            self.revealsWhenFound = false
        }
    }

    private static func hasText(_ page: PDFPage) -> Bool {
        page.string?.contains { !$0.isWhitespace } == true
    }

    /// 글자 정보가 없는 페이지의 그림에서 글자를 읽는다. 편집하며 넣은 주석은 읽지 않는다.
    /// 검색어가 바뀌어 찾기를 다시 시작해도 읽던 결과를 이어서 쓴다.
    private func recognizedText(of entry: PageEntry) async -> RecognizedText {
        let recognition = recognition(of: entry)
        let text = await recognition.task.value
        recognition.finish(text)
        return text
    }

    /// 지금 페이지 상태에 맞는 인식 결과. 아직 읽지 않았거나 페이지가 바뀌었으면 nil.
    private func knownRecognition(of entry: PageEntry) -> RecognizedPage? {
        guard let known = recognizedPages[entry.id], known.page === entry.page,
              known.rotation == entry.page.rotation, known.crop == entry.page.bounds(for: .cropBox) else { return nil }
        return known
    }

    private func recognition(of entry: PageEntry) -> RecognizedPage {
        if let known = knownRecognition(of: entry) { return known }
        let page = entry.page
        // PDFKit은 주 스레드에서 그리고, 오래 걸리는 인식만 다른 스레드에서 한다.
        let size = page.displayedSize
        let image = PageDeskew.render(page, scale: PageRecognition.imageSide / max(size.width, size.height, 1), includesAnnotations: false)
        let task = Task.detached(priority: .userInitiated) {
            image.flatMap { PageRecognition.recognize($0) } ?? RecognizedText()
        }
        let recognition = RecognizedPage(page: page, task: task)
        recognizedPages[entry.id] = recognition
        return recognition
    }

    // MARK: - 스캔 글자 읽기

    /// 글자 정보가 없고 이미지가 있는 페이지. 빈 페이지와 선으로만 그린 도면은 해당하지 않는다.
    /// macOS가 스스로 읽은 스캔 페이지는 글자가 생겨 기다릴 필요가 없으므로 역시 해당하지 않는다.
    private static func isScan(_ page: PDFPage) -> Bool {
        !hasText(page) && OversizedPage.hasImage(page)
    }

    private func scanState(of page: PDFPage) -> AnnotatingPDFView.ScanState {
        guard let entry = entry(for: page) else { return .unavailable }
        if let text = knownRecognition(of: entry)?.text { return .ready(text) }
        guard Self.isScan(page) else { return .unavailable }
        return scanAnswer == .declined ? .unavailable : .unread
    }

    private var unreadScans: [PageEntry] {
        entries.filter { Self.isScan($0.page) && knownRecognition(of: $0)?.text == nil }
    }

    /// 스캔 페이지에서 글자 기능을 쓰려 할 때. 문서에서 처음이면 읽어도 되는지 묻고, 쓰려는 페이지부터 읽는다.
    private func readScan(for page: PDFPage) {
        guard let entry = entry(for: page), scanAnswer != .declined else { return }
        if scanAnswer == .stopped {
            readScans([entry])
            scanAnswer = .stopped
            return
        }
        let targets = [entry] + unreadScans.filter { $0 !== entry }
        if scanAnswer == .none {
            guard confirmReadingScans(targets.count) else {
                scanAnswer = .declined
                return
            }
        }
        readScans(targets)
    }

    /// 메뉴에서 직접 읽는다. 앞서 취소했거나 멈춘 문서도 다시 시작할 수 있다.
    func readAllScans() {
        guard document != nil else { return }
        let targets = unreadScans
        guard !targets.isEmpty else {
            showNotice("글자를 더 읽을 스캔 페이지가 없습니다.")
            return
        }
        if confirmReadingScans(targets.count) { readScans(targets) }
    }

    private func confirmReadingScans(_ count: Int) -> Bool {
        let alert = NSAlert()
        alert.messageText = "스캔한 페이지가 \(count)쪽 있습니다"
        alert.informativeText = """
            글자를 선택하거나 글자에 맞춰 칠하려면 먼저 글자를 읽어야 합니다. 페이지가 많으면 시간이 걸릴 수 있고, \
            처음에는 macOS가 준비하느라 1분 가까이 더 걸릴 수 있습니다.

            이 Mac 안에서만 처리하며 파일은 바뀌지 않습니다. 취소하면 편집 메뉴의 ‘스캔 글자 읽기…’로 다시 시작할 수 있습니다.
            """
        alert.addButton(withTitle: "확인")
        alert.addButton(withTitle: "취소").keyEquivalent = "\u{1b}"  // Esc
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func readScans(_ targets: [PageEntry]) {
        var started: [RecognizedPage] = []
        let isFinished = ProgressPanel.runEach("글자 읽는 중", count: targets.count, over: pdfView.window) { index in
            let recognition = recognition(of: targets[index])
            started.append(recognition)
            return recognition.task
        } finish: { index, text in
            started[index].finish(text)
        }
        scanAnswer = isFinished ? .accepted : .stopped
        // 멈춘 순간 읽던 페이지도 끝나면 쓸 수 있게 한다.
        if !isFinished, let last = started.last {
            Task { last.finish(await last.task.value) }
        }
    }

    private func showNotice(_ message: String) {
        let alert = NSAlert()
        alert.messageText = message
        alert.addButton(withTitle: "확인")
        alert.runModal()
    }

    /// 문자 인식으로 찾은 자리를 화면에 표시한다. 글자를 고를 수 없는 페이지라 직접 그린다.
    private func showRecognizedMatches() {
        let current = findDidReveal && findMatches.indices.contains(findMatchPosition) ? findMatches[findMatchPosition] : nil
        pdfView.showRecognizedMatches(findMatches.flatMap { match in match.areas.map { (match.page, $0) } },
                                      current: current.map { match in match.areas.map { (match.page, $0) } })
    }

    private func publishFindMatches(resetIndex: Bool, reveal: Bool) {
        findMatchCount = findMatches.count
        if findMatches.isEmpty {
            findMatchPosition = 0
            findDidReveal = false
            pdfView.highlightedSelections = nil
            return
        }
        if resetIndex || findMatchPosition >= findMatches.count {
            findMatchPosition = 0
        }
        if let anchor = findAnchor {
            findAnchor = nil
            findMatchPosition = findMatches.firstIndex { match in
                switch anchor {
                case let .text(page, location):
                    guard match.page === page, let range = match.selection?.range(at: 0, on: page) else { return false }
                    return NSMaxRange(range) > location
                case let .scan(page, area):
                    // macOS가 그 사이 글자를 읽었으면 결과가 영역이 아니라 선택으로 온다.
                    let areas = match.selection.map { [$0.bounds(for: page)] } ?? match.areas
                    return match.page === page && areas.contains { $0.insetBy(dx: 0.5, dy: 0.5).intersects(area) }
                }
            } ?? 0
        }
        pdfView.highlightedSelections = findMatches.compactMap { $0.selection?.copy() as? PDFSelection }
        showRecognizedMatches()
        if reveal {
            revealFindMatch()
        }
    }

    private func revealFindMatch() {
        guard findMatches.indices.contains(findMatchPosition) else { return }
        let match = findMatches[findMatchPosition]
        findDidReveal = true
        if let found = match.selection {
            let selection = (found.copy() as? PDFSelection) ?? found
            pdfView.setCurrentSelection(selection, animate: true)
            pdfView.go(to: selection)
        }
        else {
            pdfView.clearSelection()
            pdfView.go(to: match.areas.reduce(CGRect.null) { $0.union($1) }, on: match.page)
        }
        showRecognizedMatches()
        findFocusToken += 1
    }

    // MARK: - 인쇄

    /// 현재 문서(회전, 추가한 텍스트/손글씨 주석 포함)를 인쇄한다.
    func printDocument() {
        guard let document else { return }
        commitFormEditing()
        let info = (NSPrintInfo.shared.copy() as? NSPrintInfo) ?? NSPrintInfo()
        AnnotationFactory.withScreenDrawingVisible(in: document) {
            if let operation = document.printOperation(
                for: info, scalingMode: .pageScaleDownToFit, autoRotate: true
            ) {
                operation.jobTitle = fileURL?.lastPathComponent ?? "제목 없음.pdf"
                if let window = pdfView.window {
                    // 창에 붙는 시트 형태로 인쇄 대화상자를 띄운다.
                    operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
                }
                else {
                    operation.run()
                }
            }
            else {
                showError("인쇄를 시작할 수 없습니다.")
            }
        }
        pdfView.prepareScreenStrokes()
    }

    // MARK: - 페이지를 이미지로 저장

    /// 썸네일로 페이지를 고른 뒤, 선택한 페이지를 JPG 파일로 저장한다.
    private func prepareExportPreviews(for document: PDFDocument, then: @escaping ([NSImage]) -> Void) {
        let pages = entries
        Task { @MainActor [weak self] in
            var previews: [NSImage] = []
            for entry in pages {
                guard let self, self.document === document else { return }
                previews.append(PageThumbnails.image(for: entry))
                await Task.yield()
            }
            guard self?.document === document else { return }
            then(previews)
        }
    }

    /// 선택한 페이지를 JPG 파일로 내보낸다.
    func exportPagesAsImages() {
        guard let document, document.pageCount > 0 else { return }
        prepareExportPreviews(for: document) { [weak self] previews in
            self?.exportImages(document: document, previews: previews)
        }
    }

    private func exportImages(document: PDFDocument, previews: [NSImage]) {
        guard self.document === document, document.pageCount > 0 else { return }
        if targetProtection?.openPassword != nil, !PasswordPrompt.confirmUnprotectedImages() { return }
        let fileName = fileURL?.deletingPathExtension().lastPathComponent ?? "제목 없음"
        guard let indices = PDFPagePicker.run(
            document: document,
            fileName: fileName,
            title: "이미지로 저장할 페이지를 선택하세요",
            confirmTitle: "저장",
            images: previews
        ), !indices.isEmpty else { return }

        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "저장"
        panel.message = indices.count == 1
            ? "선택한 페이지를 JPG 이미지로 저장할 폴더를 선택하세요."
            : "선택한 \(indices.count)페이지를 JPG 이미지로 저장할 폴더를 선택하세요. 파일 이름 뒤에 페이지 번호가 붙습니다."
        panel.directoryURL = fileURL?.deletingLastPathComponent()
            ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        guard panel.runModal() == .OK, let directory = panel.url else { return }

        let fileManager = FileManager.default
        let destinations = indices.map {
            directory.appendingPathComponent("\(fileName)_\($0 + 1).jpg")
        }
        let conflicts = destinations.filter { fileManager.fileExists(atPath: $0.path) }
        var conflictAction: ImageConflictAction = .skip
        if !conflicts.isEmpty {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "같은 이름의 이미지가 있습니다"
            alert.informativeText = "기존 파일 \(conflicts.count)개를 어떻게 처리할까요? 선택은 이번 저장에 적용됩니다."
            alert.addButton(withTitle: "이름 자동 변경")
            alert.addButton(withTitle: "덮어쓰기")
            alert.addButton(withTitle: "건너뛰기")
            alert.addButton(withTitle: "취소")
            switch alert.runModal() {
            case .alertFirstButtonReturn: conflictAction = .rename
            case .alertSecondButtonReturn: conflictAction = .overwrite
            case .alertThirdButtonReturn: conflictAction = .skip
            default: return
            }
        }

        Task { @MainActor [self] in
            var failed: [String] = []
            var skipped = 0
            for (index, originalDestination) in zip(indices, destinations) {
                guard self.document === document else { return }
                await Task.yield()
                var destination = originalDestination
                if fileManager.fileExists(atPath: destination.path) {
                    switch conflictAction {
                    case .skip:
                        skipped += 1
                        continue
                    case .rename:
                        let stem = destination.deletingPathExtension().lastPathComponent
                        var suffix = 2
                        repeat {
                            destination = directory.appendingPathComponent("\(stem)_\(suffix).jpg")
                            suffix += 1
                        } while fileManager.fileExists(atPath: destination.path)
                    case .overwrite:
                        break
                    }
                }
                guard let page = document.page(at: index), let data = Self.jpegData(of: page) else {
                    failed.append("\(index + 1)페이지")
                    continue
                }
                do {
                    try data.write(to: destination, options: .atomic)
                }
                catch {
                    failed.append("\(index + 1)페이지")
                }
            }
            guard self.document === document else { return }
            pdfView.prepareScreenStrokes()
            let savedCount = indices.count - failed.count - skipped
            if failed.isEmpty {
                let alert = NSAlert()
                alert.alertStyle = .informational
                alert.messageText = "이미지 저장이 완료되었습니다"
                alert.informativeText = savedCount == 1
                    ? "1개 파일을 저장했습니다.\n\(directory.path)"
                    : "\(savedCount)개 파일을 저장했습니다.\n\(directory.path)"
                if skipped > 0 {
                    alert.informativeText += "\n\(skipped)개 파일을 건너뛰었습니다."
                }
                alert.addButton(withTitle: "폴더 열기")
                let close = alert.addButton(withTitle: "닫기")
                close.keyEquivalent = "\u{1b}"
                if alert.runModal() == .alertFirstButtonReturn {
                    NSWorkspace.shared.open(directory)
                }
            } else {
                showError("\(savedCount)개 파일을 저장했습니다.\n건너뜀: \(skipped)개\n저장하지 못한 페이지: " + failed.joined(separator: ", "))
            }
        }
    }

    private enum ImageConflictAction {
        case rename, overwrite, skip
    }

    /// 페이지를 2배 해상도 JPG로 만든다. 회전된 페이지도 보이는 방향 그대로 저장된다.
    private static func jpegData(of page: PDFPage) -> Data? {
        var size = page.bounds(for: .cropBox).size
        if page.rotation % 180 != 0 {
            size = CGSize(width: size.height, height: size.width)
        }
        let scale: CGFloat = 2
        let pixelsWide = Int(max((size.width * scale).rounded(), 1))
        let pixelsHigh = Int(max((size.height * scale).rounded(), 1))
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelsWide,
            pixelsHigh: pixelsHigh,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ), let graphics = NSGraphicsContext(bitmapImageRep: rep) else { return nil }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        graphics.imageInterpolation = .high
        graphics.cgContext.setFillColor(NSColor.white.cgColor)
        graphics.cgContext.fill(CGRect(x: 0, y: 0, width: pixelsWide, height: pixelsHigh))
        graphics.cgContext.saveGState()
        graphics.cgContext.scaleBy(x: scale, y: scale)
        AnnotationFactory.withScreenDrawingVisible(on: page) {
            page.draw(with: .cropBox, to: graphics.cgContext)
        }
        graphics.cgContext.restoreGState()
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.9])
    }

    /// 고른 페이지만 새 PDF 파일로 저장한다. 원본은 바뀌지 않는다.
    func exportPagesAsPDF() {
        guard let document, document.pageCount > 0 else { return }
        prepareExportPreviews(for: document) { [weak self] previews in
            self?.exportPDF(document: document, previews: previews)
        }
    }

    private func exportPDF(document: PDFDocument, previews: [NSImage]) {
        guard self.document === document, document.pageCount > 0 else { return }
        let fileName = fileURL?.deletingPathExtension().lastPathComponent ?? "제목 없음"
        guard let indices = PDFPagePicker.run(
            document: document,
            fileName: fileName,
            title: "PDF로 저장할 페이지를 선택하세요",
            confirmTitle: "저장",
            images: previews
        ), !indices.isEmpty else { return }

        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "\(fileName)_발췌.pdf"
        panel.directoryURL = fileURL?.deletingLastPathComponent()
            ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        panel.prompt = "저장"
        panel.message = indices.count == 1
            ? "선택한 페이지를 새 PDF로 저장합니다."
            : "선택한 \(indices.count)페이지를 새 PDF로 저장합니다."
        guard panel.runModal() == .OK, let url = panel.url, confirmNotOpenElsewhere(url) else { return }

        let output = PDFDocument()
        AnnotationFactory.withScreenDrawingVisible(in: document) {
            for index in indices {
                if let page = document.page(at: index)?.copy() as? PDFPage {
                    output.insert(page, at: output.pageCount)
                }
            }
        }
        pdfView.prepareScreenStrokes()
        do {
            guard output.pageCount > 0 else { throw PDFProtection.Failure.data }
            // 암호가 걸린 문서에서 고른 페이지도 같은 암호로 보호한다.
            let data = try PDFProtection.data(from: output, target: derivedProtection).data
            try data.write(to: url, options: .atomic)
        }
        catch {
            showError("PDF를 저장하지 못했습니다.\n\(error.localizedDescription)")
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    // MARK: - 저장

    /// ⌘S: 편집된 상태라면 새 이름으로 저장하도록 유도하는 팝업을 띄운다.
    func save() {
        commitFormEditing()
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
        let compression = CompressionAccessory()
        alert.accessoryView = compression

        switch alert.runModal() {
        case .alertFirstButtonReturn: _ = saveAs(compression: compression.strength, asksCompression: false)
        case .alertSecondButtonReturn: _ = write(to: fileURL, compression: compression.strength)
        default: break
        }
    }

    /// 새 이름으로 저장. 저장이 완료되면 true.
    /// `compression`이 있으면 그 강도로 용량을 줄여 저장한다. `asksCompression`이면 저장 창에서 고르게 한다.
    @discardableResult
    func saveAs(compression: CompressionStrength? = nil, asksCompression: Bool = true) -> Bool {
        guard document != nil else { return false }
        commitFormEditing()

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
        // 앞 창에서 이미 골랐으면 그대로 쓰고, 아니면 저장 창 아래에 선택지를 보여 준다.
        let accessory = CompressionAccessory()
        if asksCompression {
            panel.accessoryView = accessory
        }
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        return write(to: url, compression: asksCompression ? accessory.strength : compression)
    }

    /// 강도를 골라 용량을 줄인 사본을 새 파일로 저장한다. 지금 열린 문서와 원본 파일은 바뀌지 않는다.
    func saveCompressed() {
        guard let document else { return }
        commitFormEditing()
        guard let strength = askCompressionStrength() else { return }

        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.canCreateDirectories = true
        let baseName = fileURL?.deletingPathExtension().lastPathComponent ?? "제목 없음"
        panel.directoryURL = fileURL?.deletingLastPathComponent()
            ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        panel.nameFieldStringValue = baseName + "_축소.pdf"
        panel.message = "용량을 줄인 PDF를 저장할 이름을 입력하세요"
        guard panel.runModal() == .OK, let url = panel.url, confirmNotOpenElsewhere(url) else { return }

        guard let saved = makeSaveData(of: document, compression: strength) else { return }
        do {
            try saved.output.data.write(to: url, options: .atomic)
        }
        catch {
            showError("저장하지 못했습니다.\n\(error.localizedDescription)")
            return
        }

        let alert = NSAlert()
        alert.alertStyle = .informational
        let before = Self.fileSizeText(saved.originalSize)
        if saved.output.data.count < saved.originalSize {
            let after = Self.fileSizeText(saved.output.data.count)
            let percent = Int((Double(saved.originalSize - saved.output.data.count) / Double(saved.originalSize) * 100).rounded())
            alert.messageText = "용량을 줄여 저장했습니다"
            alert.informativeText = "\(before) → \(after) (\(percent)% 감소)\n“\(url.lastPathComponent)”"
        }
        else {
            alert.messageText = "이 문서는 용량이 줄지 않았습니다"
            alert.informativeText = "줄일 수 있는 이미지가 없거나 이미 충분히 압축되어 있어, 줄이지 않은 채로 저장했습니다. (\(before))\n“\(url.lastPathComponent)”"
        }
        alert.addButton(withTitle: "Finder에서 보기")
        let close = alert.addButton(withTitle: "닫기")
        close.keyEquivalent = "\u{1b}"
        if alert.runModal() == .alertFirstButtonReturn {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    /// 강도를 고르는 창. 취소하면 nil.
    private func askCompressionStrength() -> CompressionStrength? {
        let alert = NSAlert()
        alert.messageText = "용량 줄여 저장"
        alert.informativeText = "사진과 스캔 이미지를 다시 압축합니다. 글자는 그대로 남아 검색할 수 있습니다.\n원본은 바뀌지 않고 새 파일로 저장합니다."
        alert.addButton(withTitle: "저장…")
        alert.addButton(withTitle: "취소")

        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 28, width: 280, height: 26), pullsDown: false)
        for strength in CompressionStrength.allCases {
            popup.addItem(withTitle: strength.title)
        }
        popup.selectItem(at: CompressionStrength.medium.rawValue)
        let detail = NSTextField(labelWithString: CompressionStrength.medium.detail)
        detail.frame = NSRect(x: 0, y: 4, width: 280, height: 18)
        detail.textColor = .secondaryLabelColor
        detail.font = .systemFont(ofSize: NSFont.smallSystemFontSize)

        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 280, height: 58))
        accessory.addSubview(popup)
        accessory.addSubview(detail)
        alert.accessoryView = accessory

        // 고른 강도에 맞춰 설명 문구를 바꾼다.
        let observer = StrengthDetailUpdater(popup: popup, detail: detail)
        popup.target = observer
        popup.action = #selector(StrengthDetailUpdater.changed(_:))

        let response = alert.runModal()
        withExtendedLifetime(observer) {}
        guard response == .alertFirstButtonReturn,
              let strength = CompressionStrength(rawValue: popup.indexOfSelectedItem) else { return nil }
        return strength
    }

    private static func fileSizeText(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    /// 진행률 창을 보여 주며 용량을 줄인다. 압축하는 동안에는 편집할 수 없다.
    private func compressWithProgress(_ data: Data, strength: CompressionStrength) -> Data {
        ProgressPanel.run("용량을 줄이는 중…", over: pdfView.window) { report in
            PDFCompressor.compressedData(from: data, strength: strength, progress: report)
        }
    }

    /// 다른 탭에서 편집 중인 파일을 덮어쓰지 않도록 막는다. 저장해도 되면 true.
    private func confirmNotOpenElsewhere(_ url: URL) -> Bool {
        guard isOpenInAnotherTab?(url) == true else { return true }
        showError("“\(url.lastPathComponent)” 파일이 다른 탭에 열려 있어 저장하지 않았습니다.\n다른 이름으로 저장하거나 그 탭을 닫은 뒤 다시 시도하세요.")
        return false
    }

    /// 현재 PDF 데이터를 지정한 경로에 저장한다.
    private func write(to url: URL, compression: CompressionStrength? = nil) -> Bool {
        guard confirmNotOpenElsewhere(url) else { return false }
        guard let document else {
            showError("PDF 데이터를 만들 수 없습니다.")
            return false
        }
        guard let saved = makeSaveData(of: document, compression: compression) else { return false }
        do {
            try saved.output.data.write(to: url, options: .atomic)
        }
        catch {
            showError("저장하지 못했습니다.\n\(error.localizedDescription)")
            return false
        }
        protection = saved.output.isRewritten ? targetProtection?.afterRewriting : targetProtection
        passwordChange = nil
        fileURL = url
        savedTopID = undoStack.last?.id
        recoveredDirty = false
        captureFormBaseline()
        recoveryTask?.cancel()
        recoveryTask = nil
        RecoveryStore.clear(recoveryID)
        NSDocumentController.shared.noteNewRecentDocumentURL(url)
        if compression != nil {
            showCompressionResult(before: saved.originalSize, after: saved.output.data.count, url: url)
        }
        return true
    }

    /// 보호 상태를 지킨 데이터를 만든다.
    private func protectedOutput(of document: PDFDocument, target: PDFProtection?) throws -> PDFProtection.Output {
        try withSavableContents(of: document) { try PDFProtection.data(from: document, target: target) }
    }

    /// 화면에서만 숨긴 그림과 편집한 목차가 저장되도록 준비한 상태에서 실행한다.
    private func withSavableContents<Value>(of document: PDFDocument, _ body: () throws -> Value) throws -> Value {
        let changed = connectOutline(in: document)
        defer {
            for (item, destination) in changed { item.destination = destination }
            pdfView.prepareScreenStrokes()
        }
        return try AnnotationFactory.withScreenDrawingVisible(in: document) { Result { try body() } }.get()
    }

    /// 목차가 지금 있는 페이지를 가리키게 하고, 바꾼 항목의 원래 대상을 돌려준다.
    /// 그대로 두면 지우거나 교체한 페이지를 가리키던 항목이 저장한 파일에서 첫 페이지로 연결된다.
    private func connectOutline(in document: PDFDocument) -> [(PDFOutline, PDFDestination)] {
        var changed: [(PDFOutline, PDFDestination)] = []
        for item in document.outlineRoot?.descendants ?? [] {
            guard let destination = item.destination else { continue }
            let page = outlineTarget(of: item)?.page
            guard page == nil || page !== destination.page else { continue }
            changed.append((item, destination))
            item.destination = page.map(Self.destination(toTopOf:))
        }
        // PDFKit은 페이지 구성이 바뀐 적이 없으면 목차 변경을 버리고 원래 목차를 저장한다.
        if !savesOutlineChanges, outlineEdited || !changed.isEmpty {
            let end = document.pageCount
            document.insert(PDFPage(), at: end)
            document.removePage(at: end)
            savesOutlineChanges = true
        }
        return changed
    }

    /// 저장할 데이터와 용량을 줄이기 전 크기를 만든다. 만들 수 없거나 사용자가 취소하면 nil.
    private func makeSaveData(of document: PDFDocument, compression: CompressionStrength?) -> (output: PDFProtection.Output, originalSize: Int)? {
        do {
            let target = targetProtection
            let original = try protectedOutput(of: document, target: target)
            var output = original
            if let compression {
                output = try compressed(original, of: document, target: target, strength: compression)
            }
            // 암호를 직접 바꿀 때와 앱이 이미 새로 암호화한 문서는 다시 묻지 않는다.
            if output.isRewritten, passwordChange == nil, protection?.isRewritten == false, !PasswordPrompt.confirmRewriting() { return nil }
            return (output, original.data.count)
        }
        catch {
            showError(error.localizedDescription)
            return nil
        }
    }

    /// 용량을 줄인 데이터. 암호화된 데이터는 줄일 수 없으므로 암호를 걸기 전에 줄인다.
    /// 이미 충분히 압축된 파일은 다시 압축하면 커질 수 있다. 그럴 때는 줄이지 않은 데이터를 돌려준다.
    private func compressed(_ original: PDFProtection.Output, of document: PDFDocument, target: PDFProtection?,
                            strength: CompressionStrength) throws -> PDFProtection.Output {
        guard let target else {
            let data = compressWithProgress(original.data, strength: strength)
            return data.count < original.data.count ? PDFProtection.Output(data: data, isRewritten: false) : original
        }
        guard target.canEncrypt else { return original }
        let plain = try withSavableContents(of: document) { try PDFProtection.unprotectedData(from: document) }
        let reduced = compressWithProgress(plain, strength: strength)
        guard reduced.count < plain.count, let source = PDFDocument(data: reduced) else { return original }
        let data = try target.encrypted(source)
        return data.count < original.data.count ? PDFProtection.Output(data: data, isRewritten: true) : original
    }

    // MARK: - 목차

    /// 목차 패널의 한 줄
    struct OutlineRow: Identifiable {
        let item: PDFOutline
        let depth: Int
        let label: String
        /// 가리키는 페이지 번호. 대상이 없으면 nil이다.
        let pageNumber: Int?
        /// 웹 주소처럼 페이지가 아닌 동작을 하는 항목인가.
        let hasOtherAction: Bool
        let hasChildren: Bool
        let isExpanded: Bool
        var id: ObjectIdentifier { ObjectIdentifier(item) }
    }

    /// 접힌 항목의 아래를 뺀, 화면에 보일 목차
    var outlineRows: [OutlineRow] {
        _ = outlineRevision
        guard let root = document?.outlineRoot else { return [] }
        let numbers = Dictionary(uniqueKeysWithValues: entries.enumerated().map { ($1.id, $0 + 1) })
        func rows(in parent: PDFOutline, depth: Int) -> [OutlineRow] {
            parent.children.flatMap { item -> [OutlineRow] in
                let isExpanded = expandedOutline.contains(ObjectIdentifier(item))
                let row = OutlineRow(item: item, depth: depth, label: item.label ?? "",
                                     pageNumber: outlineTarget(of: item).flatMap { numbers[$0.id] },
                                     hasOtherAction: item.destination == nil && item.action != nil,
                                     hasChildren: item.numberOfChildren > 0, isExpanded: isExpanded)
                return [row] + (isExpanded ? rows(in: item, depth: depth + 1) : [])
            }
        }
        return rows(in: root, depth: 0)
    }

    /// 항목이 가리키는 페이지. 기울기 맞추기 등으로 페이지를 교체했으면 교체한 페이지를 찾는다.
    private func outlineTarget(of item: PDFOutline) -> PageEntry? {
        guard let destination = item.destination, let entry = outlineTargets.object(forKey: destination),
              entries.contains(where: { $0 === entry }) else { return nil }
        return entry
    }

    private static func destination(toTopOf page: PDFPage) -> PDFDestination {
        PDFDestination(page: page, at: CGPoint(x: kPDFDestinationUnspecifiedValue, y: kPDFDestinationUnspecifiedValue))
    }

    private func outlineDestination(to entry: PageEntry) -> PDFDestination {
        let destination = Self.destination(toTopOf: entry.page)
        outlineTargets.setObject(entry, forKey: destination)
        return destination
    }

    func toggleOutline(_ item: PDFOutline) {
        expandedOutline.formSymmetricDifference([ObjectIdentifier(item)])
    }

    /// 항목이 가리키는 위치로 이동한다.
    func openOutline(_ item: PDFOutline) {
        guard let entry = outlineTarget(of: item) else {
            if item.destination == nil, let action = item.action { pdfView.perform(action) }
            return
        }
        selectedID = entry.id
        selectedIDs = [entry.id]
        navigate(to: entry)
        // 원래 페이지 그대로일 때만 항목에 적힌 위치를 쓴다. 배율은 바꾸지 않는다.
        if let destination = item.destination, destination.page === entry.page,
           destination.point.y != kPDFDestinationUnspecifiedValue {
            pdfView.go(to: PDFDestination(page: entry.page, at: destination.point))
        }
    }

    /// 지금 보는 페이지를 목차에 넣는다. `sibling`이 있으면 바로 아래에, 없으면 맨 끝에 넣는다.
    @discardableResult
    func addOutline(_ label: String, after sibling: PDFOutline? = nil) -> PDFOutline? {
        guard let selectedIndex else { return nil }
        let item = PDFOutline()
        item.label = label
        item.destination = outlineDestination(to: entries[selectedIndex])
        let added = editOutline { root in
            if let sibling, let parent = sibling.parent { parent.insertChild(item, at: sibling.index + 1) }
            else { root.insertChild(item, at: root.numberOfChildren) }
        }
        return added ? item : nil
    }

    func renameOutline(_ item: PDFOutline, to label: String) {
        guard item.label != label else { return }
        editOutline { _ in item.label = label }
    }

    func deleteOutline(_ item: PDFOutline) {
        editOutline { _ in item.removeFromParent() }
    }

    func moveOutline(_ item: PDFOutline, _ move: OutlineMove) {
        guard item.canMove(move) else { return }
        editOutline { _ in item.move(move) }
        // 하위로 넣은 항목이 접힌 항목 안에 숨지 않게 한다.
        if move == .indent, let parent = item.parent { expandedOutline.insert(ObjectIdentifier(parent)) }
    }

    /// 항목이 지금 보는 페이지를 가리키게 한다.
    func retargetOutline(_ item: PDFOutline) {
        guard let selectedIndex else { return }
        let destination = outlineDestination(to: entries[selectedIndex])
        editOutline { _ in item.destination = destination }
    }

    /// 목차를 고치고 전후 상태를 한 번의 편집으로 기록한다.
    @discardableResult
    private func editOutline(_ change: (PDFOutline) -> Void) -> Bool {
        guard let document, requirePageEditing() else { return false }
        let root = document.outlineRoot ?? PDFOutline()
        if document.outlineRoot == nil { document.outlineRoot = root }
        let before = OutlineState.capture(root)
        change(root)
        perform(.outline(from: before, to: OutlineState.capture(root)))
        return true
    }

    // MARK: - 암호

    /// 암호를 설정·변경·해제한다. 다음에 저장할 때 적용된다.
    func presentPasswordSettings() {
        guard let document else { return }
        if passwordChange == nil, protection?.needsOwnerPassword == true {
            guard let owner = PasswordPrompt.unlockOwner(document) else { return }
            protection?.confirmOwner(owner)
            pdfView.allowsAnnotationEditing = document.allowsCommenting
        }
        guard let change = PasswordPrompt.askChange(isProtected: targetProtection != nil) else { return }
        changePassword(change)
    }

    func changePassword(_ change: PDFProtection.Change) {
        guard document != nil else { return }
        // 원래 암호가 없던 문서는 풀 암호도 없다.
        passwordChange = change == .remove && protection == nil ? nil : change
        scheduleRecovery()
        // 암호 없이 남긴 이전 사본이 있으면 기다리지 않고 바꾼다.
        if case .set = passwordChange { saveRecovery() }
    }

    /// 용량을 줄여 저장한 결과를 보여 준다.
    private func showCompressionResult(before: Int, after: Int, url: URL) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        let beforeText = Self.fileSizeText(before)
        if after < before {
            let percent = Int((Double(before - after) / Double(before) * 100).rounded())
            alert.messageText = "용량을 줄여 저장했습니다"
            alert.informativeText = "\(beforeText) → \(Self.fileSizeText(after)) (\(percent)% 감소)\n“\(url.lastPathComponent)”"
        } else {
            alert.messageText = "이 문서는 용량이 줄지 않았습니다"
            alert.informativeText = "줄일 수 있는 이미지가 없거나 이미 충분히 압축되어 있어, 줄이지 않은 채로 저장했습니다. (\(beforeText))\n“\(url.lastPathComponent)”"
        }
        alert.addButton(withTitle: "확인")
        alert.runModal()
    }

    // MARK: - 알림창

    /// 저장하지 않은 편집이 있으면 확인을 받는다. 계속 진행해도 되면 true.
    func confirmDiscardIfNeeded() -> Bool {
        commitFormEditing()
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

/// 저장 창과 저장 확인 창 아래에 붙는 "용량 줄이기" 선택지.
@MainActor
/// 저장 창에서 용량 줄이기 옵션을 제공한다.
final class CompressionAccessory: NSView {
    private let checkbox = NSButton(checkboxWithTitle: "용량 줄이기", target: nil, action: nil)
    private let popup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let detail = NSTextField(labelWithString: "")

    /// 체크했으면 고른 강도, 아니면 nil.
    var strength: CompressionStrength? {
        guard checkbox.state == .on else { return nil }
        return CompressionStrength(rawValue: popup.indexOfSelectedItem)
    }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 420, height: 52))
        checkbox.target = self
        checkbox.action = #selector(changed)
        for strength in CompressionStrength.allCases {
            popup.addItem(withTitle: strength.title)
        }
        popup.selectItem(at: CompressionStrength.medium.rawValue)
        popup.target = self
        popup.action = #selector(changed)
        detail.textColor = .secondaryLabelColor
        detail.font = .systemFont(ofSize: NSFont.smallSystemFontSize)

        // 저장 창은 선택지를 창 가장자리에 붙여 그리므로 좌우 여백을 직접 준다.
        let inset: CGFloat = 20
        checkbox.frame = NSRect(x: inset, y: 28, width: 110, height: 20)
        popup.frame = NSRect(x: inset + 116, y: 24, width: 120, height: 26)
        detail.frame = NSRect(x: inset + 2, y: 2, width: 416 - inset, height: 18)
        addSubview(checkbox)
        addSubview(popup)
        addSubview(detail)
        changed()
    }

    required init?(coder: NSCoder) {
        nil
    }

    /// 체크 여부에 따라 강도 팝업을 켜고 끄며, 고른 강도의 설명을 보여 준다.
    @objc private func changed() {
        let on = checkbox.state == .on
        popup.isEnabled = on
        if on, let strength {
            detail.stringValue = strength.detail
        } else {
            detail.stringValue = "사진·스캔 이미지를 다시 압축합니다. 글자 검색은 그대로 됩니다."
        }
    }
}

/// 용량 줄이기 강도 팝업에서 고른 항목의 설명을 아래에 보여 준다.
@MainActor
/// 선택한 압축 강도에 맞춰 설명을 갱신한다.
private final class StrengthDetailUpdater: NSObject {
    private let popup: NSPopUpButton
    private let detail: NSTextField

    init(popup: NSPopUpButton, detail: NSTextField) {
        self.popup = popup
        self.detail = detail
    }

    @objc func changed(_ sender: NSPopUpButton) {
        guard let strength = CompressionStrength(rawValue: popup.indexOfSelectedItem) else { return }
        detail.stringValue = strength.detail
    }
}
