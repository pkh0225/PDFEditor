import AppKit
import PDFKit

/// 상세 화면에서 사용하는 도구
enum EditTool {
    /// 기본: 텍스트 선택·복사, 주석 선택/이동/삭제
    case select
    /// 클릭한 위치에 텍스트 추가
    case text
    /// 마우스로 손글씨 그리기
    case draw
    /// 시작점과 끝점을 잇는 직선
    case line
    /// 끝점에 화살촉이 있는 직선
    case arrow
    /// 두 점을 대각선으로 하는 사각형
    case rectangle
    /// 두 점을 대각선으로 하는, 모서리가 둥근 사각형
    case roundedRectangle
    /// 드래그한 크기의 원
    case circle
    /// 두 점을 대각선으로 하는 타원
    case ellipse
    /// 마우스로 긋고, 시작점과 끝점을 잇는 굵은 직선으로 보정
    case highlight
    /// 마우스로 긋고, 시작점과 끝점을 잇는 얇은 직선으로 보정
    case underline
    /// 클릭한 위치에 메모
    case note
    /// 클릭한 위치에 저장된 서명
    case signature
    /// 클릭한 위치에 고른 이미지
    case image
}

/// 텍스트/손글씨 주석 입력과 선택·이동을 처리하는 PDFView.
/// 실제 문서 변경(되돌리기 포함)은 콜백을 통해 모델이 수행한다.
final class AnnotatingPDFView: PDFView {
    var tool: EditTool = .select {
        didSet {
            if tool != .select { deselectAnnotation() }
            window?.invalidateCursorRects(for: self)
        }
    }

    /// 문서 권한이 주석 편집을 막으면 false. 기존 주석을 고르거나 옮기지 못하게 한다. (모델이 설정)
    var allowsAnnotationEditing = true

    private(set) var selectedAnnotation: PDFAnnotation?
    private(set) var selectedPage: PDFPage?

    /// 새로 그리는 손글씨의 스타일 (모델이 설정)
    var inkColor = AnnotationFactory.defaultInkColor
    var inkWidth = AnnotationFactory.defaultInkWidth
    /// 형광펜/밑줄 색 (모델이 설정)
    var markupColor = AnnotationFactory.defaultMarkupColor
    /// 사각형·원·타원·화살표 안쪽 색. nil이면 채우지 않는다.
    var shapeFillColor: NSColor?

    var onPlaceText: ((PDFPage, CGPoint) -> Void)?
    var onStroke: ((PDFPage, [CGPoint]) -> Void)?
    /// 시작점과 끝점으로 보정한 형광펜/밑줄. 마지막 값이 밑줄이면 true.
    var onStraightStroke: ((PDFPage, CGPoint, CGPoint, Bool) -> Void)?
    /// 글자 위에서 시작한 형광펜/밑줄. 두 지점 사이의 글자에 칠한다. 마지막 값이 밑줄이면 true.
    var onTextMarkup: ((PDFPage, CGPoint, CGPoint, Bool) -> Void)?
    /// 우클릭 메뉴에서 선택한 글자를 칠할 때. 마지막 값이 밑줄이면 true.
    var onMarkSelection: ((PDFSelection, Bool) -> Void)?
    /// 우클릭 메뉴에서 선택한 글자를 찾을 때: (검색어, 선택한 자리)
    var onFindSelection: ((String, PDFSelection) -> Void)?
    /// 시작점과 끝점으로 그린 직선, 화살표, 사각형, 원, 타원.
    var onShape: ((PDFPage, DrawnShape, CGPoint, CGPoint) -> Void)?
    var onPlaceNote: ((PDFPage, CGPoint) -> Void)?
    var onPlaceStamp: ((PDFPage, CGPoint) -> Void)?
    /// 이미지 크기·회전을 확정할 때: (주석, 페이지, 바꾸기 전, 바꾼 뒤)
    var onCommitGeometry: ((PDFAnnotation, PDFPage, AnnotationSnapshot, AnnotationSnapshot) -> Void)?
    var onMoveAnnotation: ((PDFAnnotation, PDFPage, CGRect, CGRect) -> Void)?
    /// 주석이 다른 페이지로 옮겨졌을 때: (주석, 원래 페이지, 원래 영역, 새 페이지, 새 영역)
    var onRelocateAnnotation: ((PDFAnnotation, PDFPage, CGRect, PDFPage, CGRect) -> Void)?
    /// 주석을 더블클릭했을 때 (텍스트: 내용/스타일, 손글씨: 색/굵기 수정)
    var onEditAnnotation: ((PDFAnnotation, PDFPage) -> Void)?
    /// 선택된 주석이 없을 때 Delete 키를 누르면: 현재 선택된 페이지 삭제 요청
    var onDeletePage: (() -> Void)?
    /// Esc로 그리기 도구를 끌 때. 툴바 선택 상태도 기본 도구로 되돌린다.
    var onCancelTool: (() -> Void)?
    var onDeleteAnnotation: ((PDFAnnotation, PDFPage) -> Void)?
    /// 앞(-1)이나 뒤(1) 페이지로 넘길 때
    var onTurnPage: ((Int) -> Void)?
    /// PageUp과 PageDown으로 페이지를 넘기는가. 아니면 한 화면씩 스크롤한다.
    var turnsPageWithPageKeys: (() -> Bool)?
    /// 이 목록이 PageUp과 PageDown을 스스로 쓰는가.
    var usesPageKeys: ((NSTableView) -> Bool)?
    /// 복사가 제한된 문서에서 복사하려 할 때
    var onCopyRestricted: (() -> Void)?
    /// 뷰 크기가 잡힐 때마다. 처음 레이아웃에서 화면 맞춤을 적용하는 데 쓴다.
    var onBoundsLayout: (() -> Void)?
    private var layoutRefreshScheduled = false

