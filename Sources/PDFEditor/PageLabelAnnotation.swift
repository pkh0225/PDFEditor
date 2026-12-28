import AppKit
import PDFKit

extension PDFPage {
    /// 회전을 반영한, 화면에 보이는 가로/세로 비율
    var displayedAspectRatio: CGFloat {
        let size = displayedSize
        return max(size.width, 1) / max(size.height, 1)
    }

    /// 화면에 보이는 방향의 너비와 높이.
    var displayedSize: CGSize {
        let size = bounds(for: .cropBox).size
        return rotation % 180 == 0 ? size : CGSize(width: size.height, height: size.width)
    }

    /// 화면에 보이는 위치(왼쪽 아래 원점, 0~1)를 회전 전 페이지 좌표로 바꾼다.
    func pagePoint(displayedUnit unit: CGPoint) -> CGPoint {
        let crop = bounds(for: .cropBox)
        let point: CGPoint
        switch (rotation % 360 + 360) % 360 {
        case 90: point = CGPoint(x: 1 - unit.y, y: unit.x)
        case 180: point = CGPoint(x: 1 - unit.x, y: 1 - unit.y)
        case 270: point = CGPoint(x: unit.y, y: 1 - unit.x)
        default: point = unit
        }
        return CGPoint(x: crop.minX + point.x * crop.width, y: crop.minY + point.y * crop.height)
    }

    /// 화면에 보이는 0~1 영역을 회전 전 페이지 좌표로 바꾼다.
    func pageRect(displayedUnit unit: CGRect) -> CGRect {
        let first = pagePoint(displayedUnit: CGPoint(x: unit.minX, y: unit.minY))
        let second = pagePoint(displayedUnit: CGPoint(x: unit.maxX, y: unit.maxY))
        return CGRect(x: min(first.x, second.x), y: min(first.y, second.y), width: abs(first.x - second.x), height: abs(first.y - second.y))
    }

    /// 회전 전 페이지 좌표를 화면에 보이는 방향의 좌표(왼쪽 아래 원점, pt)로 바꾼다.
    func displayedPoint(_ point: CGPoint) -> CGPoint {
        let crop = bounds(for: .cropBox)
        let x = point.x - crop.minX, y = point.y - crop.minY
        switch (rotation % 360 + 360) % 360 {
        case 90: return CGPoint(x: y, y: crop.width - x)
        case 180: return CGPoint(x: crop.width - x, y: crop.height - y)
        case 270: return CGPoint(x: crop.height - y, y: x)
        default: return CGPoint(x: x, y: y)
        }
    }

    /// 화면에 보이는 방향의 영역(pt)을 회전 전 페이지 좌표로 바꾼다.
    func pageRect(displayed rect: CGRect) -> CGRect {
        let size = displayedSize
        guard size.width > 0, size.height > 0 else { return .null }
        return pageRect(displayedUnit: CGRect(
            x: rect.minX / size.width, y: rect.minY / size.height,
            width: rect.width / size.width, height: rect.height / size.height))
    }
}

/// 워터마크와 페이지 번호. PDFKit의 텍스트 주석은 투명도와 페이지 회전을 저장하지 못해 직접 그린다.
/// 저장할 때 PDFKit이 이 그리기를 모양으로 기록하고, 다시 열면 `restored`로 편집할 수 있게 되돌린다.
final class PageLabelAnnotation: PDFAnnotation {
    private static let sizeKey = PDFAnnotationKey(rawValue: "/PDFEditorLabelSize")
    private static let opacityKey = PDFAnnotationKey(rawValue: "/PDFEditorLabelOpacity")
    private static let angleKey = PDFAnnotationKey(rawValue: "/PDFEditorLabelAngle")

    private(set) var fontSize: CGFloat = AnnotationFactory.defaultTextSize
    private(set) var opacity: CGFloat = 1
    /// 회전한 페이지에서 글자가 똑바로 보이도록 돌리는 각도. 0, 90, 180, 270 중 하나다.
    private(set) var angle = 0

