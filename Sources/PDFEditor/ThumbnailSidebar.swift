import AppKit
import PDFKit
import SwiftUI

/// 왼쪽 썸네일 목록. 행을 우클릭하면 삭제/추가/회전 메뉴가 나타난다.
/// ⌘클릭·⇧클릭으로 여러 장을 고르면 삭제·회전·이동이 고른 페이지 모두에 적용된다.
struct ThumbnailSidebar: View {
    let model: PDFEditorModel

    var body: some View {
        ScrollViewReader { proxy in
            List(selection: Binding(
                get: { model.selectedIDs },
                set: { model.userSelected($0) }
            )) {
                ForEach(Array(model.entries.enumerated()), id: \.element.id) { index, entry in
                    ThumbnailRow(entry: entry, number: index + 1)
                        .tag(entry.id)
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
        Button {
            model.addFiles(relativeTo: entry, below: true)
        } label: {
            Label("아래에 이미지/PDF 추가…", systemImage: "arrow.down.doc")
        }

        Divider()

        Button {
            model.addBlankPage(relativeTo: entry, below: false)
        } label: {
            Label("위에 빈 페이지 추가", systemImage: "doc.badge.plus")
        }
        Button {
            model.addBlankPage(relativeTo: entry, below: true)
        } label: {
            Label("아래에 빈 페이지 추가", systemImage: "doc.badge.plus")
        }
        Button {
            model.duplicate(targets)
        } label: {
            Label(many ? "선택한 페이지 복제" : "이 페이지 복제", systemImage: "plus.square.on.square")
        }

        Divider()

        Button {
            model.rotate(targets, left: false)
        } label: {
            Label(many ? "선택한 페이지 오른쪽으로 90° 회전" : "오른쪽으로 90° 회전", systemImage: "rotate.right")
        }
        Button {
            model.rotate(targets, left: true)
        } label: {
            Label(many ? "선택한 페이지 왼쪽으로 90° 회전" : "왼쪽으로 90° 회전", systemImage: "rotate.left")
        }

        Divider()

        Button {
            model.move(targets, .up)
        } label: {
            Label(many ? "선택한 페이지 위로 이동" : "위로 이동", systemImage: "arrow.up")
        }
        .disabled(!model.canMove(targets, .up))
        Button {
            model.move(targets, .down)
        } label: {
            Label(many ? "선택한 페이지 아래로 이동" : "아래로 이동", systemImage: "arrow.down")
        }
        .disabled(!model.canMove(targets, .down))
        Button {
            model.move(targets, .first)
        } label: {
            Label(many ? "선택한 페이지 맨 앞으로 이동" : "맨 앞으로 이동", systemImage: "arrow.up.to.line")
        }
        .disabled(!model.canMove(targets, .first))
        Button {
            model.move(targets, .last)
        } label: {
            Label(many ? "선택한 페이지 맨 뒤로 이동" : "맨 뒤로 이동", systemImage: "arrow.down.to.line")
        }
        .disabled(!model.canMove(targets, .last))

        Divider()

        Button(role: .destructive) {
            model.delete(targets)
        } label: {
            Label(many ? "선택한 페이지 삭제" : "삭제", systemImage: "trash")
        }
        .disabled(targets.count >= model.entries.count)
    }
}

private struct ThumbnailRow: View {
    let entry: PageEntry
    let number: Int

    @State private var image: NSImage?

    var body: some View {
        // 그림의 원래 크기(840)가 목록 너비를 끌고 가지 않도록, 비율만 가진 빈 칸에 그림을 채운다.
        let ratio = image.map { $0.size.width / max($0.size.height, 1) } ?? 0.7
        VStack(spacing: 4) {
            Color.clear
                .aspectRatio(ratio, contentMode: .fit)
                .overlay {
                    if let image {
                        Image(nsImage: image)
                            .resizable()
                            .scaledToFit()
                    } else {
                        Rectangle().fill(.quaternary)
                    }
                }
                // 목록 너비에 맞춰 커지고 작아진다.
                .frame(maxWidth: .infinity)
                .background(.white)
            .shadow(color: .black.opacity(0.35), radius: 2, y: 1)

            Text("\(number)")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        // 회전 등으로 revision이 바뀌면 썸네일을 다시 그린다.
        .task(id: entry.revision) {
            let rendered = PageThumbnails.image(for: entry.page)
            entry.thumbnail = rendered
            entry.thumbnailRevision = entry.revision
            image = rendered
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
