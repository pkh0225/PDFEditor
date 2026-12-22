import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// PDF 파일 안의 이미지 객체만 JPEG로 다시 압축한다. 나머지 객체(글자, 주석, 링크, 양식, 목차)는 바이트 그대로 옮긴다.
/// 해석할 수 없거나 안전하게 바꿀 수 없는 내용은 건드리지 않는다.
struct PDFImageRecompressor {
    private enum Location {
        case free
        case offset(Int, generation: Int)
        case compressed(container: Int, index: Int)
    }

    private struct ImageJob {
        let number: Int
        let generation: Int
        let dictionary: PDFSyntax.Dictionary
        let stream: Range<Int>
        let components: Int
    }

    private let bytes: [UInt8]
    private var locations: [Int: Location] = [:]
    private var trailer: PDFSyntax.Dictionary?
    /// 객체의 끝을 찾을 때 쓰는, 파일에 기록된 모든 시작 위치.
    private var boundaries: Set<Int> = []

    /// 구조를 읽을 수 없거나 암호화된 파일이면 nil.
    init?(data: Data) {
        bytes = [UInt8](data)
        guard bytes.starts(with: Array("%PDF-".utf8)),
              let marker = PDFSyntax.lastRange(of: "startxref", in: bytes, within: 0..<bytes.count) else { return nil }
        var parser = PDFSyntax(bytes: bytes, position: marker.upperBound)
        guard let start = parser.integer(), readCrossReferences(from: start),
              let trailer, trailer["Root"] != nil, trailer["Encrypt"] == nil else { return nil }
    }

