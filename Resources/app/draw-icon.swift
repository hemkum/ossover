// SPDX-License-Identifier: GPL-3.0-or-later
// Draws the app icon as a 1024 x 1024 PNG: two crossed rings on a dark rounded square.
// Usage: swift Resources/app/draw-icon.swift Resources/app/AppIcon.png
// make-app.sh turns the PNG into AppIcon.icns with sips and iconutil.

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let size = 1024
let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.png")
let space = CGColorSpace(name: CGColorSpace.sRGB)!
guard let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { fatalError("no context") }

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

// Apple's macOS icon grid: an 824 x 824 body with a 100 px margin.
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let bodyPath = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)

ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: rgb(0x000000, 0.35))
ctx.addPath(bodyPath)
ctx.setFillColor(rgb(0x1E2140))
ctx.fillPath()
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(bodyPath)
ctx.clip()
let gradient = CGGradient(colorsSpace: space, colors: [rgb(0x5B3FD0), rgb(0x1E2140)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(gradient, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])

// Two rings that cross: two systems that work together.
let radius: CGFloat = 190
let lineWidth: CGFloat = 64
ctx.setLineWidth(lineWidth)
ctx.setStrokeColor(rgb(0xFFFFFF, 0.55))
ctx.strokeEllipse(in: CGRect(x: 512 + 105 - radius, y: 512 - radius, width: radius * 2, height: radius * 2))
ctx.setStrokeColor(rgb(0xFFFFFF))
ctx.strokeEllipse(in: CGRect(x: 512 - 105 - radius, y: 512 - radius, width: radius * 2, height: radius * 2))
ctx.restoreGState()

guard let image = ctx.makeImage(),
      let dest = CGImageDestinationCreateWithURL(out as CFURL, UTType.png.identifier as CFString, 1, nil) else {
    fatalError("cannot write \(out.path)")
}
CGImageDestinationAddImage(dest, image, nil)
guard CGImageDestinationFinalize(dest) else { fatalError("cannot write \(out.path)") }
print(out.path)
