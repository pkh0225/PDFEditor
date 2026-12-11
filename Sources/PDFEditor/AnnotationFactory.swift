import AppKit
import PDFKit

/// 주석의 위치/내용/스타일 스냅샷 (이동·수정·스타일 변경의 되돌리기에 사용)
struct AnnotationSnapshot {
    var bounds: CGRect
    var contents: String?
    /// 텍스트는 글자색, 손글씨는 선 색
    var color: NSColor?
    /// 텍스트는 글자 크기(pt), 손글씨는 선 굵기(pt)
    var size: CGFloat?
}

/// 색/크기 설정 대상
enum StyleTarget {
    case text
    case ink
}

/// 텍스트(FreeText)·손글씨(Ink) 주석을 만든다.
enum AnnotationFactory {
    static let defaultTextColor = NSColor.black
    static let defaultTextSize: CGFloat = 16
    static let defaultInkColor = NSColor(calibratedRed: 0.10, green: 0.25, blue: 0.85, alpha: 1)
    static let defaultInkWidth: CGFloat = 2.5

    /// 선택 가능한 색상 (이름, 색)
    static let palette: [(name: String, color: NSColor)] = [
        ("검정", NSColor(calibratedWhite: 0, alpha: 1)),
        ("회색", NSColor(calibratedWhite: 0.5, alpha: 1)),
        ("빨강", NSColor(calibratedRed: 0.90, green: 0.15, blue: 0.15, alpha: 1)),
        ("주황", NSColor(calibratedRed: 0.97, green: 0.55, blue: 0.10, alpha: 1)),
        ("초록", NSColor(calibratedRed: 0.15, green: 0.65, blue: 0.25, alpha: 1)),
        ("파랑", NSColor(calibratedRed: 0.10, green: 0.25, blue: 0.85, alpha: 1)),
        ("보라", NSColor(calibratedRed: 0.55, green: 0.25, blue: 0.80, alpha: 1)),
        ("분홍", NSColor(calibratedRed: 0.95, green: 0.35, blue: 0.65, alpha: 1)),
    ]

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

        let bounds = path.bounds.insetBy(dx: -inkPadding, dy: -inkPadding)

        // Ink 경로는 주석 영역의 원점 기준 상대 좌표로 넣어야 한다.
        let relative = NSBezierPath()
        relative.lineCapStyle = .round
        relative.lineJoinStyle = .round
        relative.append(path)
        relative.transform(using: AffineTransform(translationByX: -bounds.minX, byY: -bounds.minY))

        let annotation = PDFAnnotation(bounds: bounds, forType: .ink, withProperties: nil)
        annotation.color = color
        let border = PDFBorder()
        border.lineWidth = width
        annotation.border = border
        annotation.add(relative)
        return annotation
    }

    // MARK: - 판별

    static func isFreeText(_ annotation: PDFAnnotation) -> Bool {
        annotation.type?.contains("FreeText") == true
    }

    static func isInk(_ annotation: PDFAnnotation) -> Bool {
        annotation.type?.contains("Ink") == true
    }

    static func isEditable(_ annotation: PDFAnnotation) -> Bool {
        isFreeText(annotation) || isInk(annotation)
    }

    static func styleTarget(of annotation: PDFAnnotation) -> StyleTarget? {
        if isFreeText(annotation) { return .text }
        if isInk(annotation) { return .ink }
        return nil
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
        } else {
            if let color = snapshot.color, !isSame(color, annotation.color) {
                annotation.color = color
            }
            if let size = snapshot.size, annotation.border?.lineWidth != size {
                let border = PDFBorder()
                border.lineWidth = size
                annotation.border = border
            }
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
