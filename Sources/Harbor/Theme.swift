import SwiftUI
import AppKit

// Aurora Ice with hybrid glass, as in the design's E + 4 window (light) and its deep-indigo night version.
// Panes of glass float over a backdrop the app draws (`Backdrop.swift`); small floating controls use the system's
// clear Liquid Glass.
// Every value below comes from the design unless a comment says otherwise.

extension Color {
    /// Refined indigo-iris accent for selection highlights, brand focus and primary actions.
    static let harbor = Color(light: 0x4F46E5, dark: 0x8EA3FF)
    /// High-contrast indigo for small accent text on optical glass.
    static let harborText = Color(light: 0x3D35C9, dark: 0xB4C2FF)
    /// Calibrated emerald optical jewel for running services, connected state and success.
    static let harborLive = Color(light: 0x059669, dark: 0x34D399)
    /// Primary body text: deep graphite by day, crisp alabaster by night.
    static let harborInk = Color(light: 0x121624, dark: 0xF4F6FC)
    /// Secondary text, metadata and idle icons.
    static let harborSub = Color(light: 0x505A74, dark: 0x949CB4)
    /// Agent-owned sandbox prism accent.
    static let harborAgent = Color(light: 0x4F46E5, dark: 0x9CB0FF)
    /// Warm amber accent for active human takeover locks and warnings.
    static let harborTakeover = Color(light: 0xB45309, dark: 0xF5B963)
    /// Optical cyan routing spine for network buses.
    static let harborBus = Color(light: 0x0284C7, dark: 0x67D4E8)
    /// Cool silver platter accent for persistent volumes.
    static let harborDisk = Color(light: 0x475569, dark: 0xCBD5F0)
    /// Crisp rose for destructive actions and blast-radius highlights.
    static let harborDanger = Color(light: 0xE11D48, dark: 0xFB7185)

    init(hex: UInt32) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
    init(light: UInt32, dark: UInt32) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        })
    }
}

/// How the content panes are drawn. Floating controls always use the system's clear Liquid Glass.
enum GlassStyle: String, CaseIterable, Identifiable {
    /// The design's clear glass (B), the default: the backdrop barely blurred, with a faint tint, a slanted sheen and
    /// bright edges.
    case clear = "Clear"
    /// The design's crystal (C): the backdrop well blurred under a stronger lilac-white tint, with an inner glow, a sheen
    /// from the top-left and edge light.
    case crystal = "Crystal"
    var id: String { rawValue }
}

/// A plain key rather than the `@Entry` macro, whose plugin may ship only with full Xcode, not the Command Line Tools.
private struct InsidePaneKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    /// Set inside a glass pane, so a panel within it draws as a lighter well instead of a second sheet of glass.
    var insidePane: Bool {
        get { self[InsidePaneKey.self] }
        set { self[InsidePaneKey.self] = newValue }
    }
}

