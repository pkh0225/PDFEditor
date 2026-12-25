import SwiftUI

/// PDF 화면 아래쪽 바: (왼쪽 패널을 닫았을 때) 페이지 번호 · 맞춤 · 두 쪽 보기 · 확대/축소 · 배율 입력
struct ZoomBar: View {
    /// 화면과 기능에서 사용하는 PDF 편집 상태다.
    let model: PDFEditorModel

    @State private var zoomText = ""

    var body: some View {
        HStack(spacing: 6) {
            if !model.showsSidebar {
                PageNumberField(model: model)
            }
            Spacer(minLength: 0)
            fitButton
            ToolbarIconButton(systemName: "rectangle.split.2x1", help: "두 쪽 보기\n두 페이지를 나란히 보여 줍니다. 다시 누르면 한 쪽씩 보여 줍니다.", isOn: model.isTwoPage) {
                model.setTwoPage(!model.isTwoPage)
            }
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

    /// 그림과 설명은 다음에 누르면 적용될 맞춤을 보여 준다.
    private var fitButton: some View {
        let isPageNext = model.isNextFitPage
        return ToolbarIconButton(
            systemName: isPageNext ? "arrow.up.left.and.arrow.down.right" : "arrow.left.and.right",
            help: isPageNext ? "페이지 맞춤 (⌘\\)\n페이지 전체가 창에 들어오도록 배율을 맞춥니다."
                             : "너비 맞춤 (⌘\\)\n가장 넓은 페이지가 창 너비를 채우도록 배율을 맞춥니다.",
            isOn: model.fit != .none) { model.toggleFit() }
    }

    private func commitZoom() {
        if let percent = Int(zoomText.filter(\.isNumber)), percent > 0 {
            model.setZoomPercent(percent)
        }
        zoomText = "\(model.zoomPercent)%"
        // 입력이 끝나면 본문으로 돌아가, 이어서 누른 ⌘Z와 방향키가 문서에 듣게 한다.
        model.focusDocument()
    }
}
