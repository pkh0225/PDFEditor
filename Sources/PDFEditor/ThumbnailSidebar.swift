import AppKit
import PDFKit
import SwiftUI

/// 왼쪽 썸네일 목록. 행을 우클릭하면 삭제/추가/회전 메뉴가 나타난다.
/// ⌘클릭·⇧클릭으로 여러 장을 고르면 삭제·회전·이동이 고른 페이지 모두에 적용된다.
struct ThumbnailSidebar: View {
    /// 화면과 기능에서 사용하는 PDF 편집 상태다.
    let model: PDFEditorModel

    var body: some View {
        // 행 높이는 목록 바깥 너비로 정한다. 행 자신의 너비로 정하면 스크롤 막대가 생기고 사라질 때마다
        // 높이가 바뀌어 배치가 끝없이 반복되고, AppKit이 예외를 던져 앱이 종료된다.
        // 회전 등으로 가장 넓은 페이지가 바뀌면 모든 행의 크기를 다시 정한다.
        let widest = model.entries.reduce(CGFloat(0)) { result, entry in
            _ = entry.revision
            return max(result, entry.page.displayedSize.width)
        }
        GeometryReader { geometry in
            ScrollViewReader { proxy in
                List(selection: Binding(
                    get: { model.selectedIDs },
                    set: { model.userSelected($0) }
                )) {
                    ForEach(Array(model.entries.enumerated()), id: \.element.id) { index, entry in
                        ThumbnailRow(entry: entry, number: index + 1,
                                     isCurrent: model.selectedID == entry.id,
                                     isSelected: model.selectedIDs.contains(entry.id),
                                     height: PageThumbnails.rowHeight(for: entry, listWidth: geometry.size.width, widest: widest))
                            .tag(entry.id)
                            .featureTooltip("\(index + 1)페이지\n클릭해서 이동합니다. ⌘클릭으로 추가 선택, ⇧클릭으로 범위 선택, 우클릭으로 편집 메뉴를 엽니다.")
                            .contextMenu { contextMenu(for: entry, index: index) }
                            .itemProvider { PageTransfer.provider(for: entry, in: model) }
                    }
                    .onMove { model.move(fromOffsets: $0, toOffset: $1) }
                    .onInsert(of: [PageTransfer.type]) { drop($1, at: $0) }
                }
                .listStyle(.sidebar)
                .background(PageDragSource(model: model))
                // 썸네일 목록에서 Delete 키: 선택된 페이지 삭제 (확인창 표시)
                .onDeleteCommand { model.deleteSelectedPage() }
                .onChange(of: model.selectedID) { _, newValue in
                    if let newValue {
                        proxy.scrollTo(newValue)
                    }
                }
            }
        }
    }