/// The design's crystal (C) over the mirrored backdrop: a lilac-white gradient, an inner glow that is strongest at the
/// top, a sheen from the top-left, a bright line along the top edge, a faint shade along the bottom, a hairline border.
private struct CrystalSurface: View {
    var radius: CGFloat
    var dark: Bool
    var body: some View {
        Canvas { context, size in
            let rect = CGRect(origin: .zero, size: size)
            let outline: Path = RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: rect)
            context.clip(to: outline)
            drawFill(in: &context, size: size)
            drawGlow(in: &context, size: size)
            drawSheen(in: &context, size: size)
            drawEdges(in: &context, rect: rect)
        }
    }
    /// linear-gradient(160deg, tint .55, tint .24), with the gradient line spanning the corners as CSS does.
    private func drawFill(in context: inout GraphicsContext, size: CGSize) {
        let tint: Color = Color(hex: dark ? 0x1A1B3A : 0xFAF8FF)
        let dx: CGFloat = 0.342, dy: CGFloat = 0.940
        let half: CGFloat = (size.width * dx + size.height * dy) / 2
        let start = CGPoint(x: size.width / 2 - half * dx, y: size.height / 2 - half * dy)
        let end = CGPoint(x: size.width / 2 + half * dx, y: size.height / 2 + half * dy)
        let gradient = Gradient(colors: [tint.opacity(dark ? 0.62 : 0.55), tint.opacity(dark ? 0.38 : 0.24)])
        context.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(gradient, startPoint: start, endPoint: end))
    }
    /// inset 0 22px 36px -28px white .7: the pane shrunk by 28, moved down 22 and blurred (σ 18) leaves a glow
    /// about 50 deep at the top, 28 at the sides and 6 at the bottom. Drawn as bands with the blur's falloff,
    /// combined in one layer so overlapping corners do not get brighter than the glow itself.
    private func drawGlow(in context: inout GraphicsContext, size: CGSize) {
        let w: CGFloat = size.width, h: CGFloat = size.height
        var glow = context
        glow.opacity = dark ? 0.35 : 0.7
        glow.drawLayer { layer in
            glowBand(&layer, CGRect(x: 0, y: 0, width: w, height: 95), from: CGPoint(x: 0, y: 0), to: CGPoint(x: 0, y: 95), Self.top)
            glowBand(&layer, CGRect(x: 0, y: h - 54, width: w, height: 54), from: CGPoint(x: 0, y: h), to: CGPoint(x: 0, y: h - 54), Self.bottom)
            glowBand(&layer, CGRect(x: 0, y: 0, width: 70, height: h), from: CGPoint(x: 0, y: 0), to: CGPoint(x: 70, y: 0), Self.side)
            glowBand(&layer, CGRect(x: w - 70, y: 0, width: 70, height: h), from: CGPoint(x: w, y: 0), to: CGPoint(x: w - 70, y: 0), Self.side)
        }
    }
    // How much of each band the blurred glow covers, at even steps from the edge inwards.
    private static let top: [Double] = [1, 0.97, 0.85, 0.56, 0.23, 0.05, 0]
    private static let side: [Double] = [0.94, 0.78, 0.5, 0.22, 0.06, 0]
    private static let bottom: [Double] = [0.63, 0.39, 0.19, 0.07, 0.02, 0]
    /// radial-gradient(130% 80% at 10% -10%, white .38, transparent 55%).
    private func drawSheen(in context: inout GraphicsContext, size: CGSize) {
        var sheen = context
        sheen.translateBy(x: size.width * 0.1, y: -size.height * 0.1)
        sheen.scaleBy(x: max(size.width * 1.3, 1), y: max(size.height * 0.8, 1))
        let gradient = Gradient(stops: [.init(color: .white.opacity(dark ? 0.16 : 0.38), location: 0), .init(color: .white.opacity(0), location: 0.55)])
        sheen.fill(Path(ellipseIn: CGRect(x: -1, y: -1, width: 2, height: 2)), with: .radialGradient(gradient, center: .zero, startRadius: 0, endRadius: 1))
    }
    /// border 1px white .38; inset 0 0 0 1px white .18; inset 0 1px 0 white .85; inset 0 -1px 0 black .10.
    private func drawEdges(in context: inout GraphicsContext, rect: CGRect) {
        let border: Path = RoundedRectangle(cornerRadius: radius - 0.5, style: .continuous).path(in: rect.insetBy(dx: 0.5, dy: 0.5))
        context.stroke(border, with: .color(.white.opacity(dark ? 0.16 : 0.38)), lineWidth: 1)
        let inner: Path = RoundedRectangle(cornerRadius: max(radius - 1, 0), style: .continuous).path(in: rect.insetBy(dx: 1, dy: 1))
        var within = context
        within.clip(to: inner)
        let ring: Path = RoundedRectangle(cornerRadius: max(radius - 1.5, 0), style: .continuous).path(in: rect.insetBy(dx: 1.5, dy: 1.5))
        within.stroke(ring, with: .color(.white.opacity(dark ? 0.06 : 0.18)), lineWidth: 1)
        within.fill(crescent(inner, dx: 0, dy: 1), with: .color(.white.opacity(dark ? 0.42 : 0.85)), style: FillStyle(eoFill: true))
        within.fill(crescent(inner, dx: 0, dy: -1), with: .color(.black.opacity(dark ? 0.35 : 0.10)), style: FillStyle(eoFill: true))
    }
}

