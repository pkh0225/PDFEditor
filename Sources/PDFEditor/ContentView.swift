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
        model.document != nil && model.showsAnnotations ? 890 : Self.minWidth
    }

    /// 왼쪽 목록이 기본 너비일 때 툴바가 모두 들어가는 창 너비
    static let minWidth: CGFloat = 740

    var body: some View {
        VStack(spacing: 0) {
            documentToolbar
            Divider()
            Group {
            if model.document == nil {
                emptyState
            } else {
                // HSplitView: 가운데 구분선을 드래그해 좌우 크기를 조절할 수 있다.
                HSplitView {
                    LeftSidebar(model: model)
                        .modifier(SidebarWidth())

                    VStack(spacing: 0) {
                        DetailToolbar(model: model)
                        if model.isFindPresented {
                            FindBar(model: model)
                            Divider()
                        }
                        PDFKitView(pdfView: model.pdfView)
                        Divider()
                        ZoomBar(model: model)
                    }
                    .frame(minWidth: DetailToolbar.minWidth)
                    // 창 크기가 바뀌면 이 영역만 늘고 줄어, 양옆 패널은 사용자가 정한 너비를 지킨다.
                    .layoutPriority(1)
                    if model.showsAnnotations {
                        AnnotationListPanel(model: model)
                            .frame(minWidth: 200, idealWidth: 240, maxWidth: 360)
                    }
                }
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

    private var documentToolbar: some View {
        // 폭이 부족하면 실행 취소/다시 실행의 글자만 숨긴다.
        ViewThatFits(in: .horizontal) {
            documentToolbarRow(showsHistoryTitles: true)
            documentToolbarRow(showsHistoryTitles: false)
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 14)
        .frame(height: 38)
        .background(.bar)
    }

    private func documentToolbarRow(showsHistoryTitles: Bool) -> some View {
        HStack(spacing: 12) {
                Button { model.requestNewDocument() } label: {
                    Label("새로 만들기", systemImage: "doc.badge.plus")
                }
                .featureTooltip("새 PDF 만들기 (⌘N)\n흰색 A4 페이지 한 장으로 새 문서를 시작합니다.")

                Button { model.presentOpenPanel() } label: {
                    Label("열기", systemImage: "folder")
                }
                .featureTooltip("PDF 열기 (⌘O)\n컴퓨터에서 편집할 PDF를 선택합니다.")

                Divider().frame(height: 20)

                if showsHistoryTitles {
                    historyButtons
                }
                else {
                    historyButtons.labelStyle(.iconOnly)
                }
            Spacer()
                Button { model.save() } label: {
                    Label("저장", systemImage: "square.and.arrow.down")
                }
                .disabled(!model.canSave)
                .featureTooltip("저장 (⌘S)\n편집한 문서를 새 이름으로 저장하거나 원본에 덮어씁니다.")

                Button { model.exportPagesAsImages() } label: {
                    Label("이미지로 저장", systemImage: "photo.on.rectangle")
                }
                .disabled(model.document == nil)
                .featureTooltip("페이지를 이미지로 저장 (⇧⌘E)\n페이지를 골라 JPG 파일로 저장합니다.")

                Button { model.exportPagesAsPDF() } label: {
                    Label("PDF로 저장", systemImage: "doc.on.doc")
                }
                .disabled(model.document == nil)
                .featureTooltip("선택한 페이지를 PDF로 저장 (⌘E)\n고른 페이지만 새 PDF 파일로 저장합니다.")
                Button { showSplit = true } label: {
                    Label("자동 분할", systemImage: "scissors")
                }
                .disabled(model.document == nil)
                .featureTooltip("PDF 자동 분할\n지정한 페이지 수마다 새 PDF를 만듭니다.")
        }
    }

    @ViewBuilder
    private var historyButtons: some View {
        Button { model.undo() } label: {
            Label("실행 취소", systemImage: "arrow.uturn.backward")
        }
        .disabled(!model.canUndo)
        .featureTooltip("실행 취소 (⌘Z)\n마지막 편집을 되돌립니다.")

        Button { model.redo() } label: {
            Label("다시 실행", systemImage: "arrow.uturn.forward")
        }
        .disabled(!model.canRedo)
        .featureTooltip("다시 실행 (⇧⌘Z)\n되돌린 편집을 다시 적용합니다.")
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

/// 왼쪽 칸의 너비 범위. HSplitView는 idealWidth를 따르지 않고 처음에 최소나 최대 너비로 배치하므로,
/// 처음 배치가 끝날 때까지 기본 너비로 묶어 다른 너비로 보였다가 바뀌지 않게 한다.
private struct SidebarWidth: ViewModifier {
    private static let initialWidth: CGFloat = 180
    @State private var isPositioned = false

    func body(content: Content) -> some View {
        content
            .frame(minWidth: isPositioned ? 120 : Self.initialWidth, idealWidth: Self.initialWidth,
                   maxWidth: isPositioned ? 420 : Self.initialWidth)
            .background(InitialSplitWidth(width: Self.initialWidth) { isPositioned = true })
    }
}

/// HSplitView 왼쪽 칸의 처음 너비를 맞춘다. 창이 처음 자리를 잡은 뒤 한 번만 적용한다.
private struct InitialSplitWidth: NSViewRepresentable {
    let width: CGFloat
    /// 너비를 맞춘 뒤 호출한다. 분할 뷰를 찾지 못해도 호출해 너비 제한이 남지 않게 한다.
    let onFinish: () -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        Task { @MainActor in
            // 창이 화면에 올라와 분할 뷰가 크기를 잡은 뒤에 옮긴다.
            try? await Task.sleep(for: .milliseconds(50))
            defer { onFinish() }
            var current: NSView? = view
            while let node = current, !(node is NSSplitView) {
                current = node.superview
            }
            guard let split = current as? NSSplitView else { return }
            // 기본 구분선은 너무 얇아 마우스로 잡기 어려우므로, 손잡이가 있는 넓은 구분선을 쓴다.
            split.dividerStyle = .paneSplitter
            split.setPosition(width, ofDividerAt: 0)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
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
                .frame(width: 64, alignment: .trailing)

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
        if model.isSearching { return "검색 중" }
        if model.findQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "" }
        if model.findMatchCount == 0 { return "없음" }
        return "\(model.findMatchPosition + 1) / \(model.findMatchCount)"
    }
}
