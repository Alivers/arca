#!/usr/bin/env python3
"""Generates Harbor's Spatial Optics app icon and writes Resources/AppIcon.icns.

Uses macOS native Swift + CoreGraphics/CoreImage/ImageIO with zero third-party
Python dependencies. Run with `--png` to also export a side-by-side preview sheet
to `/tmp/harbor-icon-preview.png` (or `--png <path>`).
"""
import os
import subprocess
import sys
import tempfile
from pathlib import Path

SWIFT_RENDERER = r'''
import Foundation
import CoreGraphics
import CoreImage
import ImageIO
import UniformTypeIdentifiers

let canvasPt: CGFloat = 1024
let scale: CGFloat = 2
let pixelSize = Int(canvasPt * scale)
let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

func pt(_ x: CGFloat, _ yTopDown: CGFloat) -> CGPoint {
    CGPoint(x: x, y: canvasPt - yTopDown)
}

func rgba(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1.0) -> CGColor {
    CGColor(colorSpace: colorSpace, components: [r / 255.0, g / 255.0, b / 255.0, a])!
}

func squirclePath(center: CGPoint, radius: CGFloat, exponent: CGFloat = 5.0, steps: Int = 720) -> CGPath {
    let path = CGMutablePath()
    for i in 0..<steps {
        let t = 2.0 * CGFloat.pi * CGFloat(i) / CGFloat(steps)
        let c = cos(t), s = sin(t)
        let x = center.x + radius * copysign(pow(abs(c), 2.0 / exponent), c)
        let y = center.y + radius * copysign(pow(abs(s), 2.0 / exponent), s)
        if i == 0 { path.move(to: CGPoint(x: x, y: y)) }
        else { path.addLine(to: CGPoint(x: x, y: y)) }
    }
    path.closeSubpath()
    return path
}

func roundedPolygonPath(_ points: [CGPoint], radius: CGFloat) -> CGPath {
    let path = CGMutablePath()
    guard points.count >= 3 else { return path }
    let last = points[points.count - 1]
    let first = points[0]
    path.move(to: CGPoint(x: (last.x + first.x) * 0.5, y: (last.y + first.y) * 0.5))
    for i in 0..<points.count {
        let curr = points[i]
        let next = points[(i + 1) % points.count]
        path.addArc(tangent1End: curr, tangent2End: next, radius: radius)
    }
    path.closeSubpath()
    return path
}

func drawLinearGradient(_ ctx: CGContext, colors: [CGColor], locations: [CGFloat], start: CGPoint, end: CGPoint) {
    guard let grad = CGGradient(colorsSpace: colorSpace, colors: colors as CFArray, locations: locations) else { return }
    ctx.drawLinearGradient(grad, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}

func drawRadialGlow(_ ctx: CGContext, center: CGPoint, radius: CGFloat, color: (CGFloat, CGFloat, CGFloat), peakAlpha: CGFloat) {
    let colors = [
        rgba(color.0, color.1, color.2, peakAlpha),
        rgba(color.0, color.1, color.2, peakAlpha * 0.42),
        rgba(color.0, color.1, color.2, 0.0)
    ]
    guard let grad = CGGradient(colorsSpace: colorSpace, colors: colors as CFArray, locations: [0, 0.46, 1]) else { return }
    ctx.drawRadialGradient(grad, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
}

func makeContext() -> CGContext {
    let ctx = CGContext(
        data: nil,
        width: pixelSize,
        height: pixelSize,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.scaleBy(x: scale, y: scale)
    ctx.interpolationQuality = .high
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    return ctx
}

func isoHexPoints(center: CGPoint, radius: CGFloat) -> (top: CGPoint, topRight: CGPoint, bottomRight: CGPoint, bottom: CGPoint, bottomLeft: CGPoint, topLeft: CGPoint) {
    let dx = radius * cos(CGFloat.pi / 6.0)
    let dy = radius * sin(CGFloat.pi / 6.0)
    return (
        top: CGPoint(x: center.x, y: center.y + radius),
        topRight: CGPoint(x: center.x + dx, y: center.y + dy),
        bottomRight: CGPoint(x: center.x + dx, y: center.y - dy),
        bottom: CGPoint(x: center.x, y: center.y - radius),
        bottomLeft: CGPoint(x: center.x - dx, y: center.y - dy),
        topLeft: CGPoint(x: center.x - dx, y: center.y + dy)
    )
}

func facePath(_ pts: [CGPoint]) -> CGPath {
    let p = CGMutablePath()
    p.move(to: pts[0])
    for i in 1..<pts.count { p.addLine(to: pts[i]) }
    p.closeSubpath()
    return p
}

func renderMaster() -> CGImage {
    let ctx = makeContext()
    let center = pt(512, 512)
    let body = squirclePath(center: center, radius: 412)

    // 1. Soft macOS icon drop shadow outside the squircle body
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 24, color: rgba(4, 6, 18, 0.34))
    ctx.addPath(body)
    ctx.setFillColor(rgba(10, 14, 30, 1))
    ctx.fillPath()
    ctx.restoreGState()

    // Clip all interior artwork strictly inside the squircle
    ctx.saveGState()
    ctx.addPath(body)
    ctx.clip()

    // 2. Deep midnight obsidian-indigo base gradient
    drawLinearGradient(
        ctx,
        colors: [rgba(27, 36, 72, 1), rgba(15, 20, 44, 1), rgba(7, 10, 23, 1)],
        locations: [0.0, 0.52, 1.0],
        start: pt(512, 95),
        end: pt(512, 929)
    )

    // 3. Atmospheric Aurora Ice optical blooms inside the housing (zero hard ellipse edges)
    drawRadialGlow(ctx, center: pt(245, 225), radius: 560, color: (116, 102, 255), peakAlpha: 0.44)
    drawRadialGlow(ctx, center: pt(805, 625), radius: 500, color: (34, 211, 238), peakAlpha: 0.30)
    drawRadialGlow(ctx, center: pt(512, 785), radius: 340, color: (45, 212, 191), peakAlpha: 0.16)
    drawRadialGlow(ctx, center: pt(340, 75), radius: 640, color: (224, 234, 255), peakAlpha: 0.13)

    // Subtle perspective harbor floor vignette at bottom quarter
    ctx.saveGState()
    drawLinearGradient(
        ctx,
        colors: [rgba(4, 7, 18, 0.0), rgba(5, 8, 22, 0.56)],
        locations: [0.0, 1.0],
        start: pt(512, 665),
        end: pt(512, 924)
    )
    ctx.restoreGState()

    // 4. Harbor water reflection + calm horizon beam under the floating container
    drawRadialGlow(ctx, center: pt(512, 732), radius: 195, color: (2, 4, 12), peakAlpha: 0.72)
    drawRadialGlow(ctx, center: pt(512, 765), radius: 220, color: (56, 189, 248), peakAlpha: 0.25)
    drawRadialGlow(ctx, center: pt(455, 760), radius: 160, color: (124, 108, 246), peakAlpha: 0.20)

    // Primary razor-clean luminous harbor horizon reflection
    ctx.saveGState()
    let mainBeamRect = CGRect(x: 205, y: canvasPt - 763.5, width: 614, height: 4.0)
    ctx.clip(to: mainBeamRect)
    drawLinearGradient(
        ctx,
        colors: [
            rgba(34, 211, 238, 0.0),
            rgba(126, 231, 250, 0.58),
            rgba(235, 248, 255, 0.90),
            rgba(126, 231, 250, 0.58),
            rgba(34, 211, 238, 0.0)
        ],
        locations: [0.0, 0.24, 0.5, 0.76, 1.0],
        start: CGPoint(x: 205, y: 0),
        end: CGPoint(x: 819, y: 0)
    )
    ctx.restoreGState()

    // Soft halo around the horizon reflection
    ctx.saveGState()
    let haloRect = CGRect(x: 230, y: canvasPt - 770, width: 564, height: 17)
    ctx.clip(to: haloRect)
    drawLinearGradient(
        ctx,
        colors: [rgba(56, 189, 248, 0.0), rgba(103, 232, 249, 0.24), rgba(56, 189, 248, 0.0)],
        locations: [0.0, 0.5, 1.0],
        start: CGPoint(x: 230, y: 0),
        end: CGPoint(x: 794, y: 0)
    )
    ctx.restoreGState()

    // Secondary delicate ripple shimmer below
    ctx.saveGState()
    let subBeamRect = CGRect(x: 342, y: canvasPt - 792, width: 340, height: 2.2)
    ctx.clip(to: subBeamRect)
    drawLinearGradient(
        ctx,
        colors: [rgba(126, 231, 250, 0.0), rgba(165, 243, 252, 0.36), rgba(126, 231, 250, 0.0)],
        locations: [0.0, 0.5, 1.0],
        start: CGPoint(x: 342, y: 0),
        end: CGPoint(x: 682, y: 0)
    )
    ctx.restoreGState()

    // 5. Centerpiece: Sculpted 3D Isometric Optical Container Monolith
    let cubeCenter = pt(512, 466)
    let radius: CGFloat = 248
    let v = isoHexPoints(center: cubeCenter, radius: radius)
    let outerHex = roundedPolygonPath([v.top, v.topRight, v.bottomRight, v.bottom, v.bottomLeft, v.topLeft], radius: 32)

    // Backlight halo behind the cube separating it cleanly from the dark housing
    drawRadialGlow(ctx, center: pt(512, 468), radius: 350, color: (110, 128, 255), peakAlpha: 0.28)
    drawRadialGlow(ctx, center: pt(595, 495), radius: 250, color: (56, 208, 248), peakAlpha: 0.24)

    // Drop shadow behind container monolith
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -20), blur: 32, color: rgba(3, 5, 16, 0.65))
    ctx.addPath(outerHex)
    ctx.setFillColor(rgba(12, 16, 38, 1))
    ctx.fillPath()
    ctx.restoreGState()

    // Clip all 3 faces + container ribs cleanly inside the rounded isometric hexagon
    ctx.saveGState()
    ctx.addPath(outerHex)
    ctx.clip()

    // 5a. Left Face: Translucent Indigo-Violet Wall with 3 precision rounded-groove ribs
    let leftFace = facePath([cubeCenter, v.bottom, v.bottomLeft, v.topLeft])
    ctx.saveGState()
    ctx.addPath(leftFace)
    ctx.clip()
    drawLinearGradient(
        ctx,
        colors: [rgba(148, 134, 255, 1.0), rgba(92, 76, 232, 1.0), rgba(50, 40, 168, 1.0)],
        locations: [0.0, 0.55, 1.0],
        start: v.topLeft,
        end: v.bottom
    )
    // Soft luminous sub-surface bloom along the upper-inner corner
    drawRadialGlow(ctx, center: CGPoint(x: cubeCenter.x - 16, y: cubeCenter.y - 24), radius: 145, color: (184, 198, 255), peakAlpha: 0.22)

    let edgeVecX = v.topLeft.x - cubeCenter.x
    let edgeVecY = v.topLeft.y - cubeCenter.y
    let vertVecX = v.bottom.x - cubeCenter.x
    let vertVecY = v.bottom.y - cubeCenter.y
    func leftPlanePt(_ u: CGFloat, _ w: CGFloat) -> CGPoint {
        CGPoint(x: cubeCenter.x + u * edgeVecX + w * vertVecX, y: cubeCenter.y + u * edgeVecY + w * vertVecY)
    }
    for ribIdx in 0..<3 {
        let u0: CGFloat = 0.175 + CGFloat(ribIdx) * 0.255
        let u1: CGFloat = u0 + 0.125
        let w0: CGFloat = 0.22
        let w1: CGFloat = 0.78
        let p0 = leftPlanePt(u0, w0)
        let p1 = leftPlanePt(u1, w0)
        let p2 = leftPlanePt(u1, w1)
        let p3 = leftPlanePt(u0, w1)
        let rib = roundedPolygonPath([p0, p1, p2, p3], radius: 7.5)

        // Subtle sunlit bottom-right inner bevel: draw slightly offset bright rounded shape behind/under the groove
        let rim = roundedPolygonPath([
            CGPoint(x: p0.x + 1.8, y: p0.y - 2.0),
            CGPoint(x: p1.x + 1.8, y: p1.y - 2.0),
            CGPoint(x: p2.x + 1.8, y: p2.y - 2.0),
            CGPoint(x: p3.x + 1.8, y: p3.y - 2.0)
        ], radius: 7.5)
        ctx.saveGState()
        ctx.addPath(rim)
        ctx.setFillColor(rgba(218, 224, 255, 0.30))
        ctx.fillPath()
        ctx.restoreGState()

        // Smooth recessed indigo groove fill
        ctx.saveGState()
        ctx.addPath(rib)
        ctx.clip()
        drawLinearGradient(
            ctx,
            colors: [rgba(22, 18, 82, 0.80), rgba(44, 34, 134, 0.56)],
            locations: [0.0, 1.0],
            start: p1,
            end: p3
        )
        ctx.restoreGState()
    }
    ctx.restoreGState()

    // 5b. Right Face: Crystalline Arctic Cyan Optical Glass Wall with internal caustic depth
    let rightFace = facePath([cubeCenter, v.topRight, v.bottomRight, v.bottom])
    ctx.saveGState()
    ctx.addPath(rightFace)
    ctx.clip()
    drawLinearGradient(
        ctx,
        colors: [rgba(164, 245, 255, 1.0), rgba(50, 196, 240, 1.0), rgba(14, 108, 178, 1.0)],
        locations: [0.0, 0.50, 1.0],
        start: v.topRight,
        end: v.bottom
    )
    // Smooth internal mint-cyan optical luminescence (no hard polygon cutoff)
    drawRadialGlow(ctx, center: CGPoint(x: cubeCenter.x + 48, y: cubeCenter.y - 36), radius: 195, color: (206, 254, 255), peakAlpha: 0.48)
    drawRadialGlow(ctx, center: CGPoint(x: v.bottomRight.x - 24, y: v.bottomRight.y + 18), radius: 160, color: (12, 86, 156), peakAlpha: 0.32)
    ctx.restoreGState()

    // 5c. Top Face: Zenith Pearl-Ice Optical Deck
    let topFace = facePath([cubeCenter, v.topLeft, v.top, v.topRight])
    ctx.saveGState()
    ctx.addPath(topFace)
    ctx.clip()
    drawLinearGradient(
        ctx,
        colors: [rgba(255, 255, 255, 1.0), rgba(232, 244, 255, 1.0), rgba(188, 222, 255, 1.0)],
        locations: [0.0, 0.56, 1.0],
        start: v.topLeft,
        end: v.bottomRight
    )
    drawRadialGlow(ctx, center: CGPoint(x: cubeCenter.x - 10, y: cubeCenter.y + 92), radius: 190, color: (255, 255, 255), peakAlpha: 0.55)
    ctx.restoreGState()

    // 5d. Precision "Y" Optical Specular Ridge Highlights along internal seams
    func drawBeamLine(from a: CGPoint, to b: CGPoint, startAlpha: CGFloat, endAlpha: CGFloat, width: CGFloat) {
        ctx.saveGState()
        ctx.setLineCap(.round)
        ctx.setLineWidth(width)
        ctx.move(to: a)
        ctx.addLine(to: b)
        ctx.replacePathWithStrokedPath()
        ctx.clip()
        drawLinearGradient(
            ctx,
            colors: [rgba(255, 255, 255, startAlpha), rgba(215, 245, 255, endAlpha)],
            locations: [0.0, 1.0],
            start: a,
            end: b
        )
        ctx.restoreGState()
    }
    drawBeamLine(from: cubeCenter, to: v.topLeft, startAlpha: 0.96, endAlpha: 0.34, width: 3.2)
    drawBeamLine(from: cubeCenter, to: v.topRight, startAlpha: 0.98, endAlpha: 0.42, width: 3.2)
    drawBeamLine(from: cubeCenter, to: v.bottom, startAlpha: 0.94, endAlpha: 0.28, width: 3.2)

    // Delicate tight apex glint right at the Y junction
    drawRadialGlow(ctx, center: cubeCenter, radius: 28, color: (255, 255, 255), peakAlpha: 0.52)

    // Crisp outer glass bezel stroke inside the clipped hexagon
    ctx.saveGState()
    ctx.addPath(outerHex)
    ctx.setLineWidth(3.8)
    ctx.replacePathWithStrokedPath()
    ctx.clip()
    drawLinearGradient(
        ctx,
        colors: [rgba(255, 255, 255, 0.92), rgba(165, 243, 252, 0.50), rgba(139, 124, 250, 0.36)],
        locations: [0.0, 0.55, 1.0],
        start: v.top,
        end: v.bottom
    )
    ctx.restoreGState()

    ctx.restoreGState() // end outerHex clip

    // 6. Anodized Liquid Glass Inner Rim around the macOS Squircle
    ctx.saveGState()
    ctx.addPath(body)
    ctx.setLineWidth(3.4)
    ctx.replacePathWithStrokedPath()
    ctx.clip()
    drawLinearGradient(
        ctx,
        colors: [rgba(255, 255, 255, 0.46), rgba(190, 210, 255, 0.18), rgba(90, 220, 250, 0.24)],
        locations: [0.0, 0.55, 1.0],
        start: pt(512, 100),
        end: pt(512, 924)
    )
    ctx.restoreGState()

    ctx.restoreGState() // end squircle body clip

    // Subtle hairline outer stroke so light wallpapers keep a razor-crisp squircle boundary
    ctx.saveGState()
    ctx.addPath(body)
    ctx.setStrokeColor(rgba(15, 23, 42, 0.14))
    ctx.setLineWidth(1.5)
    ctx.strokePath()
    ctx.restoreGState()

    return ctx.makeImage()!
}

func resized(_ image: CGImage, to size: Int) -> CGImage {
    let ctx = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.interpolationQuality = .high
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
    return ctx.makeImage()!
}

func pngData(_ image: CGImage) -> Data {
    let data = NSMutableData()
    let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, nil)
    CGImageDestinationFinalize(dest)
    return data as Data
}

func buildICNS(master: CGImage) -> Data {
    let chunks: [(String, Int)] = [
        ("icp4", 16), ("icp5", 32), ("ic11", 32), ("icp6", 64), ("ic12", 64),
        ("ic07", 128), ("ic08", 256), ("ic13", 256), ("ic09", 512), ("ic14", 512), ("ic10", 1024)
    ]
    var body = Data()
    for (tag, size) in chunks {
        let img = resized(master, to: size)
        let data = pngData(img)
        body.append(contentsOf: tag.utf8)
        var len = UInt32(data.count + 8).bigEndian
        withUnsafeBytes(of: &len) { body.append(contentsOf: $0) }
        body.append(data)
    }
    var out = Data("icns".utf8)
    var totalLen = UInt32(body.count + 8).bigEndian
    withUnsafeBytes(of: &totalLen) { out.append(contentsOf: $0) }
    out.append(body)
    return out
}

func makePreviewSheet(master: CGImage) -> CGImage {
    let width = 1240, height = 620
    let ctx = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.interpolationQuality = .high

    // Left half: light macOS wallpaper neutral; right half: dark macOS wallpaper obsidian
    ctx.setFillColor(rgba(241, 244, 249, 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
    ctx.setFillColor(rgba(18, 22, 34, 1))
    ctx.fill(CGRect(x: width / 2, y: 0, width: width / 2, height: height))

    let icon512 = resized(master, to: 512)
    let icon128 = resized(master, to: 128)
    let icon64 = resized(master, to: 64)
    let icon32 = resized(master, to: 32)

    // Large icons side-by-side
    ctx.draw(icon512, in: CGRect(x: 54, y: 120, width: 420, height: 420))
    ctx.draw(icon512, in: CGRect(x: 766, y: 120, width: 420, height: 420))

    // Dock-scale thumbnails centered along the bottom
    ctx.draw(icon128, in: CGRect(x: 496, y: 380, width: 100, height: 100))
    ctx.draw(icon64,  in: CGRect(x: 514, y: 280, width: 64, height: 64))
    ctx.draw(icon32,  in: CGRect(x: 530, y: 210, width: 32, height: 32))

    ctx.draw(icon128, in: CGRect(x: 644, y: 380, width: 100, height: 100))
    ctx.draw(icon64,  in: CGRect(x: 662, y: 280, width: 64, height: 64))
    ctx.draw(icon32,  in: CGRect(x: 678, y: 210, width: 32, height: 32))

    return ctx.makeImage()!
}

let args = CommandLine.arguments
let icnsPath = args[1]
let previewPath = args.count > 2 ? args[2] : ""

let master = renderMaster()
let icnsData = buildICNS(master: master)
let icnsURL = URL(fileURLWithPath: icnsPath)
try FileManager.default.createDirectory(at: icnsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
try icnsData.write(to: icnsURL)
print("Wrote \(icnsPath)")

if !previewPath.isEmpty {
    let sheet = makePreviewSheet(master: master)
    try pngData(sheet).write(to: URL(fileURLWithPath: previewPath))
    print("Wrote preview \(previewPath)")
}
'''


def main():
    root = Path(__file__).resolve().parent.parent
    out = root / "Resources" / "AppIcon.icns"

    preview_arg = ""
    if "--png" in sys.argv:
        idx = sys.argv.index("--png")
        if idx + 1 < len(sys.argv) and not sys.argv[idx + 1].startswith("-"):
            preview_arg = sys.argv[idx + 1]
        else:
            preview_arg = "/tmp/harbor-icon-preview.png"

    env = os.environ.copy()
    env.setdefault("TMPDIR", "/tmp")
    env.setdefault("CLANG_MODULE_CACHE_PATH", "/tmp/harbor-modcache")

    with tempfile.NamedTemporaryFile("w", suffix=".swift", delete=False, dir="/tmp") as f:
        f.write(SWIFT_RENDERER)
        swift_path = Path(f.name)

    try:
        cmd = ["swift", str(swift_path), str(out)]
        if preview_arg:
            cmd.append(preview_arg)
        subprocess.run(cmd, check=True, env=env)
    finally:
        swift_path.unlink(missing_ok=True)


if __name__ == "__main__":
    main()