/// The design's clear glass (B) over the mirrored backdrop: a lilac-white tint (stronger than the design's 12 %), a slanted sheen, light
/// along the top and left edges and less along the bottom and right, a faint inner glow and a white hairline border.
private struct ClearSurface: View {
    var radius: CGFloat
    var dark: Bool
    var body: some View {
        Canvas { context, size in
            let rect = CGRect(origin: .zero, size: size)
            let outline: Path = RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: rect)
            context.clip(to: outline)
            let tint: Color = Color(hex: dark ? 0x1A1B3A : 0xFAF8FF)
            // The design's 12 % let busy color sit right under small gray text; 30 % keeps it readable on any
            // backdrop while the shapes behind still show.
            context.fill(Path(rect), with: .color(tint.opacity(dark ? 0.34 : 0.3)))
            drawSheen(in: &context, size: size)
            drawGlow(in: &context, size: size)
            drawEdges(in: &context, rect: rect)
        }
    }
    /// linear-gradient(122deg, white .42 0%, white .05 30%, transparent 52%, white .12 100%).
    private func drawSheen(in context: inout GraphicsContext, size: CGSize) {
        let dx: CGFloat = 0.848, dy: CGFloat = 0.530
        let half: CGFloat = (size.width * dx + size.height * dy) / 2
        let start = CGPoint(x: size.width / 2 - half * dx, y: size.height / 2 - half * dy)
        let end = CGPoint(x: size.width / 2 + half * dx, y: size.height / 2 + half * dy)
        let stops: [Gradient.Stop] = [
            .init(color: .white.opacity(dark ? 0.18 : 0.42), location: 0),
            .init(color: .white.opacity(0.05), location: 0.3),
            .init(color: .white.opacity(0), location: 0.52),
            .init(color: .white.opacity(dark ? 0.05 : 0.12), location: 1)]
        context.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(Gradient(stops: stops), startPoint: start, endPoint: end))
    }
    /// inset 0 0 24px white .14: a faint glow along every edge (σ 12), fading out over about 30 pt.
    private func drawGlow(in context: inout GraphicsContext, size: CGSize) {
        let w: CGFloat = size.width, h: CGFloat = size.height
        let coverage: [Double] = [0.5, 0.31, 0.16, 0.07, 0.02, 0]
        var glow = context
        glow.opacity = dark ? 0.05 : 0.14
        glow.drawLayer { layer in
            glowBand(&layer, CGRect(x: 0, y: 0, width: w, height: 30), from: CGPoint(x: 0, y: 0), to: CGPoint(x: 0, y: 30), coverage)
            glowBand(&layer, CGRect(x: 0, y: h - 30, width: w, height: 30), from: CGPoint(x: 0, y: h), to: CGPoint(x: 0, y: h - 30), coverage)
            glowBand(&layer, CGRect(x: 0, y: 0, width: 30, height: h), from: CGPoint(x: 0, y: 0), to: CGPoint(x: 30, y: 0), coverage)
            glowBand(&layer, CGRect(x: w - 30, y: 0, width: 30, height: h), from: CGPoint(x: w, y: 0), to: CGPoint(x: w - 30, y: 0), coverage)
        }
    }
    /// border 1px white .6; inset 1px 1px 0 white .85; inset -1px -1px 0 white .21.
    private func drawEdges(in context: inout GraphicsContext, rect: CGRect) {
        let border: Path = RoundedRectangle(cornerRadius: radius - 0.5, style: .continuous).path(in: rect.insetBy(dx: 0.5, dy: 0.5))
        context.stroke(border, with: .color(.white.opacity(dark ? 0.22 : 0.6)), lineWidth: 1)
        let inner: Path = RoundedRectangle(cornerRadius: max(radius - 1, 0), style: .continuous).path(in: rect.insetBy(dx: 1, dy: 1))
        let bright: Double = dark ? 0.42 : 0.85
        var within = context
        within.clip(to: inner)
        within.fill(crescent(inner, dx: 1, dy: 1), with: .color(.white.opacity(bright)), style: FillStyle(eoFill: true))
        within.fill(crescent(inner, dx: -1, dy: -1), with: .color(.white.opacity(bright * 0.25)), style: FillStyle(eoFill: true))
    }
}