    private enum Drag {
        case stroke(page: PDFPage, points: [CGPoint], preview: PDFAnnotation?)
        /// `originPage`/`original`: 드래그를 시작한 페이지와 영역, `page`: 지금 주석이 올라가 있는 페이지,
        /// `grab`: 주석 왼쪽 아래 모서리에서 마우스를 잡은 지점까지의 거리
        case move(annotation: PDFAnnotation, originPage: PDFPage, original: CGRect, page: PDFPage, grab: CGPoint)
        /// 형광펜/밑줄: 글자 위에서 시작했는지, 시작점과 현재 끝점, 미리보기
        case markup(page: PDFPage, onText: Bool, start: CGPoint, end: CGPoint, preview: PDFAnnotation?)
        /// 직선/화살표/사각형/원/타원: 시작점과 현재 끝점, 미리보기
        case shape(page: PDFPage, kind: DrawnShape, start: CGPoint, end: CGPoint, preview: PDFAnnotation?)
        /// 이미지·도형 모서리: 중심을 기준으로 비율을 유지하며 키운다
        case resize(
            shape: TransformableAnnotation, page: PDFPage, center: CGPoint,
            startSize: CGSize, startWidth: CGFloat, startStart: CGPoint, startEnd: CGPoint,
            startDistance: CGFloat)
        /// 이미지·도형 회전 손잡이
        case rotate(shape: TransformableAnnotation, page: PDFPage, center: CGPoint, startRotation: CGFloat, startAngle: CGFloat)
    }
    private var drag: Drag?
    private var editStart: AnnotationSnapshot?
    /// 툴바나 목록이 포커스를 가져가도 Esc로 그리기 도구를 끄고, PageUp·PageDown으로 본문을 넘길 수 있게 한다.
    private var keyMonitor: Any?

    /// 문자 인식으로 찾은 자리(페이지 좌표). 문서에는 넣지 않고 화면에만 그린다.
    private(set) var recognizedMatches: [(page: PDFPage, area: CGRect)] = []
    fileprivate private(set) var currentRecognizedMatch: [(page: PDFPage, area: CGRect)] = []

    func showRecognizedMatches(_ matches: [(PDFPage, CGRect)], current: [(PDFPage, CGRect)]?) {
        recognizedMatches = matches.map { (page: $0.0, area: $0.1) }
        currentRecognizedMatch = (current ?? []).map { (page: $0.0, area: $0.1) }
        startStrokeObservation()
        refreshStrokeOverlay()
    }

    // MARK: - 선택

    func select(_ annotation: PDFAnnotation, on page: PDFPage) {
        guard allowsAnnotationEditing else { return }
        selectedAnnotation = annotation
        selectedPage = page
        refreshSelectionDisplay()
    }

    func deselectAnnotation() {
        guard selectedAnnotation != nil else { return }
        selectedAnnotation = nil
        selectedPage = nil
        refreshSelectionDisplay()
    }

    /// 지워지거나 되돌려진 주석이 선택돼 있으면 선택을 푼다.
    func deselectIfNeeded(_ annotation: PDFAnnotation) {
        if selectedAnnotation === annotation { deselectAnnotation() }
    }

    private func refreshSelectionDisplay() {
        if selectedAnnotation != nil { startOverlay() } else { stopOverlay() }
        updateOverlay()
        refreshStrokeOverlay()
    }

    // MARK: - 파일 드롭

