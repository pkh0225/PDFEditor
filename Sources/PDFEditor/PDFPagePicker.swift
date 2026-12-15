import AppKit
import Observation
import PDFKit
import SwiftUI

/// 여러 장짜리 PDF를 추가할 때, 넣을 페이지를 미리 보면서 고르는 창.
/// 처음에는 모든 페이지가 선택되어 있고, 썸네일을 눌러 개별로 선택/해제할 수 있다.
enum PDFPagePicker {
    /// 선택한 페이지 인덱스(0부터, 오름차순). 취소하면 nil.
    /// `title`과 `confirmTitle`만 바꾸면 추가/이미지 저장이 같은 화면을 쓴다.
    @MainActor
    static func run(
        document: PDFDocument,
        fileName: String,
        title: String = "추가할 페이지를 선택하세요",
        confirmTitle: String = "추가",
        images: [NSImage]? = nil
    ) -> [Int]? {
        let state = PagePickerState(pageCount: document.pageCount)
        let previews = images ?? (0..<document.pageCount).compactMap { document.page(at: $0) }.map { PageThumbnails.image(for: $0) }

        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = "“\(fileName)” — 총 \(document.pageCount)페이지. 기본으로 전체가 선택되어 있습니다."
        let addButton = alert.addButton(withTitle: confirmTitle)
        alert.addButton(withTitle: "취소")

        let hosting = PickerHostingView(rootView: PagePickerView(previews: previews, state: state))
        hosting.frame = NSRect(x: 0, y: 0, width: 560, height: 400)
        alert.accessoryView = hosting

        // 아무 페이지도 선택하지 않으면 추가할 수 없다.
        state.onCountChange = { count in addButton.isEnabled = count > 0 }

        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return state.selected.sorted()
    }
}

/// 알림창이 썸네일 영역 높이를 0으로 줄이지 않도록 고정한다.
private final class PickerHostingView<Content: View>: NSHostingView<Content> {
    override var intrinsicContentSize: NSSize { NSSize(width: 560, height: 400) }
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
    let previews: [NSImage]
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
                    ForEach(previews.indices, id: \.self) { index in
                        PageChoiceCell(
                            image: previews[index], number: index + 1,
                            isSelected: state.selected.contains(index)
                        ) {
                            state.toggle(index)
                        }
                    }
                }
                .padding(12)
            }
            .frame(height: 340)
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3)))
        }
        .frame(width: 560, height: 400)
    }
}

private struct PageChoiceCell: View {
    let image: NSImage
    let number: Int
    let isSelected: Bool
    let toggle: () -> Void

    var body: some View {
        VStack(spacing: 4) {
            ZStack(alignment: .topTrailing) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 100, height: 130)
                    .background(.white)
                    .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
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
    }
}