/// One edge of an inset glow: white at the given coverages, at even steps from `from` to `to`.
private func glowBand(_ context: inout GraphicsContext, _ rect: CGRect, from: CGPoint, to: CGPoint, _ coverage: [Double]) {
    let last = Double(coverage.count - 1)
    let stops: [Gradient.Stop] = coverage.enumerated().map { step in
        Gradient.Stop(color: Color.white.opacity(step.element), location: Double(step.offset) / last)
    }
    context.fill(Path(rect), with: .linearGradient(Gradient(stops: stops), startPoint: from, endPoint: to))
}

/// The sliver between a shape and itself moved by (dx, dy): an inset edge line on the sides the move uncovers.
private func crescent(_ shape: Path, dx: CGFloat, dy: CGFloat) -> Path {
    var path = shape
    path.addPath(shape.offsetBy(dx: dx, dy: dy))
    return path
}

/// The pane's drop shadow as a Core Animation shadow with a fixed path, cut out under the pane so it never darkens the
/// glass. A blurred SwiftUI shadow would be redrawn on every frame of a resize or slide. `blur` is half the CSS blur.
private struct PaneShadow: NSViewRepresentable {
    var radius: CGFloat
    var blur: CGFloat
    var offset: CGFloat
    var opacity: Float
    func makeNSView(context: Context) -> ShadowView { ShadowView() }
    func updateNSView(_ view: ShadowView, context: Context) {
        guard view.radius != radius || view.blur != blur || view.offset != offset || view.opacity != opacity else { return }
        view.radius = radius; view.blur = blur; view.offset = offset; view.opacity = opacity
        view.needsLayout = true
    }
    final class ShadowView: NSView {
        var radius: CGFloat = 18
        var blur: CGFloat = 24
        var offset: CGFloat = 20
        var opacity: Float = 0.26
        private let caster = CALayer()
        private let cutout = CAShapeLayer()
        override init(frame: NSRect) {
            super.init(frame: frame)
            let root = CALayer()
            root.masksToBounds = false
            layer = root
            wantsLayer = true
            caster.shadowColor = NSColor.black.cgColor
            root.addSublayer(caster)
            cutout.fillRule = .evenOdd
            root.mask = cutout
        }
        required init?(coder: NSCoder) { nil }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let shape = RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: bounds).cgPath
            caster.frame = bounds
            caster.shadowPath = shape
            caster.shadowOpacity = opacity
            caster.shadowRadius = blur
            caster.shadowOffset = CGSize(width: 0, height: -offset)
            let mask = CGMutablePath()
            mask.addRect(bounds.insetBy(dx: -120, dy: -120))
            mask.addPath(shape)
            cutout.frame = bounds
            cutout.path = mask
            CATransaction.commit()
        }
    }
}

/// The blurred backdrop behind a pane with the glass drawn over it.
private struct PaneGlass<Surface: View>: View {
    @ViewBuilder var surface: Surface
    var body: some View {
        ZStack {
            BackdropMirror()
            surface
        }
        .allowsHitTesting(false)
    }
}

