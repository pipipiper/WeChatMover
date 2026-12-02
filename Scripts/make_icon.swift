import AppKit
import CoreGraphics
import Foundation

/// WeChatMover 极简现代 macOS 风格应用图标离屏绘制（纯 Swift / CoreGraphics，无第三方依赖）：
/// - 遵循 Apple macOS HIG 图标网格（约 9.8% 外留白 + 柔和环境投影 + 连续圆角 squircle）；
/// - 背景：微信绿层次渐变（#2EE682 → #08C462 → #049449）+ 顶部柔和镜面高光 + 精细内描边；
/// - 主体：居中珠光白圆润聊天气泡（带平滑曲线尾翼与柔和立体阴影）+ 翡翠绿圆角迁移右箭头。

private func cgColor(_ hex: UInt32, alpha: CGFloat = 1.0) -> CGColor {
    CGColor(
        colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
        components: [
            CGFloat((hex >> 16) & 0xFF) / 255.0,
            CGFloat((hex >> 8) & 0xFF) / 255.0,
            CGFloat(hex & 0xFF) / 255.0,
            alpha,
        ]
    )!
}

private func makeGradient(_ colors: [CGColor], locations: [CGFloat]) -> CGGradient {
    CGGradient(
        colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
        colors: colors as CFArray,
        locations: locations
    )!
}