    /// 다른 문서에서 끌어온 페이지를 넣는다. ⇧를 누른 채 놓으면 옮긴다.
    /// ⌘를 누르면 AppKit이 드래그를 좁혀 SwiftUI 목록에 놓을 수 없으므로 쓰지 않는다.
    private func drop(_ providers: [NSItemProvider], at index: Int) {
        let moving = NSEvent.modifierFlags.contains(.shift)
        Task { [weak model] in
            let references = await PageTransfer.references(from: providers)
            model?.dropPages(references, at: index, moving: moving)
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

        let destinations = model.transferDestinations
        Menu {
            ForEach(destinations, id: \.id) { other in
                Button(other.title) { model.send(targets, to: other, moving: false) }
            }
        } label: {
            Label("다른 문서로 복사", systemImage: "doc.on.doc")
        }
        .disabled(destinations.isEmpty)
        Menu {
            ForEach(destinations, id: \.id) { other in
                Button(other.title) { model.send(targets, to: other, moving: true) }
            }
        } label: {
            Label("다른 문서로 이동", systemImage: "arrow.right.doc.on.clipboard")
        }
        .disabled(destinations.isEmpty || targets.count >= model.entries.count)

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
    let height: CGFloat

    @State private var image: NSImage?

    /// 이미지를 다시 그려야 하는 조건
    private struct RenderKey: Hashable {
        let revision: Int
        let imageHeight: CGFloat
    }

    var body: some View {
        let imageHeight = PageThumbnails.imageHeight(forRowHeight: height)
        VStack(spacing: 4) {
            thumbnail
                .frame(height: height)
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
        // 회전 등으로 revision이 바뀌거나 목록을 넓혀 더 큰 이미지가 필요하면 썸네일을 다시 그린다.
        // 그동안은 이전 이미지를 늘려 보여 준다.
        .task(id: RenderKey(revision: entry.revision, imageHeight: imageHeight)) {
            // 목록 배치가 끝난 뒤 필요한 썸네일만 생성한다.
            await Task.yield()
            guard !Task.isCancelled else { return }
            image = PageThumbnails.image(for: entry, height: imageHeight)
        }
        // 화면 밖으로 나간 행은 이미지를 놓아 준다. 다시 보이면 위 작업이 새로 채운다.
        .onDisappear { image = nil }
    }

    /// 행 안에 비율을 유지해 가운데로 맞춘 페이지 그림
    private var thumbnail: some View {
        GeometryReader { geometry in
            let pageSize = entry.page.displayedSize
            let scale = min(max(geometry.size.width - 6, 1) / max(pageSize.width, 1),
                            max(geometry.size.height - 6, 1) / max(pageSize.height, 1))
            let size = CGSize(width: max(pageSize.width, 1) * scale, height: max(pageSize.height, 1) * scale)
            ZStack {
                Rectangle().fill(.white)
                if let image = image ?? PageThumbnails.cachedImage(for: entry) {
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
    }
}

/// 왼쪽 목록과 페이지 선택 창이 같이 쓰는 썸네일.
enum PageThumbnails {
    /// 작은 썸네일의 최대 크기. 너비는 왼쪽 목록의 최대 너비와 같다.
    static let rowSize = CGSize(width: 420, height: 180)
    /// 왼쪽 목록 행의 최대 높이. A4 세로 페이지가 목록 최대 너비까지 커질 수 있는 값이다.
    static let maxRowHeight: CGFloat = 540
    /// 왼쪽 목록에 쓰는 이미지 높이 단계. 너비를 조절하는 동안 매번 다시 그리지 않도록 단계로 나눈다.
    private static let imageHeights: [CGFloat] = [rowSize.height, 360, maxRowHeight]
    /// 목록 너비에서 그림이 쓸 수 없는 좌우 여백. 스크롤 막대가 보이는지와 관계없이 같은 값을 써야 한다.
    private static let rowMargin: CGFloat = 47

    /// 문서에 아주 넓은 페이지가 섞여 있어도 알아볼 수 있게 하는, 쓸 수 있는 너비에 대한 최소 비율
    private static let minimumShare: CGFloat = 0.5

    /// 행 높이를 목록 너비와 지금 보이는 페이지 방향에 맞춘다. 회전하면 높이도 함께 바뀐다.
    /// 가장 넓은 페이지(`widest`)가 목록을 채우고, 좁은 페이지는 본문처럼 그만큼 좁게 보인다.
    @MainActor
    static func rowHeight(for entry: PageEntry, listWidth: CGFloat, widest: CGFloat) -> CGFloat {
        let share = min(max(entry.page.displayedSize.width / max(widest, 1), minimumShare), 1)
        return min(max((max(listWidth - rowMargin, 1) * share / entry.page.displayedAspectRatio).rounded(), 24), maxRowHeight)
    }

    /// 행 높이에 맞는 이미지 높이 단계. 10%까지는 늘려 보여도 차이가 거의 없어 한 단계 작은 이미지를 쓴다.
    static func imageHeight(forRowHeight height: CGFloat) -> CGFloat {
        imageHeights.first { height <= $0 * 1.1 } ?? maxRowHeight
    }

    /// 그려 둔 썸네일과 그때의 페이지 상태
    private final class Cached {
        let image: NSImage
        let revision: Int

        init(image: NSImage, revision: Int) {
            self.image = image
            self.revision = revision
        }
    }

    /// 페이지가 많아도 메모리를 정해진 만큼만 쓰고, 넘치면 버렸다가 필요할 때 다시 그린다.
    /// 삭제한 페이지나 닫은 문서를 붙잡지 않도록 페이지 대신 식별자와 이미지 높이를 key로 쓴다.
    @MainActor
    private static let cache: NSCache<NSString, Cached> = {
        let cache = NSCache<NSString, Cached>()
        cache.totalCostLimit = 128 * 1024 * 1024
        return cache
    }()

    /// 자르기 창처럼 크게 보여 줄 미리보기
    static func image(for page: PDFPage) -> NSImage {
        image(for: page, fitting: CGSize(width: 840, height: CGFloat.greatestFiniteMagnitude))
    }

    /// 목록과 선택 창에 쓰는 작은 썸네일. PDFKit이 레티나 화면에 맞춰 두 배 픽셀로 그린다.
    static func smallImage(for page: PDFPage) -> NSImage {
        image(for: page, fitting: rowSize)
    }

    private static func image(for page: PDFPage, fitting box: CGSize) -> NSImage {
        let size = page.displayedSize
        let scale = min(box.width / max(size.width, 1), box.height / max(size.height, 1))
        let thumbSize = CGSize(width: max((size.width * scale).rounded(), 1), height: max((size.height * scale).rounded(), 1))
        return page.thumbnail(of: thumbSize, for: .cropBox)
    }

    private static func cacheKey(for entry: PageEntry, height: CGFloat) -> NSString {
        "\(entry.id.uuidString)-\(Int(height))" as NSString
    }

    /// 이미 그려 둔 썸네일 중 가장 큰 것. 없거나 페이지가 바뀌었으면 nil.
    @MainActor
    static func cachedImage(for entry: PageEntry) -> NSImage? {
        imageHeights.reversed().lazy.compactMap { cachedImage(for: entry, height: $0) }.first
    }

    @MainActor
    private static func cachedImage(for entry: PageEntry, height: CGFloat) -> NSImage? {
        guard let cached = cache.object(forKey: cacheKey(for: entry, height: height)), cached.revision == entry.revision else { return nil }
        return cached.image
    }

    /// 같은 높이로 그려 둔 이미지를 우선 쓰고, 아직 없으면 새로 그린다. 높이를 정하지 않으면 작은 썸네일을 쓴다.
    @MainActor
    static func image(for entry: PageEntry, height: CGFloat = rowSize.height) -> NSImage {
        if let image = cachedImage(for: entry, height: height) { return image }
        let rendered = image(for: entry.page, fitting: CGSize(width: rowSize.width, height: height))
        let bytes = rendered.representations.reduce(0) { $0 + $1.pixelsWide * $1.pixelsHigh * 4 }
        cache.setObject(Cached(image: rendered, revision: entry.revision), forKey: cacheKey(for: entry, height: height), cost: bytes)
        return rendered
    }
}
