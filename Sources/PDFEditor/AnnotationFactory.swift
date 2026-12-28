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
    /// 이미지·도형의 회전(라디안)과 회전 전 크기
    var rotation: CGFloat?
    var imageSize: CGSize?
    /// 화살표의 시작·끝. 회전 전 중심 기준이다.
    var shapeStart: CGPoint?
    var shapeEnd: CGPoint?
}

/// 모서리로 크기를, 위 손잡이로 회전을 바꿀 수 있는 주석.
protocol TransformableAnnotation: AnyObject {
    var bounds: CGRect { get set }
    var center: CGPoint { get }
    var contentSize: CGSize { get set }
    var rotation: CGFloat { get set }
    func corners() -> [CGPoint]
    func rotateHandle(screenOffset: CGFloat) -> CGPoint
    func place(around center: CGPoint, on page: PDFPage)
    func applyScale(
        _ scale: CGFloat, from startSize: CGSize, startWidth: CGFloat,
        startStart: CGPoint, startEnd: CGPoint)
    /// 원은 돌려도 모양이 같아서 회전 손잡이를 두지 않는다.
    var canRotate: Bool { get }
}

/// 드래그 시작점과 끝점으로 그리는 도형.
enum DrawnShape {
    case line
    case arrow
    case rectangle
    case roundedRectangle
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
    /// 형광펜/밑줄처럼 페이지와 같이 커져야 하는 선을 구분한다.
    private static let strokeRoleKey = PDFAnnotationKey(rawValue: "/PDFEditorStrokeRole")
    private static let shapeKindKey = PDFAnnotationKey(rawValue: "/PDFEditorShapeKind")
    private static let shapeWidthKey = PDFAnnotationKey(rawValue: "/PDFEditorShapeWidth")
    private static let shapeHeightKey = PDFAnnotationKey(rawValue: "/PDFEditorShapeHeight")
    private static let shapeRotationKey = PDFAnnotationKey(rawValue: "/PDFEditorShapeRotation")
    private static let shapeStartXKey = PDFAnnotationKey(rawValue: "/PDFEditorShapeStartX")
    private static let shapeStartYKey = PDFAnnotationKey(rawValue: "/PDFEditorShapeStartY")
    private static let shapeEndXKey = PDFAnnotationKey(rawValue: "/PDFEditorShapeEndX")
    private static let shapeEndYKey = PDFAnnotationKey(rawValue: "/PDFEditorShapeEndY")
    private static let shapeLineWidthKey = PDFAnnotationKey(rawValue: "/PDFEditorShapeLineWidth")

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
            return makeRectangle(from: start, to: end, color: color, width: width, fill: fill, rounded: false)
        case .roundedRectangle:
            return makeRectangle(from: start, to: end, color: color, width: width, fill: fill, rounded: true)
        case .circle:
            return makeOval(from: start, to: end, color: color, width: width, fill: fill, square: true)
        case .ellipse:
            return makeOval(from: start, to: end, color: color, width: width, fill: fill, square: false)
        }
    }

    private static func makeRectangle(
        from start: CGPoint, to end: CGPoint, color: NSColor, width: CGFloat, fill: NSColor?, rounded: Bool
    ) -> PDFAnnotation? {
        let rect = CGRect(
            x: min(start.x, end.x), y: min(start.y, end.y),
            width: abs(end.x - start.x), height: abs(end.y - start.y))
        if rect.width < 2 && rect.height < 2 { return nil }
        let annotation = ShapeAnnotation(
            kind: rounded ? .roundedRectangle : .rectangle, bounds: rect, contentSize: rect.size)
        annotation.color = color
        annotation.interiorColor = fill
        let border = PDFBorder()
        border.lineWidth = width
        annotation.border = border
        annotation.storeMetadata()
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
        let annotation = ShapeAnnotation(
            kind: square ? .circle : .ellipse, bounds: rect, contentSize: rect.size)
        annotation.color = color
        annotation.interiorColor = fill
        let border = PDFBorder()
        border.lineWidth = width
        annotation.border = border
        annotation.storeMetadata()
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
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let annotation = ShapeAnnotation(
            kind: .arrow,
            bounds: bounds,
            contentSize: bounds.size,
            localStart: CGPoint(x: start.x - center.x, y: start.y - center.y),
            localEnd: CGPoint(x: end.x - center.x, y: end.y - center.y))
        annotation.color = color
        annotation.interiorColor = fill
        let border = PDFBorder()
        border.lineWidth = width
        annotation.border = border
        annotation.refitArrow()
        annotation.storeMetadata()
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
    /// 형광펜 색의 진하기.
    private static let highlightStrength: CGFloat = 0.55
    /// 줄의 앞뒤로 이만큼 떨어진 곳까지 글자 위에서 시작한 것으로 본다. 줄 높이만큼 두되 이 범위를 지킨다.
    static let textStartReach: ClosedRange<CGFloat> = 12...30
    /// 밑줄 두께.
    static let underlineWidth: CGFloat = 2

    /// 드래그 시작점과 끝점을 잇는 직선. 손글씨처럼 긋고, 결과는 두 점만 남긴다.
    static func makeStraightStroke(from start: CGPoint, to end: CGPoint, underline: Bool, color: NSColor) -> PDFAnnotation? {
        if hypot(end.x - start.x, end.y - start.y) < 4 { return nil }
        let painted = underline ? color.withAlphaComponent(1) : color.withAlphaComponent(highlightStrength)
        let width = underline ? underlineWidth : highlightWidth
        let annotation = makeInk(points: [start, end], color: painted, width: width)
        markStrokeRole(annotation, underline ? "underline" : "highlight")
        return annotation
    }

    /// 형광펜/밑줄을 글자에 칠하기 시작할 지점. 글자 위면 그대로, 줄의 바로 앞이나 뒤면 줄 끝으로 당긴 지점, 글자가 없으면 nil.
    static func textStart(near point: CGPoint, on page: PDFPage) -> CGPoint? {
        if page.characterIndex(at: point) != NSNotFound || textLine(at: point, on: page) != nil { return point }

        // 돌린 페이지는 글줄이 페이지 좌표의 세로로 놓인다.
        let isVertical = page.rotation % 180 != 0
        // 가까운 줄부터 찾는다. 간격은 좁은 글자를 건너뛰지 않을 만큼 촘촘하게 둔다.
        for distance in stride(from: CGFloat(2), through: textStartReach.upperBound, by: 2) {
            for offset in [distance, -distance] {
                let probe = CGPoint(x: point.x + (isVertical ? 0 : offset), y: point.y + (isVertical ? offset : 0))
                guard let line = textLine(at: probe, on: page) else { continue }
                // 큰 글자일수록 더 떨어진 곳까지 받아들인다.
                let lineHeight = isVertical ? line.width : line.height
                guard distance <= max(lineHeight, textStartReach.lowerBound) else { continue }
                // 옆 단의 글자가 함께 잡히지 않도록 시작점을 이 줄 안으로 옮긴다.
                return CGPoint(
                    x: min(max(point.x, line.minX + 0.1), line.maxX - 0.1),
                    y: min(max(point.y, line.minY + 0.1), line.maxY - 0.1))
            }
        }
        return nil
    }

    /// 이 지점이 들어 있는 글줄의 영역.
    private static func textLine(at point: CGPoint, on page: PDFPage) -> CGRect? {
        // 이 메서드는 조금 떨어진 줄도 돌려주므로 영역 안인지 다시 확인한다.
        guard let line = page.selectionForLine(at: point)?.bounds(for: page), line.contains(point) else { return nil }
        return line
    }

    /// 두 지점 사이의 글자를 줄마다 덮는 표준 형광펜/밑줄 주석. 사이에 글자가 없으면 nil.
    static func makeTextMarkup(on page: PDFPage, from start: CGPoint, to end: CGPoint, underline: Bool, color: NSColor) -> PDFAnnotation? {
        page.selection(from: start, to: end).flatMap { makeTextMarkup(on: page, selection: $0, underline: underline, color: color) }
    }

    /// 선택한 글자 중 이 페이지에 있는 부분을 줄마다 덮는 표준 형광펜/밑줄 주석. 이 페이지에 글자가 없으면 nil.
    static func makeTextMarkup(on page: PDFPage, selection: PDFSelection, underline: Bool, color: NSColor) -> PDFAnnotation? {
        let areas = selection.selectionsByLine()
            .filter { line in line.pages.contains { $0 === page } }
            .map { $0.bounds(for: page) }
        return makeTextMarkup(on: page, areas: areas, underline: underline, color: color)
    }

    /// 줄마다 하나씩인 영역(페이지 좌표)을 덮는 표준 형광펜/밑줄 주석. 칠할 영역이 없으면 nil.
    static func makeTextMarkup(on page: PDFPage, areas: [CGRect], underline: Bool, color: NSColor) -> PDFAnnotation? {
        let lines = areas.filter { !$0.isInfinite && $0.width > 0.5 && $0.height > 0.5 }
        guard !lines.isEmpty else { return nil }

        let bounds = lines.reduce(CGRect.null) { $0.union($1) }
        let annotation = PDFAnnotation(bounds: bounds, forType: underline ? .underline : .highlight, withProperties: nil)
        annotation.color = underline ? color.withAlphaComponent(1) : textHighlightColor(color)
        annotation.quadrilateralPoints = lines.flatMap { line in
            quadPoints(of: line.offsetBy(dx: -bounds.minX, dy: -bounds.minY), rotation: page.rotation)
        }
        return annotation
    }

    /// 화면에 보이는 방향으로 왼쪽 위, 오른쪽 위, 왼쪽 아래, 오른쪽 아래. 돌린 페이지에서도 밑줄이 글자 아래에 온다.
    private static func quadPoints(of rect: CGRect, rotation: Int) -> [NSValue] {
        let topLeft = CGPoint(x: rect.minX, y: rect.maxY), topRight = CGPoint(x: rect.maxX, y: rect.maxY)
        let bottomLeft = CGPoint(x: rect.minX, y: rect.minY), bottomRight = CGPoint(x: rect.maxX, y: rect.minY)
        let points: [CGPoint]
        switch ((rotation % 360) + 360) % 360 {
        case 90: points = [bottomLeft, topLeft, bottomRight, topRight]
        case 180: points = [bottomRight, bottomLeft, topRight, topLeft]
        case 270: points = [topRight, bottomRight, topLeft, bottomLeft]
        default: points = [topLeft, topRight, bottomLeft, bottomRight]
        }
        return points.map { NSValue(point: $0) }
    }

    /// 표준 형광펜은 저장하면 투명도가 사라져 색이 진해진다. 투명하게 하는 대신 흰색을 섞어 저장 전후의 색을 같게 한다.
    static func textHighlightColor(_ color: NSColor) -> NSColor {
        guard let rgb = color.usingColorSpace(.sRGB) else { return color.withAlphaComponent(1) }
        func mixed(_ value: CGFloat) -> CGFloat { value * highlightStrength + 1 - highlightStrength }
        return NSColor(
            srgbRed: mixed(rgb.redComponent), green: mixed(rgb.greenComponent), blue: mixed(rgb.blueComponent), alpha: 1)
    }

    /// `textHighlightColor`로 옅게 하기 전의 색.
    static func baseColor(ofTextHighlight color: NSColor) -> NSColor {
        guard let rgb = color.usingColorSpace(.sRGB) else { return color }
        func restored(_ value: CGFloat) -> CGFloat { max((value - 1 + highlightStrength) / highlightStrength, 0) }
        return NSColor(
            srgbRed: restored(rgb.redComponent), green: restored(rgb.greenComponent), blue: restored(rgb.blueComponent), alpha: 1)
    }

    /// 이 지점을 클릭하면 주석이 잡히는가. 여러 줄에 걸친 형광펜/밑줄은 칠한 줄만 본다.
    static func isHit(_ annotation: PDFAnnotation, at point: CGPoint) -> Bool {
        guard annotation.bounds.insetBy(dx: -4, dy: -4).contains(point) else { return false }
        guard isMarkup(annotation), let quads = annotation.quadrilateralPoints, quads.count >= 4 else { return true }
        let local = CGPoint(x: point.x - annotation.bounds.minX, y: point.y - annotation.bounds.minY)
        return stride(from: 0, to: quads.count - 3, by: 4).contains { index in
            let points = quads[index..<index + 4].map(\.pointValue)
            let xs = points.map(\.x), ys = points.map(\.y)
            guard let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max() else { return false }
            return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY).insetBy(dx: -4, dy: -4).contains(local)
        }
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
        if annotation is ShapeAnnotation || annotation is PageLabelAnnotation { return false }
        return annotation is ImageStampAnnotation || annotation.type?.contains("Stamp") == true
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
            || annotation is PageLabelAnnotation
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
        if let label = annotation as? PageLabelAnnotation {
            return AnnotationSnapshot(
                bounds: label.bounds, contents: label.contents, color: label.color, size: label.fontSize)
        }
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
        if let shape = annotation as? ShapeAnnotation {
            return AnnotationSnapshot(
                bounds: shape.bounds,
                contents: nil,
                color: shape.color,
                fill: shape.interiorColor,
                size: shape.border?.lineWidth ?? 1,
                rotation: shape.rotation,
                imageSize: shape.contentSize,
                shapeStart: shape.localStart,
                shapeEnd: shape.localEnd)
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

        if let label = annotation as? PageLabelAnnotation {
            if let contents = snapshot.contents { label.contents = contents }
            if let color = snapshot.color { label.color = color }
            if let size = snapshot.size { label.apply(fontSize: size) }
            return
        }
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
        if let shape = annotation as? ShapeAnnotation {
            if let color = snapshot.color, !isSame(color, shape.color) {
                shape.color = color
            }
            shape.interiorColor = snapshot.fill
            if let size = snapshot.size, shape.border?.lineWidth != size {
                let border = PDFBorder()
                border.lineWidth = size
                shape.border = border
            }
            if let rotation = snapshot.rotation { shape.rotation = rotation }
            if let imageSize = snapshot.imageSize, imageSize.width > 1, imageSize.height > 1 {
                shape.contentSize = imageSize
            }
            if let start = snapshot.shapeStart { shape.localStart = start }
            if let end = snapshot.shapeEnd { shape.localEnd = end }
            shape.storeMetadata()
            return
        }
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

    // MARK: - 화면 다시 그리기

    /// 화면에서는 PDFKit 대신 지정한 선 두께로 다시 그리는 주석.
    static func isScreenRedrawn(_ annotation: PDFAnnotation) -> Bool {
        isInk(annotation) || annotation is ShapeAnnotation || storedShapeKind(of: annotation) != nil
    }

    static func isHighlightInk(_ annotation: PDFAnnotation) -> Bool {
        strokeRole(of: annotation) == "highlight"
            || (isInk(annotation) && strokeRole(of: annotation) == nil && annotation.color.alphaComponent < 0.9)
    }

    static func isUnderlineInk(_ annotation: PDFAnnotation) -> Bool {
        strokeRole(of: annotation) == "underline"
    }

    /// 형광펜과 밑줄은 글자를 따라가야 해서 확대와 함께 굵어진다.
    static func screenStrokeWidth(of annotation: PDFAnnotation, scale: CGFloat) -> CGFloat {
        let width = max(annotation.border?.lineWidth ?? defaultInkWidth, 0.5)
        if isHighlightInk(annotation) || isUnderlineInk(annotation) {
            return width * max(scale, 0.05)
        }
        return width
    }

    /// 저장본의 도형 스탬프를 다시 편집·다시 그리기 가능한 도형으로 되돌린다.
    static func prepareScreenDrawing(in document: PDFDocument) {
        for index in 0..<document.pageCount {
            if let page = document.page(at: index) {
                restoreShapes(on: page)
                restoreHighlightColors(on: page)
                hideScreenDrawing(on: page)
            }
        }
    }

    static func hideScreenDrawing(on page: PDFPage) {
        setScreenDrawingVisible(false, on: page)
    }

    static func setScreenDrawingVisible(_ visible: Bool, on page: PDFPage) {
        for annotation in page.annotations where isScreenRedrawn(annotation) {
            annotation.shouldDisplay = visible
        }
    }

    static func setScreenDrawingVisible(_ visible: Bool, in document: PDFDocument) {
        for index in 0..<document.pageCount {
            if let page = document.page(at: index) {
                setScreenDrawingVisible(visible, on: page)
            }
        }
    }

    /// 저장·인쇄·이미지 저장처럼 PDFKit이 주석을 그려야 할 때만 화면 숨김을 잠시 푼다.
    static func withScreenDrawingVisible<T>(in document: PDFDocument, _ body: () -> T) -> T {
        setScreenDrawingVisible(true, in: document)
        let result = body()
        setScreenDrawingVisible(false, in: document)
        return result
    }

    static func withScreenDrawingVisible<T>(on page: PDFPage, _ body: () -> T) -> T {
        setScreenDrawingVisible(true, on: page)
        let result = body()
        setScreenDrawingVisible(false, on: page)
        return result
    }

    /// `copy()`가 깨진 경로에서 죽지 않게, 요소를 하나씩 옮긴다.
    static func copiedPath(_ path: NSBezierPath) -> NSBezierPath? {
        guard path.elementCount > 0 else { return nil }
        let bounds = path.bounds
        guard bounds.width.isFinite, bounds.height.isFinite,
              bounds.origin.x.isFinite, bounds.origin.y.isFinite,
              bounds.width >= 0, bounds.height >= 0 else { return nil }

        let copied = NSBezierPath()
        copied.lineCapStyle = path.lineCapStyle
        copied.lineJoinStyle = path.lineJoinStyle
        copied.flatness = path.flatness
        copied.windingRule = path.windingRule
        var points = [NSPoint](repeating: .zero, count: 3)
        for index in 0..<path.elementCount {
            let element = path.element(at: index, associatedPoints: &points)
            switch element {
            case .moveTo:
                copied.move(to: points[0])
            case .lineTo:
                copied.line(to: points[0])
            case .curveTo, .cubicCurveTo:
                copied.curve(to: points[2], controlPoint1: points[0], controlPoint2: points[1])
            case .quadraticCurveTo:
                copied.curve(to: points[1], controlPoint1: points[0], controlPoint2: points[0])
            case .closePath:
                copied.close()
            @unknown default:
                break
            }
        }
        return copied.elementCount > 0 ? copied : nil
    }

    /// 페이지 좌표 경로를 뷰 좌표로 옮긴다.
    static func viewPath(_ path: NSBezierPath, from page: PDFPage, in view: PDFView) -> NSBezierPath {
        let converted = NSBezierPath()
        converted.lineCapStyle = path.lineCapStyle
        converted.lineJoinStyle = path.lineJoinStyle
        var points = [NSPoint](repeating: .zero, count: 3)
        for index in 0..<path.elementCount {
            let element = path.element(at: index, associatedPoints: &points)
            switch element {
            case .moveTo:
                converted.move(to: view.convert(points[0], from: page))
            case .lineTo:
                converted.line(to: view.convert(points[0], from: page))
            case .curveTo, .cubicCurveTo:
                converted.curve(
                    to: view.convert(points[2], from: page),
                    controlPoint1: view.convert(points[0], from: page),
                    controlPoint2: view.convert(points[1], from: page))
            case .quadraticCurveTo:
                converted.curve(
                    to: view.convert(points[1], from: page),
                    controlPoint1: view.convert(points[0], from: page),
                    controlPoint2: view.convert(points[0], from: page))
            case .closePath:
                converted.close()
            @unknown default:
                break
            }
        }
        return converted
    }

    /// 손글씨 경로. Ink 좌표는 주석 영역 원점 기준이다.
    static func pageInkPaths(of annotation: PDFAnnotation) -> [NSBezierPath] {
        (annotation.paths ?? []).compactMap { path in
            guard let pagePath = copiedPath(path) else { return nil }
            pagePath.lineCapStyle = .round
            pagePath.lineJoinStyle = .round
            pagePath.transform(using: AffineTransform(
                translationByX: annotation.bounds.minX, byY: annotation.bounds.minY))
            return pagePath
        }
    }

    static func highlightDrawColor(of annotation: PDFAnnotation) -> NSColor {
        if isHighlightInk(annotation) {
            return annotation.color.withAlphaComponent(0.55)
        }
        return annotation.color
    }

    private static func markStrokeRole(_ annotation: PDFAnnotation, _ role: String) {
        annotation.setValue(role as NSString, forAnnotationKey: strokeRoleKey)
    }

    private static func strokeRole(of annotation: PDFAnnotation) -> String? {
        annotation.value(forAnnotationKey: strokeRoleKey) as? String
    }

    private static func storedShapeKind(of annotation: PDFAnnotation) -> String? {
        annotation.value(forAnnotationKey: shapeKindKey) as? String
    }

    private static func restoreShapes(on page: PDFPage) {
        let stamps = page.annotations.filter { !($0 is ShapeAnnotation) && storedShapeKind(of: $0) != nil }
        for stamp in stamps {
            if let shape = ShapeAnnotation.restored(from: stamp) {
                page.removeAnnotation(stamp)
                page.addAnnotation(shape)
            }
        }
        for stamp in page.annotations where PageLabelAnnotation.isStored(stamp) {
            if let label = PageLabelAnnotation.restored(from: stamp) {
                page.removeAnnotation(stamp)
                page.addAnnotation(label)
            }
        }
    }

    private static func restoreHighlightColors(on page: PDFPage) {
        for annotation in page.annotations where isHighlightInk(annotation) {
            annotation.color = annotation.color.withAlphaComponent(0.55)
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

/// 사각형·원·타원·화살표. 중심 기준으로 돌리고, 모서리로 크기를 바꾼다.
final class ShapeAnnotation: PDFAnnotation, TransformableAnnotation {
    enum Kind {
        case rectangle
        case roundedRectangle
        case circle
        case ellipse
        case arrow

        var storageName: String {
            switch self {
            case .rectangle: return "rectangle"
            case .roundedRectangle: return "roundedRectangle"
            case .circle: return "circle"
            case .ellipse: return "ellipse"
            case .arrow: return "arrow"
            }
        }

        init?(storageName: String) {
            switch storageName {
            case "rectangle": self = .rectangle
            case "roundedRectangle": self = .roundedRectangle
            case "circle": self = .circle
            case "ellipse": self = .ellipse
            case "arrow": self = .arrow
            default: return nil
            }
        }
    }

    private(set) var kind: Kind
    /// 회전하지 않은 크기. `bounds`는 회전한 뒤 둘러싸는 사각형이다.
    var contentSize: CGSize
    /// 라디안. PDF 좌표(y가 위)에서 시계 반대 방향이 양수.
    var rotation: CGFloat = 0
    /// 화살표 시작·끝. 회전 전, 중심 기준.
    var localStart: CGPoint
    var localEnd: CGPoint

    init(
        kind: Kind, bounds: CGRect, contentSize: CGSize,
        localStart: CGPoint = .zero, localEnd: CGPoint = .zero
    ) {
        self.kind = kind
        self.contentSize = contentSize
        self.localStart = localStart
        self.localEnd = localEnd
        super.init(bounds: bounds, forType: .stamp, withProperties: nil)
        storeMetadata()
    }

    required init?(coder: NSCoder) {
        kind = .rectangle
        contentSize = .zero
        localStart = .zero
        localEnd = .zero
        super.init(coder: coder)
    }

    /// 페이지를 복사하면 PDFKit이 주석도 복사하지만, 여기서 추가한 값은 직접 옮겨야 한다.
    override func copy(with zone: NSZone? = nil) -> Any {
        let copied = super.copy(with: zone)
        if let shape = copied as? ShapeAnnotation {
            shape.kind = kind
            shape.contentSize = contentSize
            shape.rotation = rotation
            shape.localStart = localStart
            shape.localEnd = localEnd
        }
        return copied
    }

    /// 저장한 뒤 다시 열어도 같은 위치와 크기로 그릴 수 있게 적어 둔다.
    func storeMetadata() {
        setValue(kind.storageName as NSString, forAnnotationKey: PDFAnnotationKey(rawValue: "/PDFEditorShapeKind"))
        setValue(NSNumber(value: Double(contentSize.width)), forAnnotationKey: PDFAnnotationKey(rawValue: "/PDFEditorShapeWidth"))
        setValue(NSNumber(value: Double(contentSize.height)), forAnnotationKey: PDFAnnotationKey(rawValue: "/PDFEditorShapeHeight"))
        setValue(NSNumber(value: Double(rotation)), forAnnotationKey: PDFAnnotationKey(rawValue: "/PDFEditorShapeRotation"))
        setValue(NSNumber(value: Double(localStart.x)), forAnnotationKey: PDFAnnotationKey(rawValue: "/PDFEditorShapeStartX"))
        setValue(NSNumber(value: Double(localStart.y)), forAnnotationKey: PDFAnnotationKey(rawValue: "/PDFEditorShapeStartY"))
        setValue(NSNumber(value: Double(localEnd.x)), forAnnotationKey: PDFAnnotationKey(rawValue: "/PDFEditorShapeEndX"))
        setValue(NSNumber(value: Double(localEnd.y)), forAnnotationKey: PDFAnnotationKey(rawValue: "/PDFEditorShapeEndY"))
        setValue(
            NSNumber(value: Double(border?.lineWidth ?? AnnotationFactory.defaultInkWidth)),
            forAnnotationKey: PDFAnnotationKey(rawValue: "/PDFEditorShapeLineWidth"))
    }

    static func restored(from annotation: PDFAnnotation) -> ShapeAnnotation? {
        if let name = annotation.value(forAnnotationKey: PDFAnnotationKey(rawValue: "/PDFEditorShapeKind")) as? String,
           let kind = Kind(storageName: name) {
            let width = (annotation.value(forAnnotationKey: PDFAnnotationKey(rawValue: "/PDFEditorShapeWidth")) as? NSNumber)
                .map { CGFloat($0.doubleValue) } ?? annotation.bounds.width
            let height = (annotation.value(forAnnotationKey: PDFAnnotationKey(rawValue: "/PDFEditorShapeHeight")) as? NSNumber)
                .map { CGFloat($0.doubleValue) } ?? annotation.bounds.height
            let shape = ShapeAnnotation(
                kind: kind,
                bounds: annotation.bounds,
                contentSize: CGSize(width: max(width, 1), height: max(height, 1)),
                localStart: CGPoint(
                    x: (annotation.value(forAnnotationKey: PDFAnnotationKey(rawValue: "/PDFEditorShapeStartX")) as? NSNumber)
                        .map { CGFloat($0.doubleValue) } ?? 0,
                    y: (annotation.value(forAnnotationKey: PDFAnnotationKey(rawValue: "/PDFEditorShapeStartY")) as? NSNumber)
                        .map { CGFloat($0.doubleValue) } ?? 0),
                localEnd: CGPoint(
                    x: (annotation.value(forAnnotationKey: PDFAnnotationKey(rawValue: "/PDFEditorShapeEndX")) as? NSNumber)
                        .map { CGFloat($0.doubleValue) } ?? 0,
                    y: (annotation.value(forAnnotationKey: PDFAnnotationKey(rawValue: "/PDFEditorShapeEndY")) as? NSNumber)
                        .map { CGFloat($0.doubleValue) } ?? 0))
            shape.rotation = (annotation.value(forAnnotationKey: PDFAnnotationKey(rawValue: "/PDFEditorShapeRotation")) as? NSNumber)
                .map { CGFloat($0.doubleValue) } ?? 0
            shape.color = annotation.color
            shape.interiorColor = annotation.interiorColor
            let lineWidth = (annotation.value(forAnnotationKey: PDFAnnotationKey(rawValue: "/PDFEditorShapeLineWidth")) as? NSNumber)
                .map { CGFloat($0.doubleValue) }
                ?? annotation.border?.lineWidth
                ?? AnnotationFactory.defaultInkWidth
            let border = PDFBorder()
            border.lineWidth = lineWidth
            shape.border = border
            shape.storeMetadata()
            return shape
        }
        return nil
    }

    var center: CGPoint {
        CGPoint(x: bounds.midX, y: bounds.midY)
    }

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

    func rotateHandle(screenOffset: CGFloat) -> CGPoint {
        let distance = contentSize.height / 2 + screenOffset
        return center + rotate(CGPoint(x: 0, y: distance), by: rotation)
    }

    func place(around center: CGPoint, on page: PDFPage) {
        let box = Self.axisAlignedSize(contentSize, rotation: rotation)
        var rect = CGRect(
            x: center.x - box.width / 2, y: center.y - box.height / 2,
            width: box.width, height: box.height)
        let limit = page.bounds(for: .mediaBox)
        rect.origin.x = min(max(rect.minX, limit.minX), max(limit.maxX - rect.width, limit.minX))
        rect.origin.y = min(max(rect.minY, limit.minY), max(limit.maxY - rect.height, limit.minY))
        bounds = rect
        storeMetadata()
    }

    var canRotate: Bool { kind != .circle }

    func applyScale(
        _ scale: CGFloat, from startSize: CGSize, startWidth: CGFloat,
        startStart: CGPoint, startEnd: CGPoint
    ) {
        contentSize = CGSize(
            width: max(startSize.width * scale, 12),
            height: max(startSize.height * scale, 12))
        let applied = startSize.width > 0 ? contentSize.width / startSize.width : scale
        // 드래그 중의 원래 점에서 다시 키워야 화살표가 상자보다 빨리 커지지 않는다.
        localStart = CGPoint(x: startStart.x * applied, y: startStart.y * applied)
        localEnd = CGPoint(x: startEnd.x * applied, y: startEnd.y * applied)
        let border = PDFBorder()
        border.lineWidth = startWidth
        self.border = border
        if kind == .arrow {
            refitArrow()
        }
        storeMetadata()
    }

    /// 촉과 선 굵기가 상자 안에 들어오게, 중심은 유지한 채 상자를 다시 잡는다.
    func refitArrow() {
        let lineWidth = border?.lineWidth ?? 1
        if let geometry = AnnotationFactory.arrowGeometry(from: localStart, to: localEnd, width: lineWidth) {
            let pad = lineWidth / 2 + 2
            let points = [geometry.start, geometry.tip, geometry.left, geometry.right]
            let halfWidth = max(points.map { abs($0.x) }.max() ?? 0, 6) + pad
            let halfHeight = max(points.map { abs($0.y) }.max() ?? 0, 6) + pad
            contentSize = CGSize(width: halfWidth * 2, height: halfHeight * 2)
            bounds = CGRect(
                x: center.x - contentSize.width / 2,
                y: center.y - contentSize.height / 2,
                width: contentSize.width,
                height: contentSize.height)
        }
        storeMetadata()
    }

    /// 확대와 상관없이 지정한 선 두께로 화면에 다시 그린다.
    func drawOnScreen(in pdfView: PDFView, page: PDFPage) {
        let pageLineWidth = max(border?.lineWidth ?? AnnotationFactory.defaultInkWidth, 0.5)
        let screenWidth = pageLineWidth
        let paths = pagePaths(lineWidth: pageLineWidth)
        if let fillPath = paths.fill,
           let viewFill = AnnotationFactory.copiedPath(
            AnnotationFactory.viewPath(fillPath, from: page, in: pdfView)) {
            if let fill = interiorColor {
                fill.setFill()
                viewFill.fill()
            }
        }
        if let strokePath = paths.stroke,
           let viewStroke = AnnotationFactory.copiedPath(
            AnnotationFactory.viewPath(strokePath, from: page, in: pdfView)) {
            viewStroke.lineWidth = screenWidth
            viewStroke.lineCapStyle = kind == .arrow ? .round : .butt
            viewStroke.lineJoinStyle = kind == .arrow ? .miter : .miter
            color.setStroke()
            viewStroke.stroke()
        }
        if let headPath = paths.head,
           let viewHead = AnnotationFactory.copiedPath(
            AnnotationFactory.viewPath(headPath, from: page, in: pdfView)) {
            viewHead.lineWidth = screenWidth
            viewHead.lineJoinStyle = .miter
            if let fill = interiorColor {
                fill.setFill()
                viewHead.fill()
            }
            color.setStroke()
            viewHead.stroke()
        }
    }

    /// 페이지 좌표의 채우기·테두리 경로. `lineWidth`는 페이지 기준 굵기다.
    private func pagePaths(lineWidth: CGFloat) -> (fill: NSBezierPath?, stroke: NSBezierPath?, head: NSBezierPath?) {
        switch kind {
        case .rectangle, .roundedRectangle:
            if let rect = localStrokeRect(lineWidth: lineWidth) {
                let path: NSBezierPath
                if kind == .roundedRectangle {
                    let radius = min(
                        max(min(contentSize.width, contentSize.height) * 0.2 - lineWidth / 2, 1),
                        min(rect.width, rect.height) / 2)
                    path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
                }
                else {
                    path = NSBezierPath(rect: rect)
                }
                if let pagePath = transformedToPage(path) {
                    return (pagePath, pagePath, nil)
                }
            }
            return (nil, nil, nil)
        case .circle, .ellipse:
            if let rect = localStrokeRect(lineWidth: lineWidth),
               let pagePath = transformedToPage(NSBezierPath(ovalIn: rect)) {
                return (pagePath, pagePath, nil)
            }
            return (nil, nil, nil)
        case .arrow:
            if let geometry = AnnotationFactory.arrowGeometry(from: localStart, to: localEnd, width: lineWidth) {
                let shaft = NSBezierPath()
                shaft.move(to: pagePoint(geometry.start))
                shaft.line(to: pagePoint(geometry.base))
                let head = NSBezierPath()
                head.move(to: pagePoint(geometry.left))
                head.line(to: pagePoint(geometry.tip))
                head.line(to: pagePoint(geometry.right))
                head.close()
                return (nil, shaft, head)
            }
            return (nil, nil, nil)
        }
    }

    private func localStrokeRect(lineWidth: CGFloat) -> CGRect? {
        let width = max(lineWidth, 0.5)
        if contentSize.width <= width || contentSize.height <= width { return nil }
        let rect = CGRect(
            x: -contentSize.width / 2, y: -contentSize.height / 2,
            width: contentSize.width, height: contentSize.height
        ).insetBy(dx: width / 2, dy: width / 2)
        if rect.width <= 0 || rect.height <= 0 { return nil }
        if !rect.width.isFinite || !rect.height.isFinite { return nil }
        return rect
    }

    private func transformedToPage(_ path: NSBezierPath) -> NSBezierPath? {
        guard let pagePath = AnnotationFactory.copiedPath(path) else { return nil }
        var transform = AffineTransform.identity
        transform.translate(x: center.x, y: center.y)
        transform.rotate(byRadians: rotation)
        pagePath.transform(using: transform)
        return pagePath
    }

    private func pagePoint(_ local: CGPoint) -> CGPoint {
        let rotated = rotate(local, by: rotation)
        return CGPoint(x: center.x + rotated.x, y: center.y + rotated.y)
    }

    override func draw(with box: PDFDisplayBox, in context: CGContext) {
        let width = max(border?.lineWidth ?? 1, 0.5)
        context.saveGState()
        // 화면, 저장, 내보내기마다 다른 좌표계를 페이지 좌표로 맞춘다. (자르기·회전 반영)
        page?.transform(context, for: box)
        context.translateBy(x: bounds.midX, y: bounds.midY)
        context.rotate(by: rotation)
        context.setLineWidth(width)
        context.setStrokeColor(color.cgColor)
        switch kind {
        case .rectangle, .roundedRectangle:
            let rect = CGRect(
                x: -contentSize.width / 2, y: -contentSize.height / 2,
                width: contentSize.width, height: contentSize.height)
                .insetBy(dx: width / 2, dy: width / 2)
            if kind == .roundedRectangle {
                let radius = min(
                    max(min(contentSize.width, contentSize.height) * 0.2 - width / 2, 1),
                    min(rect.width, rect.height) / 2)
                let path = CGPath(
                    roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
                if let fill = interiorColor?.cgColor {
                    context.setFillColor(fill)
                    context.addPath(path)
                    context.fillPath()
                }
                context.addPath(path)
                context.strokePath()
            }
            else {
                if let fill = interiorColor?.cgColor {
                    context.setFillColor(fill)
                    context.fill(rect)
                }
                context.stroke(rect)
            }
        case .circle, .ellipse:
            let rect = CGRect(
                x: -contentSize.width / 2, y: -contentSize.height / 2,
                width: contentSize.width, height: contentSize.height)
                .insetBy(dx: width / 2, dy: width / 2)
            if let fill = interiorColor?.cgColor {
                context.setFillColor(fill)
                context.fillEllipse(in: rect)
            }
            context.strokeEllipse(in: rect)
        case .arrow:
            if let geometry = AnnotationFactory.arrowGeometry(from: localStart, to: localEnd, width: width) {
                context.setLineCap(.round)
                context.setLineJoin(.miter)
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
            }
        }
        context.restoreGState()
    }

    private static func axisAlignedSize(_ size: CGSize, rotation: CGFloat) -> CGSize {
        let cosine = abs(cos(rotation))
        let sine = abs(sin(rotation))
        return CGSize(
            width: size.width * cosine + size.height * sine,
            height: size.width * sine + size.height * cosine)
    }

    private func rotate(_ point: CGPoint, by angle: CGFloat) -> CGPoint {
        CGPoint(
            x: point.x * cos(angle) - point.y * sin(angle),
            y: point.x * sin(angle) + point.y * cos(angle))
    }
}

/// 페이지 위에 올리는 이미지(서명 포함). 저장할 때 PDFKit이 이 그리기를 모양으로 기록한다.
final class ImageStampAnnotation: PDFAnnotation, TransformableAnnotation {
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

    /// 페이지를 복사하면 PDFKit이 주석도 복사하지만, 여기서 추가한 값은 직접 옮겨야 한다.
    override func copy(with zone: NSZone? = nil) -> Any {
        let copied = super.copy(with: zone)
        if let stamp = copied as? ImageStampAnnotation {
            stamp.image = image
            stamp.contentSize = contentSize
            stamp.rotation = rotation
        }
        return copied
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

    var canRotate: Bool { true }

    func applyScale(
        _ scale: CGFloat, from startSize: CGSize, startWidth: CGFloat,
        startStart: CGPoint, startEnd: CGPoint
    ) {
        contentSize = CGSize(
            width: max(startSize.width * scale, 16),
            height: max(startSize.height * scale, 16))
    }

    override func draw(with box: PDFDisplayBox, in context: CGContext) {
        guard let image, let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        let size = contentSize.width > 1 && contentSize.height > 1 ? contentSize : bounds.size
        context.saveGState()
        // 화면, 저장, 내보내기마다 다른 좌표계를 페이지 좌표로 맞춘다. (자르기·회전 반영)
        page?.transform(context, for: box)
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