/// A pane of glass in the chosen `GlassStyle`. Inside another pane it draws as a lighter well; with Reduce
/// Transparency it is solid.
struct GlassPanel: ViewModifier {
    var radius: CGFloat
    @AppStorage(Preference.glassStyle) private var style = GlassStyle.clear.rawValue
    @Environment(Backdrop.self) private var backdrop: Backdrop?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.insidePane) private var nested
    @ViewBuilder func body(content: Content) -> some View {
        let dark = scheme == .dark
        if nested {
            // A second sheet of glass would blur the desktop again and read as a hole in the pane.
            let shape = RoundedRectangle(cornerRadius: min(radius, 12), style: .continuous)
            content
                .background(Color.white.opacity(dark ? 0.06 : 0.4), in: shape)
                .overlay { shape.strokeBorder(Color.white.opacity(dark ? 0.1 : 0.65)).allowsHitTesting(false) }
        } else {
            let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
            if reduceTransparency {
                content
                    .environment(\.insidePane, true)
                    .background(Color(nsColor: .windowBackgroundColor), in: shape)
                    .overlay { shape.strokeBorder(Color.primary.opacity(0.12)).allowsHitTesting(false) }
            } else if backdrop?.style == .spatial || backdrop?.mirror == nil {
                content.opticalSlab(radius: radius, elevation: .resting)
            } else if style == GlassStyle.crystal.rawValue {
                content
                    .environment(\.insidePane, true)
                    .background { PaneGlass { CrystalSurface(radius: radius, dark: dark) } }
                    .clipShape(shape)
                    .background { PaneShadow(radius: radius, blur: 24, offset: 20, opacity: dark ? 0.4 : 0.26) }
            } else {
                content
                    .environment(\.insidePane, true)
                    .background { PaneGlass { ClearSurface(radius: radius, dark: dark) } }
                    .clipShape(shape)
                    .background { PaneShadow(radius: radius, blur: 17, offset: 14, opacity: dark ? 0.4 : 0.22) }
            }
        }
    }
}

extension View {
    func glassPanel(radius: CGFloat = 18) -> some View { modifier(GlassPanel(radius: radius)) }
    /// Groups content in a pane; inside another pane, in a lighter well.
    func card(padding: CGFloat = 16) -> some View {
        self.padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassPanel()
    }
    /// A pane only as tall as its content (up to the space there is), floating with the backdrop showing below.
    func huggingGlassPanel(height: CGFloat) -> some View {
        VStack(spacing: 0) {
            frame(maxWidth: .infinity).frame(maxHeight: height).glassPanel().layoutPriority(1)
            Spacer(minLength: 0)
        }
    }
    /// Sculptural 3D extruded optical glass slab with physical thickness lip and subtle chromatic edge dispersion.
    func opticalSlab(radius: CGFloat = 12, elevation: OpticalElevation = .resting, accent: Color? = nil) -> some View {
        modifier(OpticalSlabModifier(radius: radius, elevation: elevation, accent: accent))
    }
    /// Brushed metallic-glass hardware enclosure for heavy environments (Linux Machines & Kubernetes).
    func opticalChassis(radius: CGFloat = 14) -> some View {
        modifier(OpticalChassisModifier(radius: radius))
    }
}

/// Z-axis depth state for spatial optical components. Never scales text so typography stays razor-sharp.
enum OpticalElevation: Equatable {
    case recessed, resting, lifted
    var yOffset: CGFloat {
        switch self { case .recessed: 2; case .resting: 0; case .lifted: -4 }
    }
    var lipThickness: CGFloat {
        switch self { case .recessed: 1; case .resting: 2.5; case .lifted: 4 }
    }
    var opacity: Double {
        switch self { case .recessed: 0.56; case .resting: 1; case .lifted: 1 }
    }
}

