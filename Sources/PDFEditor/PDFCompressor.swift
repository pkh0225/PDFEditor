import PDFKit

/// 저장할 때 줄일 강도. 숫자가 클수록 파일은 작아지고 사진·스캔은 흐려진다.
enum CompressionStrength: Int, CaseIterable {
    case low = 0
    case medium = 1
    case high = 2

    var title: String {
        switch self {
        case .low: return "약하게"
        case .medium: return "보통"
        case .high: return "강하게"
        }
    }

    var detail: String {
        switch self {
        case .low: return "화질을 거의 유지합니다. 조금 줄어듭니다."
        case .medium: return "화질과 용량의 균형을 맞춥니다."
        case .high: return "용량을 가장 많이 줄입니다. 사진·스캔이 흐려질 수 있습니다."
        }
    }

    /// JPEG 품질, 목표 해상도(dpi), 이미지 최대 변 길이(픽셀)
    fileprivate var settings: (quality: Double, resolution: Int, maxSide: Int) {
        switch self {
        case .low: return (0.85, 200, 3500)
        case .medium: return (0.70, 144, 2400)
        case .high: return (0.45, 96, 1600)
        }
    }
}

/// PDF 안의 이미지를 다시 압축해 용량을 줄인다. 글자는 그대로 남아 검색·복사가 된다.
/// macOS의 Quartz 필터는 최신 버전에서 효과가 없어 이미지를 직접 다시 압축한다.
enum PDFCompressor {
    /// 줄인 PDF 데이터. 줄일 이미지가 없거나 안전하게 바꿀 수 없으면 받은 데이터를 그대로 돌려준다.
    /// `progress`에는 전체 진행률(0~1)을 알린다.
    static func compressedData(from data: Data, strength: CompressionStrength, progress: (Double) -> Void = { _ in }) -> Data {
        guard let original = PDFDocument(data: data), let recompressor = PDFImageRecompressor(data: data) else { return data }
        let settings = strength.settings
        // 이미지가 가장 큰 페이지를 가득 채운다고 보고, 목표 해상도에 필요한 만큼만 남긴다.
        let longest = (0..<original.pageCount).compactMap { original.page(at: $0)?.bounds(for: .mediaBox) }
            .map { max($0.width, $0.height) }.max() ?? 842
        let side = min(settings.maxSide, max(Int(longest / 72 * CGFloat(settings.resolution)), 1))
        // 이미지 처리가 거의 전부이고, 남은 5%는 새 파일을 만들고 확인하는 몫이다.
        guard let reduced = recompressor.recompressed(quality: settings.quality, maximumSide: side, progress: { progress($0 * 0.95) }),
              reduced.count < data.count,
              // 새로 만든 파일이 온전히 열리는지 확인한 뒤에만 쓴다.
              let checked = PDFDocument(data: reduced), checked.pageCount == original.pageCount,
              (0..<checked.pageCount).allSatisfy({ checked.page(at: $0) != nil }) else { return data }
        return reduced
    }
}
