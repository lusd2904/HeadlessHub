#!/usr/bin/swift
import AppKit
import CoreGraphics
import Foundation

func fail(_ message: String) -> Never {
    fputs("图标生成失败：\(message)\n", stderr)
    exit(1)
}

guard CommandLine.arguments.count == 2 else {
    fail("用法：swift scripts/generate-icon.swift <output-icns-path>")
}

let outputURL = URL(fileURLWithPath: CommandLine.arguments[1]).standardizedFileURL
let iconsetURL = outputURL.deletingLastPathComponent().appendingPathComponent("HeadlessHub.iconset", isDirectory: true)
let fm = FileManager.default
try? fm.removeItem(at: iconsetURL)
do { try fm.createDirectory(at: iconsetURL, withIntermediateDirectories: true) }
catch { fail("无法创建 iconset：\(error)") }

let sizes: [(name: String, pixels: Int)] = [
    ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024)
]

func drawIcon(pixels: Int) -> Data? {
    let side = CGFloat(pixels)
    guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
          let graphics = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = graphics
    let context = graphics.cgContext
    context.setAllowsAntialiasing(true)
    context.setShouldAntialias(true)
    let bounds = CGRect(x: 0, y: 0, width: side, height: side)
    let background = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [
        NSColor(calibratedRed: 0.055, green: 0.09, blue: 0.25, alpha: 1).cgColor,
        NSColor(calibratedRed: 0.25, green: 0.13, blue: 0.52, alpha: 1).cgColor,
        NSColor(calibratedRed: 0.08, green: 0.30, blue: 0.54, alpha: 1).cgColor
    ] as CFArray, locations: [0, 0.55, 1])!
    let bgPath = CGPath(roundedRect: bounds.insetBy(dx: side * 0.025, dy: side * 0.025), cornerWidth: side * 0.23, cornerHeight: side * 0.23, transform: nil)
    context.addPath(bgPath)
    context.clip()
    context.drawLinearGradient(background, start: CGPoint(x: 0, y: side), end: CGPoint(x: side, y: 0), options: [])
    context.setFillColor(NSColor.white.withAlphaComponent(0.07).cgColor)
    context.fillEllipse(in: CGRect(x: side * 0.57, y: side * 0.62, width: side * 0.62, height: side * 0.62))

    func window(_ rect: CGRect, tint: NSColor, alpha: CGFloat, offset: CGFloat) {
        let frame = rect.offsetBy(dx: offset, dy: offset)
        let path = CGPath(roundedRect: frame, cornerWidth: side * 0.075, cornerHeight: side * 0.075, transform: nil)
        context.setFillColor(NSColor(calibratedRed: 0.06, green: 0.09, blue: 0.19, alpha: alpha).cgColor)
        context.addPath(path)
        context.fillPath()
        context.setStrokeColor(tint.withAlphaComponent(alpha * 0.65).cgColor)
        context.setLineWidth(max(1, side * 0.008))
        context.addPath(path)
        context.strokePath()
        let titleY = frame.maxY - side * 0.13
        context.setFillColor(tint.withAlphaComponent(alpha * 0.8).cgColor)
        context.fillEllipse(in: CGRect(x: frame.minX + side * 0.075, y: titleY, width: side * 0.025, height: side * 0.025))
        context.setFillColor(NSColor.white.withAlphaComponent(alpha * 0.22).cgColor)
        context.fill(CGRect(x: frame.minX + side * 0.13, y: titleY + side * 0.006, width: side * 0.24, height: side * 0.012))
        let inner = CGRect(x: frame.minX + side * 0.07, y: frame.minY + side * 0.07, width: frame.width - side * 0.14, height: frame.height - side * 0.23)
        context.setFillColor(NSColor(calibratedRed: 0.12, green: 0.18, blue: 0.32, alpha: alpha).cgColor)
        context.fill(CGRect(x: inner.minX, y: inner.minY, width: inner.width * 0.58, height: inner.height))
        context.setFillColor(tint.withAlphaComponent(alpha * 0.9).cgColor)
        context.fillEllipse(in: CGRect(x: inner.maxX - side * 0.105, y: inner.minY + side * 0.055, width: side * 0.065, height: side * 0.065))
    }

    window(CGRect(x: side * 0.19, y: side * 0.30, width: side * 0.60, height: side * 0.45), tint: NSColor(calibratedRed: 0.28, green: 0.88, blue: 1, alpha: 1), alpha: 0.38, offset: side * 0.055)
    window(CGRect(x: side * 0.19, y: side * 0.30, width: side * 0.60, height: side * 0.45), tint: NSColor(calibratedRed: 0.56, green: 0.88, blue: 1, alpha: 1), alpha: 0.98, offset: 0)

    let glowRect = CGRect(x: side * 0.69, y: side * 0.69, width: side * 0.13, height: side * 0.13)
    context.setShadow(offset: .zero, blur: side * 0.045, color: NSColor(calibratedRed: 0.25, green: 1, blue: 0.72, alpha: 0.85).cgColor)
    context.setFillColor(NSColor(calibratedRed: 0.32, green: 1, blue: 0.72, alpha: 1).cgColor)
    context.fillEllipse(in: glowRect)
    context.setShadow(offset: .zero, blur: 0, color: nil)
    return bitmap.representation(using: .png, properties: [:])
}

for entry in sizes {
    guard let png = drawIcon(pixels: entry.pixels) else {
        fail("无法绘制 \(entry.pixels)×\(entry.pixels) PNG")
    }
    do { try png.write(to: iconsetURL.appendingPathComponent(entry.name), options: .atomic) }
    catch { fail("无法写入 \(entry.name)：\(error)") }
}

do { try fm.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true) }
catch { fail("无法创建输出目录：\(error)") }
let task = Process()
task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
task.arguments = ["-c", "icns", iconsetURL.path, "-o", outputURL.path]
do { try task.run(); task.waitUntilExit() }
catch { fail("无法启动 iconutil：\(error)") }
guard task.terminationStatus == 0 else { fail("iconutil 退出码：\(task.terminationStatus)") }
try? fm.removeItem(at: iconsetURL)
print("已生成图标：\(outputURL.path)")
