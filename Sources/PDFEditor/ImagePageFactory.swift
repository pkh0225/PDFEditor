import AppKit
import PDFKit

/// 이미지 파일을 PDF 한 페이지로 변환한다.
enum ImagePageFactory {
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

    /// 페이지를 `width`에 맞춰 다시 그린다. 회전은 내용에 반영되고, 결과는 회전 0이다.
    /// 이미 그 너비면 nil (원본을 그대로 쓴다).
    static func fitted(_ page: PDFPage, width: CGFloat) -> PDFPage? {
        let box = page.bounds(for: .cropBox)
        let rotation = page.rotation
        let displayWidth = rotation % 180 != 0 ? box.height : box.width
        let displayHeight = rotation % 180 != 0 ? box.width : box.height
        guard displayWidth > 1, width > 1, abs(displayWidth - width) >= 2 else { return nil }

        let scale = width / displayWidth
        var media = CGRect(
            x: 0, y: 0,
            width: width,
            height: max((displayHeight * scale).rounded(), 1)
        )
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &media, nil) else { return nil }

        context.beginPDFPage(nil)
        context.saveGState()
        context.scaleBy(x: scale, y: scale)
        page.draw(with: .cropBox, to: context)
        context.restoreGState()
        context.endPDFPage()
        context.closePDF()

        guard let document = PDFDocument(data: data as Data),
              let drawn = document.page(at: 0) else { return nil }
        return (drawn.copy() as? PDFPage) ?? drawn
    }
}
