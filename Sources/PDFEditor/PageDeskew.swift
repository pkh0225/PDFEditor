import AppKit
import PDFKit
import Vision

/// 스캔 페이지의 글자 기울기를 재고, 수평이 되도록 돌린 페이지를 만든다.
enum PageDeskew {
    /// 이보다 작은 기울기는 이미 수평으로 본다.
    static let minimumDegrees = 0.15
    /// 이 기능이 바로잡는 최대 기울기. 그보다 크면 90° 회전 쪽이다.
    static let maximumDegrees = 15.0

    enum Outcome {
        case noText
        case alreadyLevel
        case tooTilted
        case failed
        case deskewed(CGImage)
    }

    /// 화면에 보이는 방향 그대로 페이지를 그린다. 주석도 포함한다.
    static func render(_ page: PDFPage, scale: CGFloat) -> CGImage? {
        let box = page.bounds(for: .cropBox)
        let swapped = page.rotation % 180 != 0
        let pointWidth = swapped ? box.height : box.width
        let pointHeight = swapped ? box.width : box.height
        let width = max(Int((pointWidth * scale).rounded()), 1)
        let height = max(Int((pointHeight * scale).rounded()), 1)
        if let context = CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            // 비트맵 첫 줄이 화면 위쪽이 되게 맞춘 뒤, 페이지 좌표로 그린다.
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: scale, y: -scale)
            applyDisplayRotation(page.rotation, pointWidth: pointWidth, pointHeight: pointHeight, in: context)
            context.translateBy(x: -box.minX, y: -box.minY)
            page.draw(with: .cropBox, to: context)
            for annotation in page.annotations {
                annotation.draw(with: .cropBox, in: context)
            }
            return context.makeImage()
        }
        return nil
    }

    /// 글자가 있으면 기울기를 재고, 필요하면 수평으로 돌린 그림을 돌려준다.
    static func analyze(_ image: CGImage, hasTextLayer: Bool) -> Outcome {
        if !hasTextLayer && !containsText(image) { return .noText }
        if let gray = grayPixels(image) {
            return deskew(image, gray: gray)
        }
        return .failed
    }

    private static func deskew(_ image: CGImage, gray: (data: [UInt8], width: Int, height: Int)) -> Outcome {
        let angle = skewDegrees(gray.data, width: gray.width, height: gray.height)
        if abs(angle) >= maximumDegrees - 0.2 { return .tooTilted }
        if abs(angle) < minimumDegrees { return .alreadyLevel }
        // 측정한 기울기만큼 같은 방향으로 돌려야 수평이 된다.
        if let corrected = rotate(image, degrees: angle) {
            return .deskewed(corrected)
        }
        return .failed
    }

    /// 돌린 그림을 원래 해상도의 PDF 한 페이지로 만든다.
    static func page(from image: CGImage, scale: CGFloat) -> PDFPage? {
        let pointSize = CGSize(
            width: CGFloat(image.width) / scale,
            height: CGFloat(image.height) / scale)
        var box = CGRect(origin: .zero, size: pointSize)
        let data = NSMutableData()
        if let consumer = CGDataConsumer(data: data as CFMutableData),
           let context = CGContext(consumer: consumer, mediaBox: &box, nil) {
            context.beginPDFPage(nil)
            // 비트맵의 위쪽이 페이지 위쪽에 오도록 그린다.
            context.translateBy(x: 0, y: box.height)
            context.scaleBy(x: 1, y: -1)
            context.draw(image, in: CGRect(origin: .zero, size: box.size))
            context.endPDFPage()
            context.closePDF()
            if let document = PDFDocument(data: data as Data),
               let page = document.page(at: 0) {
                return (page.copy() as? PDFPage) ?? page
            }
        }
        return nil
    }

    // MARK: - 글자 확인

    private static func containsText(_ image: CGImage) -> Bool {
        if recognizeText(in: image, level: .fast) { return true }
        return recognizeText(in: image, level: .accurate)
    }

    private static func recognizeText(in image: CGImage, level: VNRequestTextRecognitionLevel) -> Bool {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = level
        request.recognitionLanguages = ["ko-KR", "en-US"]
        request.usesLanguageCorrection = false
        do {
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        }
        catch {
            return false
        }
        let observations = request.results ?? []
        return observations.contains { observation in
            (observation.topCandidates(1).first?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).count >= 2
        }
    }

    // MARK: - 기울기

    /// 가로 투영이 가장 또렷해지는 각도. 글줄과 표 선이 수평일수록 점수가 커진다.
    private static func skewDegrees(_ pixels: [UInt8], width: Int, height: Int) -> Double {
        var bestAngle = 0.0
        var bestScore = -1.0
        for step in -75...75 {
            let angle = Double(step) / 5
            let value = projectionScore(pixels, width: width, height: height, degrees: angle)
            if value > bestScore {
                bestScore = value
                bestAngle = angle
            }
        }
        let start = bestAngle - 0.3
        for step in 0...12 {
            let angle = start + Double(step) * 0.05
            let value = projectionScore(pixels, width: width, height: height, degrees: angle)
            if value > bestScore {
                bestScore = value
                bestAngle = angle
            }
        }
        return bestAngle
    }

    private static func projectionScore(_ pixels: [UInt8], width: Int, height: Int, degrees: Double) -> Double {
        let radians = degrees * .pi / 180
        let cosine = cos(radians)
        let sine = sin(radians)
        let centerX = Double(width) / 2
        let centerY = Double(height) / 2
        var projection = [Double](repeating: 0, count: height)
        let step = 2
        for y in stride(from: 0, to: height, by: step) {
            for x in stride(from: 0, to: width, by: step) {
                let dx = Double(x) - centerX
                let dy = Double(y) - centerY
                let sourceX = Int((centerX + dx * cosine - dy * sine).rounded())
                let sourceY = Int((centerY + dx * sine + dy * cosine).rounded())
                if sourceX >= 0, sourceY >= 0, sourceX < width, sourceY < height {
                    let dark = 255 - Int(pixels[sourceY * width + sourceX])
                    if dark > 40 {
                        projection[y] += Double(dark)
                    }
                }
            }
        }
        var total = 0.0
        for y in 1..<height {
            let delta = projection[y] - projection[y - 1]
            total += delta * delta
        }
        return total
    }

    // MARK: - 그림

    private static func grayPixels(_ image: CGImage) -> (data: [UInt8], width: Int, height: Int)? {
        let width = image.width
        let height = image.height
        var pixels = [UInt8](repeating: 255, count: width * height)
        let drawn = pixels.withUnsafeMutableBytes { raw -> Bool in
            if let context = CGContext(
                data: raw.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue) {
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                return true
            }
            return false
        }
        if !drawn { return nil }
        return (pixels, width, height)
    }

    /// 그림 전체를 `degrees`만큼 돌리고, 모서리가 잘리지 않게 흰 바탕으로 넓힌다.
    private static func rotate(_ image: CGImage, degrees: Double) -> CGImage? {
        let radians = degrees * .pi / 180
        let width = CGFloat(image.width)
        let height = CGFloat(image.height)
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
            .applying(CGAffineTransform(rotationAngle: radians))
        let outWidth = max(Int(ceil(abs(bounds.width))), 1)
        let outHeight = max(Int(ceil(abs(bounds.height))), 1)
        if let context = CGContext(
            data: nil, width: outWidth, height: outHeight,
            bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: outWidth, height: outHeight))
            context.translateBy(x: CGFloat(outWidth) / 2, y: CGFloat(outHeight) / 2)
            context.rotate(by: radians)
            context.draw(image, in: CGRect(x: -width / 2, y: -height / 2, width: width, height: height))
            return context.makeImage()
        }
        return nil
    }

    /// `PDFPage.draw`는 페이지 회전을 적용하지 않으므로, 화면에 보이는 방향으로 돌린다.
    private static func applyDisplayRotation(
        _ rotation: Int, pointWidth: CGFloat, pointHeight: CGFloat, in context: CGContext
    ) {
        switch (rotation % 360 + 360) % 360 {
        case 90:
            context.translateBy(x: pointWidth, y: 0)
            context.rotate(by: .pi / 2)
        case 180:
            context.translateBy(x: pointWidth, y: pointHeight)
            context.rotate(by: .pi)
        case 270:
            context.translateBy(x: 0, y: pointHeight)
            context.rotate(by: -.pi / 2)
        default:
            break
        }
    }
}
