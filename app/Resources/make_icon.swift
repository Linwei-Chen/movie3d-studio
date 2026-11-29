#!/usr/bin/env swift
// 生成 AppIcon.icns 的源图（1024×1024 PNG）。
// 用法：swift make_icon.swift /tmp/icon_1024.png
import AppKit

let size = 1024
let image = NSImage(size: NSSize(width: size, height: size))
image.lockFocus()
guard let ctx = NSGraphicsContext.current?.cgContext else { exit(1) }

// 深色圆角底
let rect = NSRect(x: 0, y: 0, width: size, height: size)
let path = NSBezierPath(roundedRect: rect.insetBy(dx: 40, dy: 40), xRadius: 220, yRadius: 220)
path.addClip()
let gradient = NSGradient(colors: [
    NSColor(srgbRed: 0.11, green: 0.14, blue: 0.20, alpha: 1),
    NSColor(srgbRed: 0.035, green: 0.045, blue: 0.065, alpha: 1),
])!
gradient.draw(in: rect, angle: -90)

// 背景网格光晕
ctx.setFillColor(NSColor(srgbRed: 0.20, green: 0.55, blue: 1.0, alpha: 0.16).cgColor)
ctx.fillEllipse(in: CGRect(x: 90, y: 520, width: 760, height: 420))

// "3D" 红蓝错位
let font = NSFont.systemFont(ofSize: 470, weight: .heavy)
func drawText(_ color: NSColor, dx: CGFloat, dy: CGFloat, alpha: CGFloat) {
    let attrs: [NSAttributedString.Key: Any] = [
        .font: font,
        .foregroundColor: color.withAlphaComponent(alpha),
    ]
    let text = NSAttributedString(string: "3D", attributes: attrs)
    let bounds = text.size()
    text.draw(at: NSPoint(x: (CGFloat(size) - bounds.width) / 2 + dx,
                          y: (CGFloat(size) - bounds.height) / 2 + dy + 30))
}
drawText(NSColor(srgbRed: 0.15, green: 0.75, blue: 1.0, alpha: 1), dx: -16, dy: 10, alpha: 0.75)
drawText(NSColor(srgbRed: 1.0, green: 0.25, blue: 0.55, alpha: 1), dx: 16, dy: -10, alpha: 0.75)
drawText(.white, dx: 0, dy: 0, alpha: 1)

image.unlockFocus()

guard let tiff = image.tiffRepresentation,
      let rep = NSBitmapImageRep(data: tiff),
      let png = rep.representation(using: .png, properties: [:]) else { exit(1) }
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "/tmp/icon_1024.png"
try png.write(to: URL(fileURLWithPath: out))
print(out)
