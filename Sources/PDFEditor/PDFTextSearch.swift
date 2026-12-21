import PDFKit

/// 공백·줄바꿈을 모두 빼고 비교해서 띄어쓰기와 상관없이 찾는다.
/// 한글 PDF는 글자마다 공백이 들어간 경우("박 길 호")가 많아 `findString`으로는 "박길호"를 못 찾는다.
enum PDFTextSearch {
    static func selections(in document: PDFDocument, query: String) -> [PDFSelection] {
        let needle = normalize(query).text
        if needle.isEmpty { return [] }

        var results: [PDFSelection] = []
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { continue }
            results += selections(on: page, query: query)
        }
        return results
    }

    static func selections(on page: PDFPage, query: String) -> [PDFSelection] {
        let needle = normalize(query).text
        guard !needle.isEmpty, let text = page.string, !text.isEmpty else { return [] }
        var results: [PDFSelection] = []
        do {
            let normalized = normalize(text)
            var from = normalized.text.startIndex
            while from < normalized.text.endIndex,
                  let found = normalized.text.range(of: needle, range: from..<normalized.text.endIndex) {
                let start = normalized.text.distance(from: normalized.text.startIndex, to: found.lowerBound)
                let end = normalized.text.distance(from: normalized.text.startIndex, to: found.upperBound) - 1
                if normalized.origins.indices.contains(start), normalized.origins.indices.contains(end) {
                    let lower = normalized.origins[start]
                    let upper = text.index(after: normalized.origins[end])
                    if let selection = page.selection(for: NSRange(lower..<upper, in: text)) {
                        results.append(selection)
                    }
                }
                from = found.upperBound
            }
        }
        return results
    }

    /// 공백을 뺀 소문자 문자열과, 각 글자가 원문 어디에서 왔는지.
    private static func normalize(_ text: String) -> (text: String, origins: [String.Index]) {
        var output = ""
        var origins: [String.Index] = []
        for index in text.indices {
            let character = text[index]
            if character.isWhitespace || character.isNewline { continue }
            for item in String(character).lowercased() {
                output.append(item)
                origins.append(index)
            }
        }
        return (output, origins)
    }
}
