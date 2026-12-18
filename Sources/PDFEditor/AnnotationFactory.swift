import AppKit
import PDFKit

/// 주석의 위치/내용/스타일 스냅샷 (이동·수정·스타일 변경의 되돌리기에 사용)
struct AnnotationSnapshot {
    var bounds: CGRect
    var contents: String?
    /// 텍스트는 글자색, 손글씨는 선 색
    var color: NSColor?
    /// 사각형·화살표 안쪽 색. nil이면 채우지 않는다.
    var fill: NSColor?
    /// 텍스트는 글자 크기(pt), 손글씨는 선 굵기(pt)
    var size: CGFloat?
    /// 이미지 주석의 회전(라디안)과 회전 전 크기
    var rotation: CGFloat?
    var imageSize: CGSize?
}

/// 드래그 시작점과 끝점으로 그리는 도형.
enum DrawnShape {
    case line
    case arrow
    case rectangle
    case circle
    case ellipse
}

/// 색/크기 설정 대상
enum StyleTarget {
    case text
    case ink
    case markup
}

/// 텍스트(FreeText)·손글씨(Ink) 주석을 만든다.
enum AnnotationFactory {
    static let defaultTextColor = NSColor.black
    static let defaultTextSize: CGFloat = 16
    static let defaultInkColor = NSColor(calibratedRed: 0.10, green: 0.25, blue: 0.85, alpha: 1)
    static let defaultInkWidth: CGFloat = 2.5
    /// 색상 목록의 "빨강"과 같은 색
    static let defaultMarkupColor = NSColor(calibratedRed: 0.90, green: 0.15, blue: 0.15, alpha: 1)

    /// 선택 가능한 색상 (이름, 색). 한 줄에 `paletteColumns`개씩 놓는다.
    static let paletteColumns = 8
    static let palette: [(name: String, color: NSColor)] = [
        ("검정", NSColor(calibratedWhite: 0, alpha: 1)),
        ("회색", NSColor(calibratedWhite: 0.5, alpha: 1)),
        ("빨강", NSColor(calibratedRed: 0.90, green: 0.15, blue: 0.15, alpha: 1)),
        ("주황", NSColor(calibratedRed: 0.97, green: 0.55, blue: 0.10, alpha: 1)),
        ("초록", NSColor(calibratedRed: 0.15, green: 0.65, blue: 0.25, alpha: 1)),
        ("파랑", NSColor(calibratedRed: 0.10, green: 0.25, blue: 0.85, alpha: 1)),
        ("보라", NSColor(calibratedRed: 0.55, green: 0.25, blue: 0.80, alpha: 1)),
        ("분홍", NSColor(calibratedRed: 0.95, green: 0.35, blue: 0.65, alpha: 1)),
        ("흰색", NSColor(calibratedWhite: 1, alpha: 1)),
        ("노랑", NSColor(calibratedRed: 0.98, green: 0.82, blue: 0.12, alpha: 1)),
        ("하늘", NSColor(calibratedRed: 0.20, green: 0.62, blue: 0.92, alpha: 1)),
        ("갈색", NSColor(calibratedRed: 0.55, green: 0.35, blue: 0.18, alpha: 1)),
        ("남색", NSColor(calibratedRed: 0.12, green: 0.22, blue: 0.48, alpha: 1)),
        ("연두", NSColor(calibratedRed: 0.55, green: 0.78, blue: 0.18, alpha: 1)),
        ("청록", NSColor(calibratedRed: 0.10, green: 0.62, blue: 0.58, alpha: 1)),
        ("자주", NSColor(calibratedRed: 0.62, green: 0.16, blue: 0.38, alpha: 1)),
    ]

    /// 색 견본을 여러 줄로 놓을 때 필요한 줄 수.
    static var paletteRows: Int {
        (palette.count + paletteColumns - 1) / paletteColumns
    }

    static let textSizes: [CGFloat] = [10, 12, 14, 16, 20, 24, 32, 48]
    static let inkWidths: [CGFloat] = [1, 2.5, 4, 6, 9, 14]

