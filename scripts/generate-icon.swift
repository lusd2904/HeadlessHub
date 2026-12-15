#!/usr/bin/swift
import AppKit
import CoreGraphics
import Foundation
import ImageIO

func fail(_ message: String) -> Never {
    fputs("图标生成失败：\(message)\n", stderr)
    exit(1)
}

guard CommandLine.arguments.count == 2 || CommandLine.arguments.count == 3 else {
    fail("用法：swift scripts/generate-icon.swift <output-icns-path> [source-png-path]")
}

let outputURL = URL(fileURLWithPath: CommandLine.arguments[1]).standardizedFileURL
let defaultSourceURL = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .appendingPathComponent("assets/AppIcon.png")
let sourceURL = CommandLine.arguments.count == 3
    ? URL(fileURLWithPath: CommandLine.arguments[2]).standardizedFileURL
    : defaultSourceURL

let fm = FileManager.default
guard fm.fileExists(atPath: sourceURL.path) else {
    fail("找不到源图标文件：\(sourceURL.path)")
}
guard let imageSource = CGImageSourceCreateWithURL(sourceURL as CFURL, nil),
      let sourceImage = CGImageSourceCreateImageAtIndex(imageSource, 0, nil) else {
    fail("无法解码源图标图像：\(sourceURL.path)")
}

let iconsetURL = outputURL.deletingLastPathComponent().appendingPathComponent("GhostDeck.iconset", isDirectory: true)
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

func drawMacOSIcon(pixels: Int, source: CGImage) -> Data? {
    let side = CGFloat(pixels)
    guard let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixels,
        pixelsHigh: pixels,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ), let graphics = NSGraphicsContext(bitmapImageRep: bitmap) else {
        return nil
    }

    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = graphics

    let context = graphics.cgContext
    context.setAllowsAntialiasing(true)
    context.setShouldAntialias(true)
    context.interpolationQuality = .high
    context.clear(CGRect(x: 0, y: 0, width: side, height: side))

    // Apple macOS icon grid: ~80.5% centered rounded square (~100px inset on 1024px) with 22.5% corner radius
    let inset = side * 0.09765
    let cardRect = CGRect(x: inset, y: inset, width: side - inset * 2, height: side - inset * 2)
    let cornerRadius = cardRect.width * 0.225
    let cardPath = CGPath(roundedRect: cardRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

    // Soft ambient shadow matching macOS Dock icons
    context.saveGState()
    context.setShadow(
        offset: CGSize(width: 0, height: -side * 0.014),
        blur: side * 0.026,
        color: NSColor.black.withAlphaComponent(0.32).cgColor
    )
    context.setFillColor(NSColor(calibratedRed: 0.16, green: 0.10, blue: 0.30, alpha: 1).cgColor)
    context.addPath(cardPath)
    context.fillPath()
    context.restoreGState()

    // Clip to rounded icon silhouette and render artwork edge-to-edge inside cardRect
    context.saveGState()
    context.addPath(cardPath)
    context.clip()
    context.draw(source, in: cardRect)

    // Subtle inner rim highlight for crisp separation on dark and light Docks
    let rimInset = max(0.5, side * 0.0012)
    let rimRect = cardRect.insetBy(dx: rimInset, dy: rimInset)
    let rimRadius = max(1, cornerRadius - rimInset)
    let rimPath = CGPath(roundedRect: rimRect, cornerWidth: rimRadius, cornerHeight: rimRadius, transform: nil)
    context.setStrokeColor(NSColor.white.withAlphaComponent(0.16).cgColor)
    context.setLineWidth(max(0.75, side * 0.0025))
    context.addPath(rimPath)
    context.strokePath()
    context.restoreGState()

    return bitmap.representation(using: .png, properties: [:])
}

for entry in sizes {
    guard let png = drawMacOSIcon(pixels: entry.pixels, source: sourceImage) else {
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
