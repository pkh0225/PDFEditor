import Foundation
import PDFKit

/// 스캔 이미지의 픽셀 수가 그대로 용지 크기(pt)로 저장된 페이지를 찾는다.
enum OversizedPage {
    /// A3 용지의 긴 변(pt). 이보다 큰 페이지만 살펴본다.
    private static let longestPaperSide: CGFloat = 420 * 72 / 25.4
    private static let a4 = CGSize(width: 210 * 72 / 25.4, height: 297 * 72 / 25.4)

    /// 페이지가 A3보다 크고, 픽셀 크기가 페이지 크기와 같은 이미지가 들어 있는가.
    /// 이미지를 함께 확인하므로 원래 큰 도면이나 해상도가 올바른 포스터는 해당하지 않는다.
    static func isOversized(_ page: PDFPage) -> Bool {
        let shown = page.bounds(for: .cropBox)
        guard max(shown.width, shown.height) > longestPaperSide + 1,
              let dictionary = page.pageRef?.dictionary,
              let resources = resources(of: dictionary) else { return false }
        return hasImage(matching: page.bounds(for: .mediaBox).size, in: resources, depth: 0)
    }

    /// 페이지에 이미지가 들어 있는가. 글자 정보도 없으면 스캔한 페이지로 본다.
    static func hasImage(_ page: PDFPage) -> Bool {
        guard let dictionary = page.pageRef?.dictionary, let resources = resources(of: dictionary) else { return false }
        return hasImage(matching: nil, in: resources, depth: 0)
    }

    /// 화면에 보이는 방향에 맞춘 A4 크기
    static func a4Size(for page: PDFPage) -> CGSize {
        let size = displayedSize(of: page)
        return size.width > size.height ? CGSize(width: a4.height, height: a4.width) : a4
    }

    /// 화면에 보이는 페이지 크기(회전 반영)
    static func displayedSize(of page: PDFPage) -> CGSize {
        let size = page.bounds(for: .cropBox).size
        return page.rotation % 180 == 0 ? size : CGSize(width: size.height, height: size.width)
    }

    /// 페이지의 리소스. 페이지에 없으면 상위 노드에서 물려받는다.
    private static func resources(of page: CGPDFDictionaryRef) -> CGPDFDictionaryRef? {
        var node = page
        // 잘못된 파일의 순환 참조에 갇히지 않도록 깊이를 제한한다.
        for _ in 0..<32 {
            var found: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(node, "Resources", &found), let found { return found }
            var parent: CGPDFDictionaryRef?
            guard CGPDFDictionaryGetDictionary(node, "Parent", &parent), let parent else { return nil }
            node = parent
        }
        return nil
    }

    /// 다른 앱에서 다시 저장한 PDF는 이미지를 폼 안에 넣기도 하므로 몇 단계 안쪽까지 찾는다. `size`가 nil이면 크기를 따지지 않는다.
    private static func hasImage(matching size: CGSize?, in resources: CGPDFDictionaryRef, depth: Int) -> Bool {
        var objects: CGPDFDictionaryRef?
        guard depth < 4, CGPDFDictionaryGetDictionary(resources, "XObject", &objects), let objects else { return false }
        var isFound = false
        CGPDFDictionaryApplyBlock(objects, { _, object, _ in
            var stream: CGPDFStreamRef?
            guard CGPDFObjectGetValue(object, .stream, &stream), let stream,
                  let dictionary = CGPDFStreamGetDictionary(stream) else { return true }
            var width: CGPDFInteger = 0
            var height: CGPDFInteger = 0
            var inner: CGPDFDictionaryRef?
            if CGPDFDictionaryGetInteger(dictionary, "Width", &width),
               CGPDFDictionaryGetInteger(dictionary, "Height", &height) {
                isFound = size.map { abs(CGFloat(width) - $0.width) <= 1 && abs(CGFloat(height) - $0.height) <= 1 } ?? true
            }
            else if CGPDFDictionaryGetDictionary(dictionary, "Resources", &inner), let inner {
                isFound = hasImage(matching: size, in: inner, depth: depth + 1)
            }
            return !isFound
        }, nil)
        return isFound
    }
}
