// 앱 아이콘(AppIcon.icns)을 생성한다.  사용법: swift Resources/make_icon.swift <출력 폴더>
import AppKit

let outDir = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")
let iconset = outDir.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

func drawIcon(in ctx: CGContext) {
    let canvas: CGFloat = 1024
    ctx.clear(CGRect(x: 0, y: 0, width: canvas, height: canvas))

    // 배경 타일 (macOS 아이콘 그리드: 824pt 정사각형, 여백 100pt)
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    let tilePath = CGPath(roundedRect: tile, cornerWidth: 186, cornerHeight: 186, transform: nil)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 28, color: CGColor(gray: 0, alpha: 0.35))
    ctx.addPath(tilePath)
    ctx.setFillColor(CGColor(red: 0.85, green: 0.2, blue: 0.2, alpha: 1))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(tilePath)
    ctx.clip()
    let colors = [
        CGColor(red: 1.00, green: 0.42, blue: 0.36, alpha: 1),
        CGColor(red: 0.78, green: 0.10, blue: 0.20, alpha: 1),
    ] as CFArray
    let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
    // 위쪽 은은한 하이라이트
    let glow = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                          colors: [CGColor(gray: 1, alpha: 0.22), CGColor(gray: 1, alpha: 0)] as CFArray,
                          locations: [0, 1])!
    ctx.drawLinearGradient(glow, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 560), options: [])
    ctx.restoreGState()

    // 페이지 크기
    let pageW: CGFloat = 400, pageH: CGFloat = 520
    let fold: CGFloat = 100

    func pagePath(_ r: CGRect) -> CGPath {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - fold))
        p.addLine(to: CGPoint(x: r.maxX - fold, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
        p.closeSubpath()
        return p
    }

    // 뒤쪽 페이지 (살짝 회전) — 여러 장이라는 느낌
    ctx.saveGState()
    ctx.translateBy(x: 512, y: 520)
    ctx.rotate(by: -9 * .pi / 180)
    let back = CGRect(x: -pageW / 2 - 10, y: -pageH / 2, width: pageW, height: pageH)
    ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 18, color: CGColor(gray: 0, alpha: 0.30))
    ctx.addPath(pagePath(back))
    ctx.setFillColor(CGColor(gray: 0.93, alpha: 1))
    ctx.fillPath()
    ctx.restoreGState()

    // 앞쪽 페이지
    ctx.saveGState()
    ctx.translateBy(x: 512, y: 520)
    ctx.rotate(by: 4 * .pi / 180)
    let front = CGRect(x: -pageW / 2, y: -pageH / 2, width: pageW, height: pageH)
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 22, color: CGColor(gray: 0, alpha: 0.35))
    ctx.addPath(pagePath(front))
    ctx.setFillColor(CGColor(gray: 1, alpha: 1))
    ctx.fillPath()
    ctx.setShadow(offset: .zero, blur: 0, color: nil)

    // 접힌 모서리
    let foldPath = CGMutablePath()
    foldPath.move(to: CGPoint(x: front.maxX - fold, y: front.maxY))
    foldPath.addLine(to: CGPoint(x: front.maxX - fold, y: front.maxY - fold))
    foldPath.addLine(to: CGPoint(x: front.maxX, y: front.maxY - fold))
    foldPath.closeSubpath()
    ctx.addPath(foldPath)
    ctx.setFillColor(CGColor(gray: 0.84, alpha: 1))
    ctx.fillPath()

    // 본문 줄
    ctx.setFillColor(CGColor(gray: 0.80, alpha: 1))
    let widths: [CGFloat] = [250, 300, 300, 190]
    var y = front.maxY - 150
    for w in widths {
        let line = CGRect(x: front.minX + 50, y: y, width: w, height: 22)
        ctx.addPath(CGPath(roundedRect: line, cornerWidth: 11, cornerHeight: 11, transform: nil))
        ctx.fillPath()
        y -= 52
    }

    // PDF 라벨
    let label = CGRect(x: front.minX - 46, y: front.minY + 70, width: 250, height: 110)
    ctx.setShadow(offset: CGSize(width: 0, height: -6), blur: 12, color: CGColor(gray: 0, alpha: 0.35))
    ctx.addPath(CGPath(roundedRect: label, cornerWidth: 26, cornerHeight: 26, transform: nil))
    ctx.setFillColor(CGColor(red: 0.80, green: 0.08, blue: 0.16, alpha: 1))
    ctx.fillPath()
    ctx.setShadow(offset: .zero, blur: 0, color: nil)

    let text = NSAttributedString(string: "PDF", attributes: [
        .font: NSFont.systemFont(ofSize: 78, weight: .heavy),
        .foregroundColor: NSColor.white,
        .kern: 3,
    ])
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    let size = text.size()
    text.draw(at: CGPoint(x: label.midX - size.width / 2, y: label.midY - size.height / 2))
    NSGraphicsContext.restoreGraphicsState()
    ctx.restoreGState()
}

func render(pixels: Int) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let gc = NSGraphicsContext(bitmapImageRep: rep)!
    let ctx = gc.cgContext
    ctx.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = gc
    drawIcon(in: ctx)
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let variants: [(name: String, pixels: Int)] = [
    ("icon_16x16", 16), ("icon_16x16@2x", 32),
    ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256),
    ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1024),
]
for v in variants {
    try render(pixels: v.pixels).write(to: iconset.appendingPathComponent("\(v.name).png"))
}
try render(pixels: 1024).write(to: outDir.appendingPathComponent("AppIcon-preview.png"))
