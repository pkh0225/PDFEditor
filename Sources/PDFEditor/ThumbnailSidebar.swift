import AppKit
import PDFKit
import SwiftUI

/// 왼쪽 썸네일 목록. 행을 우클릭하면 삭제/추가/회전 메뉴가 나타난다.
/// ⌘클릭·⇧클릭으로 여러 장을 고르면 삭제·회전·이동이 고른 페이지 모두에 적용된다.
struct ThumbnailSidebar: View {
    /// 화면과 기능에서 사용하는 PDF 편집 상태다.
    let model: PDFEditorModel

    var body: some View {
        ScrollViewReader { proxy in
            List(selection: Binding(
                get: { model.selectedIDs },
                set: { model.userSelected($0) }
            )) {
                ForEach(Array(model.entries.enumerated()), id: \.element.id) { index, entry in
                    ThumbnailRow(entry: entry, number: index + 1,
                                 isCurrent: model.selectedID == entry.id,
                                 isSelected: model.selectedIDs.contains(entry.id))
                        .tag(entry.id)
                        .featureTooltip("\(index + 1)페이지\n클릭해서 이동합니다. ⌘클릭으로 추가 선택, ⇧클릭으로 범위 선택, 우클릭으로 편집 메뉴를 엽니다.")
                        .contextMenu { contextMenu(for: entry, index: index) }
                }
                .onMove { model.move(fromOffsets: $0, toOffset: $1) }
            }
            .listStyle(.sidebar)
            // 썸네일 목록에서 Delete 키: 선택된 페이지 삭제 (확인창 표시)
            .onDeleteCommand { model.deleteSelectedPage() }
            .onChange(of: model.selectedID) { _, newValue in
                if let newValue {
                    proxy.scrollTo(newValue)
                }
            }
        }
    }

    @ViewBuilder
    private func contextMenu(for entry: PageEntry, index: Int) -> some View {
        let targets = model.actionTargets(for: entry)
        let many = targets.count > 1

        Button {
            model.addFiles(relativeTo: entry, below: false)
        } label: {
            Label("위에 이미지/PDF 추가…", systemImage: "arrow.up.doc")
        }
        .help("선택한 페이지 앞에 이미지 또는 PDF 페이지를 삽입합니다.")
        Button {
            model.addFiles(relativeTo: entry, below: true)
        } label: {
            Label("아래에 이미지/PDF 추가…", systemImage: "arrow.down.doc")
        }
        .help("선택한 페이지 뒤에 이미지 또는 PDF 페이지를 삽입합니다.")

        Divider()

        Button {
            model.addBlankPage(relativeTo: entry, below: false)
        } label: {
            Label("위에 빈 페이지 추가", systemImage: "doc.badge.plus")
        }
        .help("이 페이지와 같은 크기의 빈 페이지를 앞에 넣습니다.")
        Button {
            model.addBlankPage(relativeTo: entry, below: true)
        } label: {
            Label("아래에 빈 페이지 추가", systemImage: "doc.badge.plus")
        }
        .help("이 페이지와 같은 크기의 빈 페이지를 뒤에 넣습니다.")
        Button {
            model.duplicate(targets)
        } label: {
            Label(many ? "선택한 페이지 복제" : "이 페이지 복제", systemImage: "plus.square.on.square")
        }
        .help("페이지와 주석을 복사해 바로 뒤에 넣습니다.")

        Divider()

        Button {
            model.rotate(targets, left: false)
        } label: {
            Label(many ? "선택한 페이지 오른쪽으로 90° 회전" : "오른쪽으로 90° 회전", systemImage: "rotate.right")
        }
        .help("페이지를 시계 방향으로 90° 돌립니다.")
        Button {
            model.rotate(targets, left: true)
        } label: {
            Label(many ? "선택한 페이지 왼쪽으로 90° 회전" : "왼쪽으로 90° 회전", systemImage: "rotate.left")
        }
        .help("페이지를 반시계 방향으로 90° 돌립니다.")

        Divider()

        Button {
            model.move(targets, .up)
        } label: {
            Label(many ? "선택한 페이지 위로 이동" : "위로 이동", systemImage: "arrow.up")
        }
        .disabled(!model.canMove(targets, .up))
        .help("선택한 페이지를 앞쪽으로 한 칸 옮깁니다.")
        Button {
            model.move(targets, .down)
        } label: {
            Label(many ? "선택한 페이지 아래로 이동" : "아래로 이동", systemImage: "arrow.down")
        }
        .disabled(!model.canMove(targets, .down))
        .help("선택한 페이지를 뒤쪽으로 한 칸 옮깁니다.")
        Button {
            model.move(targets, .first)
        } label: {
            Label(many ? "선택한 페이지 맨 앞으로 이동" : "맨 앞으로 이동", systemImage: "arrow.up.to.line")
        }
        .disabled(!model.canMove(targets, .first))
        .help("선택한 페이지를 문서 맨 앞으로 옮깁니다.")
        Button {
            model.move(targets, .last)
        } label: {
            Label(many ? "선택한 페이지 맨 뒤로 이동" : "맨 뒤로 이동", systemImage: "arrow.down.to.line")
        }
        .disabled(!model.canMove(targets, .last))
        .help("선택한 페이지를 문서 맨 뒤로 옮깁니다.")

        Divider()

        Button(role: .destructive) {
            model.delete(targets)
        } label: {
            Label(many ? "선택한 페이지 삭제" : "삭제", systemImage: "trash")
        }
        .disabled(targets.count >= model.entries.count)
        .help("확인 후 선택한 페이지를 삭제합니다. 실행 취소로 복원할 수 있습니다.")
    }
}

