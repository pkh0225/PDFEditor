import SwiftUI

/// 오른쪽 상세 화면 위쪽 툴바:
/// 페이지 이동 · 확대/축소 · 화면 맞춤 · 회전 · 텍스트/손글씨 도구 · 실행 취소/다시 실행
struct DetailToolbar: View {
    /// 화면과 기능에서 사용하는 PDF 편집 상태다.
    let model: PDFEditorModel

    @State private var pageText = ""
    @State private var zoomText = ""
    @State private var showStylePopover = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Spacer(minLength: 0)
                pageControls
                separator
                zoomControls
                separator
                viewControls
                separator
                historyControls
                Spacer(minLength: 0)
                iconButton("printer", help: "인쇄 (⌘P)\n현재 문서를 인쇄합니다.") { model.printDocument() }
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity)
            .frame(height: 40)

            Divider()

            HStack(spacing: 6) {
                toolControls
                Spacer(minLength: 8)
                iconButton("magnifyingglass", help: "찾기 (⌘F)\n문서에서 글자를 검색합니다.", isOn: model.isFindPresented) {
                    model.toggleFind()
                }
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 36)
        }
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
                .featureTooltip("페이지 이동\n페이지 번호를 입력하고 Return을 누릅니다.")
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
        finishTyping()
    }

    /// 입력이 끝나면 칸에서 커서를 빼, 이어서 누른 ⌘Z가 문서 편집을 취소하게 한다.
    private func finishTyping() {
        model.pdfView.window?.makeFirstResponder(nil)
    }

    // MARK: - 확대/축소

    private var zoomControls: some View {
        HStack(spacing: 6) {
            iconButton("minus", help: "축소\n페이지를 더 작게 표시합니다.") { model.zoomOut() }
            TextField("", text: $zoomText)
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.center)
                .frame(width: 64)
                .onSubmit(commitZoom)
                .featureTooltip("배율 입력\n배율(%)을 입력하고 Return을 누릅니다.")
            iconButton("plus", help: "확대\n페이지를 더 크게 표시합니다.") { model.zoomIn() }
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
        finishTyping()
    }

    // MARK: - 보기 / 회전

    private var viewControls: some View {
        HStack(spacing: 6) {
            iconButton("rectangle.expand.vertical", help: "창 너비에 맞추기\n현재 페이지가 창 너비를 채우도록 배율을 맞춥니다.", isOn: model.isFitToWindow) { model.fitToWindow() }
            iconButton("rotate.left", help: "왼쪽 회전\n현재 페이지 또는 선택한 페이지를 왼쪽으로 90° 돌립니다.") { model.rotateCurrentPage(left: true) }
            iconButton("rotate.right", help: "오른쪽 회전\n현재 페이지 또는 선택한 페이지를 오른쪽으로 90° 돌립니다.") { model.rotateCurrentPage() }
            iconButton("level", help: "기울기 맞추기\n글자가 있는 페이지를 찾아 기울어져 있으면 수평으로 돌립니다.") {
                model.straightenSelectedPages()
            }
            .disabled(model.isStraightening)
            iconButton("crop", help: "페이지 자르기\n현재 페이지에서 표시할 영역을 고릅니다.") {
                if let index = model.selectedIndex { model.cropTarget = model.entries[index] }
            }
            iconButton("aspectratio", help: "페이지 크기 변경\n선택한 페이지의 용지 크기와 방향을 바꿉니다.") {
                model.presentPageResize()
            }
            Menu {
                Button("워터마크…") { model.decorationMode = .watermark }
                Button("페이지 번호…") { model.decorationMode = .number }
            } label: {
                Image(systemName: "number.square")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .featureTooltip("워터마크와 페이지 번호\n여러 페이지에 글자나 번호를 추가합니다.")
            iconButton("list.bullet.rectangle", help: "주석 목록\n주석을 검색하고 위치를 찾아 수정하거나 삭제합니다.", isOn: model.showsAnnotations) {
                model.showsAnnotations.toggle()
            }
        }
    }

    // MARK: - 텍스트 / 손글씨

    private var toolControls: some View {
        HStack(spacing: 6) {
            iconButton("textformat.size", help: "텍스트 추가\n클릭한 위치에 글자를 넣습니다", isOn: model.tool == .text) {
                model.toggleTool(.text)
            }
            iconButton("scribble", help: "손글씨\n마우스로 드래그해서 그립니다", isOn: model.tool == .draw) {
                model.toggleTool(.draw)
            }
            iconButton("line.diagonal", help: "직선\n드래그하면 시작점과 끝점을 잇는 선을 긋습니다", isOn: model.tool == .line) {
                model.toggleTool(.line)
            }
            iconButton("arrow.up.right", help: "화살표\n드래그하면 끝점에 화살촉이 있는 직선을 긋습니다. 안쪽 색은 색 단추의 채우기에서 고릅니다", isOn: model.tool == .arrow) {
                model.toggleTool(.arrow)
            }
            iconButton("rectangle", help: "사각형\n드래그한 두 점을 대각선으로 하는 사각형을 그립니다. 안쪽 색은 색 단추의 채우기에서 고릅니다", isOn: model.tool == .rectangle) {
                model.toggleTool(.rectangle)
            }
            iconButton("app", help: "둥근 사각형\n드래그한 두 점을 대각선으로 하는, 모서리가 둥근 사각형을 그립니다. 안쪽 색은 색 단추의 채우기에서 고릅니다", isOn: model.tool == .roundedRectangle) {
                model.toggleTool(.roundedRectangle)
            }
            iconButton("circle", help: "원\n드래그한 크기의 원을 그립니다. 안쪽 색은 색 단추의 채우기에서 고릅니다", isOn: model.tool == .circle) {
                model.toggleTool(.circle)
            }
            iconButton("oval", help: "타원\n드래그한 두 점을 대각선으로 하는 타원을 그립니다. 안쪽 색은 색 단추의 채우기에서 고릅니다", isOn: model.tool == .ellipse) {
                model.toggleTool(.ellipse)
            }
            iconButton("highlighter", help: "형광펜\n드래그하면 시작점과 끝점을 잇는 직선으로 칠합니다", isOn: model.tool == .highlight) {
                model.toggleTool(.highlight)
            }
            iconButton("underline", help: "밑줄\n드래그하면 시작점과 끝점을 잇는 직선으로 긋습니다", isOn: model.tool == .underline) {
                model.toggleTool(.underline)
            }
            iconButton("note.text", help: "메모\n클릭한 위치에 메모를 넣습니다", isOn: model.tool == .note) {
                model.toggleTool(.note)
            }
            signatureMenu
            iconButton("photo", help: "이미지\n페이지를 한 번 클릭해 올립니다. 모서리로 크기, 위 손잡이로 회전", isOn: model.tool == .image) {
                model.beginImageStamp()
            }
            styleButton
        }
    }

    private var signatureMenu: some View {
        Menu {
            Button("서명 넣기") { model.armSignature(redraw: false) }
            Button("서명 새로 만들기…") { model.armSignature(redraw: true) }
            Button("이미지로 서명 만들기…") { model.armSignature(redraw: true, fromImage: true) }
        } label: {
            Image(systemName: "signature")
                .font(.system(size: 14, weight: .regular))
                .frame(width: 28, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(model.tool == .signature ? Color.accentColor.opacity(0.28) : Color.clear)
                )
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .featureTooltip("서명\n페이지를 한 번 클릭해 넣습니다. 없으면 먼저 그립니다")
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
        .featureTooltip("색과 크기\n새 주석의 기본 색과 크기를 고릅니다. 기존 주석은 더블클릭해서 수정합니다.")
        .popover(isPresented: $showStylePopover, arrowEdge: .bottom) {
            StylePopover(model: model)
        }
    }

    // MARK: - 실행 취소 / 다시 실행

    private var historyControls: some View {
        HStack(spacing: 6) {
            iconButton("arrow.uturn.backward", help: "실행 취소 (⌘Z)\n마지막 편집을 되돌립니다.") { model.undo() }
                .disabled(!model.canUndo)
            iconButton("arrow.uturn.forward", help: "다시 실행 (⇧⌘Z)\n되돌린 편집을 다시 적용합니다.") { model.redo() }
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
        .featureTooltip(help)
    }
}

/// 새로 만들 텍스트/손글씨의 기본 색과 크기(글자 크기 / 선 굵기)를 고르는 팝오버
private struct StylePopover: View {
    /// 화면과 기능에서 사용하는 PDF 편집 상태다.
    let model: PDFEditorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("새로 만들 때의 기본값")
                .font(.headline)
            Text("이미 만든 주석은 바뀌지 않습니다. 기존 주석은 더블클릭해서 수정하세요.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            section(
                title: "텍스트", sizeTitle: "글자 크기 (pt)",
                color: model.textColor, size: model.textSize, sizes: AnnotationFactory.textSizes,
                target: .text)

            Divider()

            section(
                title: "손글씨 / 도형", sizeTitle: "선 굵기 (pt)",
                color: model.inkColor, size: model.inkWidth, sizes: AnnotationFactory.inkWidths,
                target: .ink)

            VStack(alignment: .leading, spacing: 8) {
                Text("채우기 (사각형·둥근 사각형·원·타원·화살표)").font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    fillNone
                    Text("없음").font(.caption).foregroundStyle(.secondary)
                }
                LazyVGrid(columns: swatchColumns, alignment: .leading, spacing: 8) {
                    ForEach(AnnotationFactory.palette.indices, id: \.self) { index in
                        fillSwatch(AnnotationFactory.palette[index])
                    }
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Text("형광펜 / 밑줄 / 메모").font(.subheadline.weight(.semibold))
                LazyVGrid(columns: swatchColumns, alignment: .leading, spacing: 8) {
                    ForEach(AnnotationFactory.palette.indices, id: \.self) { index in
                        swatch(AnnotationFactory.palette[index], selected: model.markupColor, target: .markup)
                    }
                }
            }
        }
        .padding(16)
        .frame(width: 320)
    }

    private func section(
        title: String, sizeTitle: String,
        color: NSColor, size: CGFloat, sizes: [CGFloat], target: StyleTarget
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline.weight(.semibold))

            LazyVGrid(columns: swatchColumns, alignment: .leading, spacing: 8) {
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

    private var swatchColumns: [GridItem] {
        Array(repeating: GridItem(.fixed(28), spacing: 6), count: AnnotationFactory.paletteColumns)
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
        .featureTooltip("\(item.name)\n이 색을 선택합니다.")
    }

    private var fillNone: some View {
        let chosen = model.shapeFillColor == nil
        return Button {
            model.setShapeFill(nil)
        } label: {
            FillNoneMark()
                .frame(width: 22, height: 22)
                .overlay(
                    Circle()
                        .stroke(Color.accentColor, lineWidth: 2)
                        .padding(-3)
                        .opacity(chosen ? 1 : 0)
                )
        }
        .buttonStyle(.plain)
        .featureTooltip("채우지 않음\n도형 안쪽을 투명하게 둡니다.")
    }

    private func fillSwatch(_ item: (name: String, color: NSColor)) -> some View {
        let isSelected = AnnotationFactory.isSame(item.color, model.shapeFillColor)
        return Button {
            model.setShapeFill(item.color)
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
        .featureTooltip("\(item.name)\n이 색을 선택합니다.")
    }
}

/// 채우기 없음. 흰색 견본과 헷갈리지 않게 회색 체크무늬로 표시한다.
private struct FillNoneMark: View {
    var body: some View {
        Canvas { context, size in
            let cell: CGFloat = 4
            let columns = Int(ceil(size.width / cell))
            let rows = Int(ceil(size.height / cell))
            for row in 0..<rows {
                for column in 0..<columns {
                    let dark = (row + column).isMultiple(of: 2)
                    let rect = CGRect(
                        x: CGFloat(column) * cell, y: CGFloat(row) * cell,
                        width: cell, height: cell)
                    context.fill(
                        Path(rect),
                        with: .color(dark ? Color(white: 0.62) : Color(white: 0.88)))
                }
            }
        }
        .clipShape(Circle())
        .overlay(Circle().stroke(Color.secondary.opacity(0.7), lineWidth: 0.8))
    }
}
