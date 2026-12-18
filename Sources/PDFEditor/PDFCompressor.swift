import PDFKit
import Quartz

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
enum PDFCompressor {
    /// 줄인 PDF 데이터. 만들지 못하면 nil.
    static func compressedData(of document: PDFDocument, strength: CompressionStrength) -> Data? {
        let settings = strength.settings
        let properties: [String: Any] = [
            "FilterType": 1,
            "Name": "PDFEditor 용량 줄이기",
            "Domains": ["Applications": true],
            "FilterData": [
                "ColorSettings": [
                    "ImageSettings": [
                        "Compression Quality": settings.quality,
                        "ImageCompression": "ImageJPEGCompress",
                        "ImageScaleSettings": [
                            "ImageResolution": settings.resolution,
                            "ImageScaleInterpolate": true,
                            "ImageSizeMax": settings.maxSide,
                            "ImageSizeMin": 0,
                        ],
                    ],
                ],
            ],
        ]
        guard let filter = QuartzFilter(properties: properties) else { return nil }
        return document.dataRepresentation(options: ["QuartzFilter": filter])
    }
}
