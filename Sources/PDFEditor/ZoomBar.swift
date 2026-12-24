import SwiftUI

/// PDF 화면 아래쪽 바: 창 너비 맞추기 · 확대/축소 · 배율 입력
struct ZoomBar: View {
    /// 화면과 기능에서 사용하는 PDF 편집 상태다.
    let model: PDFEditorModel

    @State private var zoomText = ""

    var body: some View {
        HStack(spacing: 6) {
            Spacer(minLength: 0)
            ToolbarIconButton(systemName: "rectangle.expand.vertical", help: "창 너비에 맞추기\n현재 페이지가 창 너비를 채우도록 배율을 맞춥니다.", isOn: model.isFitToWindow) { model.fitToWindow() }
            Divider()
                .frame(height: 16)
                .padding(.horizontal, 4)
            ToolbarIconButton(systemName: "minus", help: "축소\n페이지를 더 작게 표시합니다.") { model.zoomOut() }
            Slider(value: Binding(
                get: { model.zoomSliderPosition },
                set: { model.zoomSliderPosition = $0 }
            ))
            .controlSize(.small)
            .frame(width: 120)
            .accessibilityLabel("확대/축소")
            .accessibilityValue("\(model.zoomPercent)%")
            .featureTooltip("확대/축소\n오른쪽으로 밀면 확대, 왼쪽으로 밀면 축소합니다.")
            ToolbarIconButton(systemName: "plus", help: "확대\n페이지를 더 크게 표시합니다.") { model.zoomIn() }
            TextField("", text: $zoomText)
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.center)
                .frame(width: 64)
                .onSubmit(commitZoom)
                .featureTooltip("배율 입력\n배율(%)을 입력하고 Return을 누릅니다.")
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity)
        .frame(height: 32)
        .background(.bar)
        .onChange(of: model.zoomPercent, initial: true) { _, newValue in
            zoomText = "\(newValue)%"
        }
    }

    private func commitZoom() {
        if let percent = Int(zoomText.filter(\.isNumber)), percent > 0 {
            model.setZoomPercent(percent)
        }
        zoomText = "\(model.zoomPercent)%"
        // 입력이 끝나면 칸에서 커서를 빼, 이어서 누른 ⌘Z가 문서 편집을 취소하게 한다.
        model.pdfView.window?.makeFirstResponder(nil)
    }
}
