import AppKit

// Moly 应用图标生成脚本：路径单点概念
// 中性暖白底 + 近黑阶梯路径线 + 深绿实心「当前行动」圆点，颜色取自 MolyTheme。
// 用法: swift design/app-icon.swift <输出路径.png>（输出 1024×1024 无 alpha PNG）

let outputPath = CommandLine.arguments[1]
let size = 1024

let colorSpace = CGColorSpaceCreateDeviceRGB()
let cg = CGContext(
    data: nil,
    width: size,
    height: size,
    bitsPerComponent: 8,
    bytesPerRow: size * 4,
    space: colorSpace,
    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
)!

let ctx = NSGraphicsContext(cgContext: cg, flipped: false)
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = ctx
ctx.imageInterpolation = .high
ctx.shouldAntialias = true

let side = CGFloat(size)
let canvas = NSRect(x: 0, y: 0, width: side, height: side)

// 背景：MolyTheme 浅色背景（中性暖白）
NSColor(calibratedRed: 0.965, green: 0.958, blue: 0.925, alpha: 1).setFill()
canvas.fill()

let ink = NSColor(calibratedRed: 0.080, green: 0.090, blue: 0.084, alpha: 1)
let green = NSColor(calibratedRed: 0.105, green: 0.350, blue: 0.245, alpha: 1)

// 阶梯路径：左低右高，在「当前」处抬升一级，圆头圆接
let path = NSBezierPath()
path.move(to: NSPoint(x: 140, y: 460))
path.line(to: NSPoint(x: 468, y: 460))
path.line(to: NSPoint(x: 556, y: 564))
path.line(to: NSPoint(x: 884, y: 564))
path.lineWidth = 40
path.lineCapStyle = .round
path.lineJoinStyle = .round
ink.setStroke()
path.stroke()

// 当前行动：唯一的深绿实心圆点，位于路径拐点
green.setFill()
let dotD: CGFloat = 240
let dot = NSBezierPath(ovalIn: NSRect(x: 512 - dotD / 2, y: 512 - dotD / 2, width: dotD, height: dotD))
dot.fill()

NSGraphicsContext.restoreGraphicsState()

let image = cg.makeImage()!
let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!
try png.write(to: URL(fileURLWithPath: outputPath))
print("written: \(outputPath)")
