import AppKit
import CoreGraphics
import Foundation

/// WeChatMover 现代 macOS 风格应用图标离屏绘制（纯 Swift / CoreGraphics，无第三方依赖）：
/// - 遵循 Apple macOS HIG 图标网格（约 9.8% 外留白 + 柔和环境投影 + 连续圆角 squircle）；
/// - 背景：微信绿层次渐变（#26DF7A → #07C160 → #04964A）+ 顶部柔和镜面高光 + 精细内描边；
/// - 主体：珠光白圆润聊天气泡（带平滑曲线尾翼与柔和立体阴影）+ 精致圆角翡翠绿迁移右箭头；
/// - 右下角：极简银白外置硬盘徽章（含状态指示灯），一眼传达「微信数据 → 外置硬盘」。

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

/// 近似 Apple continuous squircle 路径。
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
    let r = h * 0.44

    // 主体椭圆感圆角矩形 + 左下自然平滑曲线尾翼
    let mainRect = CGRect(x: x, y: y + h * 0.14, width: w, height: h * 0.86)
    let mr = min(r, mainRect.height * 0.48)
    p.addRoundedRect(in: mainRect, cornerWidth: mr, cornerHeight: mr)

    // 平滑曲线尾翼（左下角）
    let tail = CGMutablePath()
    let tBaseX = x + w * 0.21
    let tBaseY = mainRect.minY + mainRect.height * 0.12
    tail.move(to: CGPoint(x: tBaseX, y: tBaseY))
    tail.addQuadCurve(
        to: CGPoint(x: x + w * 0.085, y: y + h * 0.005),
        control: CGPoint(x: x + w * 0.16, y: y + h * 0.06)
    )
    tail.addQuadCurve(
        to: CGPoint(x: x + w * 0.125, y: y + h * 0.00),
        control: CGPoint(x: x + w * 0.095, y: y - h * 0.012)
    )
    tail.addQuadCurve(
        to: CGPoint(x: x + w * 0.37, y: mainRect.minY + mainRect.height * 0.04),
        control: CGPoint(x: x + w * 0.26, y: y + h * 0.03)
    )
    tail.closeSubpath()
    p.addPath(tail)
    return p
}