    /// PDFView는 파일 드래그를 등록해 두고 거부한다. 등록하지 않아야 창 전체의 드롭 처리(FileDropHostingView)로 넘어간다.
    override func registerForDraggedTypes(_ newTypes: [NSPasteboard.PasteboardType]) {}

    // MARK: - 마우스

    /// PDFView 내부의 documentView가 마우스 이벤트를 가져가므로,
    /// 우리가 처리해야 하는 클릭(도구 사용, 주석 클릭)만 이 뷰로 돌려받는다.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        guard hit != nil, let event = NSApp.currentEvent, event.type == .leftMouseDown else { return hit }

        switch tool {
        case .text, .draw, .line, .arrow, .rectangle, .roundedRectangle, .circle, .ellipse, .highlight, .underline, .note, .signature, .image:
            return self
        case .select:
            let viewPoint = convert(point, from: superview)
            if stampHandle(at: viewPoint) != nil { return self }
            if let (page, pagePoint) = pagePoint(for: viewPoint),
               editableAnnotation(on: page, at: pagePoint) != nil {
                return self
            }
            return hit
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let viewPoint = convert(event.locationInWindow, from: nil)

        switch tool {
        case .text:
            if let (page, point) = pagePoint(for: viewPoint) {
                onPlaceText?(page, point)
            }

        case .draw:
            if let (page, point) = pagePoint(for: viewPoint) {
                drag = .stroke(page: page, points: [point], preview: nil)
            }

        case .highlight, .underline:
            if let (page, point) = pagePoint(for: viewPoint) {
                let textStart = AnnotationFactory.textStart(near: point, on: page)
                drag = .markup(page: page, onText: textStart != nil, start: textStart ?? point, end: point, preview: nil)
            }

        case .line, .arrow, .rectangle, .roundedRectangle, .circle, .ellipse:
            if let (page, point) = pagePoint(for: viewPoint), let kind = drawnShape {
                drag = .shape(page: page, kind: kind, start: point, end: point, preview: nil)
            }

        case .note:
            if let (page, point) = pagePoint(for: viewPoint) {
                onPlaceNote?(page, point)
            }

        case .signature, .image:
            if let (page, point) = pagePoint(for: viewPoint) {
                onPlaceStamp?(page, point)
            }

        case .select:
            if let handle = stampHandle(at: viewPoint),
               let shape = selectedAnnotation as? TransformableAnnotation,
               let annotation = selectedAnnotation,
               let page = selectedPage {
                editStart = AnnotationFactory.snapshot(of: annotation)
                let center = shape.center
                let pagePoint = convert(viewPoint, to: page)
                switch handle {
                case .rotate:
                    if shape.canRotate {
                        drag = .rotate(
                            shape: shape, page: page, center: center, startRotation: shape.rotation,
                            startAngle: atan2(pagePoint.y - center.y, pagePoint.x - center.x))
                    }
                case .corner:
                    let arrow = annotation as? ShapeAnnotation
                    drag = .resize(
                        shape: shape, page: page, center: center, startSize: shape.contentSize,
                        startWidth: annotation.border?.lineWidth ?? 1,
                        startStart: arrow?.localStart ?? .zero,
                        startEnd: arrow?.localEnd ?? .zero,
                        startDistance: max(hypot(pagePoint.x - center.x, pagePoint.y - center.y), 1))
                }
                return
            }
            guard let (page, point) = pagePoint(for: viewPoint),
                  let annotation = editableAnnotation(on: page, at: point) else {
                deselectAnnotation()
                super.mouseDown(with: event)
                return
            }
            select(annotation, on: page)
            if event.clickCount >= 2 {
                onEditAnnotation?(annotation, page)
                return
            }
            if !AnnotationFactory.canMove(annotation) { return }
            let origin = annotation.bounds.origin
            drag = .move(
                annotation: annotation, originPage: page, original: annotation.bounds,
                page: page, grab: CGPoint(x: point.x - origin.x, y: point.y - origin.y))
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let viewPoint = convert(event.locationInWindow, from: nil)

        switch drag {
        case let .stroke(page, points, preview):
            let next = points + [convert(viewPoint, to: page)]
            if let preview { page.removeAnnotation(preview) }
            var newPreview: PDFAnnotation?
            if next.count >= 2 {
                let annotation = AnnotationFactory.makeInk(points: next, color: inkColor, width: inkWidth)
                page.addAnnotation(annotation)
                newPreview = annotation
            }
            annotationsChanged(on: page)
            drag = .stroke(page: page, points: next, preview: newPreview)

        case let .move(annotation, originPage, original, page, grab):
            // 마우스가 있는 페이지(페이지 사이 빈 곳이면 가장 가까운 페이지)로 주석을 옮긴다.
            let target = self.page(for: viewPoint, nearest: true) ?? page
            let point = convert(viewPoint, to: target)
            var bounds = CGRect(origin: CGPoint(x: point.x - grab.x, y: point.y - grab.y), size: annotation.bounds.size)
            bounds = clamped(bounds, to: target.bounds(for: .mediaBox))

            if target !== page {
                page.removeAnnotation(annotation)
                annotation.bounds = bounds
                target.addAnnotation(annotation)
                annotationsChanged(on: page)
                selectedPage = target
            } else {
                annotation.bounds = bounds
            }
            annotationsChanged(on: target)
            refreshSelectionDisplay()
            drag = .move(annotation: annotation, originPage: originPage, original: original, page: target, grab: grab)

        case let .resize(shape, page, center, startSize, startWidth, startStart, startEnd, startDistance):
            let point = convert(viewPoint, to: page)
            let scale = min(max(hypot(point.x - center.x, point.y - center.y) / startDistance, 0.15), 12)
            shape.applyScale(
                scale, from: startSize, startWidth: startWidth,
                startStart: startStart, startEnd: startEnd)
            shape.place(around: center, on: page)
            annotationsChanged(on: page)
            refreshSelectionDisplay()

        case let .rotate(shape, page, center, startRotation, startAngle):
            let point = convert(viewPoint, to: page)
            shape.rotation = startRotation + atan2(point.y - center.y, point.x - center.x) - startAngle
            shape.place(around: center, on: page)
            annotationsChanged(on: page)
            refreshSelectionDisplay()

        case let .markup(page, onText, start, _, preview):
            let end = convert(viewPoint, to: page)
            if let preview { page.removeAnnotation(preview) }
            let next = markupPreview(on: page, onText: onText, from: start, to: end)
            annotationsChanged(on: page)
            drag = .markup(page: page, onText: onText, start: start, end: end, preview: next)

        case let .shape(page, kind, start, _, preview):
            let end = convert(viewPoint, to: page)
            if let preview { page.removeAnnotation(preview) }
            let next = shapePreview(on: page, kind: kind, from: start, to: end)
            annotationsChanged(on: page)
            drag = .shape(page: page, kind: kind, start: start, end: end, preview: next)

        case nil:
            super.mouseDragged(with: event)
        }
    }

    override func mouseUp(with event: NSEvent) {
        defer { drag = nil }

        switch drag {
        case let .stroke(page, points, preview):
            if let preview {
                page.removeAnnotation(preview)
                annotationsChanged(on: page)
            }
            if points.count >= 2 {
                onStroke?(page, points)
            }

        case let .move(annotation, originPage, original, page, _):
            if page !== originPage {
                onRelocateAnnotation?(annotation, originPage, original, page, annotation.bounds)
            } else if annotation.bounds != original {
                onMoveAnnotation?(annotation, page, original, annotation.bounds)
            }

        case let .resize(shape, page, _, _, _, _, _, _):
            if let annotation = shape as? PDFAnnotation {
                commitStampEdit(annotation, on: page)
            }

        case let .rotate(shape, page, _, _, _):
            if let annotation = shape as? PDFAnnotation {
                commitStampEdit(annotation, on: page)
            }

        case let .markup(page, onText, start, end, preview):
            if let preview {
                page.removeAnnotation(preview)
                annotationsChanged(on: page)
            }
            if onText {
                onTextMarkup?(page, start, end, tool == .underline)
            }
            else {
                onStraightStroke?(page, start, end, tool == .underline)
            }

        case let .shape(page, kind, start, end, preview):
            if let preview {
                page.removeAnnotation(preview)
                annotationsChanged(on: page)
            }
            onShape?(page, kind, start, end)

        case nil:
            super.mouseUp(with: event)
        }
    }

    /// 선택된 본문을 클립보드에 복사한다. 선택 도구에서 드래그한 글자는 ⌘C로도 복사된다.
    func copySelectedText() -> Bool {
        guard let text = currentSelection?.string, !text.isEmpty else { return false }
        guard document?.allowsCopying != false else {
            onCopyRestricted?()
            return true
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        return true
    }

    override func copy(_ sender: Any?) {
        if copySelectedText() { return }
        super.copy(sender)
    }

    /// 우클릭 메뉴 맨 위의 시스템 글자 색 선택(빈 제목의 색 버튼)은 빼 둔다.
    override func menu(for event: NSEvent) -> NSMenu? {
        guard let menu = super.menu(for: event) else { return nil }
        var removedColor = false
        while let first = menu.items.first {
            let viewName = first.view.map { String(describing: type(of: $0)) } ?? ""
            let isSystemColor = (first.title.isEmpty && first.view != nil)
                || viewName.localizedCaseInsensitiveContains("Color")
                || viewName.localizedCaseInsensitiveContains("Format")
            if isSystemColor {
                menu.removeItem(at: 0)
                removedColor = true
                continue
            }
            if removedColor, first.isSeparatorItem {
                menu.removeItem(at: 0)
                continue
            }
            break
        }
        addSelectionItems(to: menu)
        return menu
    }

    /// 선택한 글자가 있으면 메뉴 맨 위에 형광펜/밑줄 칠하기와 찾기를 넣는다.
    private func addSelectionItems(to menu: NSMenu) {
        var items: [NSMenuItem] = []
        if allowsAnnotationEditing, currentSelection?.string?.isEmpty == false {
            items.append(NSMenuItem(title: "형광펜 칠하기", action: #selector(highlightSelection(_:)), keyEquivalent: ""))
            items.append(NSMenuItem(title: "밑줄 칠하기", action: #selector(underlineSelection(_:)), keyEquivalent: ""))
        }
        if let query = selectedQuery {
            let shown = query.count > 20 ? query.prefix(20) + "…" : query
            items.append(NSMenuItem(title: "문서에서 “\(shown)” 찾기", action: #selector(findSelection(_:)), keyEquivalent: ""))
        }
        guard !items.isEmpty else { return }
        items.forEach { $0.target = self }
        if !menu.items.isEmpty { menu.insertItem(.separator(), at: 0) }
        for item in items.reversed() { menu.insertItem(item, at: 0) }
    }

    /// 선택한 글자로 만든 한 줄 검색어. 찾기는 페이지마다 하므로 여러 페이지에 걸친 선택은 nil.
    /// 검색 칸에 들어간 글자는 복사할 수 있으므로 복사가 제한된 문서에서도 nil.
    private var selectedQuery: String? {
        guard document?.allowsCopying != false, let selection = currentSelection, selection.pages.count == 1 else { return nil }
        let query = (selection.string ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return query.isEmpty ? nil : query
    }

    @objc private func findSelection(_ sender: Any?) {
        guard let query = selectedQuery, let selection = currentSelection else { return }
        onFindSelection?(query, selection)
    }

    @objc private func highlightSelection(_ sender: Any?) { markSelection(underline: false) }

    @objc private func underlineSelection(_ sender: Any?) { markSelection(underline: true) }

    private func markSelection(underline: Bool) {
        guard let selection = currentSelection else { return }
        onMarkSelection?(selection, underline)
    }

    // MARK: - 키보드 / 커서

    override func keyDown(with event: NSEvent) {
        // Delete(51) / Forward Delete(117)
        if event.keyCode == 51 || event.keyCode == 117 {
            if let annotation = selectedAnnotation, let page = selectedPage {
                onDeleteAnnotation?(annotation, page)
            } else {
                onDeletePage?()
            }
            return
        }
        // Esc: 선택을 풀고, 선·도형·형광펜 같은 도구도 끈다.
        if event.keyCode == 53 {
            cancelActiveTool()
            return
        }
        if event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
            // 왼쪽(123)·오른쪽(124) 방향키: 옆으로 스크롤할 것이 없으면 페이지를 넘긴다.
            if event.keyCode == 123 || event.keyCode == 124, !canScrollHorizontally {
                onTurnPage?(event.keyCode == 123 ? -1 : 1)
                return
            }
            if let direction = Self.pageKeyDirection(event), turnsPageWithPageKeys?() == true {
                onTurnPage?(direction)
                return
            }
        }
        super.keyDown(with: event)
    }

    private var canScrollHorizontally: Bool {
        guard let content = documentView, let clip = content.enclosingScrollView?.contentView else { return false }
        return content.frame.width > clip.bounds.width + 1
    }

    /// PageUp(116)은 -1, PageDown(121)은 1. 다른 글쇠는 nil.
    private static func pageKeyDirection(_ event: NSEvent) -> Int? {
        switch event.keyCode {
        case 116: return -1
        case 121: return 1
        default: return nil
        }
    }

    /// 단추나 썸네일 목록에 초점이 있을 때 누른 PageUp·PageDown을 본문이 대신 처리해야 하는가.
    private func takesPageKey(_ event: NSEvent) -> Bool {
        guard Self.pageKeyDirection(event) != nil, let window, event.window === window, window.isKeyWindow,
              event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
              NSApp.modalWindow == nil, window.attachedSheet == nil else { return false }
        guard let responder = window.firstResponder, responder !== self else { return false }
        if responder is NSText || responder is NSTextField { return false }
        if let table = responder as? NSTableView { return usesPageKeys?(table) != true }
        // 양식 칸처럼 본문 안에 있는 뷰는 스스로 처리한다.
        return (responder as? NSView)?.isDescendant(of: self) != true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stopKeyMonitor()
        if window != nil {
            startKeyMonitor()
            startStrokeObservation()
        }
    }

    /// 문서의 선·도형을 화면용으로 숨기고, 확대할 때마다 지정 두께로 다시 그린다.
    func prepareScreenStrokes() {
        if let document {
            AnnotationFactory.prepareScreenDrawing(in: document)
        }
        startStrokeObservation()
        refreshStrokeOverlay()
    }

    override func annotationsChanged(on page: PDFPage) {
        AnnotationFactory.hideScreenDrawing(on: page)
        super.annotationsChanged(on: page)
        refreshStrokeOverlay()
    }

    /// 선택과 그리기 도구를 함께 끈다.
    private func cancelActiveTool() {
        if selectedAnnotation != nil { deselectAnnotation() }
        if tool != .select {
            tool = .select
            onCancelTool?()
        }
    }

    private func startKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if let self, self.takesPageKey(event) {
                self.keyDown(with: event)
                return nil
            }
            if let self, event.keyCode == 53, self.tool != .select, self.window?.isKeyWindow == true {
                if NSApp.modalWindow != nil || self.window?.attachedSheet != nil {
                    return event
                }
                if let responder = self.window?.firstResponder,
                   responder is NSTextView || responder is NSTextField {
                    return event
                }
                self.cancelActiveTool()
                return nil
            }
            return event
        }
    }

    private func stopKeyMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        switch tool {
        case .text: addCursorRect(bounds, cursor: .iBeam)
        case .draw, .line, .arrow, .rectangle, .roundedRectangle, .circle, .ellipse, .highlight, .underline, .note, .signature, .image:
            addCursorRect(bounds, cursor: .crosshair)
        case .select: break
        }
    }

    // MARK: - 선택 표시 (오버레이)

    private let overlay = SelectionOverlayView()
    private let strokeOverlay = StrokeRedrawView()
    private var strokeScrollObservation: Task<Void, Never>?
    private var strokeScaleObservation: Task<Void, Never>?

    /// 선택된 주석의 테두리를 뷰 좌표로 변환해 오버레이에 반영한다. (회전/확대/스크롤에 안전)
    func updateOverlay() {
        guard let annotation = selectedAnnotation, let page = selectedPage else {
            overlay.rect = nil
            overlay.corners = []
            overlay.rotatePoint = nil
            return
        }
        if let shape = annotation as? TransformableAnnotation {
            overlay.rect = nil
            overlay.corners = shape.corners().map { convert($0, from: page) }
            let offset = 22 / max(scaleFactor, 0.05)
            overlay.rotatePoint = shape.canRotate
                ? convert(shape.rotateHandle(screenOffset: offset), from: page)
                : nil
            return
        }
        overlay.corners = []
        overlay.rotatePoint = nil
        overlay.rect = convert(annotation.bounds, from: page).insetBy(dx: -3, dy: -3)
    }

    private enum StampHandle {
        case corner
        case rotate
    }

    /// 선택된 이미지·사각형·원·타원·화살표의 모서리 또는 회전 손잡이.
    private func stampHandle(at viewPoint: CGPoint) -> StampHandle? {
        guard let shape = selectedAnnotation as? TransformableAnnotation, let page = selectedPage else { return nil }
        let offset = 22 / max(scaleFactor, 0.05)
        if shape.canRotate {
            let rotate = convert(shape.rotateHandle(screenOffset: offset), from: page)
            if hypot(viewPoint.x - rotate.x, viewPoint.y - rotate.y) <= 12 { return .rotate }
        }
        for corner in shape.corners() {
            let view = convert(corner, from: page)
            if hypot(viewPoint.x - view.x, viewPoint.y - view.y) <= 12 { return .corner }
        }
        return nil
    }

    private func commitStampEdit(_ stamp: PDFAnnotation, on page: PDFPage) {
        guard let editStart else { return }
        let now = AnnotationFactory.snapshot(of: stamp)
        self.editStart = nil
        let changed = now.bounds != editStart.bounds
            || now.rotation != editStart.rotation
            || now.imageSize != editStart.imageSize
            || now.size != editStart.size
            || now.shapeStart != editStart.shapeStart
            || now.shapeEnd != editStart.shapeEnd
        if changed {
            onCommitGeometry?(stamp, page, editStart, now)
        }
    }

    private func startOverlay() {
        startStrokeObservation()
        if overlay.superview == nil {
            overlay.frame = bounds
            overlay.autoresizingMask = [.width, .height]
            addSubview(overlay, positioned: .above, relativeTo: strokeOverlay)
        }
    }

    private func stopOverlay() {
        overlay.rect = nil
    }

    private func startStrokeObservation() {
        if strokeOverlay.superview == nil {
            strokeOverlay.pdfView = self
            strokeOverlay.frame = bounds
            strokeOverlay.autoresizingMask = [.width, .height]
            addSubview(strokeOverlay, positioned: .above, relativeTo: nil)
        }
        if strokeScrollObservation == nil, let clip = documentView?.enclosingScrollView?.contentView {
            strokeScrollObservation = Task { [weak self] in
                for await _ in NotificationCenter.default.notifications(named: NSView.boundsDidChangeNotification, object: clip) {
                    self?.refreshStrokeOverlay()
                    self?.updateOverlay()
                }
            }
        }
        if strokeScaleObservation == nil {
            strokeScaleObservation = Task { [weak self] in
                // object에 self를 넘기면 기다리는 동안 뷰가 해제되지 않으므로 받은 뒤에 걸러 낸다.
                for await note in NotificationCenter.default.notifications(named: .PDFViewScaleChanged) {
                    guard let self else { return }
                    guard note.object as? PDFView === self else { continue }
                    self.refreshStrokeOverlay()
                    self.updateOverlay()
                }
            }
        }
    }

    func refreshStrokeOverlay() {
        strokeOverlay.needsDisplay = true
    }

    override func layout() {
        super.layout()
        guard !layoutRefreshScheduled else { return }
        layoutRefreshScheduled = true
        // 배치 중 PDF 배율이나 하위 뷰를 바꾸면 창 배치가 다시 시작될 수 있다.
        Task { @MainActor [weak self] in
            await Task.yield()
            guard let self else { return }
            self.layoutRefreshScheduled = false
            self.startStrokeObservation()
            self.updateOverlay()
            self.refreshStrokeOverlay()
            self.onBoundsLayout?()
        }
    }

    deinit {
        strokeScrollObservation?.cancel()
        strokeScaleObservation?.cancel()
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
    }

    // MARK: - 보조

    /// 영역이 페이지 밖으로 나가지 않게 보정한다.
    private func clamped(_ rect: CGRect, to limit: CGRect) -> CGRect {
        var result = rect
        result.origin.x = min(max(rect.minX, limit.minX), max(limit.maxX - rect.width, limit.minX))
        result.origin.y = min(max(rect.minY, limit.minY), max(limit.maxY - rect.height, limit.minY))
        return result
    }

    /// 형광펜/밑줄 미리보기. 글자 위에서 시작했으면 글자에, 아니면 두 점을 잇는 직선으로 그린다.
    private func markupPreview(on page: PDFPage, onText: Bool, from start: CGPoint, to end: CGPoint) -> PDFAnnotation? {
        let underline = tool == .underline
        let annotation = onText
            ? AnnotationFactory.makeTextMarkup(on: page, from: start, to: end, underline: underline, color: markupColor)
            : AnnotationFactory.makeStraightStroke(from: start, to: end, underline: underline, color: markupColor)
        if let annotation { page.addAnnotation(annotation) }
        return annotation
    }

    /// 직선, 화살표, 사각형, 원, 타원 미리보기. 너무 짧으면 그리지 않는다.
    private func shapePreview(on page: PDFPage, kind: DrawnShape, from start: CGPoint, to end: CGPoint) -> PDFAnnotation? {
        let annotation = AnnotationFactory.makeShape(
            kind, from: start, to: end, color: inkColor, width: inkWidth, fill: shapeFillColor)
        if let annotation { page.addAnnotation(annotation) }
        return annotation
    }

    private var drawnShape: DrawnShape? {
        switch tool {
        case .line: return .line
        case .arrow: return .arrow
        case .rectangle: return .rectangle
        case .roundedRectangle: return .roundedRectangle
        case .circle: return .circle
        case .ellipse: return .ellipse
        case .select, .text, .draw, .highlight, .underline, .note, .signature, .image: return nil
        }
    }

    private func pagePoint(for viewPoint: CGPoint) -> (PDFPage, CGPoint)? {
        guard let page = page(for: viewPoint, nearest: false) else { return nil }
        return (page, convert(viewPoint, to: page))
    }

    private func editableAnnotation(on page: PDFPage, at point: CGPoint) -> PDFAnnotation? {
        guard allowsAnnotationEditing else { return nil }
        return page.annotations.reversed().first {
            AnnotationFactory.isEditable($0) && AnnotationFactory.isHit($0, at: point)
        }
    }
}

/// 확대해도 지정한 선 두께를 유지하도록, 숨긴 선·도형을 뷰 좌표로 다시 그린다.
private final class StrokeRedrawView: NSView {
    weak var pdfView: AnnotatingPDFView?

    override var isFlipped: Bool { superview?.isFlipped ?? false }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        if let pdfView, let document = pdfView.document {
            let pages = pdfView.visiblePages.isEmpty
                ? (0..<document.pageCount).compactMap { document.page(at: $0) }
                : pdfView.visiblePages
            for page in pages {
                for annotation in page.annotations where AnnotationFactory.isScreenRedrawn(annotation) {
                    if let shape = annotation as? ShapeAnnotation {
                        shape.drawOnScreen(in: pdfView, page: page)
                    }
                    else if AnnotationFactory.isInk(annotation) {
                        drawInk(annotation, on: page, in: pdfView)
                    }
                }
            }
            NSColor.systemYellow.withAlphaComponent(0.4).setFill()
            draw(pdfView.recognizedMatches, on: pages, in: pdfView)
            NSColor.systemOrange.withAlphaComponent(0.5).setFill()
            draw(pdfView.currentRecognizedMatch, on: pages, in: pdfView)
        }
    }

    private func draw(_ matches: [(page: PDFPage, area: CGRect)], on pages: [PDFPage], in pdfView: PDFView) {
        for match in matches where pages.contains(where: { $0 === match.page }) {
            NSBezierPath(rect: pdfView.convert(match.area, from: match.page)).fill()
        }
    }

    private func drawInk(_ annotation: PDFAnnotation, on page: PDFPage, in pdfView: PDFView) {
        let width = AnnotationFactory.screenStrokeWidth(
            of: annotation, scale: max(pdfView.scaleFactor, 0.05))
        AnnotationFactory.highlightDrawColor(of: annotation).setStroke()
        for path in AnnotationFactory.pageInkPaths(of: annotation) {
            let viewPath = AnnotationFactory.viewPath(path, from: page, in: pdfView)
            guard let strokePath = AnnotationFactory.copiedPath(viewPath) else { continue }
            strokePath.lineWidth = width
            strokePath.lineCapStyle = .round
            strokePath.lineJoinStyle = .round
            strokePath.stroke()
        }
    }
}

/// 선택된 주석 둘레에 점선 테두리를 그리는 투명 오버레이. 마우스 이벤트는 통과시킨다.
private final class SelectionOverlayView: NSView {
    var rect: NSRect? {
        didSet { needsDisplay = true }
    }
    var corners: [CGPoint] = [] {
        didSet { needsDisplay = true }
    }
    var rotatePoint: CGPoint? {
        didSet { needsDisplay = true }
    }

    // PDFView와 같은 좌표 방향을 쓰도록 맞춘다.
    override var isFlipped: Bool { superview?.isFlipped ?? false }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        if corners.count == 4 {
            let path = NSBezierPath()
            path.move(to: corners[0])
            for point in corners.dropFirst() {
                path.line(to: point)
            }
            path.close()
            path.lineWidth = 1.5
            path.setLineDash([5, 3], count: 2, phase: 0)
            NSColor.controlAccentColor.setStroke()
            path.stroke()

            if let rotatePoint {
                let top = CGPoint(x: (corners[2].x + corners[3].x) / 2, y: (corners[2].y + corners[3].y) / 2)
                let stem = NSBezierPath()
                stem.move(to: top)
                stem.line(to: rotatePoint)
                stem.lineWidth = 1
                NSColor.controlAccentColor.setStroke()
                stem.stroke()
                drawHandle(at: rotatePoint)
            }
            for point in corners {
                drawHandle(at: point)
            }
            return
        }
        guard let rect else { return }
        let path = NSBezierPath(roundedRect: rect, xRadius: 2, yRadius: 2)
        path.lineWidth = 1.5
        path.setLineDash([5, 3], count: 2, phase: 0)
        NSColor.controlAccentColor.setStroke()
        path.stroke()
    }

    private func drawHandle(at point: CGPoint) {
        let handle = NSBezierPath(ovalIn: CGRect(x: point.x - 4.5, y: point.y - 4.5, width: 9, height: 9))
        NSColor.white.setFill()
        handle.fill()
        NSColor.controlAccentColor.setStroke()
        handle.lineWidth = 1.5
        handle.stroke()
    }
}
