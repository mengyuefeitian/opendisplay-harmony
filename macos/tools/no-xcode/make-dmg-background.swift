// 生成 DMG 窗口背景图：640×420 px，1x（72 dpi），与 dmgbuild 的 window_rect 一一对应。
//
//   swiftc -o /tmp/mkbg make-dmg-background.swift && /tmp/mkbg /path/out.png "OpenDisplay Dev"
//
// 为什么自己画而不是用设计稿：这是本地开发脚手架，不该引入额外素材文件；
// 而且背景必须和图标坐标严格对齐，算出来的比画出来的不容易错位。

import AppKit

let args = CommandLine.arguments
guard args.count >= 2 else {
    FileHandle.standardError.write("usage: make-dmg-background <out.png> [app-name]\n".data(using: .utf8)!)
    exit(2)
}
let outPath = args[1]
let appName = args.count >= 3 ? args[2] : "OpenDisplay Dev"

let width: CGFloat = 640
let height: CGFloat = 380

// 显式按 640×420 像素建位图，避免 lockFocus 在 Retina 屏上偷偷生成 2x 图，
// 那样 Finder 会把背景放大一倍、和图标坐标对不上。
guard let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: Int(width), pixelsHigh: Int(height),
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0
) else { exit(1) }
rep.size = NSSize(width: width, height: height)

guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { exit(1) }
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = ctx

// ---- 底色：淡蓝灰竖向渐变（和 App 图标同一色系）
let top = NSColor(calibratedRed: 0.980, green: 0.988, blue: 0.999, alpha: 1)
let bottom = NSColor(calibratedRed: 0.867, green: 0.902, blue: 0.957, alpha: 1)
NSGradient(starting: bottom, ending: top)?.draw(in: NSRect(x: 0, y: 0, width: width, height: height), angle: 90)

// ---- 中央面板：圆角白卡，留出视觉焦点
let cardPath = NSBezierPath(roundedRect: NSRect(x: 22, y: 22, width: width - 44, height: height - 44),
                           xRadius: 26, yRadius: 26)
NSGraphicsContext.saveGraphicsState()
let shadow = NSShadow()
shadow.shadowColor = NSColor(calibratedRed: 0.13, green: 0.20, blue: 0.33, alpha: 0.13)
shadow.shadowBlurRadius = 18
shadow.shadowOffset = NSSize(width: 0, height: -3)
shadow.set()
NSColor(calibratedWhite: 1, alpha: 0.92).setFill()
cardPath.fill()
NSGraphicsContext.restoreGraphicsState()

func drawCentered(_ text: String, centerX: CGFloat, topY: CGFloat,
                  font: NSFont, color: NSColor, tracking: CGFloat = 0) {
    var attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
    if tracking != 0 { attrs[.kern] = tracking }
    let size = (text as NSString).size(withAttributes: attrs)
    // topY 以「距窗口顶部」计，方便和 Finder 的图标坐标同一套参照
    (text as NSString).draw(at: NSPoint(x: centerX - size.width / 2, y: height - topY - size.height),
                            withAttributes: attrs)
}

let ink = NSColor(calibratedRed: 0.09, green: 0.14, blue: 0.24, alpha: 1)
let subtle = NSColor(calibratedRed: 0.38, green: 0.45, blue: 0.56, alpha: 1)
let faint = NSColor(calibratedRed: 0.55, green: 0.61, blue: 0.70, alpha: 1)

drawCentered("OpenDisplay", centerX: width / 2, topY: 52,
             font: .systemFont(ofSize: 27, weight: .semibold), color: ink, tracking: -0.4)
drawCentered("把 \(appName) 拖进右侧「应用程序」完成安装", centerX: width / 2, topY: 89,
             font: .systemFont(ofSize: 13, weight: .regular), color: subtle)

// ---- 箭头：两个图标落点之间（x=160 与 x=480，y 距顶 182）
let arrowY = height - 182
let shaft = NSBezierPath()
shaft.lineWidth = 8
shaft.lineCapStyle = .round
shaft.move(to: NSPoint(x: 262, y: arrowY))
shaft.line(to: NSPoint(x: 372, y: arrowY))
NSColor(calibratedRed: 0.24, green: 0.48, blue: 0.86, alpha: 0.55).setStroke()
shaft.stroke()

let head = NSBezierPath()
head.lineWidth = 8
head.lineCapStyle = .round
head.lineJoinStyle = .round
head.move(to: NSPoint(x: 352, y: arrowY + 17))
head.line(to: NSPoint(x: 374, y: arrowY))
head.line(to: NSPoint(x: 352, y: arrowY - 17))
NSColor(calibratedRed: 0.24, green: 0.48, blue: 0.86, alpha: 0.55).setStroke()
head.stroke()

// ---- 底部：架构与构建性质，避免和正式版混淆
drawCentered("arm64 · 本地开发构建", centerX: width / 2, topY: height - 46,
             font: .systemFont(ofSize: 11, weight: .regular), color: faint)

NSGraphicsContext.restoreGraphicsState()

guard let tiff = rep.tiffRepresentation,
      let bitmap = NSBitmapImageRep(data: tiff),
      let png = bitmap.representation(using: .png, properties: [:]) else { exit(1) }
try png.write(to: URL(fileURLWithPath: outPath))
print("background: \(outPath) \(Int(width))x\(Int(height))")
