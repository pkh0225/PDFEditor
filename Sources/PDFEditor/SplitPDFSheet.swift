import AppKit
import PDFKit
import SwiftUI

extension Notification.Name {
    static let showPDFSplit = Notification.Name("showPDFSplit")
}

/// 일정 페이지 수마다 PDF 파일을 만든다.
struct SplitPDFSheet: View {
    let document: PDFDocument
    let name: String
    let sourceURL: URL?
    /// 나눈 파일에 걸 보호 상태
    let protection: PDFProtection?
    @Environment(\.dismiss) private var dismiss
    @State private var count = "10"
    @State private var working = false
    @State private var progress = 0
    @State private var result: String?
    @State private var outputFolder: URL?

    private var pagesPerFile: Int? {
        guard let value = Int(count), value > 0 else { return nil }
        return value
    }

    private var fileCount: Int {
        guard let pagesPerFile, document.pageCount > 0 else { return 0 }
        return (document.pageCount - 1) / pagesPerFile + 1
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("PDF 자동 분할").font(.title2.bold())
            Text("전체 \(document.pageCount)페이지").foregroundStyle(.secondary)
            TextField("파일당 페이지 수", text: $count)
                .textFieldStyle(.roundedBorder)
                .disabled(working || result != nil)
            Text("예상 파일 수 \(fileCount)개")
            if working { ProgressView(value: Double(progress), total: Double(max(fileCount, 1))) }
            if let result { Text(result).textSelection(.enabled) }
            HStack {
                Spacer()
                if let outputFolder, result != nil {
                    Button("폴더 열기") { NSWorkspace.shared.open(outputFolder) }
                }
                Button(result == nil ? "취소" : "닫기") { dismiss() }
                    .disabled(working)
                    .keyboardShortcut(.cancelAction)
                if result == nil {
                    Button("폴더 선택 후 분할…") { chooseFolder() }
                        .disabled(pagesPerFile == nil || working)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .frame(width: 400)
        .interactiveDismissDisabled(working)
    }

    /// 분할 결과 폴더를 선택하고 파일 저장을 시작한다.
    private func chooseFolder() {
        guard let pagesPerFile else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "분할"
        panel.directoryURL = sourceURL?.deletingLastPathComponent()
            ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        guard panel.runModal() == .OK, let parent = panel.url else { return }
        working = true
        Task { @MainActor in
            defer { working = false }
            do {
                let folder = try newFolder(in: parent)
                outputFolder = folder
                for start in stride(from: 0, to: document.pageCount, by: pagesPerFile) {
                    let end = start + min(pagesPerFile, document.pageCount - start)
                    let output = PDFDocument()
                    for index in start..<end {
                        guard let page = document.page(at: index) else { throw SplitError.page }
                        let copied = AnnotationFactory.withScreenDrawingVisible(on: page) { page.copy() as? PDFPage }
                        guard let copied else { throw SplitError.page }
                        output.insert(copied, at: output.pageCount)
                    }
                    let url = folder.appendingPathComponent("\(name)_\(start + 1)-\(end).pdf")
                    let data = try PDFProtection.data(from: output, target: protection).data
                    try data.write(to: url, options: .atomic)
                    progress += 1
                    await Task.yield()
                }
                result = "\(progress)개 파일을 저장했습니다.\n\(folder.path)"
            }
            catch {
                result = "\(progress)개 파일을 저장한 뒤 작업이 중단되었습니다.\n\(error.localizedDescription)"
            }
        }
    }

    private func newFolder(in parent: URL) throws -> URL {
        let manager = FileManager.default
        var folder = parent.appendingPathComponent("\(name)_분할", isDirectory: true)
        var suffix = 2
        while manager.fileExists(atPath: folder.path) {
            folder = parent.appendingPathComponent("\(name)_분할_\(suffix)", isDirectory: true)
            suffix += 1
        }
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        return folder
    }

    private enum SplitError: LocalizedError {
        case page
        var errorDescription: String? { "PDF 페이지를 복사할 수 없습니다." }
    }
}
