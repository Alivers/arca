import AppKit
import SwiftUI
import CoreGraphics

/// Arca's mark in the menu bar: the app icon's "A" shelter with the container box as its crossbar
/// (see `scripts/make-icon.py`). In colour (the default) the frame takes the menu bar's ink and the box the icon's
/// blue, yellow while a resource alert is active and red while a container has an issue; the monochrome version is a
/// template image that macOS tints like any status item. A thin gap keeps the box apart from the frame at 18 pt.
enum ArcaMark {
    enum Tone: Hashable { case normal, warn, bad }

    /// One image per variant, made once. The colour images draw at display time with dynamic colours, so they follow
    /// the menu bar's light or dark appearance (which goes by the wallpaper, not the app's appearance setting).
    @MainActor static func menuBarImage(colour: Bool, tone: Tone = .normal) -> NSImage {
        let key = colour ? tone : nil
        if let image = cache[key] { return image }
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            if colour {
                let box = boxPath
                context.addPath(framePath(gap: 0.6))
                context.setFillColor(NSColor.sbMarkFrameNS.cgColor)
                context.fillPath()
                context.addPath(box)
                context.setFillColor(boxColour(tone).cgColor)
                context.fillPath()
            } else {
                context.addPath(framePath(gap: 0.9).union(boxPath))
                context.setFillColor(NSColor.black.cgColor)
                context.fillPath()
            }
            return true
        }
        image.isTemplate = !colour
        // Draw on every display so the dynamic colours resolve against the appearance it draws in, never a cached one.
        image.cacheMode = .never
        image.accessibilityDescription = "Arca"
        cache[key] = image
        return image
    }

    @MainActor private static var cache: [Tone?: NSImage] = [:]

    private static func boxColour(_ tone: Tone) -> NSColor {
        switch tone {
        case .normal: .sbMarkBoxNS
        case .warn: .sbMarkWarnNS
        case .bad: .sbMarkBadNS
        }
    }

    // Geometry on an 18 × 18 pt canvas, y pointing down: the app icon's proportions with a larger box, so the crossbar
    // still reads at menu bar size.
    private static let centre: CGFloat = 9
    private static let box = CGRect(x: centre - 2.5, y: 8.3, width: 5, height: 5)
    private static let boxCorner: CGFloat = 1.2
    static var boxPath: CGPath {
        CGPath(roundedRect: box, cornerWidth: boxCorner, cornerHeight: boxCorner, transform: nil)
    }

    /// The "A" with room cut out around the box.
    static func framePath(gap: CGFloat) -> CGPath {
        let top: CGFloat = 1.5, bottom: CGFloat = 16.5, halfWidth: CGFloat = 7.4, leg: CGFloat = 3.1
        // The inner edges run parallel to the outer ones, `leg` points further in.
        let innerApex = top + leg * (bottom - top) / halfWidth
        let frame = roundedPolygon([
            CGPoint(x: centre, y: top),
            CGPoint(x: centre + halfWidth, y: bottom),
            CGPoint(x: centre + halfWidth - leg, y: bottom),
            CGPoint(x: centre, y: innerApex),
            CGPoint(x: centre - halfWidth + leg, y: bottom),
            CGPoint(x: centre - halfWidth, y: bottom)
        ], radius: 0.8)
        let clearance = CGPath(
            roundedRect: box.insetBy(dx: -gap, dy: -gap),
            cornerWidth: boxCorner + gap, cornerHeight: boxCorner + gap, transform: nil
        )
        return frame.subtracting(clearance)
    }

    /// A closed polygon whose corners are rounded with circular arcs of `radius`.
    private static func roundedPolygon(_ points: [CGPoint], radius: CGFloat) -> CGPath {
        let path = CGMutablePath()
        let last = points[points.count - 1], first = points[0]
        path.move(to: CGPoint(x: (last.x + first.x) / 2, y: (last.y + first.y) / 2))
        for index in points.indices {
            path.addArc(tangent1End: points[index], tangent2End: points[(index + 1) % points.count], radius: radius)
        }
        path.closeSubpath()
        return path
    }
}

/// The mark inside Arca's own views (the menu bar panel's header), drawn as SwiftUI shapes in `sbInk` and `sbAccent`,
/// so it follows the view's appearance like any other ink.
struct ArcaMarkView: View {
    var body: some View {
        ZStack {
            Path(ArcaMark.framePath(gap: 0.6)).fill(Color.sbInk)
            Path(ArcaMark.boxPath).fill(Color.sbAccent)
        }
        .frame(width: 18, height: 18)
        .accessibilityHidden(true)
    }
}
