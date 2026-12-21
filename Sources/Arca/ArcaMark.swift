import AppKit
import CoreGraphics

/// Arca's mark in the menu bar: the app icon's "A" shelter with the container box as its crossbar
/// (see `scripts/make-icon.py`), drawn as one monochrome template image so macOS tints it like any
/// status item. A thin gap separates the box from the frame because a template has only one colour.
enum ArcaMark {
    static let menuBarImage: NSImage = {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.addPath(path)
            context.setFillColor(NSColor.black.cgColor)
            context.fillPath()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Arca"
        return image
    }()

    /// The mark on an 18 × 18 pt canvas, y pointing down. Same proportions as the app icon, with a larger
    /// box so the crossbar still reads at menu bar size.
    static let path: CGPath = {
        let centre: CGFloat = 9, top: CGFloat = 1.5, bottom: CGFloat = 16.5
        let halfWidth: CGFloat = 7.4, leg: CGFloat = 3.1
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

        let side: CGFloat = 5, gap: CGFloat = 0.9, corner: CGFloat = 1.2
        let box = CGRect(x: centre - side / 2, y: 8.3, width: side, height: side)
        let boxPath = CGPath(roundedRect: box, cornerWidth: corner, cornerHeight: corner, transform: nil)
        let clearance = box.insetBy(dx: -gap, dy: -gap)
        let clearancePath = CGPath(
            roundedRect: clearance, cornerWidth: corner + gap, cornerHeight: corner + gap, transform: nil
        )
        return frame.subtracting(clearancePath).union(boxPath)
    }()

    /// A closed polygon whose corners are rounded with circular arcs of `radius`.
    private static func roundedPolygon(_ points: [CGPoint], radius: CGFloat) -> CGPath {
        let path = CGMutablePath()
        let last = points[points.count - 1], first = points[0]
        path.move(to: CGPoint(x: (last.x + first.x) / 2, y: (last.y + first.y) / 2))
        for index in points.indices {
            path.addArc(
                tangent1End: points[index],
                tangent2End: points[(index + 1) % points.count],
                radius: radius
            )
        }
        path.closeSubpath()
        return path
    }
}