    /// 글자 크기를 PDF 안에 따로 기록하는 키.
    /// PDFKit은 저장된 파일을 다시 열면 FreeText 글꼴 크기를 12pt로 잘못 보고하므로 직접 기억해 둔다.
    private static let fontSizeKey = PDFAnnotationKey(rawValue: "/PDFEditorFontSize")

    private static func storedFontSize(of annotation: PDFAnnotation) -> CGFloat? {
        (annotation.value(forAnnotationKey: fontSizeKey) as? NSNumber).map { CGFloat($0.doubleValue) }
    }

    private static func store(fontSize: CGFloat, in annotation: PDFAnnotation) {
        annotation.setValue(NSNumber(value: Double(fontSize)), forAnnotationKey: fontSizeKey)
    }

    /// 손글씨 주석 영역의 여백 (굵은 선도 잘리지 않게 넉넉히)
    private static let inkPadding: CGFloat = 14

    // MARK: - 텍스트

    /// 텍스트가 들어갈 영역. `topLeft`는 페이지 좌표(좌하단 원점) 기준 왼쪽 위 모서리.
    static func textBounds(for text: String, topLeft: CGPoint, fontSize: CGFloat) -> CGRect {
        let attributed = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: fontSize)])
        let size = attributed.boundingRect(
            with: CGSize(width: 480, height: CGFloat.greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        ).size
        let width = ceil(size.width) + 12
        let height = ceil(size.height) + 8
        return CGRect(x: topLeft.x, y: topLeft.y - height, width: width, height: height)
    }

    static func makeText(
        _ text: String, topLeft: CGPoint, in page: PDFPage,
        color: NSColor, fontSize: CGFloat
    ) -> PDFAnnotation {
        var bounds = textBounds(for: text, topLeft: topLeft, fontSize: fontSize)
        // 페이지 밖으로 나가지 않게 보정
        let pageBounds = page.bounds(for: .mediaBox)
        bounds.origin.x = min(max(bounds.origin.x, pageBounds.minX), max(pageBounds.maxX - bounds.width, pageBounds.minX))
        bounds.origin.y = min(max(bounds.origin.y, pageBounds.minY), max(pageBounds.maxY - bounds.height, pageBounds.minY))

        let annotation = PDFAnnotation(bounds: bounds, forType: .freeText, withProperties: nil)
        annotation.font = NSFont.systemFont(ofSize: fontSize)
        store(fontSize: fontSize, in: annotation)
        annotation.fontColor = color
        annotation.color = .clear
        annotation.alignment = .left
        annotation.contents = text
        let border = PDFBorder()
        border.lineWidth = 0
        annotation.border = border
        return annotation
    }

    // MARK: - 손글씨

    /// 페이지 좌표의 점들을 이어 붙인 선 주석. 점은 2개 이상이어야 한다.
    static func makeInk(points: [CGPoint], color: NSColor, width: CGFloat) -> PDFAnnotation {
        let path = NSBezierPath()
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        path.move(to: points[0])
        for point in points.dropFirst() {
            path.line(to: point)
        }
        return makeInk(paths: [path], color: color, width: width)
    }

    /// 여러 선을 한 손글씨 주석으로 만든다. 경로는 페이지 좌표다.
    static func makeInk(paths: [NSBezierPath], color: NSColor, width: CGFloat) -> PDFAnnotation {
        var bounds = CGRect.null
        for path in paths {
            bounds = bounds.union(path.bounds)
        }
        bounds = bounds.insetBy(dx: -inkPadding, dy: -inkPadding)

        let annotation = PDFAnnotation(bounds: bounds, forType: .ink, withProperties: nil)
        annotation.color = color
        let border = PDFBorder()
        border.lineWidth = width
        annotation.border = border
        // Ink 경로는 주석 영역 원점 기준 상대 좌표로 넣어야 한다.
        for path in paths {
            let relative = NSBezierPath()
            relative.lineCapStyle = path.lineCapStyle
            relative.lineJoinStyle = path.lineJoinStyle
            relative.append(path)
            relative.transform(using: AffineTransform(translationByX: -bounds.minX, byY: -bounds.minY))
            annotation.add(relative)
        }
        return annotation
    }

    /// 시작점과 끝점으로 직선, 화살표, 사각형을 만든다. 너무 짧으면 nil.
    /// `fill`은 사각형 안과 화살촉 안쪽이다. nil이면 테두리만 그린다.
    static func makeShape(
        _ shape: DrawnShape, from start: CGPoint, to end: CGPoint,
        color: NSColor, width: CGFloat, fill: NSColor?
    ) -> PDFAnnotation? {
        switch shape {
        case .line:
            if hypot(end.x - start.x, end.y - start.y) < 4 { return nil }
            return makeInk(paths: [linePath(from: start, to: end)], color: color, width: width)
        case .arrow:
            return makeArrow(from: start, to: end, color: color, width: width, fill: fill)
        case .rectangle:
            return makeRectangle(from: start, to: end, color: color, width: width, fill: fill)
        case .circle:
            return makeOval(from: start, to: end, color: color, width: width, fill: fill, square: true)
        case .ellipse:
            return makeOval(from: start, to: end, color: color, width: width, fill: fill, square: false)
        }
    }

    private static func makeRectangle(
        from start: CGPoint, to end: CGPoint, color: NSColor, width: CGFloat, fill: NSColor?
    ) -> PDFAnnotation? {
        let rect = CGRect(
            x: min(start.x, end.x), y: min(start.y, end.y),
            width: abs(end.x - start.x), height: abs(end.y - start.y))
        if rect.width < 2 && rect.height < 2 { return nil }
        let annotation = PDFAnnotation(bounds: rect, forType: .square, withProperties: nil)
        annotation.color = color
        annotation.interiorColor = fill
        let border = PDFBorder()
        border.lineWidth = width
        annotation.border = border
        return annotation
    }

    /// 두 점을 대각선으로 하는 타원. `square`이면 긴 쪽에 맞춰 원으로 만든다.
    private static func makeOval(
        from start: CGPoint, to end: CGPoint, color: NSColor, width: CGFloat, fill: NSColor?, square: Bool
    ) -> PDFAnnotation? {
        var corner = end
        if square {
            let dx = end.x - start.x
            let dy = end.y - start.y
            let side = max(abs(dx), abs(dy))
            corner = CGPoint(
                x: start.x + (dx < 0 ? -side : side),
                y: start.y + (dy < 0 ? -side : side))
        }
        let rect = CGRect(
            x: min(start.x, corner.x), y: min(start.y, corner.y),
            width: abs(corner.x - start.x), height: abs(corner.y - start.y))
        if rect.width < 2 && rect.height < 2 { return nil }
        let annotation = PDFAnnotation(bounds: rect, forType: .circle, withProperties: nil)
        annotation.color = color
        annotation.interiorColor = fill
        let border = PDFBorder()
        border.lineWidth = width
        annotation.border = border
        return annotation
    }

    private static func makeArrow(
        from start: CGPoint, to end: CGPoint, color: NSColor, width: CGFloat, fill: NSColor?
    ) -> PDFAnnotation? {
        if arrowGeometry(from: start, to: end, width: width) == nil { return nil }
        // 굵은 촉도 잘리지 않게 끝점 주변을 넉넉히 감싼다.
        let pad = max(width * 6, 36)
        var bounds = CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x - start.x), height: abs(end.y - start.y))
        bounds = bounds.insetBy(dx: -pad, dy: -pad)
        let annotation = ShapeAnnotation(
            bounds: bounds,
            localStart: CGPoint(x: start.x - bounds.minX, y: start.y - bounds.minY),
            localEnd: CGPoint(x: end.x - bounds.minX, y: end.y - bounds.minY))
        annotation.color = color
        annotation.interiorColor = fill
        let border = PDFBorder()
        border.lineWidth = width
        annotation.border = border
        return annotation
    }

    private static func linePath(from start: CGPoint, to end: CGPoint) -> NSBezierPath {
        let path = NSBezierPath()
        path.lineCapStyle = .round
        path.move(to: start)
        path.line(to: end)
        return path
    }

    /// 끝점에 세모 촉이 달린 화살표. 자루는 촉의 밑변에서 끝난다.
    fileprivate static func arrowGeometry(from start: CGPoint, to end: CGPoint, width: CGFloat) -> ArrowGeometry? {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = hypot(dx, dy)
        if length < 4 { return nil }
        let ux = dx / length
        let uy = dy / length
        let head = min(max(width * 4.5, 14), length * 0.5)
        let wing = head * 0.5
        let base = CGPoint(x: end.x - ux * head, y: end.y - uy * head)
        return ArrowGeometry(
            start: start,
            base: base,
            tip: end,
            left: CGPoint(x: base.x - uy * wing, y: base.y + ux * wing),
            right: CGPoint(x: base.x + uy * wing, y: base.y - ux * wing))
    }

    // MARK: - 형광펜 / 밑줄

    /// 형광펜 두께. 양 끝이 둥근 막대처럼 보이게 굵게 둔다.
    static let highlightWidth: CGFloat = 20
    /// 밑줄 두께.
    static let underlineWidth: CGFloat = 2

    /// 드래그 시작점과 끝점을 잇는 직선. 손글씨처럼 긋고, 결과는 두 점만 남긴다.
    static func makeStraightStroke(from start: CGPoint, to end: CGPoint, underline: Bool, color: NSColor) -> PDFAnnotation? {
        if hypot(end.x - start.x, end.y - start.y) < 4 { return nil }
        let painted = underline ? color.withAlphaComponent(1) : color.withAlphaComponent(0.55)
        let width = underline ? underlineWidth : highlightWidth
        return makeInk(points: [start, end], color: painted, width: width)
    }

    // MARK: - 메모

    /// 클릭한 지점에 메모 아이콘을 둔다. `topLeft`는 페이지 좌표의 왼쪽 위.
    static func makeNote(_ text: String, topLeft: CGPoint, in page: PDFPage, color: NSColor) -> PDFAnnotation {
        let side: CGFloat = 28
        var bounds = CGRect(x: topLeft.x, y: topLeft.y - side, width: side, height: side)
        bounds = clamped(bounds, to: page.bounds(for: .mediaBox))
        let annotation = PDFAnnotation(bounds: bounds, forType: .text, withProperties: nil)
        annotation.contents = text
        annotation.color = color
        annotation.iconType = .comment
        return annotation
    }

    // MARK: - 이미지 / 서명

    /// 클릭한 지점에 이미지를 올린다. 가로는 `maxWidth`를 넘지 않고, 세로는 이미지 비율을 따른다.
    static func makeStamp(image: NSImage, topLeft: CGPoint, in page: PDFPage, maxWidth: CGFloat) -> PDFAnnotation {
        let aspect = image.size.height / max(image.size.width, 1)
        let pageBounds = page.bounds(for: .mediaBox)
        let width = min(max(maxWidth, 40), max(pageBounds.width - 8, 40))
        let height = max((width * aspect).rounded(), 12)
        var bounds = CGRect(x: topLeft.x, y: topLeft.y - height, width: width, height: height)
        bounds = clamped(bounds, to: pageBounds)
        let annotation = ImageStampAnnotation(image: image, bounds: bounds)
        return annotation
    }

    // MARK: - 판별

    static func isFreeText(_ annotation: PDFAnnotation) -> Bool {
        annotation.type?.contains("FreeText") == true
    }

    static func isInk(_ annotation: PDFAnnotation) -> Bool {
        annotation.type?.contains("Ink") == true
    }

    static func isHighlight(_ annotation: PDFAnnotation) -> Bool {
        annotation.type?.contains("Highlight") == true
    }

    static func isUnderline(_ annotation: PDFAnnotation) -> Bool {
        annotation.type?.contains("Underline") == true
    }

    static func isMarkup(_ annotation: PDFAnnotation) -> Bool {
        isHighlight(annotation) || isUnderline(annotation)
    }

    static func isNote(_ annotation: PDFAnnotation) -> Bool {
        annotation.type == "Text" && !isFreeText(annotation)
    }

    static func isStamp(_ annotation: PDFAnnotation) -> Bool {
        annotation is ImageStampAnnotation || annotation.type?.contains("Stamp") == true
    }

    static func isSquare(_ annotation: PDFAnnotation) -> Bool {
        annotation.type?.contains("Square") == true
    }

    static func isCircle(_ annotation: PDFAnnotation) -> Bool {
        annotation.type?.contains("Circle") == true
    }

    static func isArrowShape(_ annotation: PDFAnnotation) -> Bool {
        annotation is ShapeAnnotation
    }

    /// 안쪽 색을 가질 수 있는 도형.
    static func canFill(_ annotation: PDFAnnotation) -> Bool {
        isSquare(annotation) || isCircle(annotation) || isArrowShape(annotation)
    }

    static func isEditable(_ annotation: PDFAnnotation) -> Bool {
        isFreeText(annotation) || isInk(annotation) || isMarkup(annotation)
            || isNote(annotation) || isStamp(annotation) || canFill(annotation)
    }

    /// 형광펜/밑줄은 글자 위치에 붙어 있으므로 드래그로 옮기지 않는다.
    static func canMove(_ annotation: PDFAnnotation) -> Bool {
        isEditable(annotation) && !isMarkup(annotation)
    }

    static func styleTarget(of annotation: PDFAnnotation) -> StyleTarget? {
        if isFreeText(annotation) { return .text }
        if isInk(annotation) { return .ink }
        if isMarkup(annotation) || isNote(annotation) { return .markup }
        return nil
    }

    /// 영역이 페이지 밖으로 나가지 않게 보정한다.
    private static func clamped(_ rect: CGRect, to limit: CGRect) -> CGRect {
        var result = rect
        result.origin.x = min(max(rect.minX, limit.minX), max(limit.maxX - rect.width, limit.minX))
        result.origin.y = min(max(rect.minY, limit.minY), max(limit.maxY - rect.height, limit.minY))
        return result
    }

    // MARK: - 스냅샷

    static func snapshot(of annotation: PDFAnnotation) -> AnnotationSnapshot {
        if isFreeText(annotation) {
            return AnnotationSnapshot(
                bounds: annotation.bounds,
                contents: annotation.contents,
                color: annotation.fontColor ?? defaultTextColor,
                size: storedFontSize(of: annotation) ?? annotation.font?.pointSize ?? defaultTextSize)
        }
        if isNote(annotation) || isMarkup(annotation) {
            return AnnotationSnapshot(
                bounds: annotation.bounds,
                contents: annotation.contents,
                color: annotation.color,
                size: nil)
        }
        if let stamp = annotation as? ImageStampAnnotation {
            return AnnotationSnapshot(
                bounds: stamp.bounds, contents: nil, color: nil, size: nil,
                rotation: stamp.rotation, imageSize: stamp.contentSize)
        }
        if isStamp(annotation) {
            return AnnotationSnapshot(bounds: annotation.bounds, contents: nil, color: nil, size: nil)
        }
        if canFill(annotation) {
            return AnnotationSnapshot(
                bounds: annotation.bounds,
                contents: nil,
                color: annotation.color,
                fill: annotation.interiorColor,
                size: annotation.border?.lineWidth ?? 1)
        }
        return AnnotationSnapshot(
            bounds: annotation.bounds,
            contents: annotation.contents,
            color: annotation.color,
            size: annotation.border?.lineWidth ?? 1)
    }

    /// 스냅샷 내용을 주석에 반영한다. 바뀐 항목만 건드려서 원래 글꼴 등을 보존한다.
    static func apply(_ snapshot: AnnotationSnapshot, to annotation: PDFAnnotation) {
        annotation.bounds = snapshot.bounds

        if isFreeText(annotation) {
            if let contents = snapshot.contents, contents != annotation.contents {
                annotation.contents = contents
            }
            if let color = snapshot.color, !isSame(color, annotation.fontColor) {
                annotation.fontColor = color
            }
            if let size = snapshot.size, storedFontSize(of: annotation) != size {
                annotation.font = NSFont.systemFont(ofSize: size)
                store(fontSize: size, in: annotation)
            }
            return
        }
        if isNote(annotation) {
            if let contents = snapshot.contents {
                annotation.contents = contents
            }
            if let color = snapshot.color, !isSame(color, annotation.color) {
                annotation.color = color
            }
            return
        }
        if isMarkup(annotation) {
            if let color = snapshot.color, !isSame(color, annotation.color) {
                annotation.color = color
            }
            return
        }
        if let stamp = annotation as? ImageStampAnnotation {
            if let rotation = snapshot.rotation { stamp.rotation = rotation }
            if let imageSize = snapshot.imageSize, imageSize.width > 1, imageSize.height > 1 {
                stamp.contentSize = imageSize
            }
            return
        }
        if isStamp(annotation) { return }
        if canFill(annotation) {
            if let color = snapshot.color, !isSame(color, annotation.color) {
                annotation.color = color
            }
            annotation.interiorColor = snapshot.fill
            if let size = snapshot.size, annotation.border?.lineWidth != size {
                let border = PDFBorder()
                border.lineWidth = size
                annotation.border = border
            }
            return
        }
        if let color = snapshot.color, !isSame(color, annotation.color) {
            annotation.color = color
        }
        if let size = snapshot.size, annotation.border?.lineWidth != size {
            let border = PDFBorder()
            border.lineWidth = size
            annotation.border = border
        }
    }

    /// 두 색이 같은지 (색 공간이 달라도 RGB 값으로 비교)
    static func isSame(_ lhs: NSColor?, _ rhs: NSColor?) -> Bool {
        guard let a = lhs?.usingColorSpace(.sRGB), let b = rhs?.usingColorSpace(.sRGB) else {
            return lhs == nil && rhs == nil
        }
        let tolerance: CGFloat = 0.01
        return abs(a.redComponent - b.redComponent) < tolerance
            && abs(a.greenComponent - b.greenComponent) < tolerance
            && abs(a.blueComponent - b.blueComponent) < tolerance
            && abs(a.alphaComponent - b.alphaComponent) < tolerance
    }
}