private func squirclePath(in rect: CGRect, radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

/// 绘制带圆润曲线尾翼的聊天气泡（左下坐标原点，macOS CoreGraphics 坐标系）。
private func chatBubblePath(in box: CGRect) -> CGPath {
    let p = CGMutablePath()
    let x = box.minX
    let y = box.minY
    let w = box.width
    let h = box.height

    let mainRect = CGRect(x: x, y: y + h * 0.145, width: w, height: h * 0.855)
    let mr = mainRect.height * 0.46
    p.addRoundedRect(in: mainRect, cornerWidth: mr, cornerHeight: mr)

    // 左下角平滑曲线尾翼
    let tail = CGMutablePath()
    let tBaseX = x + w * 0.215
    let tBaseY = mainRect.minY + mainRect.height * 0.12
    tail.move(to: CGPoint(x: tBaseX, y: tBaseY))
    tail.addQuadCurve(
        to: CGPoint(x: x + w * 0.09, y: y + h * 0.008),
        control: CGPoint(x: x + w * 0.165, y: y + h * 0.065)
    )
    tail.addQuadCurve(
        to: CGPoint(x: x + w * 0.13, y: y + h * 0.002),
        control: CGPoint(x: x + w * 0.10, y: y - h * 0.01)
    )
    tail.addQuadCurve(
        to: CGPoint(x: x + w * 0.37, y: mainRect.minY + mainRect.height * 0.04),
        control: CGPoint(x: x + w * 0.265, y: y + h * 0.035)
    )
    tail.closeSubpath()
    p.addPath(tail)
    return p
}

func drawIcon(ctx: CGContext, size s: CGFloat) {
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    // 1. macOS HIG 标准图标留白与底板尺寸
    let inset = s * 0.098
    let tileRect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let tileRadius = tileRect.width * 0.228
    let tilePath = squirclePath(in: tileRect, radius: tileRadius)

    // 底板柔和环境投影
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -s * 0.022),
        blur: s * 0.038,
        color: cgColor(0x032A16, alpha: 0.26)
    )
    ctx.addPath(tilePath)
    ctx.setFillColor(cgColor(0x07C160))
    ctx.fillPath()
    ctx.restoreGState()

    // 2. 微信绿立体渐变底板 + 顶部柔光 + 底部微妙层次
    ctx.saveGState()
    ctx.addPath(tilePath)
    ctx.clip()

    let bgGrad = makeGradient(
        [cgColor(0x2EE682), cgColor(0x08C462), cgColor(0x049449)],
        locations: [0.0, 0.52, 1.0]
    )
    ctx.drawLinearGradient(
        bgGrad,
        start: CGPoint(x: tileRect.midX - tileRect.width * 0.15, y: tileRect.maxY),
        end: CGPoint(x: tileRect.midX + tileRect.width * 0.15, y: tileRect.minY),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    )

    let sheen = makeGradient(
        [cgColor(0xFFFFFF, alpha: 0.24), cgColor(0xFFFFFF, alpha: 0.0)],
        locations: [0.0, 1.0]
    )
    ctx.drawRadialGradient(
        sheen,
        startCenter: CGPoint(x: tileRect.midX - tileRect.width * 0.10, y: tileRect.maxY + tileRect.height * 0.05),
        startRadius: 0,
        endCenter: CGPoint(x: tileRect.midX, y: tileRect.maxY * 0.85),
        endRadius: tileRect.width * 0.78,
        options: []
    )

    let bottomShade = makeGradient(
        [cgColor(0x014722, alpha: 0.20), cgColor(0x014722, alpha: 0.0)],
        locations: [0.0, 1.0]
    )
    ctx.drawLinearGradient(
        bottomShade,
        start: CGPoint(x: tileRect.midX, y: tileRect.minY),
        end: CGPoint(x: tileRect.midX, y: tileRect.minY + tileRect.height * 0.28),
        options: []
    )

    // 3. 居中珠光白圆润聊天气泡
    let bubbleW = tileRect.width * 0.70
    let bubbleH = tileRect.height * 0.57
    let bubbleRect = CGRect(
        x: tileRect.midX - bubbleW * 0.5,
        y: tileRect.minY + tileRect.height * 0.20,
        width: bubbleW,
        height: bubbleH
    )
    let bubble = chatBubblePath(in: bubbleRect)

    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -tileRect.height * 0.028),
        blur: tileRect.width * 0.055,
        color: cgColor(0x024E26, alpha: 0.26)
    )
    ctx.addPath(bubble)
    ctx.setFillColor(cgColor(0xFFFFFF))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(bubble)
    ctx.clip()
    let bubbleGrad = makeGradient(
        [cgColor(0xFFFFFF), cgColor(0xEFFAF3)],
        locations: [0.0, 1.0]
    )
    ctx.drawLinearGradient(
        bubbleGrad,
        start: CGPoint(x: bubbleRect.midX, y: bubbleRect.maxY),
        end: CGPoint(x: bubbleRect.midX, y: bubbleRect.minY),
        options: []
    )
    ctx.restoreGState()

    // 4. 气泡内居中：圆润翡翠绿迁移右箭头
    let bubbleBodyMidY = bubbleRect.minY + bubbleRect.height * (0.145 + 0.4275)
    let arrowStartX = bubbleRect.minX + bubbleRect.width * 0.23
    let arrowTipX = bubbleRect.minX + bubbleRect.width * 0.77
    let arrowStroke = tileRect.width * 0.072
    let chevronSpan = tileRect.height * 0.12

    ctx.saveGState()
    let arrowPath = CGMutablePath()
    arrowPath.move(to: CGPoint(x: arrowStartX, y: bubbleBodyMidY))
    arrowPath.addLine(to: CGPoint(x: arrowTipX - arrowStroke * 0.15, y: bubbleBodyMidY))
    arrowPath.move(to: CGPoint(x: arrowTipX - chevronSpan, y: bubbleBodyMidY + chevronSpan))
    arrowPath.addLine(to: CGPoint(x: arrowTipX, y: bubbleBodyMidY))
    arrowPath.addLine(to: CGPoint(x: arrowTipX - chevronSpan, y: bubbleBodyMidY - chevronSpan))

    let strokedArrow = arrowPath.copy(
        strokingWithWidth: arrowStroke,
        lineCap: .round,
        lineJoin: .round,
        miterLimit: 4
    )
    ctx.addPath(strokedArrow)
    ctx.clip()
    let arrowGrad = makeGradient(
        [cgColor(0x13D46D), cgColor(0x049B4C)],
        locations: [0.0, 1.0]
    )
    ctx.drawLinearGradient(
        arrowGrad,
        start: CGPoint(x: arrowStartX, y: bubbleBodyMidY + chevronSpan),
        end: CGPoint(x: arrowTipX, y: bubbleBodyMidY - chevronSpan),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    )
    ctx.restoreGState()

    // 5. 底板 1px 内高光描边
    let innerBorder = tileRect.insetBy(dx: max(0.8, s * 0.0025), dy: max(0.8, s * 0.0025))
    let innerPath = squirclePath(in: innerBorder, radius: tileRadius - max(0.8, s * 0.0025))
    ctx.addPath(innerPath)
    ctx.setStrokeColor(cgColor(0xFFFFFF, alpha: 0.24))
    ctx.setLineWidth(max(1.0, s * 0.0045))
    ctx.strokePath()

    ctx.restoreGState()
}

func render(px: Int, to url: URL) throws {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    NSGraphicsContext.saveGraphicsState()
    let nsCtx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = nsCtx
    drawIcon(ctx: nsCtx.cgContext, size: CGFloat(px))
    NSGraphicsContext.restoreGraphicsState()
    try rep.representation(using: .png, properties: [:])!.write(to: url)
}

let iconset = URL(fileURLWithPath: "Resources/AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

let entries: [(name: String, px: Int)] = [
    ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024),
]
for entry in entries {
    try render(px: entry.px, to: iconset.appendingPathComponent(entry.name))
}
print("iconset 已生成：\(iconset.path)")
