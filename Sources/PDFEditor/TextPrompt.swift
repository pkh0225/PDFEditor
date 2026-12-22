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

    /// 도형의 테두리 색, 굵기, 안쪽 색을 고른다. 안쪽 색이 nil이면 채우지 않는다. 취소하면 nil.
    @MainActor
    static func runShapeStyle(
        title: String, message: String,
        initialColor: NSColor, initialWidth: CGFloat, initialFill: NSColor?
    ) -> (color: NSColor, size: CGFloat, fill: NSColor?)? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "확인")
        alert.addButton(withTitle: "취소")
        let form = ShapeStyleForm(color: initialColor, width: initialWidth, fill: initialFill)
        alert.accessoryView = form
        if alert.runModal() != .alertFirstButtonReturn { return nil }
        return (form.color, form.width, form.fill)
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
/// 주석 색상을 선택하는 입력 영역이다.
private final class ColorOnlyForm: NSView {
    private(set) var color: NSColor
    private var swatches: [SwatchButton] = []

    init(color: NSColor) {
        self.color = color
        let columns = AnnotationFactory.paletteColumns
        let rows = AnnotationFactory.paletteRows
        let height = CGFloat(rows) * 34
        super.init(frame: NSRect(x: 0, y: 0, width: CGFloat(columns) * 34, height: height))
        for (index, item) in AnnotationFactory.palette.enumerated() {
            let button = SwatchButton(color: item.color)
            button.toolTip = item.name
            button.target = self
            button.action = #selector(pickColor(_:))
            let column = index % columns
            let row = index / columns
            button.frame = NSRect(
                x: CGFloat(column) * 34,
                y: height - 32 - CGFloat(row) * 34,
                width: 28, height: 28)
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
/// 텍스트 내용과 글자 스타일을 입력받는다.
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
        let colorRows = AnnotationFactory.paletteRows
        let extraColorHeight = CGFloat(max(colorRows - 1, 0)) * 32
        super.init(frame: NSRect(
            x: 0, y: 0, width: 320,
            height: (text != nil ? 176 : 80) + extraColorHeight))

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
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 86 + extraColorHeight, width: 320, height: 90))
        scroll.documentView = textView
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.drawsBackground = true
        scroll.backgroundColor = .white
        if showsText { addSubview(scroll) }