func drawIcon(ctx: CGContext, size s: CGFloat) {
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    // 1. macOS HIG 标准图标留白与底板尺寸（约 80.4% 主体区）
    let inset = s * 0.098
    let tileRect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let tileRadius = tileRect.width * 0.228
    let tilePath = squirclePath(in: tileRect, radius: tileRadius)

    // 底板柔和环境投影
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -s * 0.022),
        blur: s * 0.038,
        color: cgColor(0x032A16, alpha: 0.28)
    )
    ctx.addPath(tilePath)
    ctx.setFillColor(cgColor(0x07C160))
    ctx.fillPath()
    ctx.restoreGState()

    // 2. 微信绿立体渐变底板 + 顶部柔光 + 微妙内高光边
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

    // 顶部柔和径向高光（Apple 玻璃质感）
    let sheen = makeGradient(
        [cgColor(0xFFFFFF, alpha: 0.26), cgColor(0xFFFFFF, alpha: 0.0)],
        locations: [0.0, 1.0]
    )
    ctx.drawRadialGradient(
        sheen,
        startCenter: CGPoint(x: tileRect.midX - tileRect.width * 0.12, y: tileRect.maxY + tileRect.height * 0.05),
        startRadius: 0,
        endCenter: CGPoint(x: tileRect.midX, y: tileRect.maxY * 0.85),
        endRadius: tileRect.width * 0.78,
        options: []
    )

    // 底部柔和环境暗角增加厚重感
    let bottomShade = makeGradient(
        [cgColor(0x014722, alpha: 0.22), cgColor(0x014722, alpha: 0.0)],
        locations: [0.0, 1.0]
    )
    ctx.drawLinearGradient(
        bottomShade,
        start: CGPoint(x: tileRect.midX, y: tileRect.minY),
        end: CGPoint(x: tileRect.midX, y: tileRect.minY + tileRect.height * 0.28),
        options: []
    )

    // 3. 主视觉：珠光白圆润聊天气泡（微偏左上，给右下外置盘徽章留出优雅呼吸空间）
    let bubbleRect = CGRect(
        x: tileRect.minX + tileRect.width * 0.135,
        y: tileRect.minY + tileRect.height * 0.245,
        width: tileRect.width * 0.675,
        height: tileRect.height * 0.545
    )
    let bubble = chatBubblePath(in: bubbleRect)

    // 气泡立体投影
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -tileRect.height * 0.028),
        blur: tileRect.width * 0.055,
        color: cgColor(0x024E26, alpha: 0.28)
    )
    ctx.addPath(bubble)
    ctx.setFillColor(cgColor(0xFFFFFF))
    ctx.fillPath()
    ctx.restoreGState()

    // 气泡珠光渐变填充
    ctx.saveGState()
    ctx.addPath(bubble)
    ctx.clip()
    let bubbleGrad = makeGradient(
        [cgColor(0xFFFFFF), cgColor(0xF0FAF4)],
        locations: [0.0, 1.0]
    )
    ctx.drawLinearGradient(
        bubbleGrad,
        start: CGPoint(x: bubbleRect.midX, y: bubbleRect.maxY),
        end: CGPoint(x: bubbleRect.midX, y: bubbleRect.minY),
        options: []
    )
    ctx.restoreGState()

    // 4. 气泡内部：圆润翡翠绿迁移右箭头（流畅描边 + 圆端帽 + 圆拐角）
    let bubbleBodyMidY = bubbleRect.minY + bubbleRect.height * (0.14 + 0.43)
    let arrowStartX = bubbleRect.minX + bubbleRect.width * 0.225
    let arrowTipX = bubbleRect.minX + bubbleRect.width * 0.775
    let arrowStroke = tileRect.width * 0.068
    let chevronSpan = tileRect.height * 0.112

    ctx.saveGState()
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.setLineWidth(arrowStroke)

    // 构造箭头路径并通过 strokingWithWidth 转成可渐变填充的实心轮廓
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

    // 5. 右下角精致外置硬盘徽章（深空灰钛金属质感 SSD 卡片 + 翡翠绿发光指示灯，与白色气泡形成高级对比）
    let driveW = tileRect.width * 0.375
    let driveH = tileRect.height * 0.22
    let driveRect = CGRect(
        x: tileRect.maxX - tileRect.width * 0.11 - driveW,
        y: tileRect.minY + tileRect.height * 0.115,
        width: driveW,
        height: driveH
    )
    let driveRadius = driveH * 0.34
    let drivePath = squirclePath(in: driveRect, radius: driveRadius)

    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -tileRect.height * 0.024),
        blur: tileRect.width * 0.045,
        color: cgColor(0x012B15, alpha: 0.40)
    )
    ctx.addPath(drivePath)
    ctx.setFillColor(cgColor(0x182620))
    ctx.fillPath()
    ctx.restoreGState()

    // 深空灰钛金属渐变表面 + 细微高光描边
    ctx.saveGState()
    ctx.addPath(drivePath)
    ctx.clip()
    let driveGrad = makeGradient(
        [cgColor(0x2D4238), cgColor(0x182620), cgColor(0x111B17)],
        locations: [0.0, 0.55, 1.0]
    )
    ctx.drawLinearGradient(
        driveGrad,
        start: CGPoint(x: driveRect.midX, y: driveRect.maxY),
        end: CGPoint(x: driveRect.midX, y: driveRect.minY),
        options: []
    )
    let driveBorder = driveRect.insetBy(dx: max(0.7, s * 0.002), dy: max(0.7, s * 0.002))
    ctx.addPath(squirclePath(in: driveBorder, radius: driveRadius - max(0.7, s * 0.002)))
    ctx.setStrokeColor(cgColor(0xFFFFFF, alpha: 0.24))
    ctx.setLineWidth(max(1.0, s * 0.004))
    ctx.strokePath()
    ctx.restoreGState()

    // 硬盘正面细节：左侧浅银色接口横槽 + 右侧发光翡翠绿 LED 圆点
    let slotH = driveH * 0.165
    let slotW = driveW * 0.42
    let slotRect = CGRect(
        x: driveRect.minX + driveW * 0.15,
        y: driveRect.midY - slotH * 0.5,
        width: slotW,
        height: slotH
    )
    ctx.addPath(CGPath(roundedRect: slotRect, cornerWidth: slotH * 0.5, cornerHeight: slotH * 0.5, transform: nil))
    ctx.setFillColor(cgColor(0xD6E7DE, alpha: 0.48))
    ctx.fillPath()

    let ledD = driveH * 0.29
    let ledRect = CGRect(
        x: driveRect.maxX - driveW * 0.16 - ledD,
        y: driveRect.midY - ledD * 0.5,
        width: ledD,
        height: ledD
    )
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: ledD * 0.75, color: cgColor(0x2EE682, alpha: 0.95))
    ctx.setFillColor(cgColor(0x2EE682))
    ctx.fillEllipse(in: ledRect)
    ctx.restoreGState()

    // 6. 底板 1px 精致内高光描边（增强深色/浅色 Dock 边缘立体感）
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
