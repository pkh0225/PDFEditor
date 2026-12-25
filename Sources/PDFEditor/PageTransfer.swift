import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// 열려 있는 문서들. 탭을 열고 닫으면 메뉴에 바로 반영된다.
@MainActor @Observable
final class OpenDocuments {
    var models: [PDFEditorModel] = []
}

/// 끌고 있는 페이지. 페이지 내용은 담지 않고 어느 문서의 어느 페이지인지만 담는다.
struct PageReference: Codable, Equatable {
    let document: UUID
    let page: UUID
}

/// 썸네일을 다른 문서로 끌어다 놓기
@MainActor
enum PageTransfer {
    static let type = UTType(exportedAs: "com.pkh0225.pdfeditor.page")

    static func provider(for entry: PageEntry, in model: PDFEditorModel) -> NSItemProvider? {
        guard let data = try? JSONEncoder().encode(PageReference(document: model.id, page: entry.id)) else { return nil }
        let provider = NSItemProvider()
        // 이 앱 안에서만 뜻이 있으므로 다른 앱에는 보이지 않게 한다.
        provider.registerDataRepresentation(forTypeIdentifier: type.identifier, visibility: .ownProcess) { completion in
            completion(data, nil)
            return nil
        }
        return provider
    }

    static func references(from providers: [NSItemProvider]) async -> [PageReference] {
        var result: [PageReference] = []
        for provider in providers {
            let data: Data? = await withCheckedContinuation { continuation in
                _ = provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in
                    continuation.resume(returning: data)
                }
            }
            if let data, let reference = try? JSONDecoder().decode(PageReference.self, from: data) { result.append(reference) }
        }
        return result
    }
}

/// 순서를 바꿀 수 있는 SwiftUI 목록은 드래그를 "이동"으로만 내보내 다른 목록이 받지 못한다. 복사도 허용하게 한다.
struct PageDragSource: NSViewRepresentable {
    /// 찾은 목록을 기억할 편집 모델
    let model: PDFEditorModel

    func makeNSView(context: Context) -> NSView {
        let probe = Probe()
        probe.model = model
        return probe
    }
    func updateNSView(_ view: NSView, context: Context) { (view as? Probe)?.apply() }

    private final class Probe: NSView {
        weak var model: PDFEditorModel?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }

        func apply() {
            // 목록이 만들어진 뒤에 찾는다.
            Task { [weak self] in
                await Task.yield()
                guard let self, let table = self.table else { return }
                table.setDraggingSourceOperationMask([.copy, .move], forLocal: true)
                self.model?.thumbnailTable = table
            }
        }

        /// 이 뷰와 같은 자리에 놓인 목록
        private var table: NSTableView? {
            var ancestor = superview
            while let view = ancestor {
                if let table = Self.table(in: view) { return table }
                ancestor = view.superview
            }
            return nil
        }

        private static func table(in view: NSView) -> NSTableView? {
            if let table = view as? NSTableView { return table }
            for child in view.subviews {
                if let table = table(in: child) { return table }
            }
            return nil
        }
    }
}