    /// `center`는 페이지 좌표다.
    init(text: String, center: CGPoint, color: NSColor, fontSize: CGFloat, opacity: CGFloat, angle: Int) {
        super.init(bounds: Self.bounds(for: text, center: center, fontSize: fontSize, angle: angle),
                   forType: .stamp, withProperties: nil)
        contents = text
        self.color = color
        self.fontSize = fontSize
        self.opacity = opacity
        self.angle = angle
        storeMetadata()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    override func copy(with zone: NSZone? = nil) -> Any {
        let copied = super.copy(with: zone)
        if let label = copied as? PageLabelAnnotation {
            label.fontSize = fontSize
            label.opacity = opacity
            label.angle = angle
        }
        return copied
    }

    /// 저장본의 스탬프가 이 앱이 만든 워터마크·번호면 편집할 수 있는 주석으로 되돌린다.
    static func restored(from annotation: PDFAnnotation) -> PageLabelAnnotation? {
        guard !(annotation is PageLabelAnnotation), let text = annotation.contents,
              let size = number(sizeKey, of: annotation), size > 0,
              let opacity = number(opacityKey, of: annotation),
              let angle = number(angleKey, of: annotation) else { return nil }
        let label = PageLabelAnnotation(
            text: text, center: CGPoint(x: annotation.bounds.midX, y: annotation.bounds.midY),
            color: annotation.color, fontSize: size, opacity: opacity, angle: Int(angle))
        label.bounds = annotation.bounds
        return label
    }

    static func isStored(_ annotation: PDFAnnotation) -> Bool {
        number(sizeKey, of: annotation) != nil
    }

    private static func number(_ key: PDFAnnotationKey, of annotation: PDFAnnotation) -> CGFloat? {
        (annotation.value(forAnnotationKey: key) as? NSNumber).map { CGFloat($0.doubleValue) }
    }

    private func storeMetadata() {
        setValue(NSNumber(value: Double(fontSize)), forAnnotationKey: Self.sizeKey)
        setValue(NSNumber(value: Double(opacity)), forAnnotationKey: Self.opacityKey)
        setValue(NSNumber(value: angle), forAnnotationKey: Self.angleKey)
    }

    func apply(fontSize: CGFloat) {
        self.fontSize = fontSize
        storeMetadata()
    }

    /// 가운데 위치를 유지하면서 새 글자에 맞춘 영역.
    func bounds(for text: String, fontSize: CGFloat) -> CGRect {
        Self.bounds(for: text, center: CGPoint(x: bounds.midX, y: bounds.midY), fontSize: fontSize, angle: angle)
    }

    private static func bounds(for text: String, center: CGPoint, fontSize: CGFloat, angle: Int) -> CGRect {
        var size = AnnotationFactory.textBounds(for: text, topLeft: .zero, fontSize: fontSize).size
        if angle % 180 != 0 { size = CGSize(width: size.height, height: size.width) }
        return CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height)
    }

    override func draw(with box: PDFDisplayBox, in context: CGContext) {
        guard let text = contents, !text.isEmpty else { return }
        let size = angle % 180 == 0 ? bounds.size : CGSize(width: bounds.height, height: bounds.width)
        let attributed = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: fontSize),
            .foregroundColor: color.withAlphaComponent(opacity),
        ])
        context.saveGState()
        // 화면, 저장, 내보내기마다 다른 좌표계를 페이지 좌표로 맞춘다. (자르기·회전 반영)
        page?.transform(context, for: box)
        context.translateBy(x: bounds.midX, y: bounds.midY)
        context.rotate(by: CGFloat(angle) * .pi / 180)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        // textBounds가 더한 여백(가로 12, 세로 8)을 빼고 가운데에 그린다.
        attributed.draw(with: CGRect(x: -size.width / 2 + 6, y: -size.height / 2 + 4,
                                     width: size.width - 12, height: size.height - 8),
                        options: [.usesLineFragmentOrigin, .usesFontLeading])
        NSGraphicsContext.restoreGraphicsState()
        context.restoreGState()
    }
}
