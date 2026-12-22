import PDFKit
import SwiftUI

/// 주석 목록에서 사용할 종류를 분류한다.
private enum AnnotationKind: String, CaseIterable, Identifiable {
    case text = "텍스트", note = "메모", markup = "형광펜·밑줄", shape = "도형", ink = "손글씨", image = "이미지", other = "기타"
    var id: Self { self }

    init(_ annotation: PDFAnnotation) {
        if AnnotationFactory.isFreeText(annotation) || annotation is PageLabelAnnotation { self = .text }
        else if AnnotationFactory.isNote(annotation) { self = .note }
        else if AnnotationFactory.isMarkup(annotation) { self = .markup }
        else if AnnotationFactory.canFill(annotation) { self = .shape }
        else if AnnotationFactory.isInk(annotation) { self = .ink }
        else if AnnotationFactory.isStamp(annotation) { self = .image }
        else { self = .other }
    }
}

/// 주석과 해당 페이지 정보를 목록 항목으로 묶는다.
private struct AnnotationRow: Identifiable {
    let entry: PageEntry
    let pageNumber: Int
    let annotation: PDFAnnotation
    var id: ObjectIdentifier { ObjectIdentifier(annotation) }
    var kind: AnnotationKind { AnnotationKind(annotation) }
}

/// 문서의 주석을 찾아 해당 위치로 이동하는 목록이다.
struct AnnotationListPanel: View {
    /// 화면과 기능에서 사용하는 PDF 편집 상태다.
    let model: PDFEditorModel
    @State private var query = ""
    @State private var filter: AnnotationKind?
    @State private var pageFilter: Int?
    @State private var selected: ObjectIdentifier?

    private var rows: [AnnotationRow] {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return model.entries.enumerated().flatMap { index, entry -> [AnnotationRow] in
            guard pageFilter == nil || pageFilter == index + 1 else { return [] }
            _ = entry.revision
            return entry.page.annotations.compactMap { annotation in
                let row = AnnotationRow(entry: entry, pageNumber: index + 1, annotation: annotation)
                guard filter == nil || row.kind == filter else { return nil }
                let label = "\(row.pageNumber) \(row.kind.rawValue) \(annotation.contents ?? "")"
                return search.isEmpty || label.localizedCaseInsensitiveContains(search) ? row : nil
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("주석 목록").font(.headline)
                Spacer()
                Button { model.showsAnnotations = false } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain)
                    .featureTooltip("주석 목록 닫기\n목록 패널을 닫습니다.")
            }
            TextField("주석 검색", text: $query).textFieldStyle(.roundedBorder)
            Picker("종류", selection: $filter) {
                Text("전체").tag(nil as AnnotationKind?)
                ForEach(AnnotationKind.allCases) { Text($0.rawValue).tag(Optional($0)) }
            }
            Picker("페이지", selection: $pageFilter) {
                Text("전체 페이지").tag(nil as Int?)
                ForEach(model.entries.indices, id: \.self) { index in
                    Text("\(index + 1)페이지").tag(Optional(index + 1))
                }
            }
            .onChange(of: model.entries.count) { _, count in
                if let pageFilter, pageFilter > count { self.pageFilter = nil }
            }
            Text("\(rows.count)개 주석").font(.caption).foregroundStyle(.secondary)
            List(selection: $selected) {
                ForEach(rows) { row in
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(row.pageNumber)페이지 · \(row.kind.rawValue)").font(.subheadline.weight(.semibold))
                        if let text = row.annotation.contents, !text.isEmpty {
                            Text(text).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                        }
                        HStack {
                            Button("이동") { model.focusAnnotation(row.annotation, on: row.entry) }
                            if row.kind != .image && row.kind != .other {
                                Button("수정") { model.editListedAnnotation(row.annotation, on: row.entry) }
                            }
                            Button("삭제", role: .destructive) {
                                model.deleteListedAnnotation(row.annotation, on: row.entry)
                            }
                        }
                        .buttonStyle(.borderless)
                        .font(.caption)
                    }
                    .padding(.vertical, 4)
                    .tag(row.id)
                }
            }
            .listStyle(.sidebar)
            .onChange(of: selected) { _, id in
                if let row = rows.first(where: { $0.id == id }) {
                    model.focusAnnotation(row.annotation, on: row.entry)
                }
            }
        }
        .padding(10)
    }
}
