import AppKit
import PDFKit
import SwiftUI

/// 왼쪽 패널. 페이지 썸네일과 목차를 바꿔 가며 보여 준다.
struct LeftSidebar: View {
    /// 화면과 기능에서 사용하는 PDF 편집 상태다.
    let model: PDFEditorModel

    var body: some View {
        VStack(spacing: 0) {
            Picker("왼쪽 패널", selection: Binding(get: { model.showsOutline }, set: { model.showsOutline = $0 })) {
                Text("페이지").tag(false)
                Text("목차").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(6)
            Divider()
            if model.showsOutline {
                OutlineSidebar(model: model)
            }
            else {
                ThumbnailSidebar(model: model)
            }
            Divider()
            // 패널을 닫으면 아래쪽 바에서 보여 준다.
            if model.showsSidebar {
                PageNumberField(model: model)
                    .frame(maxWidth: .infinity)
                    .frame(height: 34)
            }
        }
    }
}

/// 현재 페이지 번호를 보여 주고, 번호를 입력해 이동하는 칸.
/// 왼쪽 패널 맨 아래에 두고, 패널을 닫으면 아래쪽 바에서 보여 준다.
struct PageNumberField: View {
    /// 화면과 기능에서 사용하는 PDF 편집 상태다.
    let model: PDFEditorModel
    @State private var pageText = ""

    var body: some View {
        HStack(spacing: 6) {
            TextField("", text: $pageText)
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.center)
                .frame(width: 46)
                .onSubmit(commitPage)
                .accessibilityLabel("페이지 번호")
                .featureTooltip("페이지 이동\n페이지 번호를 입력하고 Return을 누릅니다.")
            Text("/ \(model.entries.count)")
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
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
        // 본문으로 돌아가, 이어서 누른 ⌘Z와 방향키가 문서에 듣게 한다.
        model.focusDocument()
    }
}

/// 문서 목차를 보고 편집하는 목록
private struct OutlineSidebar: View {
    /// 화면과 기능에서 사용하는 PDF 편집 상태다.
    let model: PDFEditorModel
    @State private var selected: ObjectIdentifier?

    var body: some View {
        let rows = model.outlineRows
        let current = rows.first { $0.id == selected }
        VStack(spacing: 0) {
            if rows.isEmpty {
                Text("목차가 없습니다.\n+ 단추로 지금 보는 페이지를 추가하세요.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            else {
                list(rows)
            }
            Divider()
            HStack(spacing: 10) {
                Button { add(after: current?.item) } label: { Image(systemName: "plus") }
                    .accessibilityLabel("현재 페이지를 목차에 추가")
                    .featureTooltip("현재 페이지를 목차에 추가\n고른 항목 바로 아래에 넣습니다. 고른 항목이 없으면 맨 끝에 넣습니다.")
                Menu {
                    if let current { commands(for: current) }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .disabled(current == nil)
                .accessibilityLabel("고른 목차 항목 편집")
                .featureTooltip("목차 항목 편집\n고른 항목의 이름, 순서, 단계, 대상 페이지를 바꾸거나 삭제합니다.")
                Spacer()
            }
            .buttonStyle(.borderless)
            .padding(8)
        }
    }

    private func list(_ rows: [PDFEditorModel.OutlineRow]) -> some View {
        List(selection: Binding(get: { selected }, set: { id in
            selected = id
            if let row = rows.first(where: { $0.id == id }) { model.openOutline(row.item) }
        })) {
            ForEach(rows) { row in
                OutlineRowView(row: row) { model.toggleOutline(row.item) }
                    .tag(row.id)
                    .contextMenu { commands(for: row) }
            }
        }
        .listStyle(.sidebar)
        .onDeleteCommand {
            if let row = rows.first(where: { $0.id == selected }) { model.deleteOutline(row.item) }
        }
    }

    @ViewBuilder
    private func commands(for row: PDFEditorModel.OutlineRow) -> some View {
        let item = row.item
        Button("이동") { model.openOutline(item) }
        Button("이름 변경…") {
            if let label = Self.askLabel(title: "목차 이름 변경", initial: row.label) { model.renameOutline(item, to: label) }
        }
        Button("현재 페이지로 연결") { model.retargetOutline(item) }
        Divider()
        Button("아래에 현재 페이지 추가…") { add(after: item) }
        Divider()
        Button("위로 이동") { model.moveOutline(item, .up) }.disabled(!item.canMove(.up))
        Button("아래로 이동") { model.moveOutline(item, .down) }.disabled(!item.canMove(.down))
        Button("들여쓰기") { model.moveOutline(item, .indent) }.disabled(!item.canMove(.indent))
        Button("내어쓰기") { model.moveOutline(item, .outdent) }.disabled(!item.canMove(.outdent))
        Divider()
        Button(row.hasChildren ? "하위 항목까지 삭제" : "삭제", role: .destructive) { model.deleteOutline(item) }
    }

    private func add(after sibling: PDFOutline?) {
        guard let index = model.selectedIndex,
              let label = Self.askLabel(title: "\(index + 1)페이지를 목차에 추가", initial: "\(index + 1)페이지"),
              let item = model.addOutline(label, after: sibling) else { return }
        selected = ObjectIdentifier(item)
    }

    /// 항목 이름을 묻는다. 취소하거나 비워 두면 nil.
    private static func askLabel(title: String, initial: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.addButton(withTitle: "확인")
        alert.addButton(withTitle: "취소")
        let field = NSTextField(string: initial)
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        field.setAccessibilityLabel("목차 이름")
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let label = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return label.isEmpty ? nil : label
    }
}

/// 목차 한 줄. 높이가 너비에 따라 바뀌지 않도록 한 줄로만 보여 준다.
private struct OutlineRowView: View {
    let row: PDFEditorModel.OutlineRow
    let onToggle: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Button(action: onToggle) {
                Image(systemName: row.isExpanded ? "chevron.down" : "chevron.right")
                    .font(.caption2)
                    .frame(width: 12, height: 12)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(row.hasChildren ? 1 : 0)
            .disabled(!row.hasChildren)
            .accessibilityHidden(!row.hasChildren)
            .accessibilityLabel(row.isExpanded ? "접기" : "펼치기")
            Text(row.label.isEmpty ? "이름 없음" : row.label)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            Text(target)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
        }
        // 깊은 단계도 좁은 패널에서 이름이 보이도록 들여쓰기를 제한한다.
        .padding(.leading, CGFloat(min(row.depth, 6)) * 12)
        .contentShape(Rectangle())
        .featureTooltip("\(row.label)\n클릭하면 이 위치로 이동합니다. 우클릭으로 편집합니다.")
    }

    private var target: String {
        if let number = row.pageNumber { return "\(number)" }
        return row.hasOtherAction ? "링크" : "대상 없음"
    }
}