/// 화살표 자루와 세모 촉.
fileprivate struct ArrowGeometry {
    var start: CGPoint
    var base: CGPoint
    var tip: CGPoint
    var left: CGPoint
    var right: CGPoint
}

/// 안쪽을 칠할 수 있는 화살표. 시작·끝은 주석 영역 원점 기준이라 영역을 옮기면 같이 움직인다.
final class ShapeAnnotation: PDFAnnotation {
    var localStart: CGPoint
    var localEnd: CGPoint

    init(bounds: CGRect, localStart: CGPoint, localEnd: CGPoint) {
        self.localStart = localStart
        self.localEnd = localEnd
        super.init(bounds: bounds, forType: .line, withProperties: nil)
    }

    required init?(coder: NSCoder) {
        localStart = .zero
        localEnd = .zero
        super.init(coder: coder)
    }

    override func draw(with box: PDFDisplayBox, in context: CGContext) {
        let start = CGPoint(x: bounds.minX + localStart.x, y: bounds.minY + localStart.y)
        let end = CGPoint(x: bounds.minX + localEnd.x, y: bounds.minY + localEnd.y)
        let width = max(border?.lineWidth ?? 1, 0.5)
        if let geometry = AnnotationFactory.arrowGeometry(from: start, to: end, width: width) {
            context.saveGState()
            context.setLineWidth(width)
            context.setLineCap(.round)
            context.setLineJoin(.miter)
            context.setStrokeColor(color.cgColor)
            context.beginPath()
            context.move(to: geometry.start)
            context.addLine(to: geometry.base)
            context.strokePath()

            context.beginPath()
            context.move(to: geometry.left)
            context.addLine(to: geometry.tip)
            context.addLine(to: geometry.right)
            context.closePath()
            if let fill = interiorColor?.cgColor {
                context.setFillColor(fill)
                context.drawPath(using: .fillStroke)
            }
            else {
                context.strokePath()
            }
            context.restoreGState()
        }
    }
}

