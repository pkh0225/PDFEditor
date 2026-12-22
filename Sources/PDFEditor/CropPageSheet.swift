import PDFKit
import SwiftUI

/// 현재 페이지에서 남길 영역을 드래그해 고른다.
struct CropPageSheet: View {
    let entry: PageEntry
    /// 화면과 기능에서 사용하는 PDF 편집 상태다.
    let model: PDFEditorModel
    @Environment(\.dismiss) private var dismiss
    @State private var selection = CGRect(x: 0, y: 0, width: 1, height: 1)
    @State private var dragStart: CGPoint?

    private var crop: CGRect { entry.page.bounds(for: .cropBox) }
    private var displaySize: CGSize {
        entry.page.rotation % 180 == 0 ? crop.size : CGSize(width: crop.height, height: crop.width)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("페이지 자르기").font(.title2.bold())
            Text("미리보기에서 남길 영역을 드래그하세요. 페이지 내용은 삭제되지 않습니다.")
                .foregroundStyle(.secondary)
            GeometryReader { geometry in
                let size = geometry.size
                ZStack(alignment: .topLeading) {
                    Image(nsImage: PageThumbnails.image(for: entry.page))
                        .resizable()
                        .frame(width: size.width, height: size.height)
                    let rect = CGRect(x: selection.minX * size.width, y: selection.minY * size.height,
                                      width: selection.width * size.width, height: selection.height * size.height)
                    Path { path in
                        path.addRect(CGRect(origin: .zero, size: size))
                        path.addRect(rect)
                    }
                    .fill(.black.opacity(0.4), style: FillStyle(eoFill: true))
                    Rectangle().stroke(Color.accentColor, lineWidth: 2)
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 1).onChanged { value in
                    let start = dragStart ?? value.startLocation
                    dragStart = start
                    func unit(_ point: CGPoint) -> CGPoint {
                        CGPoint(x: min(max(point.x / max(size.width, 1), 0), 1),
                                y: min(max(point.y / max(size.height, 1), 0), 1))
                    }
                    let a = unit(start), b = unit(value.location)
                    selection = CGRect(x: min(a.x, b.x), y: min(a.y, b.y),
                                       width: abs(a.x - b.x), height: abs(a.y - b.y))
                }.onEnded { _ in dragStart = nil })
            }
            .aspectRatio(max(displaySize.width, 1) / max(displaySize.height, 1), contentMode: .fit)
            .frame(maxHeight: 420)
            HStack {
                Button("전체 선택") { selection = CGRect(x: 0, y: 0, width: 1, height: 1) }
                Button("원래 용지 크기") {
                    model.cropPage(entry, to: entry.page.bounds(for: .mediaBox))
                    dismiss()
                }
                Spacer()
                Button("취소") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("자르기") {
                    model.cropPage(entry, to: pageRect())
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(selection.width < 0.01 || selection.height < 0.01)
            }
        }
        .padding(20)
        .frame(width: 480)
    }

    /// 화면의 위쪽 기준 좌표를 회전 전 PDF 좌표로 바꾼다.
    private func pageRect() -> CGRect {
        func convert(_ point: CGPoint) -> CGPoint {
            let u = point.x, v = 1 - point.y
            let p: CGPoint
            switch (entry.page.rotation % 360 + 360) % 360 {
            case 90: p = CGPoint(x: 1 - v, y: u)
            case 180: p = CGPoint(x: 1 - u, y: 1 - v)
            case 270: p = CGPoint(x: v, y: 1 - u)
            default: p = CGPoint(x: u, y: v)
            }
            return CGPoint(x: crop.minX + p.x * crop.width, y: crop.minY + p.y * crop.height)
        }
        let a = convert(CGPoint(x: selection.minX, y: selection.minY))
        let b = convert(CGPoint(x: selection.maxX, y: selection.maxY))
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }
}