/// Sculptural 3D optical glass slab: pure GPU-composited translucent surface, diagonal catchlight,
/// subtle cyan/violet prism side bevels, physical lower glass thickness edge and zero per-frame layout thrashing.
private struct OpticalSlabModifier: ViewModifier {
    var radius: CGFloat
    var elevation: OpticalElevation
    var accent: Color?
    @AppStorage(Preference.glassStyle) private var glassStyle = GlassStyle.clear.rawValue
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let dark = scheme == .dark
        let crystal = glassStyle == GlassStyle.crystal.rawValue
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let lifted = elevation == .lifted
        content
            .environment(\.insidePane, true)
            .background {
                if reduceTransparency {
                    shape.fill(Color(nsColor: .windowBackgroundColor))
                } else {
                    ZStack {
                        // Fast native GPU material tint + subtle specular gradient (no 4K NSImage or GeometryReader).
                        shape.fill(crystal ? .regularMaterial : (dark ? .ultraThinMaterial : .regularMaterial))
                        shape.fill(
                            LinearGradient(
                                colors: dark
                                    ? [Color(hex: lifted ? 0x262E44 : 0x181D2B).opacity(lifted ? (crystal ? 0.86 : 0.80) : (crystal ? 0.80 : 0.72)),
                                       Color(hex: lifted ? 0x171C2B : 0x10141F).opacity(lifted ? (crystal ? 0.90 : 0.86) : (crystal ? 0.84 : 0.78))]
                                    : [Color.white.opacity(lifted ? (crystal ? 0.88 : 0.82) : (crystal ? 0.76 : 0.66)),
                                       Color(hex: 0xEEF2FA).opacity(lifted ? (crystal ? 0.78 : 0.70) : (crystal ? 0.66 : 0.56))],
                                startPoint: .topLeading, endPoint: .bottomTrailing
                            )
                        )
                        // Diagonal specular catchlight sheen.
                        shape.fill(
                            LinearGradient(
                                stops: [
                                    .init(color: .white.opacity(dark ? (lifted ? 0.18 : 0.11) : 0.65), location: 0),
                                    .init(color: .white.opacity(dark ? 0.02 : 0.14), location: 0.34),
                                    .init(color: .clear, location: 0.58),
                                    .init(color: .white.opacity(dark ? 0.06 : 0.36), location: 1)
                                ],
                                startPoint: .topLeading, endPoint: .bottomTrailing
                            )
                        )
                    }
                    .allowsHitTesting(false)
                }
            }
            .clipShape(shape)
            .overlay {
                if reduceTransparency {
                    shape.strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
                        .allowsHitTesting(false)
                } else {
                    ZStack {
                        // Subtle chromatic prism rim (cyan left, violet right) + crisp top bevel.
                        shape.strokeBorder(
                            LinearGradient(
                                colors: [
                                    Color(hex: 0x8CE4FF).opacity(dark ? (lifted ? 0.34 : 0.18) : 0.38),
                                    (accent ?? .white).opacity(dark ? (lifted ? 0.55 : 0.24) : 0.88),
                                    Color(hex: 0xD8B4FF).opacity(dark ? (lifted ? 0.30 : 0.16) : 0.32)
                                ],
                                startPoint: .leading, endPoint: .trailing
                            ),
                            lineWidth: lifted ? 1.15 : 1
                        )
                        // Top specular highlight edge.
                        shape.strokeBorder(
                            LinearGradient(
                                colors: [.white.opacity(dark ? (lifted ? 0.52 : 0.28) : 0.96), .clear],
                                startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.18)
                            ),
                            lineWidth: 1
                        )
                    }
                    .allowsHitTesting(false)
                }
            }
            // Physical 3D extruded lower glass thickness lip (pure vector shape, zero blur cost).
            .background {
                if !reduceTransparency {
                    shape
                        .fill(
                            LinearGradient(
                                colors: dark
                                    ? [Color(hex: 0x9AD8FF).opacity(lifted ? 0.32 : 0.18),
                                       Color(hex: 0x6F84B5).opacity(lifted ? 0.28 : 0.16),
                                       Color(hex: 0xCCB0FF).opacity(lifted ? 0.30 : 0.16)]
                                    : [Color.white.opacity(0.85),
                                       Color(hex: 0x8CA2D0).opacity(lifted ? 0.50 : 0.34),
                                       Color.white.opacity(0.82)],
                                startPoint: .leading, endPoint: .trailing
                            )
                        )
                        .offset(y: elevation.lipThickness)
                        .allowsHitTesting(false)
                }
            }
            // Grounded contact shadow without animated blur thrashing.
            .background {
                if !reduceTransparency {
                    shape
                        .fill(Color.black.opacity(dark ? (lifted ? 0.42 : 0.26) : (lifted ? 0.12 : 0.07)))
                        .offset(y: lifted ? 7 : 4)
                        .allowsHitTesting(false)
                }
            }
            .opacity(elevation.opacity)
            .offset(y: elevation.yOffset)
    }
}

