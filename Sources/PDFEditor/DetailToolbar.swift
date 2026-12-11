import SwiftUI

/// 오른쪽 상세 화면 위쪽 툴바:
/// 페이지 이동 · 확대/축소 · 화면 맞춤 · 회전 · 텍스트/손글씨 도구 · 실행 취소/다시 실행
struct DetailToolbar: View {
    let model: PDFEditorModel

    @State private var pageText = ""
    @State private var zoomText = ""
    @State private var showStylePopover = false

    var body: some View {
        HStack(spacing: 14) {
            Spacer(minLength: 0)
            pageControls
            separator
            zoomControls
            separator
            viewControls
            separator
            toolControls
            separator
            historyControls
            Spacer(minLength: 0)
            // 맨 오른쪽 끝: 인쇄
            iconButton("printer", help: "인쇄 (⌘P)") { model.printDocument() }
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity)
        .frame(height: 40)
        .background(.bar)
    }

    // MARK: - 페이지 번호

    private var pageControls: some View {
        HStack(spacing: 6) {
            TextField("", text: $pageText)
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.center)
                .frame(width: 46)
                .onSubmit(commitPage)
                .help("이동할 페이지 번호를 입력하고 Return")
            Text("/ \(model.entries.count)")
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .onChange(of: model.selectedIndex, initial: true) { _, newValue in
            pageText = newValue.map { String($0 + 1) } ?? ""
        }
    }

    private func commitPage() {
        if let number = Int(pageText.filter(\.isNumber)) {
            model.goToPage(number: number)
        }
        // 입력값 대신 실제 현재 페이지로 되돌려 표시
        pageText = model.selectedIndex.map { String($0 + 1) } ?? ""
    }

    // MARK: - 확대/축소

    private var zoomControls: some View {
        HStack(spacing: 6) {
            iconButton("minus", help: "축소") { model.zoomOut() }
            TextField("", text: $zoomText)
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.center)
                .frame(width: 64)
                .onSubmit(commitZoom)
                .help("배율(%)을 입력하고 Return")
            iconButton("plus", help: "확대") { model.zoomIn() }
        }
        .onChange(of: model.zoomPercent, initial: true) { _, newValue in
            zoomText = "\(newValue)%"
        }
    }

    private func commitZoom() {
        if let percent = Int(zoomText.filter(\.isNumber)), percent > 0 {
            model.setZoomPercent(percent)
        }
        zoomText = "\(model.zoomPercent)%"
    }

    // MARK: - 보기 / 회전

    private var viewControls: some View {
        HStack(spacing: 6) {
            iconButton("rectangle.expand.vertical", help: "창 너비에 맞추기 (기본)", isOn: model.isFitToWindow) { model.fitToWindow() }
            iconButton("rotate.left", help: "현재 페이지를 왼쪽으로 90° 회전") { model.rotateCurrentPage(left: true) }
            iconButton("rotate.right", help: "현재 페이지를 오른쪽으로 90° 회전") { model.rotateCurrentPage() }
        }
    }

    // MARK: - 텍스트 / 손글씨

    private var toolControls: some View {
        HStack(spacing: 6) {
            iconButton("textformat.size", help: "텍스트 추가: 클릭한 위치에 글자를 넣습니다", isOn: model.tool == .text) {
                model.toggleTool(.text)
            }
            iconButton("signature", help: "손글씨: 마우스로 드래그해서 그립니다", isOn: model.tool == .draw) {
                model.toggleTool(.draw)
            }
            styleButton
        }
    }

    // MARK: - 색 / 크기 (새로 만들 때의 기본값)

    /// 새로 만들 텍스트/손글씨의 기본 색·크기를 고르는 버튼.
    /// 이미 만든 주석에는 영향을 주지 않는다. (기존 주석은 더블클릭으로 수정)
    private var styleButton: some View {
        Button {
            showStylePopover.toggle()
        } label: {
            Circle()
                .fill(Color(nsColor: model.defaultColorForCurrentTool))
                .overlay(Circle().stroke(Color.secondary.opacity(0.7), lineWidth: 1))
                .frame(width: 16, height: 16)
                .frame(width: 28, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("새로 만들 텍스트/손글씨의 기본 색과 크기 (이미 만든 주석은 더블클릭해서 수정)")
        .popover(isPresented: $showStylePopover, arrowEdge: .bottom) {
            StylePopover(model: model)
        }
    }

    // MARK: - 실행 취소 / 다시 실행

    private var historyControls: some View {
        HStack(spacing: 6) {
            iconButton("arrow.uturn.backward", help: "실행 취소 (⌘Z)") { model.undo() }
                .disabled(!model.canUndo)
            iconButton("arrow.uturn.forward", help: "다시 실행 (⇧⌘Z)") { model.redo() }
                .disabled(!model.canRedo)
        }
    }

    // MARK: - 공용

    private var separator: some View {
        Divider().frame(height: 20)
    }

    private func iconButton(
        _ systemName: String,
        help: String,
        isOn: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 14, weight: .regular))
                .frame(width: 28, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(isOn ? Color.accentColor.opacity(0.28) : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

/// 새로 만들 텍스트/손글씨의 기본 색과 크기(글자 크기 / 선 굵기)를 고르는 팝오버
private struct StylePopover: View {
    let model: PDFEditorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("새로 만들 때의 기본값")
                .font(.headline)
            Text("이미 만든 텍스트/손글씨는 바뀌지 않습니다. 기존 주석은 더블클릭해서 수정하세요.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            section(
                title: "텍스트", sizeTitle: "글자 크기 (pt)",
                color: model.textColor, size: model.textSize, sizes: AnnotationFactory.textSizes,
                target: .text)

            Divider()

            section(
                title: "손글씨", sizeTitle: "선 굵기 (pt)",
                color: model.inkColor, size: model.inkWidth, sizes: AnnotationFactory.inkWidths,
                target: .ink)
        }
        .padding(16)
        .frame(width: 290)
    }

    private func section(
        title: String, sizeTitle: String,
        color: NSColor, size: CGFloat, sizes: [CGFloat], target: StyleTarget
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline.weight(.semibold))

            HStack(spacing: 8) {
                ForEach(AnnotationFactory.palette.indices, id: \.self) { index in
                    swatch(AnnotationFactory.palette[index], selected: color, target: target)
                }
            }

            Text(sizeTitle).font(.caption).foregroundStyle(.secondary)
            Picker("", selection: Binding(
                get: { size },
                set: { model.setDefaultStyle(for: target, size: $0) }
            )) {
                ForEach(sizes, id: \.self) { value in
                    Text(value == value.rounded() ? String(Int(value)) : String(format: "%.1f", value)).tag(value)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
    }

    private func swatch(_ item: (name: String, color: NSColor), selected: NSColor, target: StyleTarget) -> some View {
        let isSelected = AnnotationFactory.isSame(item.color, selected)
        return Button {
            model.setDefaultStyle(for: target, color: item.color)
        } label: {
            Circle()
                .fill(Color(nsColor: item.color))
                .frame(width: 22, height: 22)
                .overlay(Circle().stroke(Color.secondary.opacity(0.5), lineWidth: 0.5))
                .overlay(
                    Circle()
                        .stroke(Color.accentColor, lineWidth: 2)
                        .padding(-3)
                        .opacity(isSelected ? 1 : 0)
                )
        }
        .buttonStyle(.plain)
        .help(item.name)
    }
}
