import PDFKit
import SwiftUI

extension View {
    /// macOS가 우클릭 메뉴 맨 위에 붙이는 글자 색 선택. PDF 내용과는 연결되지 않는다.
    @ViewBuilder
    func hideSystemTextFormattingMenu() -> some View {
        if #available(macOS 26.0, *) {
            self.textInputFormattingControlVisibility(.hidden, for: .contextMenu)
        } else {
            self
        }
    }
}

/// 모델이 소유한 PDFView를 SwiftUI에 올린다.
struct PDFKitView: NSViewRepresentable {
    let pdfView: PDFView

    func makeNSView(context: Context) -> PDFView { pdfView }
    func updateNSView(_ nsView: PDFView, context: Context) {}
}

/// 문서 편집 화면과 각종 설정 창을 구성한다.
struct ContentView: View {
    /// 화면과 기능에서 사용하는 PDF 편집 상태다.
    let model: PDFEditorModel
    @State private var showSplit = false

    /// 툴바가 잘리지 않는 창의 최소 너비. 주석 목록이 열리면 그만큼 더 필요하다.
    private var minWindowWidth: CGFloat {
        model.document != nil && model.showsAnnotations ? 902 : Self.minWidth
    }

    /// 왼쪽 목록이 기본 너비일 때 툴바가 모두 들어가는 창 너비
    static let minWidth: CGFloat = 752

    var body: some View {
        VStack(spacing: 0) {
            Group {
            if model.document == nil {
                emptyState
            } else {
                EditorSplitView(model: model)
                .overlay {
                    if model.isStraightening {
                        straighteningOverlay
                    }
                }
            }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: minWindowWidth, minHeight: 420)
        .navigationTitle(model.title)
        .sheet(item: Binding(get: { model.cropTarget }, set: { model.cropTarget = $0 })) { entry in
            CropPageSheet(entry: entry, model: model)
        }
        .sheet(isPresented: Binding(get: { model.isResizePresented }, set: { model.isResizePresented = $0 })) {
            PageSizeSheet(model: model)
        }
        .sheet(item: Binding(get: { model.decorationMode }, set: { model.decorationMode = $0 })) { mode in
            PageDecorationSheet(model: model, mode: mode)
        }
        .sheet(isPresented: $showSplit) {
            if let document = model.document {
                SplitPDFSheet(document: document, name: model.fileURL?.deletingPathExtension().lastPathComponent ?? "제목 없음",
                              sourceURL: model.fileURL, protection: model.derivedProtection)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .showPDFSplit)) { notification in
            if let target = notification.object as? PDFEditorModel, target === model, model.document != nil { showSplit = true }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first(where: { $0.pathExtension.lowercased() == "pdf" }) else { return false }
            model.requestOpen(url)
            return true
        }
        .hideSystemTextFormattingMenu()
    }

    private var straighteningOverlay: some View {
        ZStack {
            Color.black.opacity(0.18)
            VStack(spacing: 12) {
                ProgressView()
                    .controlSize(.large)
                Text(model.straighteningLabel)
                    .font(.headline)
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 22)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        }
        .allowsHitTesting(true)
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "doc.richtext")
                .font(.system(size: 56))
                .foregroundStyle(.secondary)
            Text("PDF 파일을 열거나 이 창으로 끌어다 놓으세요")
                .font(.title3)
            HStack(spacing: 12) {
                Button("PDF 열기…") { model.presentOpenPanel() }
                    .keyboardShortcut(.defaultAction)
                    .featureTooltip("PDF 열기 (⌘O)\n편집할 PDF 파일을 선택합니다.")
                Button("새 PDF 만들기") { model.requestNewDocument() }
                    .featureTooltip("새 PDF 만들기 (⌘N)\n흰색 A4 페이지 한 장으로 시작합니다.")
            }
            .controlSize(.large)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// 왼쪽 패널, 본문, 주석 목록을 나란히 놓고 구분선으로 너비를 조절하게 한다.
/// SwiftUI의 HSplitView는 처음 너비를 정할 수 없고, 칸을 빼고 넣으면 예외가 나거나 예전 최소 너비가 남는다.
/// AppKit의 분할 화면으로 칸을 접고 펴면 이런 문제가 없고, 다시 열 때 너비도 그대로 돌아온다.
private struct EditorSplitView: NSViewControllerRepresentable {
    let model: PDFEditorModel

    func makeNSViewController(context: Context) -> EditorSplitViewController {
        EditorSplitViewController(model: model)
    }

    func updateNSViewController(_ controller: EditorSplitViewController, context: Context) {
        controller.show(sidebar: model.showsSidebar, annotations: model.showsAnnotations)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsViewController: EditorSplitViewController, context: Context) -> CGSize? {
        // 받은 자리를 그대로 채운다. 최소 크기는 ContentView가 정한다.
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: ContentView.minWidth, height: 420))
    }
}

private final class EditorSplitViewController: NSSplitViewController {
    private static let sidebarWidth: CGFloat = 180
    private let sidebar: NSSplitViewItem
    private let annotations: NSSplitViewItem
    private var isPositioned = false