/// 페이지 위에 올리는 이미지(서명 포함). 저장할 때 PDFKit이 이 그리기를 모양으로 기록한다.
final class ImageStampAnnotation: PDFAnnotation {
    var image: NSImage?
    /// 회전하지 않은 그림 크기. `bounds`는 회전한 뒤 둘러싸는 사각형이다.
    var contentSize: CGSize
    /// 라디안. PDF 좌표(y가 위)에서 시계 반대 방향이 양수.
    var rotation: CGFloat = 0

    init(image: NSImage, bounds: CGRect) {
        self.image = image
        self.contentSize = bounds.size
        super.init(bounds: bounds, forType: .stamp, withProperties: nil)
    }

    required init?(coder: NSCoder) {
        self.contentSize = .zero
        super.init(coder: coder)
    }

    var center: CGPoint {
        CGPoint(x: bounds.midX, y: bounds.midY)
    }

    /// 회전된 그림의 네 모서리. 순서는 왼쪽 아래, 오른쪽 아래, 오른쪽 위, 왼쪽 위.
    func corners() -> [CGPoint] {
        let half = CGPoint(x: contentSize.width / 2, y: contentSize.height / 2)
        let locals = [
            CGPoint(x: -half.x, y: -half.y),
            CGPoint(x: half.x, y: -half.y),
            CGPoint(x: half.x, y: half.y),
            CGPoint(x: -half.x, y: half.y),
        ]
        return locals.map { center + rotate($0, by: rotation) }
    }

