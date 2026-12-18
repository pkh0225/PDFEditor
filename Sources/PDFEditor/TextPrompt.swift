import AppKit

/// 텍스트 입력창에서 사용자가 정한 내용과 스타일
struct TextPromptResult {
    var text: String
    var color: NSColor
    var size: CGFloat
}

/// 텍스트 주석을 추가/수정할 때 쓰는 입력창.
/// 여러 줄 텍스트 입력과 함께 글자 색상 / 글자 크기를 고를 수 있다.
enum TextPrompt {
    /// 확인을 누르면 결과를, 취소하면 nil을 돌려준다.
    @MainActor
    static func run(
        title: String, message: String,
        initialText: String, initialColor: NSColor, initialSize: CGFloat
    ) -> TextPromptResult? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "확인")
        alert.addButton(withTitle: "취소")

        let form = TextPromptForm(
            text: initialText, color: initialColor, size: initialSize,
            sizes: AnnotationFactory.textSizes, sizeLabel: "크기")
        alert.accessoryView = form
        alert.window.initialFirstResponder = form.textView

        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return TextPromptResult(
            text: form.textView.string.trimmingCharacters(in: .whitespacesAndNewlines),
            color: form.color,
            size: form.size)
    }
}

extension TextPrompt {
    /// 손글씨의 색과 굵기만 고르는 창. 취소하면 nil.
    @MainActor
    static func runInkStyle(
        title: String, message: String, initialColor: NSColor, initialWidth: CGFloat
    ) -> (color: NSColor, size: CGFloat)? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "확인")
        alert.addButton(withTitle: "취소")

        let form = TextPromptForm(
            text: nil, color: initialColor, size: initialWidth,
            sizes: AnnotationFactory.inkWidths, sizeLabel: "굵기")
        alert.accessoryView = form

        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return (form.color, form.size)
    }

    /// 메모 내용만 입력받는다. 취소하거나 빈 문자열이면 nil.
    @MainActor
    static func runNote(title: String, message: String, initialText: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "확인")
        alert.addButton(withTitle: "취소")

        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 320, height: 72))
        textView.string = initialText
        textView.font = .systemFont(ofSize: 13)
        textView.isRichText = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 320, height: 72))
        scroll.documentView = textView
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        alert.accessoryView = scroll
        alert.window.initialFirstResponder = textView

        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let text = textView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// 색만 고르는 창. 취소하면 nil.
    @MainActor
    static func runColor(title: String, message: String, initial: NSColor) -> NSColor? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "확인")
        alert.addButton(withTitle: "취소")
        let form = ColorOnlyForm(color: initial)
        alert.accessoryView = form
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return form.color
    }
}

/// 색 견본만 있는 폼
@MainActor
private final class ColorOnlyForm: NSView {
    private(set) var color: NSColor
    private var swatches: [SwatchButton] = []

    init(color: NSColor) {
        self.color = color
        super.init(frame: NSRect(x: 0, y: 0, width: 280, height: 36))
        for (index, item) in AnnotationFactory.palette.enumerated() {
            let button = SwatchButton(color: item.color)
            button.toolTip = item.name
            button.target = self
            button.action = #selector(pickColor(_:))
            button.frame = NSRect(x: CGFloat(index) * 34, y: 4, width: 28, height: 28)
            button.isChosen = AnnotationFactory.isSame(item.color, color)
            addSubview(button)
            swatches.append(button)
        }
    }

    required init?(coder: NSCoder) { nil }

    @objc private func pickColor(_ sender: SwatchButton) {
        color = sender.swatchColor
        for button in swatches {
            button.isChosen = button === sender
        }
    }
}

/// 입력창 안에 들어가는 폼: (텍스트 입력칸) + 색상 견본 + 크기/굵기 선택.
/// `text`가 nil이면 입력칸 없이 색상과 크기만 보여준다.
@MainActor
private final class TextPromptForm: NSView {
    let textView = NSTextView()
    private(set) var color: NSColor
    private(set) var size: CGFloat

    private var swatches: [SwatchButton] = []
    private let sizePopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    private let sizes: [CGFloat]
    private let showsText: Bool

