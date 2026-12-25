import CoreGraphics
import Foundation
import Vision

/// 문자 인식으로 읽은 글자와 각 글자의 자리
struct RecognizedText: Sendable {
    /// 줄은 줄바꿈으로, 낱말은 공백으로 나눈 글
    var text = ""
    /// `text`의 글자마다 하나씩, 화면에 보이는 방향의 자리(왼쪽 아래 원점, 0~1). 공백과 줄바꿈은 nil.
    var boxes: [CGRect?] = []

    /// 찾은 글자를 덮는 영역. 여러 줄이나 낱말에 걸치면 나눈다.
    func areas(of range: Range<String.Index>) -> [CGRect] {
        let start = text.distance(from: text.startIndex, to: range.lowerBound)
        let end = text.distance(from: text.startIndex, to: range.upperBound)
        guard start >= 0, end <= boxes.count else { return [] }
        return boxes[start..<end].split(separator: nil).map { word in
            word.compactMap { $0 }.reduce(CGRect.null) { $0.union($1) }
        }
    }
}

/// 스캔한 페이지처럼 글자 정보가 없는 페이지를 macOS의 문자 인식(Vision)으로 읽는다. 모두 이 Mac 안에서 처리한다.
enum PageRecognition {
    /// 인식할 때 그리는 크기(긴 변, 픽셀). A4에서 200dpi쯤이다.
    static let imageSide: CGFloat = 2400

    /// 그림에서 한글과 영문을 읽는다. 오래 걸리므로 주 스레드 밖에서 부른다. 읽지 못하면 nil.
    static func recognize(_ image: CGImage) -> RecognizedText? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["ko-KR", "en-US"]
        do {
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        }
        catch {
            return nil
        }
        var result = RecognizedText()
        for observation in request.results ?? [] {
            guard let line = observation.topCandidates(1).first else { continue }
            append(line, of: observation, to: &result)
            result.text.append("\n")
            result.boxes.append(nil)
        }
        return result
    }

    private static func append(_ line: VNRecognizedText, of observation: VNRecognizedTextObservation, to result: inout RecognizedText) {
        let string = line.string
        var index = string.startIndex
        while index < string.endIndex {
            if string[index].isWhitespace {
                result.text.append(" ")
                result.boxes.append(nil)
                index = string.index(after: index)
                continue
            }
            let end = string[index...].firstIndex(where: \.isWhitespace) ?? string.endIndex
            let word = string[index..<end]
            // 자리는 낱말 단위로만 믿을 수 있으므로 글자 수로 나눈다.
            let box = (try? line.boundingBox(for: index..<end))??.boundingBox ?? observation.boundingBox
            let step = box.width / CGFloat(word.count)
            for (offset, character) in word.enumerated() {
                result.text.append(character)
                result.boxes.append(CGRect(x: box.minX + CGFloat(offset) * step, y: box.minY, width: step, height: box.height))
            }
            index = end
        }
    }
}