    /// 화면에서 일정한 거리만큼 위쪽 모서리 밖으로 떨어진 회전 손잡이.
    func rotateHandle(screenOffset: CGFloat) -> CGPoint {
        let distance = contentSize.height / 2 + screenOffset
        return center + rotate(CGPoint(x: 0, y: distance), by: rotation)
    }

    /// 중심을 유지한 채 크기와 회전에 맞게 `bounds`를 다시 잡는다.
    func place(around center: CGPoint, on page: PDFPage) {
        let box = Self.axisAlignedSize(contentSize, rotation: rotation)
        var rect = CGRect(x: center.x - box.width / 2, y: center.y - box.height / 2, width: box.width, height: box.height)
        let limit = page.bounds(for: .mediaBox)
        rect.origin.x = min(max(rect.minX, limit.minX), max(limit.maxX - rect.width, limit.minX))
        rect.origin.y = min(max(rect.minY, limit.minY), max(limit.maxY - rect.height, limit.minY))
        bounds = rect
    }

    override func draw(with box: PDFDisplayBox, in context: CGContext) {
        guard let image, let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        let size = contentSize.width > 1 && contentSize.height > 1 ? contentSize : bounds.size
        context.saveGState()
        context.translateBy(x: bounds.midX, y: bounds.midY)
        context.rotate(by: rotation)
        context.draw(cgImage, in: CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height))
        context.restoreGState()
    }

    private static func axisAlignedSize(_ size: CGSize, rotation: CGFloat) -> CGSize {
        let cosine = abs(cos(rotation))
        let sine = abs(sin(rotation))
        return CGSize(
            width: size.width * cosine + size.height * sine,
            height: size.width * sine + size.height * cosine
        )
    }

    private func rotate(_ point: CGPoint, by angle: CGFloat) -> CGPoint {
        CGPoint(
            x: point.x * cos(angle) - point.y * sin(angle),
            y: point.x * sin(angle) + point.y * cos(angle)
        )
    }
}

private func + (lhs: CGPoint, rhs: CGPoint) -> CGPoint {
    CGPoint(x: lhs.x + rhs.x, y: lhs.y + rhs.y)
}
