// Draws Woodshed's app icon and writes every size the macOS asset catalog wants.
// Run from the repo root:  swift tools/make_icon.swift
//
// The mark is the app's own stereo waveform (fuchsia up, violet down) with a purple
// loop band across the middle, on the Futureproof dark tile.

import AppKit
import CoreGraphics

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255, alpha: a)
}

let purple = 0xa373f8 as UInt32
let waveL = 0xe879f9 as UInt32, waveLDeep = 0xc026d3 as UInt32
let waveR = 0x8b5cf6 as UInt32, waveRDeep = 0x6d28d9 as UInt32

func drawIcon(_ ctx: CGContext, _ S: CGFloat) {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    func grad(_ stops: [(CGColor, CGFloat)]) -> CGGradient {
        CGGradient(colorsSpace: space, colors: stops.map { $0.0 } as CFArray, locations: stops.map { $0.1 })!
    }
    // CoreGraphics is y-up; flip so the maths below reads top-down.
    ctx.translateBy(x: 0, y: S); ctx.scaleBy(x: 1, y: -1)
    let u = S / 1024

    // Apple's macOS grid: an 824-pt tile centred on a 1024 canvas, ~185 corner radius.
    let tile = CGRect(x: 100 * u, y: 100 * u, width: 824 * u, height: 824 * u)
    let shape = CGPath(roundedRect: tile, cornerWidth: 185 * u, cornerHeight: 185 * u, transform: nil)

    // Drop shadow under the tile.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: 10 * u), blur: 24 * u, color: rgb(0x030414, 0.55))
    ctx.addPath(shape); ctx.setFillColor(rgb(0x120c1c)); ctx.fillPath()
    ctx.restoreGState()

    // Tile: deep plum gradient with the app's soft purple glows.
    ctx.saveGState()
    ctx.addPath(shape); ctx.clip()
    ctx.drawLinearGradient(grad([(rgb(0x241a3a), 0), (rgb(0x120c1c), 0.6), (rgb(0x0a0712), 1)]),
                           start: CGPoint(x: tile.midX, y: tile.minY), end: CGPoint(x: tile.midX, y: tile.maxY), options: [])
    ctx.drawRadialGradient(grad([(rgb(0x5d2da8, 0.55), 0), (rgb(0x5d2da8, 0), 1)]),
                           startCenter: CGPoint(x: tile.midX + 150 * u, y: tile.minY + 60 * u), startRadius: 0,
                           endCenter: CGPoint(x: tile.midX + 150 * u, y: tile.minY + 60 * u), endRadius: 520 * u, options: [])
    ctx.drawRadialGradient(grad([(rgb(0xc026d3, 0.22), 0), (rgb(0xc026d3, 0), 1)]),
                           startCenter: CGPoint(x: tile.minX + 120 * u, y: tile.maxY - 40 * u), startRadius: 0,
                           endCenter: CGPoint(x: tile.minX + 120 * u, y: tile.maxY - 40 * u), endRadius: 460 * u, options: [])

    let mid = tile.midY
    let half: CGFloat = 250 * u

    // Loop band behind the waveform.
    let loopX0 = 356 * u, loopX1 = 618 * u   // edges sit in the gaps around bars 4–8
    let band = CGRect(x: loopX0, y: mid - 300 * u, width: loopX1 - loopX0, height: 600 * u)
    ctx.setFillColor(rgb(purple, 0.16)); ctx.fill(band)

    // Waveform: chunky rounded bars so it still reads at 16 px.
    let heights: [CGFloat] = [0.18, 0.32, 0.26, 0.50, 0.40, 0.72, 0.95, 0.82, 1.00, 0.68, 0.46, 0.58, 0.30, 0.22]
    let rights: [CGFloat]  = [0.14, 0.26, 0.30, 0.44, 0.36, 0.64, 0.88, 0.76, 0.92, 0.62, 0.40, 0.50, 0.26, 0.18]
    let barW: CGFloat = 28 * u, pitch: CGFloat = 50 * u
    let x0 = tile.midX - (CGFloat(heights.count) * pitch - (pitch - barW)) / 2
    let up = CGMutablePath(), down = CGMutablePath()
    for (i, h) in heights.enumerated() {
        let x = x0 + CGFloat(i) * pitch
        let hu = max(barW, h * half), hd = max(barW, rights[i] * half)
        up.addRoundedRect(in: CGRect(x: x, y: mid - hu - 4 * u, width: barW, height: hu + barW / 2),
                          cornerWidth: barW / 2, cornerHeight: barW / 2)
        down.addRoundedRect(in: CGRect(x: x, y: mid - barW / 2 + 4 * u, width: barW, height: hd + barW / 2),
                            cornerWidth: barW / 2, cornerHeight: barW / 2)
    }
    func paint(_ path: CGPath, deep: UInt32, tip: UInt32, toward: CGFloat, clipY: CGRect) {
        // Glow, then the gradient body, clipped to its own half so the round caps meet flat at the centre.
        ctx.saveGState()
        ctx.clip(to: clipY)
        ctx.setShadow(offset: .zero, blur: 28 * u, color: rgb(tip, 0.8))
        ctx.addPath(path); ctx.setFillColor(rgb(deep)); ctx.fillPath()
        ctx.restoreGState()
        ctx.saveGState()
        ctx.clip(to: clipY)
        ctx.addPath(path); ctx.clip()
        ctx.drawLinearGradient(grad([(rgb(deep, 0.75), 0), (rgb(deep), 0.45), (rgb(tip), 1)]),
                               start: CGPoint(x: 0, y: mid), end: CGPoint(x: 0, y: mid + toward), options: [.drawsAfterEndLocation])
        ctx.restoreGState()
    }
    paint(up, deep: waveLDeep, tip: waveL, toward: -half,
          clipY: CGRect(x: tile.minX, y: tile.minY, width: tile.width, height: mid - tile.minY - 3 * u))
    paint(down, deep: waveRDeep, tip: waveR, toward: half,
          clipY: CGRect(x: tile.minX, y: mid + 3 * u, width: tile.width, height: tile.maxY - mid))

    // Loop edges with grab tabs, like the app's loop handles.
    let edgeW: CGFloat = 12 * u
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 22 * u, color: rgb(purple, 0.9))
    ctx.setFillColor(rgb(purple))
    for x in [loopX0, loopX1 - edgeW] {
        ctx.fill(CGRect(x: x, y: band.minY, width: edgeW, height: band.height))
    }
    let tabW: CGFloat = 44 * u, tabH: CGFloat = 44 * u
    for (x, flip) in [(loopX0, false), (loopX1 - edgeW, true)] {
        let tx = flip ? x + edgeW - tabW : x
        ctx.addPath(CGPath(roundedRect: CGRect(x: tx, y: band.minY, width: tabW, height: tabH), cornerWidth: 10 * u, cornerHeight: 10 * u, transform: nil))
        ctx.fillPath()
    }
    ctx.restoreGState()

    // A thin inner rim so the tile edge holds on dark Docks.
    ctx.addPath(shape); ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.10)); ctx.setLineWidth(4 * u); ctx.strokePath()
    ctx.restoreGState()
}

func png(_ px: Int) -> Data {
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high
    drawIcon(ctx, CGFloat(px))
    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    return rep.representation(using: .png, properties: [:])!
}

let dir = URL(fileURLWithPath: "Woodshed/Assets.xcassets/AppIcon.appiconset", isDirectory: true)
try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
var images: [String] = []
for pt in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(pt)x\(pt)\(scale == 2 ? "@2x" : "").png"
        try png(pt * scale).write(to: dir.appendingPathComponent(name))
        images.append(#"    { "idiom" : "mac", "size" : "\#(pt)x\#(pt)", "scale" : "\#(scale)x", "filename" : "\#(name)" }"#)
    }
}
let contents = "{\n  \"images\" : [\n" + images.joined(separator: ",\n") + "\n  ],\n  \"info\" : { \"author\" : \"xcode\", \"version\" : 1 }\n}\n"
try contents.write(to: dir.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
try #"{ "info" : { "author" : "xcode", "version" : 1 } }"#.write(
    to: dir.deletingLastPathComponent().appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
print("Wrote \(images.count) icons to \(dir.path)")
