import PDFKit
import SwiftUI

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
                        .frame(minWidth: 120, idealWidth: 190, maxWidth: 420)

                    VStack(spacing: 0) {
                        DetailToolbar(model: model)
                        Divider()
                        PDFKitView(pdfView: model.pdfView)
                    }
                    .frame(minWidth: 480)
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
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first(where: { $0.pathExtension.lowercased() == "pdf" }) else { return false }
            model.open(url: url)
            return true
        }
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