        // 색상 행. 아래 줄이 크기 선택 바로 위에 오도록 위에서부터 놓는다.
        let colorTop = 46 + extraColorHeight
        addSubview(label("색상", y: colorTop + 6))
        for (index, item) in AnnotationFactory.palette.enumerated() {
            let button = SwatchButton(color: item.color)
            let column = index % AnnotationFactory.paletteColumns
            let row = index / AnnotationFactory.paletteColumns
            button.frame.origin = NSPoint(
                x: 48 + CGFloat(column) * 33,
                y: colorTop - CGFloat(row) * 32)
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

/// 도형 수정 폼. 테두리 색, 채우기 색, 선 굵기.
@MainActor
/// 도형의 선 굵기와 채우기 색을 입력받는다.
private final class ShapeStyleForm: NSView {
    private(set) var color: NSColor
    private(set) var width: CGFloat
    private(set) var fill: NSColor?

    private var strokeSwatches: [SwatchButton] = []
    private var fillSwatches: [SwatchButton] = []
    private let noneButton = SwatchButton(color: .white)
    private let sizePopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    private let widths: [CGFloat]

    init(color: NSColor, width: CGFloat, fill: NSColor?) {
        self.color = color
        self.width = width
        self.fill = fill
        self.widths = Array(Set(AnnotationFactory.inkWidths + [width])).sorted()
        let strokeRows = AnnotationFactory.paletteRows
        let fillRows = AnnotationFactory.paletteRows
        let fillTop = 46 + CGFloat(fillRows - 1) * 32
        let noneY = fillTop + 36
        let strokeTop = noneY + 36 + CGFloat(strokeRows - 1) * 32
        let height = strokeTop + 34
        super.init(frame: NSRect(x: 0, y: 0, width: 340, height: height))

        addSubview(label("테두리", y: strokeTop + 6))
        addSwatches(to: &strokeSwatches, top: strokeTop, x: 52, startIndex: 0, action: #selector(pickStroke(_:)))

        addSubview(label("채우기", y: noneY + 6))
        noneButton.frame.origin = NSPoint(x: 52, y: noneY)
        noneButton.toolTip = "채우지 않음"
        noneButton.showsSlash = true
        noneButton.target = self
        noneButton.action = #selector(pickNone(_:))
        addSubview(noneButton)
        addSwatches(to: &fillSwatches, top: fillTop, x: 52, startIndex: 0, action: #selector(pickFill(_:)))

        addSubview(label("굵기", y: 14))
        sizePopUp.frame = NSRect(x: 52, y: 8, width: 110, height: 26)
        for value in widths {
            let title = value == value.rounded() ? "\(Int(value)) pt" : String(format: "%.1f pt", value)
            sizePopUp.addItem(withTitle: title)
        }
        if let index = widths.firstIndex(of: width) {
            sizePopUp.selectItem(at: index)
        }
        sizePopUp.target = self
        sizePopUp.action = #selector(widthChanged(_:))
        addSubview(sizePopUp)
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func addSwatches(
        to list: inout [SwatchButton], top: CGFloat, x: CGFloat, startIndex: Int, action: Selector
    ) {
        for (index, item) in AnnotationFactory.palette.enumerated() {
            let button = SwatchButton(color: item.color)
            let slot = index + startIndex
            let column = slot % AnnotationFactory.paletteColumns
            let row = slot / AnnotationFactory.paletteColumns
            button.frame.origin = NSPoint(
                x: x + CGFloat(column) * 33,
                y: top - CGFloat(row) * 32)
            button.toolTip = item.name
            button.target = self
            button.action = action
            list.append(button)
            addSubview(button)
        }
    }

    @objc private func pickStroke(_ sender: SwatchButton) {
        color = sender.swatchColor
        refresh()
    }

    @objc private func pickFill(_ sender: SwatchButton) {
        fill = sender.swatchColor
        refresh()
    }

    @objc private func pickNone(_ sender: SwatchButton) {
        fill = nil
        refresh()
    }

    @objc private func widthChanged(_ sender: NSPopUpButton) {
        width = widths[sender.indexOfSelectedItem]
    }

    private func refresh() {
        for swatch in strokeSwatches {
            swatch.isChosen = AnnotationFactory.isSame(swatch.swatchColor, color)
        }
        noneButton.isChosen = fill == nil
        for swatch in fillSwatches {
            swatch.isChosen = AnnotationFactory.isSame(swatch.swatchColor, fill)
        }
    }

    private func label(_ text: String, y: CGFloat) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.frame = NSRect(x: 0, y: y, width: 48, height: 18)
        return field
    }
}

/// 원형 색상 견본 버튼. 선택되면 바깥에 강조 링이 나타난다.
private final class SwatchButton: NSButton {
    let swatchColor: NSColor
    var showsSlash = false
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
        if showsSlash {
            drawCheckerboard(in: circle)
        }
        else {
            swatchColor.setFill()
            circle.fill()
        }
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

    /// 채우기 없음을 흰색과 구분되게 회색 체크무늬로 칠한다.
    private func drawCheckerboard(in circle: NSBezierPath) {
        NSGraphicsContext.saveGraphicsState()
        circle.addClip()
        let cell: CGFloat = 4
        let box = circle.bounds
        var y = box.minY
        var row = 0
        while y < box.maxY {
            var x = box.minX
            var column = 0
            while x < box.maxX {
                let dark = (row + column).isMultiple(of: 2)
                let shade: CGFloat = dark ? 0.62 : 0.88
                NSColor(calibratedWhite: shade, alpha: 1).setFill()
                NSRect(x: x, y: y, width: cell, height: cell).fill()
                x += cell
                column += 1
            }
            y += cell
            row += 1
        }
        NSGraphicsContext.restoreGraphicsState()
    }
}