/// 현재 페이지와 선택 상태를 썸네일 한 행에 표시한다.
private struct ThumbnailRow: View {
    let entry: PageEntry
    let number: Int
    let isCurrent: Bool
    let isSelected: Bool

    @State private var image: NSImage?

    var body: some View {
        // 회전으로 그림 비율이 바뀌어도 목록 행의 높이는 유지한다.
        VStack(spacing: 4) {
            GeometryReader { geometry in
                let box = entry.page.bounds(for: .cropBox).size
                let pageSize = entry.page.rotation % 180 == 0 ? box : CGSize(width: box.height, height: box.width)
                let scale = min(max(geometry.size.width - 6, 1) / max(pageSize.width, 1),
                                max(geometry.size.height - 6, 1) / max(pageSize.height, 1))
                let size = CGSize(width: max(pageSize.width, 1) * scale, height: max(pageSize.height, 1) * scale)
                ZStack {
                    Rectangle().fill(.white)
                    if let image {
                        Image(nsImage: image).resizable().scaledToFit()
                    }
                }
                .frame(width: size.width, height: size.height)
                .overlay {
                    Rectangle().strokeBorder(isCurrent ? Color.accentColor : isSelected ? Color.accentColor.opacity(0.65) : .clear,
                                             lineWidth: isCurrent ? 3 : 2)
                }
                .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
            }
            .frame(height: 180)
            .frame(maxWidth: .infinity)

            Text("\(number)")
                .font(.caption)
                .fontWeight(isCurrent ? .bold : .regular)
                .foregroundStyle(isCurrent ? Color.white : Color.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(isCurrent ? Color.accentColor : .clear, in: Capsule())
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        // 회전 등으로 revision이 바뀌면 썸네일을 다시 그린다.
        .task(id: entry.revision) {
            // 목록 배치가 끝난 뒤 필요한 썸네일만 생성한다.
            await Task.yield()
            guard !Task.isCancelled else { return }
            image = PageThumbnails.image(for: entry)
        }
    }
}

/// 왼쪽 목록과 페이지 선택 창이 같이 쓰는 썸네일.
enum PageThumbnails {
    static func image(for page: PDFPage) -> NSImage {
        var size = page.bounds(for: .cropBox).size
        if page.rotation % 180 != 0 {
            size = CGSize(width: size.height, height: size.width)
        }
        // 목록을 가장 넓혔을 때(420)도 레티나 화면에서 흐려지지 않을 크기
        let targetWidth: CGFloat = 840
        let scale = targetWidth / max(size.width, 1)
        let thumbSize = CGSize(width: targetWidth, height: max((size.height * scale).rounded(), 1))
        return page.thumbnail(of: thumbSize, for: .cropBox)
    }

    /// 왼쪽 목록에 이미 있는 이미지를 우선 쓰고, 아직 없으면 같은 방식으로 만든다.
    @MainActor
    static func image(for entry: PageEntry) -> NSImage {
        if entry.thumbnailRevision == entry.revision, let thumbnail = entry.thumbnail {
            return thumbnail
        }
        let rendered = image(for: entry.page)
        entry.thumbnail = rendered
        entry.thumbnailRevision = entry.revision
        return rendered
    }
}
