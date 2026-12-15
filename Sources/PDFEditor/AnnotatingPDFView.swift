import AppKit
import PDFKit

/// 상세 화면에서 사용하는 도구
enum EditTool {
    /// 기본: 텍스트 선택, 주석 선택/이동/삭제
    case select
    /// 클릭한 위치에 텍스트 추가
    case text
    /// 마우스로 손글씨 그리기
    case draw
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

    private(set) var selectedAnnotation: PDFAnnotation?
    private(set) var selectedPage: PDFPage?

    /// 새로 그리는 손글씨의 스타일 (모델이 설정)
    var inkColor = AnnotationFactory.defaultInkColor
    var inkWidth = AnnotationFactory.defaultInkWidth

    var onPlaceText: ((PDFPage, CGPoint) -> Void)?
    var onStroke: ((PDFPage, [CGPoint]) -> Void)?
    var onMoveAnnotation: ((PDFAnnotation, PDFPage, CGRect, CGRect) -> Void)?
    /// 주석이 다른 페이지로 옮겨졌을 때: (주석, 원래 페이지, 원래 영역, 새 페이지, 새 영역)
    var onRelocateAnnotation: ((PDFAnnotation, PDFPage, CGRect, PDFPage, CGRect) -> Void)?
    /// 주석을 더블클릭했을 때 (텍스트: 내용/스타일, 손글씨: 색/굵기 수정)
    var onEditAnnotation: ((PDFAnnotation, PDFPage) -> Void)?
    /// 선택된 주석이 없을 때 Delete 키를 누르면: 현재 선택된 페이지 삭제 요청
    var onDeletePage: (() -> Void)?
    var onDeleteAnnotation: ((PDFAnnotation, PDFPage) -> Void)?
    /// 뷰 크기가 잡힐 때마다. 처음 레이아웃에서 화면 맞춤을 적용하는 데 쓴다.
    var onBoundsLayout: (() -> Void)?

    private enum Drag {
        case stroke(page: PDFPage, points: [CGPoint], preview: PDFAnnotation?)
        /// `originPage`/`original`: 드래그를 시작한 페이지와 영역, `page`: 지금 주석이 올라가 있는 페이지,
        /// `grab`: 주석 왼쪽 아래 모서리에서 마우스를 잡은 지점까지의 거리
        case move(annotation: PDFAnnotation, originPage: PDFPage, original: CGRect, page: PDFPage, grab: CGPoint)
    }
    private var drag: Drag?

    // MARK: - 선택

    func select(_ annotation: PDFAnnotation, on page: PDFPage) {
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
    }

    // MARK: - 마우스

    /// PDFView 내부의 documentView가 마우스 이벤트를 가져가므로,
    /// 우리가 처리해야 하는 클릭(도구 사용, 주석 클릭)만 이 뷰로 돌려받는다.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        guard hit != nil, let event = NSApp.currentEvent, event.type == .leftMouseDown else { return hit }

        switch tool {
        case .text, .draw:
            return self
        case .select:
            let viewPoint = convert(point, from: superview)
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

        case .select:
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

        case nil:
            super.mouseUp(with: event)
        }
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
        // Esc: 선택 해제
        if event.keyCode == 53, selectedAnnotation != nil {
            deselectAnnotation()
            return
        }
        super.keyDown(with: event)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        switch tool {
        case .text: addCursorRect(bounds, cursor: .iBeam)
        case .draw: addCursorRect(bounds, cursor: .crosshair)
        case .select: break
        }
    }

    // MARK: - 선택 표시 (오버레이)

    private let overlay = SelectionOverlayView()
    private var scrollObservation: Task<Void, Never>?
    private var scaleObservation: Task<Void, Never>?

    /// 선택된 주석의 테두리를 뷰 좌표로 변환해 오버레이에 반영한다. (회전/확대/스크롤에 안전)
    func updateOverlay() {
        guard let annotation = selectedAnnotation, let page = selectedPage else {
            overlay.rect = nil
            return
        }
        overlay.rect = convert(annotation.bounds, from: page).insetBy(dx: -3, dy: -3)
    }

    private func startOverlay() {
        if overlay.superview == nil {
            overlay.frame = bounds
            overlay.autoresizingMask = [.width, .height]
            addSubview(overlay, positioned: .above, relativeTo: nil)
        }
        if scrollObservation == nil, let clip = documentView?.enclosingScrollView?.contentView {
            scrollObservation = Task { [weak self] in
                for await _ in NotificationCenter.default.notifications(named: NSView.boundsDidChangeNotification, object: clip) {
                    self?.updateOverlay()
                }
            }
        }
        if scaleObservation == nil {
            scaleObservation = Task { [weak self] in
                guard let self else { return }
                for await _ in NotificationCenter.default.notifications(named: .PDFViewScaleChanged, object: self) {
                    self.updateOverlay()
                }
            }
        }
    }

    private func stopOverlay() {
        scrollObservation?.cancel()
        scrollObservation = nil
        scaleObservation?.cancel()
        scaleObservation = nil
        overlay.rect = nil
    }

    override func layout() {
        super.layout()
        updateOverlay()
        onBoundsLayout?()
    }

    // MARK: - 보조

    /// 영역이 페이지 밖으로 나가지 않게 보정한다.
    private func clamped(_ rect: CGRect, to limit: CGRect) -> CGRect {
        var result = rect
        result.origin.x = min(max(rect.minX, limit.minX), max(limit.maxX - rect.width, limit.minX))
        result.origin.y = min(max(rect.minY, limit.minY), max(limit.maxY - rect.height, limit.minY))
        return result
    }

    private func pagePoint(for viewPoint: CGPoint) -> (PDFPage, CGPoint)? {
        guard let page = page(for: viewPoint, nearest: false) else { return nil }
        return (page, convert(viewPoint, to: page))
    }

    private func editableAnnotation(on page: PDFPage, at point: CGPoint) -> PDFAnnotation? {
        page.annotations.reversed().first {
            AnnotationFactory.isEditable($0) && $0.bounds.insetBy(dx: -4, dy: -4).contains(point)
        }
    }
}

/// 선택된 주석 둘레에 점선 테두리를 그리는 투명 오버레이. 마우스 이벤트는 통과시킨다.
private final class SelectionOverlayView: NSView {
    var rect: NSRect? {
        didSet { needsDisplay = true }
    }

    // PDFView와 같은 좌표 방향을 쓰도록 맞춘다.
    override var isFlipped: Bool { superview?.isFlipped ?? false }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let rect else { return }
        let path = NSBezierPath(roundedRect: rect, xRadius: 2, yRadius: 2)
        path.lineWidth = 1.5
        path.setLineDash([5, 3], count: 2, phase: 0)
        NSColor.controlAccentColor.setStroke()
        path.stroke()
    }
}
