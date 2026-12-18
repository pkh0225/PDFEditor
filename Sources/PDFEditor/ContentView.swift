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

struct ContentView: View {
    let model: PDFEditorModel

    var body: some View {
        Group {
            if model.document == nil {
                emptyState
            } else {
                // HSplitView: 가운데 구분선을 드래그해 좌우 크기를 조절할 수 있다.
                HSplitView {
                    ThumbnailSidebar(model: model)
                        .frame(minWidth: 120, idealWidth: 180, maxWidth: 420)
                        // HSplitView는 idealWidth를 따르지 않아 처음 너비를 직접 맞춘다.
                        .background(InitialSplitWidth(width: 180))

                    VStack(spacing: 0) {
                        DetailToolbar(model: model)
                        if model.isFindPresented {
                            FindBar(model: model)
                            Divider()
                        }
                        PDFKitView(pdfView: model.pdfView)
                    }
                    .frame(minWidth: 480)
                }
                .overlay {
                    if model.isStraightening {
                        straighteningOverlay
                    }
                }
            }
        }
        .frame(minWidth: 720, minHeight: 420)
        .navigationTitle(model.title)
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Button { model.newBlankDocument() } label: {
                    Label("새로 만들기", systemImage: "doc.badge.plus")
                }
                .help("새 PDF 만들기 (⌘N)")

                Button { model.presentOpenPanel() } label: {
                    Label("열기", systemImage: "folder")
                }
                .help("PDF 열기 (⌘O)")
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button { model.save() } label: {
                    Label("저장", systemImage: "square.and.arrow.down")
                }
                .disabled(!model.canSave)
                .help("저장 (⌘S)")

                Button { model.exportPagesAsImages() } label: {
                    Label("이미지로 저장", systemImage: "photo.on.rectangle")
                }
                .disabled(model.document == nil)
                .help("선택한 페이지를 이미지로 저장 (⇧⌘E)")

                Button { model.exportPagesAsPDF() } label: {
                    Label("PDF로 저장", systemImage: "doc.on.doc")
                }
                .disabled(model.document == nil)
                .help("선택한 페이지를 새 PDF로 저장 (⌘E)")
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first(where: { $0.pathExtension.lowercased() == "pdf" }) else { return false }
            model.open(url: url)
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
                Button("새 PDF 만들기") { model.newBlankDocument() }
            }
            .controlSize(.large)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// HSplitView 왼쪽 칸의 처음 너비를 맞춘다. 창이 처음 자리를 잡은 뒤 한 번만 적용한다.
private struct InitialSplitWidth: NSViewRepresentable {
    let width: CGFloat

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        Task { @MainActor in
            // 창이 화면에 올라와 분할 뷰가 크기를 잡은 뒤에 옮긴다.
            try? await Task.sleep(for: .milliseconds(50))
            var current: NSView? = view
            while let node = current, !(node is NSSplitView) {
                current = node.superview
            }
            (current as? NSSplitView)?.setPosition(width, ofDividerAt: 0)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

/// 본문 검색 칸. ⌘F로 열고, Return은 다음 일치, Esc는 닫기.
private struct FindBar: View {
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
                    .help("검색어 지우기")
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
            .help("이전 찾기 (⇧⌘G)")

            Button { model.findNext() } label: {
                Image(systemName: "chevron.down")
            }
            .disabled(model.findMatchCount == 0)
            .help("다음 찾기 (⌘G)")

            Button { model.closeFind() } label: {
                Image(systemName: "xmark")
            }
            .help("찾기 닫기")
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
        if model.findQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "" }
        if model.findMatchCount == 0 { return "없음" }
        return "\(model.findMatchPosition + 1) / \(model.findMatchCount)"
    }
}
