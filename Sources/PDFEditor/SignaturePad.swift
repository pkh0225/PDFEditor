import AppKit
import UniformTypeIdentifiers

/// 만들어 둔 서명을 다음에 그대로 넣을 수 있게 저장한다.
enum SignatureStore {
    private static let key = "PDFEditor.signaturePNG"

    static func image() -> NSImage? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return NSImage(data: data)
    }

    static func save(_ image: NSImage) {
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return }
        UserDefaults.standard.set(png, forKey: key)
    }
}

/// 서명을 그리는 창. 확인하면 그린 그림만 잘라 낸 이미지를 돌려준다.
enum SignaturePad {
    @MainActor
    static func run() -> NSImage? {
        let alert = NSAlert()
        alert.messageText = "서명 만들기"
        alert.informativeText = "아래 칸에 서명을 그리거나, 서명 이미지를 고르세요. 한 번 만들면 다음부터 클릭만으로 넣을 수 있습니다."
        alert.addButton(withTitle: "사용")
        alert.addButton(withTitle: "취소")

        let canvas = SignatureCanvas(frame: NSRect(x: 0, y: 0, width: 440, height: 168))
        alert.accessoryView = canvas
        if alert.runModal() != .alertFirstButtonReturn { return nil }
        return canvas.renderedImage()
    }

    /// 이미지 파일을 골라 서명으로 쓸 이미지를 돌려준다. 큰 이미지는 줄인다.
    @MainActor
    static func pickImage() -> NSImage? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = "서명으로 쓸 이미지를 고르세요"
        if panel.runModal() != .OK { return nil }
        guard let url = panel.url, let image = NSImage(contentsOf: url),
              image.size.width > 0, image.size.height > 0 else { return nil }
        return downscaled(image, maxSide: 1200)
    }

    private static func downscaled(_ image: NSImage, maxSide: CGFloat) -> NSImage {
        let longest = max(image.size.width, image.size.height)
        if longest <= maxSide { return image }
        let scale = maxSide / longest
        let size = CGSize(width: (image.size.width * scale).rounded(), height: (image.size.height * scale).rounded())
        let result = NSImage(size: size)
        result.lockFocus()
        image.draw(in: CGRect(origin: .zero, size: size))
        result.unlockFocus()
        return result
    }
}

@MainActor
/// 마우스 입력으로 서명 획을 수집한다.
private final class SignatureCanvas: NSView {
    private var strokes: [[NSPoint]] = []
    private var current: [NSPoint] = []
    /// 파일에서 고른 서명 이미지. 그리기 시작하면 지운다.
    private var pickedImage: NSImage?

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.white.cgColor
        layer?.borderColor = NSColor.separatorColor.cgColor
        layer?.borderWidth = 1
        layer?.cornerRadius = 6

        let pick = NSButton(title: "이미지 고르기…", target: self, action: #selector(pickImage))
        pick.bezelStyle = .rounded
        pick.translatesAutoresizingMaskIntoConstraints = false
        addSubview(pick)

        let clear = NSButton(title: "지우기", target: self, action: #selector(clearStrokes))
        clear.bezelStyle = .rounded
        clear.translatesAutoresizingMaskIntoConstraints = false
        addSubview(clear)
        NSLayoutConstraint.activate([
            pick.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            pick.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            clear.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            clear.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
        ])
    }

    required init?(coder: NSCoder) {
        nil
    }

    @objc private func clearStrokes() {
        strokes.removeAll()
        current.removeAll()
        pickedImage = nil
        needsDisplay = true
    }

    @objc private func pickImage() {
        guard let image = SignaturePad.pickImage() else { return }
        pickedImage = image
        strokes.removeAll()
        current.removeAll()
        needsDisplay = true
    }

    /// 버튼 줄을 뺀, 이미지를 보여 줄 영역
    private var imageArea: CGRect {
        CGRect(x: 8, y: 8, width: bounds.width - 16, height: bounds.height - 44)
    }

    override func mouseDown(with event: NSEvent) {
        // 그리기 시작하면 고른 이미지는 버린다.
        pickedImage = nil
        current = [convert(event.locationInWindow, from: nil)]
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        current.append(convert(event.locationInWindow, from: nil))
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        current.append(convert(event.locationInWindow, from: nil))
        if current.count >= 2 {
            strokes.append(current)
        }
        current.removeAll()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.white.setFill()
        dirtyRect.fill()
        if let pickedImage {
            let area = imageArea
            let scale = min(area.width / pickedImage.size.width, area.height / pickedImage.size.height, 1)
            let size = CGSize(width: pickedImage.size.width * scale, height: pickedImage.size.height * scale)
            let rect = CGRect(
                x: area.midX - size.width / 2, y: area.midY - size.height / 2,
                width: size.width, height: size.height)
            pickedImage.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        NSColor.black.setStroke()
        for stroke in strokes + (current.count >= 2 ? [current] : []) {
            let path = NSBezierPath()
            path.lineWidth = 2.2
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            path.move(to: stroke[0])
            for point in stroke.dropFirst() {
                path.line(to: point)
            }
            path.stroke()
        }
    }

    /// 고른 이미지가 있으면 그대로, 없으면 획이 있는 부분만 잘라 투명 배경 이미지로 만든다.
    func renderedImage() -> NSImage? {
        if let pickedImage { return pickedImage }
        let all = strokes.flatMap { $0 }
        if all.isEmpty { return nil }
        let minX = all.map(\.x).min() ?? 0
        let minY = all.map(\.y).min() ?? 0
        let maxX = all.map(\.x).max() ?? 0
        let maxY = all.map(\.y).max() ?? 0
        let padding: CGFloat = 10
        let crop = CGRect(
            x: minX - padding,
            y: minY - padding,
            width: max(maxX - minX + padding * 2, 8),
            height: max(maxY - minY + padding * 2, 8)
        )

        let image = NSImage(size: crop.size)
        image.lockFocusFlipped(true)
        NSColor.black.setStroke()
        for stroke in strokes {
            if stroke.isEmpty { continue }
            let path = NSBezierPath()
            path.lineWidth = 2.2
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            path.move(to: CGPoint(x: stroke[0].x - crop.minX, y: stroke[0].y - crop.minY))
            for point in stroke.dropFirst() {
                path.line(to: CGPoint(x: point.x - crop.minX, y: point.y - crop.minY))
            }
            path.stroke()
        }
        image.unlockFocus()
        return image
    }
}
