import AppKit
import PDFKit

/// 여러 장짜리 PDF를 추가할 때, 넣을 페이지를 미리 보면서 고르는 창.
/// 처음에는 모든 페이지가 선택되어 있고, 썸네일을 눌러 개별로 선택/해제할 수 있다.
/// NSAlert 안에서는 SwiftUI 버튼·탭이 눌리지 않아 AppKit 뷰로 만든다.
enum PDFPagePicker {
    /// 선택한 페이지 인덱스(0부터, 오름차순). 취소하면 nil.
    /// `title`과 `confirmTitle`만 바꾸면 추가/이미지 저장이 같은 화면을 쓴다.
    @MainActor
    static func run(
        document: PDFDocument,
        fileName: String,
        title: String = "추가할 페이지를 선택하세요",
        confirmTitle: String = "추가",
        images: [NSImage]? = nil
    ) -> [Int]? {
        let previews = images ?? (0..<document.pageCount).compactMap { document.page(at: $0) }.map { PageThumbnails.smallImage(for: $0) }

        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = "“\(fileName)” — 총 \(document.pageCount)페이지. 기본으로 전체가 선택되어 있습니다."
        let addButton = alert.addButton(withTitle: confirmTitle)
        alert.addButton(withTitle: "취소")

        let picker = PagePickerView(previews: previews)
        alert.accessoryView = picker

        // 아무 페이지도 선택하지 않으면 추가할 수 없다.
        picker.onCountChange = { count in addButton.isEnabled = count > 0 }

        if alert.runModal() != .alertFirstButtonReturn { return nil }
        return picker.selected.sorted()
    }
}

/// 선택 개수 줄과 썸네일 격자를 담은 선택 창 내용.
@MainActor
/// 페이지 미리보기와 전체 선택 조작을 제공한다.
private final class PagePickerView: NSView {
    private static let viewSize = NSSize(width: 560, height: 400)
    private static let headerHeight: CGFloat = 32

    private let pageCount: Int
    private(set) var selected: Set<Int>
    var onCountChange: ((Int) -> Void)?

    private let countLabel = NSTextField(labelWithString: "")
    private let selectAllButton = NSButton(title: "전체 선택", target: nil, action: nil)
    private let deselectAllButton = NSButton(title: "전체 해제", target: nil, action: nil)
    private var cells: [PageChoiceCell] = []

    override var isFlipped: Bool { true }

    /// 알림창이 썸네일 영역 높이를 0으로 줄이지 않도록 고정한다.
    override var intrinsicContentSize: NSSize { Self.viewSize }

    init(previews: [NSImage]) {
        pageCount = previews.count
        selected = Set(0..<previews.count)  // 기본: 전체 선택
        super.init(frame: NSRect(origin: .zero, size: Self.viewSize))

        countLabel.textColor = .secondaryLabelColor
        countLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        addSubview(countLabel)

        for button in [selectAllButton, deselectAllButton] {
            button.bezelStyle = .rounded
            button.target = self
            addSubview(button)
        }
        selectAllButton.action = #selector(selectAllPages)
        deselectAllButton.action = #selector(deselectAllPages)
        selectAllButton.toolTip = "모든 페이지를 선택합니다."
        deselectAllButton.toolTip = "선택한 페이지를 모두 해제합니다."

        // 썸네일 격자
        let scroll = NSScrollView(frame: NSRect(
            x: 0, y: Self.headerHeight, width: Self.viewSize.width,
            height: Self.viewSize.height - Self.headerHeight))
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        scroll.backgroundColor = .controlBackgroundColor
        scroll.borderType = .lineBorder
        scroll.documentView = makeGrid(previews: previews, width: Self.viewSize.width)
        addSubview(scroll)

        refresh()
    }

    required init?(coder: NSCoder) {
        nil
    }

    private func makeGrid(previews: [NSImage], width: CGFloat) -> NSView {
        let cellSize = PageChoiceCell.cellSize
        let spacing: CGFloat = 12
        let padding: CGFloat = 12
        let columns = max(Int((width - padding * 2 + spacing) / (cellSize.width + spacing)), 1)
        let rows = (previews.count + columns - 1) / columns
        let grid = FlippedView(frame: NSRect(
            x: 0, y: 0, width: width,
            height: max(padding * 2 + CGFloat(rows) * cellSize.height + CGFloat(max(rows - 1, 0)) * spacing, 1)))

        // 남는 폭은 좌우로 똑같이 나눈다.
        let used = CGFloat(columns) * cellSize.width + CGFloat(columns - 1) * spacing
        let left = max((width - used) / 2, padding)
        for (index, image) in previews.enumerated() {
            let column = index % columns
            let row = index / columns
            let cell = PageChoiceCell(image: image, number: index + 1)
            cell.frame.origin = NSPoint(
                x: left + CGFloat(column) * (cellSize.width + spacing),
                y: padding + CGFloat(row) * (cellSize.height + spacing))
            cell.target = self
            cell.action = #selector(toggleCell(_:))
            cell.tag = index
            grid.addSubview(cell)
            cells.append(cell)
        }
        return grid
    }