    init(text: String?, color: NSColor, size: CGFloat, sizes: [CGFloat], sizeLabel: String) {
        self.color = color
        self.size = size
        // 현재 크기가 목록에 없으면(외부에서 만든 주석 등) 목록에 끼워 넣는다.
        self.sizes = Array(Set(sizes + [size])).sorted()
        self.showsText = text != nil
        super.init(frame: NSRect(x: 0, y: 0, width: 320, height: text != nil ? 176 : 80))

        // 텍스트 입력칸
        textView.string = text ?? ""
        textView.frame = NSRect(x: 0, y: 0, width: 320, height: 90)
        textView.isRichText = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.textContainerInset = NSSize(width: 4, height: 4)
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        // PDF 페이지는 흰 바탕이므로, 다크 모드에서도 입력칸을 흰 배경으로 고정해
        // 검정 등 어두운 글자색이 보이도록 한다.
        textView.drawsBackground = true
        textView.backgroundColor = .white
        textView.insertionPointColor = .black
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 86, width: 320, height: 90))
        scroll.documentView = textView
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.drawsBackground = true
        scroll.backgroundColor = .white
        if showsText { addSubview(scroll) }

        // 색상 행
        addSubview(label("색상", y: 52))
        for (index, item) in AnnotationFactory.palette.enumerated() {
            let button = SwatchButton(color: item.color)
            button.frame.origin = NSPoint(x: 48 + CGFloat(index) * 33, y: 46)
            button.toolTip = item.name
            button.target = self
            button.action = #selector(swatchClicked(_:))
            swatches.append(button)
            addSubview(button)
        }

        // 크기 행
        addSubview(label(sizeLabel, y: 14))
        sizePopUp.frame = NSRect(x: 48, y: 8, width: 110, height: 26)
        for value in sizes {
            sizePopUp.addItem(withTitle: "\(Self.format(value)) pt")
        }
        if let index = sizes.firstIndex(of: size) {
            sizePopUp.selectItem(at: index)
        }
        sizePopUp.target = self
        sizePopUp.action = #selector(sizeChanged(_:))
        addSubview(sizePopUp)

        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func swatchClicked(_ sender: SwatchButton) {
        color = sender.swatchColor
        refresh()
    }

    @objc private func sizeChanged(_ sender: NSPopUpButton) {
        size = sizes[sender.indexOfSelectedItem]
        refresh()
    }

    /// 선택 표시와 입력칸 미리보기를 현재 색/크기에 맞춘다.
    private func refresh() {
        for swatch in swatches {
            swatch.isChosen = AnnotationFactory.isSame(swatch.swatchColor, color)
        }
        guard showsText else { return }
        // 입력칸이 너무 커지지 않도록 미리보기 글자 크기는 제한한다.
        let font = NSFont.systemFont(ofSize: min(max(size, 12), 28))
        textView.textColor = color
        textView.font = font
        // 아직 비어 있는 입력칸에 새로 입력하는 글자에도 같은 스타일이 적용되도록 한다.
        textView.typingAttributes = [.font: font, .foregroundColor: color]
    }

    private func label(_ text: String, y: CGFloat) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.frame = NSRect(x: 0, y: y, width: 44, height: 18)
        return field
    }

    private static func format(_ value: CGFloat) -> String {
        value == value.rounded() ? String(Int(value)) : String(format: "%.1f", value)
    }
}

/// 원형 색상 견본 버튼. 선택되면 바깥에 강조 링이 나타난다.
private final class SwatchButton: NSButton {
    let swatchColor: NSColor
    var isChosen = false {
        didSet { needsDisplay = true }
    }

    init(color: NSColor) {
        swatchColor = color
        super.init(frame: NSRect(x: 0, y: 0, width: 28, height: 28))
        title = ""
        isBordered = false
        setButtonType(.momentaryChange)
        focusRingType = .none
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func draw(_ dirtyRect: NSRect) {
        let circle = NSBezierPath(ovalIn: bounds.insetBy(dx: 5, dy: 5))
        swatchColor.setFill()
        circle.fill()
        NSColor.separatorColor.setStroke()
        circle.lineWidth = 0.5
        circle.stroke()

        if isChosen {
            let ring = NSBezierPath(ovalIn: bounds.insetBy(dx: 1.5, dy: 1.5))
            ring.lineWidth = 2
            NSColor.controlAccentColor.setStroke()
            ring.stroke()
        }
    }
}