    /// 다시 압축한 파일. 줄어든 이미지가 없으면 nil.
    /// `progress`에는 처리한 이미지의 비율(0~1)을 여러 스레드에서 알린다.
    func recompressed(quality: Double, maximumSide: Int, progress: (Double) -> Void = { _ in }) -> Data? {
        var objects: [(number: Int, generation: Int, range: Range<Int>)] = []
        var images: [(number: Int, generation: Int, dictionary: PDFSyntax.Dictionary, end: Int)] = []
        var masks: Set<Int> = []
        let sorted = boundaries.sorted()

        for (number, location) in locations.sorted(by: { $0.key < $1.key }) {
            guard case let .offset(offset, generation) = location else { continue }
            guard let range = objectRange(at: offset, boundaries: sorted) else { return nil }
            var parser = PDFSyntax(bytes: bytes, position: offset)
            guard parser.integer() == number, parser.integer() == generation, parser.keyword("obj"),
                  let value = parser.value() else { return nil }
            if case let .dictionary(dictionary) = value {
                // 새 목차를 쓰므로 예전 목차 객체는 버린다.
                if dictionary["Type"] == .name("XRef") { continue }
                if dictionary["Subtype"] == .name("Image") {
                    images.append((number, generation, dictionary, parser.position))
                    for key in ["SMask", "Mask"] {
                        if case let .reference(mask)? = dictionary[key] { masks.insert(mask) }
                    }
                }
            }
            objects.append((number, generation, range))
        }

        let jobs = images.compactMap { image -> ImageJob? in
            guard !masks.contains(image.number) else { return nil }
            return makeJob(number: image.number, generation: image.generation, dictionary: image.dictionary, end: image.end)
        }
        var replacements: [Int: Data] = [:]
        // 이미지마다 걸리는 시간이 크게 다르므로 개수가 아닌 데이터 크기로 진행률을 잰다.
        let total = jobs.reduce(0) { $0 + $1.stream.count }
        var done = 0
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: jobs.count) { index in
            autoreleasepool {
                let data = recompress(jobs[index], quality: quality, maximumSide: maximumSide)
                lock.lock()
                if let data { replacements[jobs[index].number] = data }
                done += jobs[index].stream.count
                let fraction = Double(done) / Double(max(total, 1))
                lock.unlock()
                progress(fraction)
            }
        }
        return replacements.isEmpty ? nil : assemble(objects, replacements: replacements)
    }

    // MARK: - 파일 구조 읽기

    /// 최신 목차부터 이전 목차로 거슬러 올라가며 객체 위치를 모은다. 먼저 읽은 값이 최신이다.
    private mutating func readCrossReferences(from start: Int) -> Bool {
        var pending = [start]
        var visited: Set<Int> = []
        while let offset = pending.popLast() {
            guard offset >= 0, offset < bytes.count else { return false }
            guard visited.insert(offset).inserted else { continue }
            boundaries.insert(offset)
            var parser = PDFSyntax(bytes: bytes, position: offset)
            let section: PDFSyntax.Dictionary?
            if parser.keyword("xref") {
                section = readTable(&parser)
            }
            else {
                section = readStream(at: offset)
            }
            guard let section else { return false }
            if trailer == nil { trailer = section }
            if let previous = section["Prev"]?.integer { pending.append(previous) }
            // 같은 구역의 보조 목차는 이전 구역보다 먼저 읽어야 한다.
            if let hybrid = section["XRefStm"]?.integer { pending.append(hybrid) }
        }
        return true
    }

    private mutating func record(_ location: Location, for number: Int) {
        if case let .offset(offset, _) = location { boundaries.insert(offset) }
        if locations[number] == nil { locations[number] = location }
    }

    private mutating func readTable(_ parser: inout PDFSyntax) -> PDFSyntax.Dictionary? {
        while !parser.keyword("trailer") {
            guard let first = parser.integer(), let count = parser.integer(), count >= 0 else { return nil }
            for index in 0..<count {
                guard let offset = parser.integer(), let generation = parser.integer() else { return nil }
                if parser.keyword("n") {
                    record(.offset(offset, generation: generation), for: first + index)
                }
                else if parser.keyword("f") {
                    record(.free, for: first + index)
                }
                else {
                    return nil
                }
            }
        }
        guard case let .dictionary(dictionary)? = parser.value() else { return nil }
        return dictionary
    }

    private mutating func readStream(at offset: Int) -> PDFSyntax.Dictionary? {
        var parser = PDFSyntax(bytes: bytes, position: offset)
        guard parser.integer() != nil, parser.integer() != nil, parser.keyword("obj"),
              case let .dictionary(dictionary)? = parser.value(), dictionary["Type"] == .name("XRef"),
              let range = streamRange(dictionary, after: parser.position),
              let data = unfiltered(range, dictionary: dictionary),
              case let .array(widthValues)? = dictionary["W"], widthValues.count == 3 else { return nil }
        let widths = widthValues.compactMap(\.integer)
        guard widths.count == 3, widths.allSatisfy({ (0...8).contains($0) }) else { return nil }
        let entrySize = widths.reduce(0, +)
        guard entrySize > 0, let size = dictionary["Size"]?.integer else { return nil }
        var sections = [0, size]
        if case let .array(index)? = dictionary["Index"] { sections = index.compactMap(\.integer) }
        guard sections.count % 2 == 0 else { return nil }

        var position = 0
        func field(_ width: Int, default value: Int) -> Int {
            guard width > 0 else { return value }
            var result: UInt64 = 0
            for _ in 0..<width {
                result = result << 8 | UInt64(data[position])
                position += 1
            }
            return Int(clamping: result)
        }
        for pair in stride(from: 0, to: sections.count, by: 2) {
            for number in 0..<max(sections[pair + 1], 0) {
                guard position + entrySize <= data.count else { return nil }
                let type = field(widths[0], default: 1)
                let second = field(widths[1], default: 0)
                let third = field(widths[2], default: 0)
                switch type {
                case 0: record(.free, for: sections[pair] + number)
                case 1: record(.offset(second, generation: third), for: sections[pair] + number)
                case 2: record(.compressed(container: second, index: third), for: sections[pair] + number)
                default: return nil
                }
            }
        }
        return dictionary
    }

    /// 다음 기록 위치 전까지에서 마지막 `endobj`를 객체의 끝으로 본다.
    private func objectRange(at offset: Int, boundaries: [Int]) -> Range<Int>? {
        guard offset > 0, offset < bytes.count else { return nil }
        var low = 0
        var high = boundaries.count
        while low < high {
            let middle = (low + high) / 2
            if boundaries[middle] <= offset { low = middle + 1 }
            else { high = middle }
        }
        let limit = low < boundaries.count ? min(boundaries[low], bytes.count) : bytes.count
        guard let end = PDFSyntax.lastRange(of: "endobj", in: bytes, within: offset..<limit) else { return nil }
        return offset..<end.upperBound
    }

    /// 다른 객체를 가리키는 값이면 실제 값을 찾아 준다.
    private func resolved(_ value: PDFSyntax.Value?) -> PDFSyntax.Value? {
        guard case let .reference(number)? = value else { return value }
        switch locations[number] {
        case let .offset(offset, _)?:
            var parser = PDFSyntax(bytes: bytes, position: offset)
            guard parser.integer() == number, parser.integer() != nil, parser.keyword("obj") else { return nil }
            return parser.value()
        case let .compressed(container, index)?:
            guard case let .offset(offset, _)? = locations[container] else { return nil }
            var parser = PDFSyntax(bytes: bytes, position: offset)
            guard parser.integer() == container, parser.integer() != nil, parser.keyword("obj"),
                  case let .dictionary(dictionary)? = parser.value(),
                  let first = dictionary["First"]?.integer,
                  let range = streamRange(dictionary, after: parser.position),
                  let data = unfiltered(range, dictionary: dictionary) else { return nil }
            var header = PDFSyntax(bytes: data, position: 0)
            for _ in 0..<index {
                guard header.integer() != nil, header.integer() != nil else { return nil }
            }
            guard header.integer() == number, let relative = header.integer(),
                  relative >= 0, first >= 0, first + relative < data.count else { return nil }
            var content = PDFSyntax(bytes: data, position: first + relative)
            return content.value()
        default:
            return nil
        }
    }

    private func streamRange(_ dictionary: PDFSyntax.Dictionary, after position: Int) -> Range<Int>? {
        var parser = PDFSyntax(bytes: bytes, position: position)
        guard parser.keyword("stream") else { return nil }
        var start = parser.position
        if start < bytes.count, bytes[start] == 13 { start += 1 }
        if start < bytes.count, bytes[start] == 10 { start += 1 }
        guard let length = resolved(dictionary["Length"])?.integer, length >= 0, start + length <= bytes.count else { return nil }
        return start..<(start + length)
    }

    // MARK: - 압축 풀기

    private func filters(of dictionary: PDFSyntax.Dictionary) -> [String]? {
        switch resolved(dictionary["Filter"]) {
        case nil: return []
        case let .name(name)?: return [name]
        case let .array(values)?:
            let names = values.compactMap { value -> String? in
                guard case let .name(name) = value else { return nil }
                return name
            }
            return names.count == values.count ? names : nil
        default: return nil
        }
    }

    /// 압축하지 않았거나 Flate 하나로만 압축한 스트림을 푼다.
    private func unfiltered(_ range: Range<Int>, dictionary: PDFSyntax.Dictionary) -> [UInt8]? {
        guard let filters = filters(of: dictionary) else { return nil }
        if filters.isEmpty { return Array(bytes[range]) }
        guard filters == ["FlateDecode"], range.count > 2,
              // zlib 머리글 2바이트를 뺀 나머지가 Foundation이 다루는 형식이다.
              let inflated = try? (Data(bytes[range.dropFirst(2)]) as NSData).decompressed(using: .zlib) as Data else { return nil }
        let output = [UInt8](inflated)

        var parameters = resolved(dictionary["DecodeParms"])
        if case let .array(values)? = parameters { parameters = resolved(values.first) }
        guard case let .dictionary(settings)? = parameters else { return output }
        let predictor = settings["Predictor"]?.integer ?? 1
        if predictor == 1 { return output }
        guard predictor >= 10 else { return nil }
        return removePNGPrediction(
            output, colors: settings["Colors"]?.integer ?? 1,
            bits: settings["BitsPerComponent"]?.integer ?? 8, columns: settings["Columns"]?.integer ?? 1)
    }

    private func removePNGPrediction(_ data: [UInt8], colors: Int, bits: Int, columns: Int) -> [UInt8]? {
        guard (1...32).contains(colors), (1...16).contains(bits), (1...1_000_000).contains(columns) else { return nil }
        let pixel = max(colors * bits / 8, 1)
        let row = (colors * bits * columns + 7) / 8
        let rows = data.count / (row + 1)
        var output = [UInt8](repeating: 0, count: rows * row)
        for y in 0..<rows {
            let source = y * (row + 1)
            let target = y * row
            let kind = data[source]
            guard kind <= 4 else { return nil }
            for x in 0..<row {
                let left = x >= pixel ? Int(output[target + x - pixel]) : 0
                let up = y > 0 ? Int(output[target + x - row]) : 0
                let prediction: Int
                switch kind {
                case 1: prediction = left
                case 2: prediction = up
                case 3: prediction = (left + up) / 2
                case 4:
                    let corner = x >= pixel && y > 0 ? Int(output[target + x - row - pixel]) : 0
                    let estimate = left + up - corner
                    let distances = (abs(estimate - left), abs(estimate - up), abs(estimate - corner))
                    if distances.0 <= distances.1, distances.0 <= distances.2 { prediction = left }
                    else if distances.1 <= distances.2 { prediction = up }
                    else { prediction = corner }
                default: prediction = 0
                }
                output[target + x] = data[source + 1 + x] &+ UInt8(truncatingIfNeeded: prediction)
            }
        }
        return output
    }

    // MARK: - 이미지 다시 압축

    /// 회색·RGB 8비트 이미지만 다룬다. 색인 색, CMYK, 흑백 1비트, 색 반전 이미지는 원래대로 둔다.
    private func makeJob(number: Int, generation: Int, dictionary: PDFSyntax.Dictionary, end: Int) -> ImageJob? {
        if dictionary["ImageMask"] != nil || dictionary["Decode"] != nil { return nil }
        if case .array? = resolved(dictionary["Mask"]) { return nil }
        guard resolved(dictionary["BitsPerComponent"])?.integer == 8,
              let components = components(of: dictionary["ColorSpace"]),
              let range = streamRange(dictionary, after: end), range.count > 4096 else { return nil }
        return ImageJob(number: number, generation: generation, dictionary: dictionary, stream: range, components: components)
    }

    private func components(of colorSpace: PDFSyntax.Value?) -> Int? {
        switch resolved(colorSpace) {
        case .name("DeviceRGB")?: return 3
        case .name("DeviceGray")?: return 1
        case let .array(values)?:
            switch values.first {
            case .name("CalRGB")?: return 3
            case .name("CalGray")?: return 1
            case .name("ICCBased")?:
                guard values.count > 1, case let .dictionary(profile)? = resolved(values[1]),
                      let count = resolved(profile["N"])?.integer, count == 1 || count == 3 else { return nil }
                return count
            default: return nil
            }
        default: return nil
        }
    }

    private func recompress(_ job: ImageJob, quality: Double, maximumSide: Int) -> Data? {
        // 색 공간 정의는 원래 객체의 것을 그대로 쓰므로 픽셀 값을 변환하지 않는다.
        let space = job.components == 3 ? CGColorSpaceCreateDeviceRGB() : CGColorSpaceCreateDeviceGray()
        guard let image = decode(job, space: space) else { return nil }
        let scale = min(1, Double(maximumSide) / Double(max(image.width, image.height)))
        let width = max(Int((Double(image.width) * scale).rounded()), 1)
        let height = max(Int((Double(image.height) * scale).rounded()), 1)
        let info = job.components == 3 ? CGImageAlphaInfo.noneSkipLast : CGImageAlphaInfo.none
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: info.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let encoded = NSMutableData()
        guard let output = context.makeImage(),
              let destination = CGImageDestinationCreateWithData(encoded, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, output, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        // 거의 줄지 않는데 화질만 떨어지는 경우는 원래 이미지를 쓴다.
        guard CGImageDestinationFinalize(destination),
              Double(encoded.length) < Double(job.stream.count) * 0.95 else { return nil }

        var object = Data("\(job.number) \(job.generation) obj\n<<".utf8)
        let replaced: Set<String> = ["Width", "Height", "Filter", "DecodeParms", "Length", "BitsPerComponent"]
        for entry in job.dictionary.entries where !replaced.contains(entry.key) {
            object.append(contentsOf: bytes[entry.raw])
            object.append(10)
        }
        object.append(Data("""
            /Width \(width) /Height \(height) /BitsPerComponent 8 /Filter /DCTDecode /Length \(encoded.length) >>
            stream

            """.utf8))
        object.append(encoded as Data)
        object.append(Data("\nendstream\nendobj".utf8))
        return object
    }

    private func decode(_ job: ImageJob, space: CGColorSpace) -> CGImage? {
        guard let filters = filters(of: job.dictionary) else { return nil }
        if filters == ["DCTDecode"] {
            guard job.dictionary["DecodeParms"] == nil,
                  let source = CGImageSourceCreateWithData(Data(bytes[job.stream]) as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
                  image.colorSpace?.numberOfComponents == job.components else { return nil }
            return image.copy(colorSpace: space)
        }
        guard let width = resolved(job.dictionary["Width"])?.integer,
              let height = resolved(job.dictionary["Height"])?.integer,
              (1...100_000).contains(width), (1...100_000).contains(height),
              let pixels = unfiltered(job.stream, dictionary: job.dictionary),
              pixels.count >= width * height * job.components,
              let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8 * job.components,
                       bytesPerRow: width * job.components, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: provider,
                       decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    // MARK: - 새 파일 쓰기

    private func assemble(_ objects: [(number: Int, generation: Int, range: Range<Int>)], replacements: [Int: Data]) -> Data? {
        guard let trailer else { return nil }
        // 압축된 목차는 PDF 1.5부터 쓸 수 있다.
        var version = String(decoding: bytes[5..<min(8, bytes.count)], as: UTF8.self)
        if version < "1.5" { version = "1.5" }
        var output = Data("%PDF-\(version)\n%".utf8)
        output.append(contentsOf: [0xE2, 0xE3, 0xCF, 0xD3, 10])

        var offsets: [Int: (offset: Int, generation: Int)] = [:]
        for object in objects {
            offsets[object.number] = (output.count, object.generation)
            if let replacement = replacements[object.number] { output.append(replacement) }
            else { output.append(contentsOf: bytes[object.range]) }
            output.append(10)
        }
        guard output.count < Int(UInt32.max), let last = locations.keys.max() else { return nil }

        let tableNumber = last + 1
        let tableOffset = output.count
        var table = Data(capacity: (tableNumber + 1) * 8)
        func append(_ type: UInt8, _ second: Int, _ third: Int) {
            table.append(type)
            for shift in [24, 16, 8, 0] { table.append(UInt8(truncatingIfNeeded: second >> shift)) }
            for shift in [16, 8, 0] { table.append(UInt8(truncatingIfNeeded: third >> shift)) }
        }
        for number in 0..<tableNumber {
            if let entry = offsets[number] { append(1, entry.offset, entry.generation) }
            else if case let .compressed(container, index)? = locations[number] { append(2, container, index) }
            else { append(0, 0, 65535) }
        }
        append(1, tableOffset, 0)
        output.append(Data("\(tableNumber) 0 obj\n<< /Type /XRef /Size \(tableNumber + 1) /W [1 4 3] /Length \(table.count)\n".utf8))
        for entry in trailer.entries where ["Root", "Info", "ID"].contains(entry.key) {
            output.append(contentsOf: bytes[entry.raw])
            output.append(10)
        }
        output.append(Data(">>\nstream\n".utf8))
        output.append(table)
        output.append(Data("\nendstream\nendobj\nstartxref\n\(tableOffset)\n%%EOF\n".utf8))
        return output
    }
}

/// PDF 객체 문법을 읽는 작은 해석기.
struct PDFSyntax {
    indirect enum Value: Equatable {
        case name(String)
        case number(Double)
        case reference(Int)
        case array([Value])
        case dictionary(Dictionary)
        /// 문자열, 참/거짓처럼 내용을 볼 필요가 없는 값.
        case other

        var integer: Int? {
            guard case let .number(number) = self else { return nil }
            return Int(exactly: number)
        }
    }

    struct Dictionary: Equatable {
        struct Entry: Equatable {
            let key: String
            let value: Value
            /// 이름과 값을 합친 원래 바이트 범위.
            let raw: Range<Int>
        }
        var entries: [Entry] = []

        subscript(key: String) -> Value? {
            entries.last { $0.key == key }?.value
        }
    }

    let bytes: [UInt8]
    private(set) var position: Int

    init(bytes: [UInt8], position: Int) {
        self.bytes = bytes
        self.position = max(position, 0)
    }

    static func lastRange(of text: String, in bytes: [UInt8], within range: Range<Int>) -> Range<Int>? {
        let target = Array(text.utf8)
        var start = range.upperBound - target.count
        while start >= range.lowerBound {
            if bytes[start] == target[0], bytes[start..<(start + target.count)].elementsEqual(target) {
                return start..<(start + target.count)
            }
            start -= 1
        }
        return nil
    }

    private var current: UInt8? { position < bytes.count ? bytes[position] : nil }

    private static func isSpace(_ byte: UInt8) -> Bool { [0, 9, 10, 12, 13, 32].contains(byte) }
    private static func isDelimiter(_ byte: UInt8) -> Bool {
        switch byte {
        case UInt8(ascii: "("), UInt8(ascii: ")"), UInt8(ascii: "<"), UInt8(ascii: ">"), UInt8(ascii: "["),
             UInt8(ascii: "]"), UInt8(ascii: "{"), UInt8(ascii: "}"), UInt8(ascii: "/"), UInt8(ascii: "%"): return true
        default: return isSpace(byte)
        }
    }

    private mutating func skipSpace() {
        while let byte = current {
            if byte == UInt8(ascii: "%") {
                while let next = current, next != 10, next != 13 { position += 1 }
            }
            else if Self.isSpace(byte) { position += 1 }
            else { return }
        }
    }

    private mutating func token() -> ArraySlice<UInt8> {
        let start = position
        while let byte = current, !Self.isDelimiter(byte) { position += 1 }
        return bytes[start..<position]
    }

    mutating func keyword(_ text: String) -> Bool {
        let start = position
        skipSpace()
        if token().elementsEqual(text.utf8) { return true }
        position = start
        return false
    }

    mutating func integer() -> Int? {
        let start = position
        skipSpace()
        if let value = Int(String(decoding: token(), as: UTF8.self)) { return value }
        position = start
        return nil
    }

    mutating func value(depth: Int = 0) -> Value? {
        guard depth < 64 else { return nil }
        skipSpace()
        guard let byte = current else { return nil }
        let next = position + 1 < bytes.count ? bytes[position + 1] : 0
        switch byte {
        case UInt8(ascii: "/"):
            return .name(name())
        case UInt8(ascii: "<") where next == UInt8(ascii: "<"):
            return dictionary(depth: depth)
        case UInt8(ascii: "<"):
            while let byte = current, byte != UInt8(ascii: ">") { position += 1 }
            position += 1
            return .other
        case UInt8(ascii: "("):
            return skipString() ? .other : nil
        case UInt8(ascii: "["):
            position += 1
            var values: [Value] = []
            while true {
                skipSpace()
                guard let byte = current else { return nil }
                if byte == UInt8(ascii: "]") {
                    position += 1
                    return .array(values)
                }
                guard let value = value(depth: depth + 1) else { return nil }
                values.append(value)
            }
        default:
            let text = String(decoding: token(), as: UTF8.self)
            guard !text.isEmpty else { return nil }
            guard let number = Double(text) else { return .other }
            // "12 0 R" 형태면 다른 객체를 가리킨다.
            if let object = Int(text), object >= 0 {
                let end = position
                if integer() != nil, keyword("R") { return .reference(object) }
                position = end
            }
            return .number(number)
        }
    }

    private mutating func name() -> String {
        position += 1
        let raw = Array(token())
        var decoded: [UInt8] = []
        var index = 0
        while index < raw.count {
            if raw[index] == UInt8(ascii: "#"), index + 2 < raw.count,
               let byte = UInt8(String(decoding: raw[(index + 1)...(index + 2)], as: UTF8.self), radix: 16) {
                decoded.append(byte)
                index += 3
            }
            else {
                decoded.append(raw[index])
                index += 1
            }
        }
        return String(decoding: decoded, as: UTF8.self)
    }

    private mutating func dictionary(depth: Int) -> Value? {
        position += 2
        var result = Dictionary()
        while true {
            skipSpace()
            guard let byte = current else { return nil }
            if byte == UInt8(ascii: ">") {
                position += 2
                return .dictionary(result)
            }
            guard byte == UInt8(ascii: "/") else { return nil }
            let start = position
            let key = name()
            guard let value = value(depth: depth + 1) else { return nil }
            result.entries.append(.init(key: key, value: value, raw: start..<position))
        }
    }

    private mutating func skipString() -> Bool {
        var level = 0
        while let byte = current {
            position += 1
            switch byte {
            case UInt8(ascii: "\\"): position += 1
            case UInt8(ascii: "("): level += 1
            case UInt8(ascii: ")"):
                level -= 1
                if level == 0 { return true }
            default: break
            }
        }
        return false
    }
}