    override func layout() {
        super.layout()
        countLabel.sizeToFit()
        countLabel.frame.origin = NSPoint(x: 0, y: (Self.headerHeight - countLabel.frame.height) / 2 - 4)

        deselectAllButton.sizeToFit()
        selectAllButton.sizeToFit()
        let y = (Self.headerHeight - deselectAllButton.frame.height) / 2 - 4
        deselectAllButton.frame.origin = NSPoint(x: bounds.width - deselectAllButton.frame.width, y: y)
        selectAllButton.frame.origin = NSPoint(
            x: deselectAllButton.frame.minX - 8 - selectAllButton.frame.width, y: y)
    }

    @objc private func toggleCell(_ sender: PageChoiceCell) {
        if selected.contains(sender.tag) {
            selected.remove(sender.tag)
        }
        else {
            selected.insert(sender.tag)
        }
        refresh()
    }

    @objc private func selectAllPages() {
        selected = Set(0..<pageCount)
        refresh()
    }

    @objc private func deselectAllPages() {
        selected = []
        refresh()
    }

    private func refresh() {
        countLabel.stringValue = "\(selected.count) / \(pageCount) 페이지 선택됨"
        for cell in cells {
            cell.isChosen = selected.contains(cell.tag)
        }
        selectAllButton.isEnabled = selected.count < pageCount
        deselectAllButton.isEnabled = !selected.isEmpty
        needsLayout = true
        onCountChange?(selected.count)
    }
}

/// 위에서 아래로 배치하는 격자 바탕 뷰.
@MainActor
/// 페이지 선택 격자를 위쪽부터 배치한다.
private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// 썸네일 한 장. 누르면 target/action으로 알린다.
@MainActor
/// 페이지 미리보기와 선택 상태를 표시한다.
private final class PageChoiceCell: NSControl {
    static let cellSize = NSSize(width: 112, height: 160)

    private let image: NSImage
    private let number: Int
    var isChosen = true {
        didSet { needsDisplay = true }
    }

    override var isFlipped: Bool { true }

    init(image: NSImage, number: Int) {
        self.image = image
        self.number = number
        super.init(frame: NSRect(origin: .zero, size: Self.cellSize))
        toolTip = "\(number)페이지 선택 또는 해제"
    }

    required init?(coder: NSCoder) {
        nil
    }

    /// 다른 창이 앞에 있을 때 첫 클릭도 바로 받는다.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        sendAction(action, to: target)
    }

    override func draw(_ dirtyRect: NSRect) {
        let imageBox = NSRect(x: 6, y: 6, width: 100, height: 130)

        // 썸네일을 비율에 맞춰 상자 가운데에 그린다.
        let scale = min(imageBox.width / max(image.size.width, 1), imageBox.height / max(image.size.height, 1))
        let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        let imageRect = NSRect(
            x: imageBox.midX - size.width / 2, y: imageBox.midY - size.height / 2,
            width: size.width, height: size.height)
        NSColor.white.setFill()
        imageRect.fill()
        image.draw(in: imageRect, from: .zero, operation: .sourceOver, fraction: isChosen ? 1 : 0.45,
                   respectFlipped: true, hints: nil)

        if isChosen {
            NSColor.controlAccentColor.setStroke()
            let border = NSBezierPath(roundedRect: NSRect(x: 1, y: 1, width: bounds.width - 2, height: 140), xRadius: 6, yRadius: 6)
            border.lineWidth = 2
            border.stroke()
        }

        // 오른쪽 위 체크 표시
        let symbolName = isChosen ? "checkmark.circle.fill" : "circle"
        let color: NSColor = isChosen ? .controlAccentColor : .secondaryLabelColor
        if let symbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(paletteColors: [color, .white])) {
            let side: CGFloat = 20
            symbol.draw(in: NSRect(x: imageBox.maxX - side / 2, y: imageBox.minY - side / 2, width: side, height: side),
                        from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }

        let label = "\(number)" as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
            .foregroundColor: NSColor.secondaryLabelColor,
        ]
        let labelSize = label.size(withAttributes: attributes)
        label.draw(at: NSPoint(x: (bounds.width - labelSize.width) / 2, y: 142), withAttributes: attributes)
    }
}