/// Brushed metallic-glass hardware chassis used for heavy environments (Linux Machines and Kubernetes clusters).
private struct OpticalChassisModifier: ViewModifier {
    var radius: CGFloat
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        let dark = scheme == .dark
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .environment(\.insidePane, true)
            .background(
                LinearGradient(
                    colors: dark ? [Color(hex: 0x242834).opacity(0.88), Color(hex: 0x10131B).opacity(0.94)]
                                 : [Color(hex: 0xE2E8F4).opacity(0.92), Color(hex: 0xCED7E8).opacity(0.90)],
                    startPoint: .top, endPoint: .bottom
                ),
                in: shape
            )
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(dark ? 0.28 : 0.95), Color.white.opacity(dark ? 0.08 : 0.2)],
                        startPoint: .top, endPoint: .bottom
                    )
                )
                .allowsHitTesting(false)
            }
            .background {
                shape.fill(Color.black.opacity(dark ? 0.32 : 0.09)).offset(y: 4).allowsHitTesting(false)
            }
    }
}

/// Restrained monochrome keycap badge rendered on nodes and actions when Key Hints mode is active.
struct KeyHintBadge: View {
    let key: String
    var inline: Bool = false
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let dark = scheme == .dark
        Text(key)
            .font(.system(size: inline ? 8.5 : 9, weight: .bold, design: .monospaced))
            .foregroundStyle(inline ? Color.harborInk : (dark ? Color(hex: 0x10131E) : Color(hex: 0xF6F8FF)))
            .padding(.horizontal, inline ? 4 : 4.5)
            .frame(minWidth: inline ? 14 : 16, minHeight: inline ? 14 : 16)
            .background(
                inline
                    ? (dark ? Color.white.opacity(0.14) : Color(hex: 0x141E3C).opacity(0.08))
                    : (dark ? Color(hex: 0xF5F7FF).opacity(0.94) : Color(hex: 0x141826)),
                in: RoundedRectangle(cornerRadius: 4, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(Color.white.opacity(inline ? 0.22 : 0.6), lineWidth: 0.75)
            }
            .shadow(color: inline ? .clear : .black.opacity(0.35), radius: 3, y: 2)
    }
}

