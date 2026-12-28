import CoreGraphics

/// 스캔 페이지에서 문자 인식으로 읽은 낱말들을 줄로 묶어, 두 지점 사이의 글자를 고른다.
/// 좌표는 모두 화면에 보이는 방향의 페이지 좌표(왼쪽 아래 원점, pt)다.
struct ScannedText {
    private struct Word {
        let text: String
        let box: CGRect
    }

    private struct Line {
        let words: [Word]
        let box: CGRect
    }

    struct Selection {
        /// 줄마다 고른 낱말을 덮는 영역. 위에서 아래 순서다.
        let areas: [CGRect]
        let text: String
    }

    private let lines: [Line]

    /// - Parameter size: 화면에 보이는 페이지 크기. 인식 결과의 0~1 좌표를 pt로 바꾼다.
    init(_ recognized: RecognizedText, size: CGSize) {
        var lines: [Line] = []
        var words: [Word] = []
        var text = ""
        var box = CGRect.null

        func endWord() {
            if !text.isEmpty, !box.isNull {
                words.append(Word(text: text, box: CGRect(
                    x: box.minX * size.width, y: box.minY * size.height,
                    width: box.width * size.width, height: box.height * size.height)))
            }
            text = ""
            box = .null
        }
        func endLine() {
            endWord()
            if !words.isEmpty {
                lines.append(Line(words: words, box: words.reduce(CGRect.null) { $0.union($1.box) }))
            }
            words = []
        }

        for (character, area) in zip(recognized.text, recognized.boxes) {
            if let area {
                text.append(character)
                box = box.union(area)
            }
            else if character.isNewline {
                endLine()
            }
            else {
                endWord()
            }
        }
        endLine()
        self.lines = lines
    }

    /// 글자를 고르기 시작할 지점. 줄 위면 그대로, 줄의 바로 앞이나 뒤면 줄 끝으로 당긴 지점, 글자가 없으면 nil.
    func start(near point: CGPoint, reach: ClosedRange<CGFloat>) -> CGPoint? {
        if lines.contains(where: { $0.box.contains(point) }) { return point }
        let nearest = lines
            .filter { line in
                (line.box.minY...line.box.maxY).contains(point.y)
                    && Self.horizontalDistance(point, line.box) <= min(max(line.box.height, reach.lowerBound), reach.upperBound)
            }
            .min { Self.horizontalDistance(point, $0.box) < Self.horizontalDistance(point, $1.box) }
        return nearest.map { CGPoint(x: min(max(point.x, $0.box.minX), $0.box.maxX), y: point.y) }
    }

    /// 두 지점 사이의 낱말. 문자 인식은 낱말 자리까지만 믿을 수 있으므로 낱말 단위로 고른다.
    func selection(from start: CGPoint, to end: CGPoint) -> Selection? {
        guard let first = line(nearest: start), let last = line(nearest: end) else { return nil }

        var picked: [Line] = []
        if Self.isSameRow(first.box, last.box) {
            let range = min(start.x, end.x)...max(start.x, end.x)
            for line in lines where Self.isSameRow(line.box, first.box) {
                picked += Self.part(of: line) { $0.maxX >= range.lowerBound && $0.minX <= range.upperBound }
            }
        }
        else {
            let isDownward = first.box.midY > last.box.midY
            let (upper, lower) = isDownward ? (first, last) : (last, first)
            var from = isDownward ? start : end, to = isDownward ? end : start
            // 줄에서 위나 아래로 확실히 벗어났으면 그 줄을 모두 고른다.
            if from.y > upper.box.maxY + upper.box.height / 2 { from.x = -.greatestFiniteMagnitude }
            if to.y < lower.box.minY - lower.box.height / 2 { to.x = .greatestFiniteMagnitude }
            // 여러 단으로 된 페이지에서 옆 단까지 고르지 않게 한다.
            let column = upper.box.union(lower.box)
            for line in lines where line.box.maxX > column.minX && line.box.minX < column.maxX {
                if Self.isSameRow(line.box, upper.box) {
                    picked += Self.part(of: line) { $0.maxX >= from.x }
                }
                else if Self.isSameRow(line.box, lower.box) {
                    picked += Self.part(of: line) { $0.minX <= to.x }
                }
                else if line.box.midY < upper.box.midY, line.box.midY > lower.box.midY {
                    picked.append(line)
                }
            }
        }
        guard !picked.isEmpty else { return nil }

        // 인식 결과의 순서를 믿지 않고 보이는 순서로 놓는다. 한 줄이 나뉘어 읽혔으면 다시 합친다.
        var rows: [[Line]] = []
        for line in picked.sorted(by: { $0.box.midY > $1.box.midY }) {
            if let head = rows.last?.first, Self.isSameRow(head.box, line.box) {
                rows[rows.count - 1].append(line)
            }
            else {
                rows.append([line])
            }
        }
        return Selection(
            areas: rows.map { row in row.reduce(CGRect.null) { $0.union($1.box) } },
            text: rows.map { row in
                row.sorted { $0.box.minX < $1.box.minX }.flatMap(\.words).map(\.text).joined(separator: " ")
            }.joined(separator: "\n"))
    }

    /// 위아래로 가장 가까운 줄. 같은 높이에 여럿이면 옆으로 가까운 줄.
    private func line(nearest point: CGPoint) -> Line? {
        lines.min {
            let first = Self.verticalDistance(point, $0.box), second = Self.verticalDistance(point, $1.box)
            if first != second { return first < second }
            return Self.horizontalDistance(point, $0.box) < Self.horizontalDistance(point, $1.box)
        }
    }

    private static func part(of line: Line, where isIncluded: (CGRect) -> Bool) -> [Line] {
        let words = line.words.filter { isIncluded($0.box) }
        return words.isEmpty ? [] : [Line(words: words, box: words.reduce(CGRect.null) { $0.union($1.box) })]
    }

    private static func isSameRow(_ first: CGRect, _ second: CGRect) -> Bool {
        let overlap = min(first.maxY, second.maxY) - max(first.minY, second.minY)
        return overlap > min(first.height, second.height) / 2
    }

    private static func verticalDistance(_ point: CGPoint, _ box: CGRect) -> CGFloat {
        max(box.minY - point.y, point.y - box.maxY, 0)
    }

    private static func horizontalDistance(_ point: CGPoint, _ box: CGRect) -> CGFloat {
        max(box.minX - point.x, point.x - box.maxX, 0)
    }
}