    init(model: PDFEditorModel) {
        func item(_ view: some View, width: ClosedRange<CGFloat>? = nil) -> NSSplitViewItem {
            let controller = NSHostingController(rootView: view)
            // 너비 범위는 아래에서 직접 정한다.
            controller.sizingOptions = []
            let item = NSSplitViewItem(viewController: controller)
            if let width {
                item.minimumThickness = width.lowerBound
                item.maximumThickness = width.upperBound
            }
            item.collapseBehavior = .preferResizingSiblingsWithFixedSplitView
            return item
        }
        // 처음 배치가 끝날 때까지 기본 너비로 묶어, 다른 너비로 보였다가 바뀌지 않게 한다.
        sidebar = item(LeftSidebar(model: model), width: Self.sidebarWidth...Self.sidebarWidth)
        annotations = item(AnnotationsPane(model: model), width: 200...360)
        let page = item(PagePane(model: model))
        page.minimumThickness = DetailToolbar.minWidth
        // 창 크기가 바뀌면 본문만 늘고 줄어, 양옆 패널은 사용자가 정한 너비를 지킨다.
        page.holdingPriority = .defaultLow - 1
        super.init(nibName: nil, bundle: nil)
        // 기본 구분선은 너무 얇아 마우스로 잡기 어려우므로, 손잡이가 있는 넓은 구분선을 쓴다.
        splitView.dividerStyle = .paneSplitter
        splitView.isVertical = true
        splitViewItems = [sidebar, page, annotations]
        annotations.isCollapsed = !model.showsAnnotations
        sidebar.isCollapsed = !model.showsSidebar
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func viewDidLayout() {
        super.viewDidLayout()
        guard !isPositioned, splitView.bounds.width >= ContentView.minWidth else { return }
        isPositioned = true
        Task { [weak self] in
            // 배치가 끝난 뒤 구분선 위치를 기록하고 나서 범위를 풀어야 기본 너비가 유지된다.
            await Task.yield()
            guard let self else { return }
            if !self.sidebar.isCollapsed { self.splitView.setPosition(Self.sidebarWidth, ofDividerAt: 0) }
            self.sidebar.minimumThickness = 120
            self.sidebar.maximumThickness = 420
        }
    }

    func show(sidebar showsSidebar: Bool, annotations showsAnnotations: Bool) {
        if sidebar.isCollapsed == showsSidebar { sidebar.isCollapsed = !showsSidebar }
        if annotations.isCollapsed == showsAnnotations { annotations.isCollapsed = !showsAnnotations }
    }

    /// 접은 칸의 구분선은 숨긴다. 기본 동작은 굵은 구분선을 창 가장자리에 남긴다.
    override func splitView(_ splitView: NSSplitView, shouldHideDividerAt dividerIndex: Int) -> Bool {
        dividerIndex == 0 ? sidebar.isCollapsed : annotations.isCollapsed
    }
}

/// 가운데 칸: 도구 막대, 찾기, PDF 화면, 아래쪽 바
private struct PagePane: View {
    let model: PDFEditorModel

    var body: some View {
        VStack(spacing: 0) {
            DetailToolbar(model: model)
            Divider()
            if model.isFindPresented {
                FindBar(model: model)
                Divider()
            }
            PDFKitView(pdfView: model.pdfView)
            Divider()
            ZoomBar(model: model)
        }
    }
}

/// 오른쪽 칸. 닫혀 있는 동안에는 주석을 모으지 않는다.
private struct AnnotationsPane: View {
    let model: PDFEditorModel

    var body: some View {
        if model.showsAnnotations {
            AnnotationListPanel(model: model)
        }
        else {
            Color.clear
        }
    }
}

/// 본문 검색 칸. ⌘F로 열고, Return은 다음 일치, Esc는 닫기.
private struct FindBar: View {
    /// 화면과 기능에서 사용하는 PDF 편집 상태다.
    let model: PDFEditorModel
    @FocusState private var focused: Bool
    /// 모델과 왕복하면 입력 중이던 뒷글자가 잘리므로, 칸의 글자는 여기에 둔다.
    @State private var query = ""

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            HStack(spacing: 4) {
                TextField("페이지에서 찾기", text: $query)
                    .textFieldStyle(.plain)
                    .featureTooltip("검색어 입력\n찾을 글자를 입력합니다. Return으로 다음 결과로 이동합니다.")
                    .focused($focused)
                    .onSubmit { model.findNext() }
                    .onExitCommand { model.closeFind() }
                    .onChange(of: query) { _, newValue in
                        model.updateFindQuery(newValue)
                    }
                if !query.isEmpty {
                    Button {
                        query = ""
                        focused = true
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .featureTooltip("검색어 지우기\n입력한 검색어를 지웁니다.")
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 5)
                    .fill(Color(nsColor: .textBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5)
                    .strokeBorder(Color(nsColor: .separatorColor))
            )
            .frame(minWidth: 160)

            Text(status)
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .fixedSize()
                .frame(minWidth: 64, alignment: .trailing)

            Button { model.findPrevious() } label: {
                Image(systemName: "chevron.up")
            }
            .disabled(model.findMatchCount == 0)
            .featureTooltip("이전 찾기 (⇧⌘G)\n이전 검색 결과로 이동합니다.")

            Button { model.findNext() } label: {
                Image(systemName: "chevron.down")
            }
            .disabled(model.findMatchCount == 0)
            .featureTooltip("다음 찾기 (⌘G)\n다음 검색 결과로 이동합니다.")

            Button { model.closeFind() } label: {
                Image(systemName: "xmark")
            }
            .featureTooltip("찾기 닫기\n검색창을 닫습니다.")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.bar)
        .onAppear {
            query = model.findQuery
            focused = true
        }
        .onChange(of: model.findFocusToken) { _, _ in
            focused = false
            Task { @MainActor in
                focused = true
            }
        }
    }

    private var status: String {
        if let progress = model.searchProgress { return progress }
        if model.isSearching { return "검색 중" }
        if model.findQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "" }
        if model.findMatchCount == 0 { return "없음" }
        return "\(model.findMatchPosition + 1) / \(model.findMatchCount)"
    }
}