/// Tactile raised optical button style: unmistakable bevel, hover illumination and press depression
/// so interactive controls read immediately as buttons without needing to guess.
struct OpticalButtonStyle: ButtonStyle {
    enum Tone { case neutral, primary, accent(Color), destructive }
    var tone: Tone = .neutral
    var compact: Bool = false
    var capsule: Bool = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        OpticalButtonBody(configuration: configuration, tone: tone, compact: compact, capsule: capsule, dark: scheme == .dark, enabled: enabled)
    }

    private struct OpticalButtonBody: View {
        let configuration: Configuration
        let tone: Tone
        let compact: Bool
        let capsule: Bool
        let dark: Bool
        let enabled: Bool
        @ViewState<Bool> private var hovering = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: capsule ? 999 : (compact ? 7.5 : 8.5), style: .continuous)
            let pressed = configuration.isPressed
            configuration.label
                .font(.system(size: compact ? 10.5 : 11.5, weight: .semibold))
                .foregroundStyle(foreground)
                .padding(.horizontal, compact ? 9 : 12)
                .padding(.vertical, compact ? 5.5 : 6.5)
                .background(fill(hovering: hovering, pressed: pressed), in: shape)
                .overlay {
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [topRim(hovering: hovering), bottomRim],
                            startPoint: .top, endPoint: .bottom
                        ),
                        lineWidth: 1
                    )
                }
                .background {
                    shape.fill(Color.black.opacity(dark ? 0.34 : 0.10))
                        .offset(y: pressed ? 0.5 : 1.5)
                        .allowsHitTesting(false)
                }
                .offset(y: pressed ? 0.8 : 0)
                .scaleEffect(pressed ? 0.98 : 1)
                .opacity(enabled ? 1 : 0.42)
                .contentShape(shape)
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.10), value: hovering)
                .animation(.easeOut(duration: 0.07), value: pressed)
        }

        private var foreground: Color {
            switch tone {
            case .primary: return dark ? Color(hex: 0x0B0E18) : .white
            case .accent(let color): return color
            case .destructive: return .harborDanger
            case .neutral: return .harborInk
            }
        }

        private func fill(hovering: Bool, pressed: Bool) -> AnyShapeStyle {
            switch tone {
            case .primary:
                if dark {
                    let top = Color.white.opacity(pressed ? 0.82 : (hovering ? 0.98 : 0.90))
                    let bot = Color(hex: 0xDCE5FF).opacity(pressed ? 0.74 : (hovering ? 0.90 : 0.82))
                    return AnyShapeStyle(LinearGradient(colors: [top, bot], startPoint: .top, endPoint: .bottom))
                } else {
                    let top = Color(hex: 0x242B42).opacity(hovering ? 0.95 : 1)
                    let bot = Color(hex: 0x131726)
                    return AnyShapeStyle(LinearGradient(colors: [top, bot], startPoint: .top, endPoint: .bottom))
                }
            case .accent(let color):
                let boost = pressed ? 0.28 : (hovering ? 0.24 : 0.16)
                return AnyShapeStyle(LinearGradient(
                    colors: [color.opacity(boost + 0.06), color.opacity(boost)],
                    startPoint: .top, endPoint: .bottom
                ))
            case .destructive:
                let boost = pressed ? 0.26 : (hovering ? 0.22 : 0.14)
                return AnyShapeStyle(Color.harborDanger.opacity(boost))
            case .neutral:
                if dark {
                    let top = Color.white.opacity(pressed ? 0.10 : (hovering ? 0.20 : 0.13))
                    let bot = Color.white.opacity(pressed ? 0.06 : (hovering ? 0.11 : 0.07))
                    return AnyShapeStyle(LinearGradient(colors: [top, bot], startPoint: .top, endPoint: .bottom))
                } else {
                    let top = Color.white.opacity(pressed ? 0.72 : (hovering ? 0.96 : 0.84))
                    let bot = Color(hex: 0xE8EEF8).opacity(pressed ? 0.65 : (hovering ? 0.88 : 0.72))
                    return AnyShapeStyle(LinearGradient(colors: [top, bot], startPoint: .top, endPoint: .bottom))
                }
            }
        }

        private func topRim(hovering: Bool) -> Color {
            switch tone {
            case .accent(let color): return color.opacity(hovering ? 0.72 : 0.45)
            case .destructive: return Color.harborDanger.opacity(hovering ? 0.72 : 0.45)
            case .primary: return Color.white.opacity(dark ? 0.95 : 0.35)
            case .neutral: return Color.white.opacity(dark ? (hovering ? 0.42 : 0.26) : 0.98)
            }
        }

        private var bottomRim: Color {
            switch tone {
            case .accent(let color): return color.opacity(0.22)
            case .destructive: return Color.harborDanger.opacity(0.22)
            case .primary: return Color.black.opacity(0.22)
            case .neutral: return dark ? Color.white.opacity(0.08) : Color(hex: 0x1E2A4E).opacity(0.14)
            }
        }
    }
}

/// Interactive hover pill for HUD / rail links so clickable areas give immediate visual feedback.
struct OpticalHoverPill: ViewModifier {
    var cornerRadius: CGFloat = 8
    var active: Bool = false
    @Environment(\.colorScheme) private var scheme
    @ViewState<Bool> private var hovering = false
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let show = hovering && !active
        content
            .background(
                show ? Color.white.opacity(scheme == .dark ? 0.12 : 0.72) : Color.clear,
                in: shape
            )
            .overlay {
                if show {
                    shape.strokeBorder(Color.white.opacity(scheme == .dark ? 0.22 : 0.88), lineWidth: 0.8)
                }
            }
            .contentShape(shape)
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

extension View {
    func opticalHoverPill(cornerRadius: CGFloat = 8, active: Bool = false) -> some View {
        modifier(OpticalHoverPill(cornerRadius: cornerRadius, active: active))
    }
}
