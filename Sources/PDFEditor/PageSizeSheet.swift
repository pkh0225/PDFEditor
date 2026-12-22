import SwiftUI
import PDFKit

/// 선택한 페이지의 용지 크기를 지정한다.
struct PageSizeSheet: View {
    /// 화면과 기능에서 사용하는 PDF 편집 상태다.
    let model: PDFEditorModel
    @Environment(\.dismiss) private var dismiss
    @State private var preset: PaperSize = .a4
    @State private var landscape = false
    @State private var fittingContent = true
    @State private var width = ""
    @State private var height = ""

    private enum PaperSize: String, CaseIterable, Identifiable {
        case a3 = "A3", a4 = "A4", a5 = "A5", letter = "Letter", legal = "Legal", custom = "직접 입력"
        var id: Self { self }
        var millimeters: CGSize? {
            switch self {
            case .a3: return CGSize(width: 297, height: 420)
            case .a4: return CGSize(width: 210, height: 297)
            case .a5: return CGSize(width: 148, height: 210)
            case .letter: return CGSize(width: 215.9, height: 279.4)
            case .legal: return CGSize(width: 215.9, height: 355.6)
            case .custom: return nil
            }
        }
    }

    private var dimensions: CGSize? {
        guard let w = Double(width), let h = Double(height), w.isFinite, h.isFinite,
              w >= 1, h >= 1, w <= 5080, h <= 5080 else { return nil }
        return CGSize(width: w * 72 / 25.4, height: h * 72 / 25.4)
    }

    private var currentSizes: [CGSize] {
        model.resizeTargets.map { entry in
            let size = entry.page.bounds(for: .cropBox).size
            return entry.page.rotation % 180 == 0 ? size : CGSize(width: size.height, height: size.width)
        }
    }

    private var currentSizeDescription: String {
        guard let first = currentSizes.first else { return "선택한 페이지 없음" }
        guard currentSizes.allSatisfy({ abs($0.width - first.width) < 0.5 && abs($0.height - first.height) < 0.5 }) else {
            return "혼합 크기"
        }
        let w = first.width * 25.4 / 72
        let h = first.height * 25.4 / 72
        let match = PaperSize.allCases.first { paper in
            guard let size = paper.millimeters else { return false }
            return (abs(w - size.width) < 0.5 && abs(h - size.height) < 0.5)
                || (abs(w - size.height) < 0.5 && abs(h - size.width) < 0.5)
        }
        let name = match.map { "\($0.rawValue) · " } ?? ""
        let orientation = w > h ? "가로" : "세로"
        return name + String(format: "%.1f × %.1fmm · %@", w, h, orientation)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("페이지 크기 변경").font(.title2.bold())
            Text("선택한 \(model.resizeTargets.count)페이지의 용지 크기를 변경합니다.")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 4) {
                Text("현재 페이지 크기").font(.caption).foregroundStyle(.secondary)
                Text(currentSizeDescription).font(.body.weight(.medium)).monospacedDigit()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Picker("용지", selection: $preset) {
                ForEach(PaperSize.allCases) { Text($0.rawValue).tag($0) }
            }
            .onChange(of: preset) { _, _ in updatePreset() }
            Picker("방향", selection: $landscape) {
                Text("세로").tag(false)
                Text("가로").tag(true)
            }
            .pickerStyle(.segmented)
            .onChange(of: landscape) { _, _ in
                if preset == .custom {
                    if let w = Double(width), let h = Double(height), (w > h) != landscape {
                        let oldWidth = width
                        width = height
                        height = oldWidth
                    }
                }
                else { updatePreset() }
            }
            HStack {
                TextField("너비 (mm)", text: $width)
                Text("×")
                TextField("높이 (mm)", text: $height)
                Text("mm").foregroundStyle(.secondary)
            }
            .textFieldStyle(.roundedBorder)
            Toggle("내용을 용지에 맞춰 크기 조절", isOn: $fittingContent)
            Text(fittingContent
                 ? "내용의 비율을 유지하고 가운데 배치합니다. 주석은 페이지에 합쳐져 개별 편집이 어려울 수 있습니다."
                 : "내용의 크기를 유지합니다. 용지 밖의 내용은 가려질 수 있습니다.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("취소") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("적용") {
                    if let dimensions { model.resizePages(to: dimensions, fittingContent: fittingContent) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(dimensions == nil)
            }
        }
        .padding(20)
        .frame(width: 400)
        .onAppear {
            updatePreset()
        }
    }

    private func updatePreset() {
        guard let size = preset.millimeters else { return }
        width = String(format: "%.1f", landscape ? size.height : size.width)
        height = String(format: "%.1f", landscape ? size.width : size.height)
    }
}
