import AppKit
import Observation
import PDFKit
import SwiftUI

/// 여러 장짜리 PDF를 추가할 때, 넣을 페이지를 미리 보면서 고르는 창.
/// 처음에는 모든 페이지가 선택되어 있고, 썸네일을 눌러 개별로 선택/해제할 수 있다.
enum PDFPagePicker {
    /// 선택한 페이지 인덱스(0부터, 오름차순). 취소하면 nil.
    @MainActor
    static func run(document: PDFDocument, fileName: String) -> [Int]? {
        let state = PagePickerState(pageCount: document.pageCount)

        let alert = NSAlert()
        alert.messageText = "추가할 페이지를 선택하세요"
        alert.informativeText = "“\(fileName)” — 총 \(document.pageCount)페이지. 기본으로 전체가 선택되어 있습니다."
        let addButton = alert.addButton(withTitle: "추가")
        alert.addButton(withTitle: "취소")

        let hosting = NSHostingView(rootView: PagePickerView(document: document, state: state))
        hosting.frame = NSRect(x: 0, y: 0, width: 560, height: 400)
        alert.accessoryView = hosting

        // 아무 페이지도 선택하지 않으면 추가할 수 없다.
        state.onCountChange = { count in addButton.isEnabled = count > 0 }

        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return state.selected.sorted()
    }
}

@MainActor @Observable
final class PagePickerState {
    let pageCount: Int
    private(set) var selected: Set<Int>

    @ObservationIgnored var onCountChange: ((Int) -> Void)?

    init(pageCount: Int) {
        self.pageCount = pageCount
        self.selected = Set(0..<pageCount)  // 기본: 전체 선택
    }

    func toggle(_ index: Int) {
        if selected.contains(index) { selected.remove(index) } else { selected.insert(index) }
        onCountChange?(selected.count)
    }

    func selectAll() {
        selected = Set(0..<pageCount)
        onCountChange?(selected.count)
    }

    func deselectAll() {
        selected = []
        onCountChange?(selected.count)
    }
}

private struct PagePickerView: View {
    let document: PDFDocument
    let state: PagePickerState

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("\(state.selected.count) / \(state.pageCount) 페이지 선택됨")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Spacer()
                Button("전체 선택") { state.selectAll() }
                    .disabled(state.selected.count == state.pageCount)
                Button("전체 해제") { state.deselectAll() }
                    .disabled(state.selected.isEmpty)
            }

            ScrollView {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 110, maximum: 130), spacing: 12)],
                    spacing: 14
                ) {
                    ForEach(0..<state.pageCount, id: \.self) { index in
                        if let page = document.page(at: index) {
                            PageChoiceCell(
                                page: page, number: index + 1,
                                isSelected: state.selected.contains(index)
                            ) {
                                state.toggle(index)
                            }
                        }
                    }
                }
                .padding(12)
            }
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3)))
        }
        .frame(width: 560, height: 400)
    }
}

private struct PageChoiceCell: View {
    let page: PDFPage
    let number: Int
    let isSelected: Bool
    let toggle: () -> Void

    @State private var image: NSImage?

    var body: some View {
        VStack(spacing: 4) {
            ZStack(alignment: .topTrailing) {
                Group {
                    if let image {
                        // 흰 배경과 그림자는 페이지 이미지에만 붙인다. (칸 전체가 아니라)
                        Image(nsImage: image)
                            .resizable()
                            .scaledToFit()
                            .background(.white)
                            .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
                    } else {
                        Rectangle().fill(.quaternary)
                    }
                }
                .frame(width: 100, height: 130)
                .opacity(isSelected ? 1 : 0.45)

                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    .background(Circle().fill(.white).padding(2))
                    .offset(x: 6, y: -6)
            }
            .padding(6)
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(Color.accentColor, lineWidth: isSelected ? 2 : 0)
            )

            Text("\(number)")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: toggle)
        .task {
            image = Self.render(page)
        }
    }

    private static func render(_ page: PDFPage) -> NSImage {
        var size = page.bounds(for: .cropBox).size
        if page.rotation % 180 != 0 {
            size = CGSize(width: size.height, height: size.width)
        }
        let width: CGFloat = 220
        let scale = width / max(size.width, 1)
        return page.thumbnail(
            of: CGSize(width: width, height: max((size.height * scale).rounded(), 1)),
            for: .cropBox)
    }
}
