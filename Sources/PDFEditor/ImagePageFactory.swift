import AppKit
import PDFKit

/// 이미지 파일을 PDF 한 페이지로 변환한다.
enum ImagePageFactory {
    /// 기존 페이지 내용을 비율에 맞춰 새 용지 가운데에 배치한다.
    static func fittingContent(of page: PDFPage, to size: CGSize) -> PDFPage? {
        let crop = page.bounds(for: .cropBox)
        guard crop.width > 0, crop.height > 0, size.width > 0, size.height > 0 else { return nil }
        let scale = min(size.width / crop.width, size.height / crop.height)
        var box = CGRect(origin: .zero, size: size)
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { return nil }
        context.beginPDFPage(nil)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(box)
        context.saveGState()
        context.translateBy(x: (size.width - crop.width * scale) / 2, y: (size.height - crop.height * scale) / 2)
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -crop.minX, y: -crop.minY)
        context.clip(to: crop)
        AnnotationFactory.withScreenDrawingVisible(on: page) {
            page.draw(with: .cropBox, to: context)
            for annotation in page.annotations { annotation.draw(with: .cropBox, in: context) }
        }
        context.restoreGState()
        context.endPDFPage()
        context.closePDF()
        guard let document = PDFDocument(data: data as Data), let result = document.page(at: 0)?.copy() as? PDFPage else { return nil }
        result.rotation = page.rotation
        return result
    }
    /// - Parameters:
    ///   - url: 이미지 파일 경로
    ///   - width: 생성할 페이지의 가로 길이(pt). 세로는 이미지 비율에 맞춘다.
    static func makePage(from url: URL, width: CGFloat) -> PDFPage? {
        guard let image = NSImage(contentsOf: url),
              image.size.width > 0, image.size.height > 0 else { return nil }

        let aspect = image.size.height / image.size.width
        var box = CGRect(x: 0, y: 0, width: width, height: (width * aspect).rounded())

        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { return nil }

        context.beginPDFPage(nil)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        image.draw(in: box)
        NSGraphicsContext.restoreGraphicsState()
        context.endPDFPage()
        context.closePDF()

        guard let document = PDFDocument(data: data as Data),
              let page = document.page(at: 0) else { return nil }
        // 임시 문서에 묶여 있지 않도록 복사본을 사용한다.
        return (page.copy() as? PDFPage) ?? page
    }

    /// 흰 배경의 빈 페이지(기본 A4)를 만든다.
    static func makeBlankPage(size: CGSize = CGSize(width: 595, height: 842)) -> PDFPage? {
        var box = CGRect(origin: .zero, size: size)
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { return nil }
        context.beginPDFPage(nil)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(box)
        context.endPDFPage()
        context.closePDF()

        guard let document = PDFDocument(data: data as Data),
              let page = document.page(at: 0) else { return nil }
        return (page.copy() as? PDFPage) ?? page
    }
}
