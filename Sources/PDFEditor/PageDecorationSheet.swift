import SwiftUI

/// 워터마크와 페이지 번호 추가 모드를 구분한다.
enum PageDecorationMode: String, Identifiable {
    case watermark, number
    var id: Self { self }
}

/// 워터마크 또는 페이지 번호를 한 번에 추가한다.
struct PageDecorationSheet: View {
    /// 화면과 기능에서 사용하는 PDF 편집 상태다.
    let model: PDFEditorModel
    let mode: PageDecorationMode
    @Environment(\.dismiss) private var dismiss
    @State private var text = "초안"
    @State private var size = "48"
    @State private var opacity = 0.3
    @State private var start = "1"
    @State private var allPages = true

    private var valid: Bool {
        guard let size = Double(size), size.isFinite, size >= 1, size <= 300,
              let start = Int(start), start > 0, start <= 1_000_000 else { return false }
        return mode == .number || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(mode == .watermark ? "워터마크 추가" : "페이지 번호 추가").font(.title2.bold())
            if mode == .watermark {
                TextField("워터마크 글자", text: $text)
                HStack {
                    Text("불투명도")
                    Slider(value: $opacity, in: 0.05...1)
                    Text("\(Int(opacity * 100))% ").monospacedDigit()
                }
            }
            else {
                TextField("시작 번호", text: $start)
                Text("번호는 페이지 아래쪽 가운데에 추가됩니다.").foregroundStyle(.secondary)
            }
            TextField("글자 크기 (pt)", text: $size)
            Toggle("모든 페이지에 적용", isOn: $allPages)
            HStack {
                Spacer()
                Button("취소") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("추가") {
                    if let size = Double(size), let start = Int(start) {
                        model.addPageDecoration(mode, text: text, size: size, opacity: mode == .watermark ? opacity : 1,
                                                start: start, allPages: allPages)
                    }
                    dismiss()
                }
                .disabled(!valid)
                .keyboardShortcut(.defaultAction)
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(20)
        .frame(width: 400)
        .onAppear {
            if mode == .number {
                size = "12"
                opacity = 1
            }
        }
    }
}
