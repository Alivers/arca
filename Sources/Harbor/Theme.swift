import SwiftUI
import AppKit

// Harbor Switchboard "Crisp" theme: high-contrast neutral greys, a single blue accent, and disciplined status tokens.
// Every color token lives here; views never use literal Color or opacity values.
// WCAG contrast verified in both dark and light appearances:
//   - Dark: all text tokens (sbInk #FFFFFF, sbInk2 #B5BBC4, sbPlaceholder #8A919C, sbAccent #5CAFFF, sbOk #22D37F,
//     sbWarn #FFD23F, sbBad #FF5C6C) clear >= 4.6:1 against every surface (canvas, well, surface, hover, selected,
//     control fill/hover, segment track/active, soft fills); sbOnFill #02101E on sbFill #3B9EFF clears 6.87:1.
//   - Light: all text tokens (sbInk #0A0C10, sbInk2 #464E5A, sbPlaceholder #5F6773, sbAccent #005AD4, sbOk #0B7538,
//     sbWarn #8C5B00, sbBad #C51D35) clear >= 4.6:1 against every surface including well, selected, control hover,
//     segment track/active, and soft tints. The status inks are a shade darker than the #0E8A43/#8F5E00/#D1243B
//     starting values, which fell to 3.6-4.5:1 on control hover. sbOnFill #FFFFFF on sbFill #0062E6 clears 5.40:1.
//   - Red and yellow never decorate: no red/yellow row backgrounds, left bars, or buttons — only the small status glyph
//     (triangle / diamond) and state text.

extension Color {
    // MARK: Neutral Surfaces
    static let sbCanvas = Color(light: 0xFFFFFF, dark: 0x08090A)
    static let sbWell = Color(light: 0xF7F8FA, dark: 0x101113)
    static let sbSurface = Color(light: 0xFFFFFF, dark: 0x141518)
    static let sbHover = Color(light: 0xF3F5F8, dark: 0x1A1C20)
    static let sbSelected = Color(light: 0x0062E6, lightAlpha: 0.10, dark: 0x3B9EFF, darkAlpha: 0.15)
    static let sbControlFill = Color(light: 0xEFF1F4, dark: 0x1C1D21)
    static let sbControlHover = Color(light: 0xE4E7EC, dark: 0x26282D)
    // Recessed segmented track below sbWell/sbSurface (#0C0D0F dark / #E8EBF0 light; sbInk2 10.06:1 / 7.04:1,
    // sbInk 19.44:1 / 16.38:1) and elevated active thumb (#26282D dark / #FFFFFF light; sbInk 14.75:1 / 19.57:1,
    // all text/status inks >= 4.64:1; thumb lifts 1.32:1 dark / 1.20:1 light above track).
    static let sbSegmentTrack = Color(light: 0xE8EBF0, dark: 0x0C0D0F)
    static let sbSegmentActive = Color(light: 0xFFFFFF, dark: 0x26282D)

    // MARK: Structural Lines (calm hairlines, rails, and borders)
    static let sbHairline = Color(light: 0x000000, lightAlpha: 0.08, dark: 0xFFFFFF, darkAlpha: 0.08)
    static let sbDivider = Color(light: 0x000000, lightAlpha: 0.11, dark: 0xFFFFFF, darkAlpha: 0.11)
    static let sbRail = Color(light: 0x000000, lightAlpha: 0.18, dark: 0xFFFFFF, darkAlpha: 0.18)
    static let sbBorder = Color(light: 0x000000, lightAlpha: 0.14, dark: 0xFFFFFF, darkAlpha: 0.15)
    static let sbWire = Color(light: 0x000000, lightAlpha: 0.26, dark: 0xFFFFFF, darkAlpha: 0.26)

    // MARK: Text Ink (>= 4.61:1 on all surfaces including selected and controls)
    static let sbInk = Color(light: 0x0A0C10, dark: 0xFFFFFF)
    static let sbInk2 = Color(light: 0x464E5A, dark: 0xB5BBC4)
    static let sbPlaceholder = Color(light: 0x5F6773, dark: 0x8A919C)

    // MARK: Crisp Blue Accent (primary actions, published ports, selection tint, active trace, exec prompt)
    static let sbAccent = Color(light: 0x005AD4, dark: 0x5CAFFF)
    static let sbFill = Color(light: 0x0062E6, dark: 0x3B9EFF)
    static let sbOnFill = Color(light: 0xFFFFFF, dark: 0x02101E)
    static let sbAccentSoft = Color(light: 0x0062E6, lightAlpha: 0.06, dark: 0x3B9EFF, darkAlpha: 0.08)
    static let sbAccentSelected = Color(light: 0x0062E6, lightAlpha: 0.10, dark: 0x3B9EFF, darkAlpha: 0.15)
    static let sbAccentLine = Color(light: 0x0062E6, lightAlpha: 0.45, dark: 0x3B9EFF, darkAlpha: 0.55)

    // MARK: Runtime Status Colors (glyph + state text only for warn/bad; never decorative)
    static let sbOk = Color(light: 0x0B7538, dark: 0x22D37F)
    static let sbOkSoft = Color(light: 0x0B7538, lightAlpha: 0.08, dark: 0x22D37F, darkAlpha: 0.10)
    static let sbOkLine = Color(light: 0x0B7538, lightAlpha: 0.45, dark: 0x22D37F, darkAlpha: 0.50)

    static let sbWarn = Color(light: 0x8C5B00, dark: 0xFFD23F)

    static let sbBad = Color(light: 0xC51D35, dark: 0xFF5C6C)

    // MARK: Elevation & Scrim
    static let sbShadow = Color(light: 0x000000, lightAlpha: 0.14, dark: 0x000000, darkAlpha: 0.56)
    static let sbControlShadow = Color(light: 0x000000, lightAlpha: 0.08, dark: 0x000000, darkAlpha: 0.35)
    static let sbScrim = Color(light: 0x000000, lightAlpha: 0.24, dark: 0x000000, darkAlpha: 0.54)

    init(light: UInt32, lightAlpha: CGFloat = 1, dark: UInt32, darkAlpha: CGFloat = 1) {
        self.init(nsColor: NSColor.sbDynamic(light: light, lightAlpha: lightAlpha, dark: dark, darkAlpha: darkAlpha))
    }
}

extension NSColor {
    static func sbDynamic(light: UInt32, lightAlpha: CGFloat = 1, dark: UInt32, darkAlpha: CGFloat = 1) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let hex = isDark ? dark : light
            let alpha = isDark ? darkAlpha : lightAlpha
            return NSColor(
                srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255,
                alpha: alpha
            )
        }
    }

    static let sbInkNS = sbDynamic(light: 0x0A0C10, dark: 0xFFFFFF)
    static let sbLogBandNS = sbDynamic(light: 0x0A0C10, lightAlpha: 0.025, dark: 0xFFFFFF, darkAlpha: 0.025)
    static let sbLogRuleNS = sbDynamic(light: 0x000000, lightAlpha: 0.08, dark: 0xFFFFFF, darkAlpha: 0.08)
    /// Find highlights in `LogTextView`: every match, and the current one (stronger, same accent hue; ink stays readable).
    static let sbFindMatchNS = sbDynamic(light: 0x0062E6, lightAlpha: 0.16, dark: 0x3B9EFF, darkAlpha: 0.22)
    static let sbFindCurrentNS = sbDynamic(light: 0x0062E6, lightAlpha: 0.38, dark: 0x3B9EFF, darkAlpha: 0.50)
}

// MARK: - Typography Scale (SF Pro 13 pt medium resource names; mono only for IPs/numbers/sizes/refs; uppercase 11 pt semibold headers)

enum SBFont {
    static let wordmark = Font.system(size: 13, weight: .semibold)
    static let deckTitle = Font.system(size: 13, weight: .semibold)
    static let name = Font.system(size: 13, weight: .medium)
    static let nameBold = Font.system(size: 13, weight: .semibold)
    static let rowName = Font.system(size: 13, weight: .medium)
    static let body = Font.system(size: 12, weight: .regular)
    static let bodyMedium = Font.system(size: 12, weight: .medium)
    static let bodySemibold = Font.system(size: 12, weight: .semibold)
    static let button = Font.system(size: 11.5, weight: .medium)
    static let buttonCompact = Font.system(size: 11, weight: .medium)
    static let mono = Font.system(size: 11.5, weight: .regular, design: .monospaced).monospacedDigit()
    static let monoMedium = Font.system(size: 11.5, weight: .medium, design: .monospaced).monospacedDigit()
    static let monoSmall = Font.system(size: 11, weight: .regular, design: .monospaced).monospacedDigit()
    static let monoSmallMedium = Font.system(size: 11, weight: .medium, design: .monospaced).monospacedDigit()
    static let secondary = Font.system(size: 11, weight: .regular)
    static let secondaryMedium = Font.system(size: 11, weight: .medium)
    static let sectionTitle = Font.system(size: 11, weight: .semibold)
    static let tag = Font.system(size: 10.5, weight: .semibold)
}

/// Unified uppercase sans style (11 pt semibold, 0.06em tracking) for every column and section header across Switchboard.
struct SBSectionHeader: View {
    let title: String
    var color: Color = .sbInk2

    init(_ title: String, color: Color = .sbInk2) {
        self.title = title
        self.color = color
    }

    var body: some View {
        Text(title.uppercased())
            .font(SBFont.sectionTitle)
            .tracking(0.66)
            .foregroundStyle(color)
            .lineLimit(1)
            .accessibilityLabel(title)
    }
}

// MARK: - Status Glyph (Shape-Coded, Never Color Alone)

enum SBStatusKind: Equatable {
    case ok, idle, bad, warn, none
}

struct SBStatusGlyph: View {
    let status: SBStatusKind
    var size: CGFloat = 8.5
    var label: String? = nil
    var decorative: Bool = false

    private var accessibilityText: String {
        if let label { return label }
        switch status {
        case .ok: return "Running"
        case .idle: return "Stopped"
        case .bad: return "Fault"
        case .warn: return "Degraded"
        case .none: return ""
        }
    }

    var body: some View {
        Group {
            switch status {
            case .ok:
                Circle()
                    .fill(Color.sbOk)
                    .frame(width: size * 0.78, height: size * 0.78)
                    .frame(width: size, height: size)
            case .idle:
                Circle()
                    .stroke(Color.sbInk2, lineWidth: 1.5)
                    .frame(width: size * 0.72, height: size * 0.72)
                    .frame(width: size, height: size)
            case .bad:
                TriangleShape()
                    .fill(Color.sbBad)
                    .frame(width: size, height: size)
            case .warn:
                DiamondShape()
                    .fill(Color.sbWarn)
                    .frame(width: size, height: size)
            case .none:
                EmptyView()
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .accessibilityHidden(decorative || status == .none)
    }
}

private struct TriangleShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.midX, y: rect.minY + rect.height * 0.1))
        p.addLine(to: CGPoint(x: rect.maxX - rect.width * 0.08, y: rect.maxY - rect.height * 0.12))
        p.addLine(to: CGPoint(x: rect.minX + rect.width * 0.08, y: rect.maxY - rect.height * 0.12))
        p.closeSubpath()
        return p
    }
}

private struct DiamondShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.midX, y: rect.minY + rect.height * 0.08))
        p.addLine(to: CGPoint(x: rect.maxX - rect.width * 0.08, y: rect.midY))
        p.addLine(to: CGPoint(x: rect.midX, y: rect.maxY - rect.height * 0.08))
        p.addLine(to: CGPoint(x: rect.minX + rect.width * 0.08, y: rect.midY))
        p.closeSubpath()
        return p
    }
}

// MARK: - Kind Stroke Icons (Exact 12 pt Monochrome Silhouettes)

enum SBIconKind {
    case container, network, volume, image, cluster, node, machine, builder, engine, dns, registry
}

struct SBIcon: View {
    let kind: SBIconKind
    var size: CGFloat = 12
    var color: Color = .sbInk2

    var body: some View {
        SBIconShape(kind: kind)
            .stroke(color, style: StrokeStyle(lineWidth: 1.35, lineCap: .round, lineJoin: .round))
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

private struct SBIconShape: Shape {
    let kind: SBIconKind

    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 16.0
        let sy = rect.height / 16.0
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * sx, y: rect.minY + y * sy) }
        var p = Path()
        switch kind {
        case .container:
            // Isometric 3D cube
            p.move(to: pt(8, 1.8)); p.addLine(to: pt(13.4, 4.8)); p.addLine(to: pt(13.4, 11.2))
            p.addLine(to: pt(8, 14.2)); p.addLine(to: pt(2.6, 11.2)); p.addLine(to: pt(2.6, 4.8)); p.closeSubpath()
            p.move(to: pt(8, 8)); p.addLine(to: pt(8, 14.2))
            p.move(to: pt(13.4, 4.8)); p.addLine(to: pt(8, 8)); p.addLine(to: pt(2.6, 4.8))
        case .network:
            // Bus line with 3 vertical taps
            p.move(to: pt(1.5, 9.5)); p.addLine(to: pt(14.5, 9.5))
            p.move(to: pt(4, 9.5)); p.addLine(to: pt(4, 13))
            p.move(to: pt(8, 9.5)); p.addLine(to: pt(8, 13))
            p.move(to: pt(12, 9.5)); p.addLine(to: pt(12, 13))
            p.move(to: pt(8, 5.1)); p.addLine(to: pt(8, 9.5))
            p.addEllipse(in: CGRect(x: rect.minX + 6.6 * sx, y: rect.minY + 2.4 * sy, width: 2.8 * sx, height: 2.8 * sy))
        case .volume:
            // Database cylinder
            p.addEllipse(in: CGRect(x: rect.minX + 3 * sx, y: rect.minY + 2.5 * sy, width: 10 * sx, height: 4 * sy))
            p.move(to: pt(3, 4.5)); p.addLine(to: pt(3, 11.5))
            p.addCurve(to: pt(13, 11.5), control1: pt(3, 13.5), control2: pt(13, 13.5))
            p.addLine(to: pt(13, 4.5))
            p.move(to: pt(3, 8))
            p.addCurve(to: pt(13, 8), control1: pt(3, 10), control2: pt(13, 10))
        case .image:
            // Three stacked planes
            p.move(to: pt(8, 2.3)); p.addLine(to: pt(13.5, 5.2)); p.addLine(to: pt(8, 8.1)); p.addLine(to: pt(2.5, 5.2)); p.closeSubpath()
            p.move(to: pt(2.5, 8.1)); p.addLine(to: pt(8, 11)); p.addLine(to: pt(13.5, 8.1))
            p.move(to: pt(2.5, 11)); p.addLine(to: pt(8, 13.9)); p.addLine(to: pt(13.5, 11))
        case .cluster:
            // 3-node triangle mesh
            p.move(to: pt(8, 2.6)); p.addLine(to: pt(3, 12)); p.addLine(to: pt(13, 12)); p.closeSubpath()
            p.move(to: pt(8, 2.6)); p.addLine(to: pt(8, 8.6))
            p.move(to: pt(3, 12)); p.addLine(to: pt(8, 8.6)); p.addLine(to: pt(13, 12))
        case .node:
            // Hexagon with inner cross
            p.move(to: pt(8, 2)); p.addLine(to: pt(13.2, 5)); p.addLine(to: pt(13.2, 11))
            p.addLine(to: pt(8, 14)); p.addLine(to: pt(2.8, 11)); p.addLine(to: pt(2.8, 5)); p.closeSubpath()
            p.move(to: pt(8, 6.2)); p.addLine(to: pt(8, 9.8))
            p.move(to: pt(6.2, 8)); p.addLine(to: pt(9.8, 8))
        case .machine:
            // Terminal monitor
            p.addRect(CGRect(x: rect.minX + 2.2 * sx, y: rect.minY + 3.2 * sy, width: 11.6 * sx, height: 8.4 * sy))
            p.move(to: pt(5, 6.3)); p.addLine(to: pt(6.8, 7.6)); p.addLine(to: pt(5, 8.9))
            p.move(to: pt(8.4, 8.9)); p.addLine(to: pt(11, 8.9))
            p.move(to: pt(5.5, 13.6)); p.addLine(to: pt(10.5, 13.6))
        case .builder:
            // Build block with inner cross
            p.addRect(CGRect(x: rect.minX + 3 * sx, y: rect.minY + 4.5 * sy, width: 10 * sx, height: 8 * sy))
            p.move(to: pt(5.5, 4.5)); p.addLine(to: pt(5.5, 2.5)); p.addLine(to: pt(10.5, 2.5)); p.addLine(to: pt(10.5, 4.5))
            p.move(to: pt(6, 8.5)); p.addLine(to: pt(10, 8.5))
            p.move(to: pt(8, 6.5)); p.addLine(to: pt(8, 10.5))
        case .engine:
            // Silicon microchip
            p.addRect(CGRect(x: rect.minX + 5 * sx, y: rect.minY + 5 * sy, width: 6 * sx, height: 6 * sy))
            for x in [6.5, 9.5] as [CGFloat] {
                p.move(to: pt(x, 2)); p.addLine(to: pt(x, 5))
                p.move(to: pt(x, 11)); p.addLine(to: pt(x, 14))
            }
            for y in [6.5, 9.5] as [CGFloat] {
                p.move(to: pt(2, y)); p.addLine(to: pt(5, y))
                p.move(to: pt(11, y)); p.addLine(to: pt(14, y))
            }
        case .dns:
            // Globe
            p.addEllipse(in: CGRect(x: rect.minX + 2.2 * sx, y: rect.minY + 2.2 * sy, width: 11.6 * sx, height: 11.6 * sy))
            p.move(to: pt(2.4, 8)); p.addLine(to: pt(13.6, 8))
            p.addEllipse(in: CGRect(x: rect.minX + 5.4 * sx, y: rect.minY + 2.2 * sy, width: 5.2 * sx, height: 11.6 * sy))
        case .registry:
            // Key
            p.addEllipse(in: CGRect(x: rect.minX + 2.8 * sx, y: rect.minY + 6.3 * sy, width: 5 * sx, height: 5 * sy))
            p.move(to: pt(7.8, 8.8)); p.addLine(to: pt(13.8, 8.8))
            p.move(to: pt(11.4, 8.8)); p.addLine(to: pt(11.4, 11.2))
            p.move(to: pt(13.4, 8.8)); p.addLine(to: pt(13.4, 10.8))
        }
        return p
    }
}

// MARK: - D-Shaped Port Plug & Mini Sparkline

/// Flat left wall edge (`2 pt`) with rounded right cap (`999 pt`) for published ports.
struct DPlugShape: InsettableShape {
    var insetAmount: CGFloat = 0

    func inset(by amount: CGFloat) -> DPlugShape {
        var copy = self
        copy.insetAmount += amount
        return copy
    }

    func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: insetAmount, dy: insetAmount)
        let leftR: CGFloat = min(2, r.height / 2)
        let rightR: CGFloat = r.height / 2
        return UnevenRoundedRectangle(
            topLeadingRadius: leftR,
            bottomLeadingRadius: leftR,
            bottomTrailingRadius: rightR,
            topTrailingRadius: rightR,
            style: .continuous
        ).path(in: r)
    }
}

/// Compact 32x11 CPU activity sparkline for running workloads.
struct SBSparkline: View {
    let points: [Double]
    var color: Color = .sbOk

    var body: some View {
        Canvas { ctx, size in
            guard points.count >= 2 else { return }
            let hi = max(points.max() ?? 1, 1)
            let lo = min(points.min() ?? 0, 0)
            let span = max(hi - lo, 1)
            var path = Path()
            for (idx, val) in points.enumerated() {
                let x = size.width * CGFloat(idx) / CGFloat(points.count - 1)
                let norm = (val - lo) / span
                let y = size.height - 1.5 - CGFloat(norm) * (size.height - 3)
                if idx == 0 { path.move(to: CGPoint(x: x, y: y)) }
                else { path.addLine(to: CGPoint(x: x, y: y)) }
            }
            ctx.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
        }
        .frame(width: 30, height: 11)
        .accessibilityHidden(true)
    }
}

// MARK: - Buttons, Segments, Pills, Tags, and Inline Metadata Links

struct SBButtonStyle: ButtonStyle {
    enum Tone { case normal, primary, plug, ghost }
    var tone: Tone = .normal
    var compact: Bool = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        BodyView(configuration: configuration, tone: tone, compact: compact, enabled: enabled)
    }

    private struct BodyView: View {
        let configuration: Configuration
        let tone: Tone
        let compact: Bool
        let enabled: Bool
        @ViewState<Bool> private var hovering = false

        var body: some View {
            let isPlug = tone == .plug
            let isGhost = tone == .ghost
            configuration.label
                .font(isPlug ? SBFont.monoSmallMedium : (compact ? SBFont.buttonCompact : SBFont.button))
                .foregroundStyle(foreground)
                .padding(.leading, isPlug ? 7 : (isGhost ? 5 : (compact ? 7 : 10)))
                .padding(.trailing, isPlug ? 8 : (isGhost ? 5 : (compact ? 7 : 10)))
                .frame(height: compact || isPlug ? 22 : 26)
                .background {
                    if isPlug {
                        DPlugShape().fill(background(pressed: configuration.isPressed))
                    } else {
                        RoundedRectangle(cornerRadius: compact ? 4 : 5, style: .continuous)
                            .fill(background(pressed: configuration.isPressed))
                    }
                }
                .overlay {
                    if isPlug {
                        DPlugShape().strokeBorder(hovering ? Color.sbAccent : Color.sbAccentLine, lineWidth: 1)
                    } else if let border = borderColor {
                        RoundedRectangle(cornerRadius: compact ? 4 : 5, style: .continuous)
                            .strokeBorder(border, lineWidth: 1)
                    }
                }
                .opacity(enabled ? (configuration.isPressed ? 0.86 : 1) : 0.42)
                .contentShape(.rect)
                .onHover { hovering = $0 }
        }

        private var foreground: Color {
            switch tone {
            case .primary: .sbOnFill
            case .plug: .sbAccent
            case .ghost: hovering ? .sbInk : .sbInk2
            case .normal: .sbInk
            }
        }

        private func background(pressed: Bool) -> Color {
            switch tone {
            case .primary: return .sbFill
            case .plug: return hovering || pressed ? .sbHover : .sbAccentSoft
            case .ghost: return pressed ? .sbControlHover : (hovering ? .sbControlFill : .clear)
            case .normal:
                if compact {
                    return hovering || pressed ? .sbControlHover : .sbControlFill
                }
                return hovering || pressed ? .sbHover : .sbSurface
            }
        }

        private var borderColor: Color? {
            switch tone {
            case .primary, .plug, .ghost: return nil
            case .normal: return compact ? nil : (hovering ? .sbWire : .sbBorder)
            }
        }
    }
}

private struct SBSegmentNamespaceKey: EnvironmentKey {
    static let defaultValue: Namespace.ID? = nil
}

extension EnvironmentValues {
    var sbSegmentNamespace: Namespace.ID? {
        get { self[SBSegmentNamespaceKey.self] }
        set { self[SBSegmentNamespaceKey.self] = newValue }
    }
}

/// Groups compact segmented controls with a shared `@Namespace` and `GlassEffectContainer` so the active
/// thumb glides smoothly with Liquid Glass (`glassEffectID`) while keeping the Switchboard's 22 pt density.
struct SBSegmentedGroup<Content: View>: View {
    var spacing: CGFloat = 2
    @ViewBuilder var content: () -> Content
    @Namespace private var namespace

    var body: some View {
        GlassEffectContainer(spacing: spacing) {
            HStack(spacing: spacing) {
                content()
            }
        }
        .environment(\.sbSegmentNamespace, namespace)
        .sbSegmentedTrack()
        .fixedSize()
    }
}

struct SBSegmentButton: View {
    let label: String
    let active: Bool
    let action: () -> Void
    @ViewState<Bool> private var hovering = false
    @Environment(\.sbSegmentNamespace) private var namespace
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 4.5, style: .continuous)
        Button {
            withAnimation(reduceMotion ? nil : .snappy(duration: 0.22, extraBounce: 0.02)) {
                action()
            }
        } label: {
            Text(label)
                .font(SBFont.buttonCompact)
                .foregroundStyle(active || hovering ? Color.sbInk : Color.sbInk2)
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background {
                    if active {
                        activeThumb(shape: shape)
                    } else if hovering {
                        shape.fill(Color.sbHover)
                    }
                }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    @ViewBuilder
    private func activeThumb(shape: RoundedRectangle) -> some View {
        let useGlass = !reduceTransparency && SnapshotMode.outputDirectory == nil
        if useGlass {
            let thumb = shape
                .fill(Color.clear)
                .glassEffect(.regular.interactive(), in: shape)
            if let namespace {
                thumb
                    .glassEffectID("sb.segment.active", in: namespace)
                    .matchedGeometryEffect(id: "sb.segment.active", in: namespace)
            } else {
                thumb
            }
        } else {
            let thumb = shape
                .fill(Color.sbSegmentActive)
                .overlay { shape.strokeBorder(Color.sbBorder, lineWidth: 1) }
                .shadow(color: Color.sbControlShadow, radius: 1, y: 0.5)
            if let namespace {
                thumb.matchedGeometryEffect(id: "sb.segment.active", in: namespace)
            } else {
                thumb
            }
        }
    }
}

struct SBPillButton<Label: View>: View {
    var active: Bool = false
    let action: () -> Void
    @ViewBuilder var label: () -> Label
    @ViewState<Bool> private var hovering = false

    var body: some View {
        Button(action: action) {
            label()
                .font(SBFont.buttonCompact)
                .foregroundStyle(active ? Color.sbAccent : Color.sbInk)
                .padding(.horizontal, 9)
                .frame(height: 24)
                .sbGlassSurface(
                    in: Capsule(),
                    tint: active ? .sbAccentSoft : nil,
                    interactive: true,
                    fallbackFill: active ? .sbAccentSoft : (hovering ? .sbControlHover : .sbControlFill),
                    fallbackStroke: active ? .sbAccentLine : .sbHairline
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

/// Borderless compact kind code used in Deck header, pinned Deck tabs, Trace bar, Host popover, and ⌘K results.
struct SBTag: View {
    let text: String
    var fill: Color = .sbControlFill
    var foreground: Color = .sbInk2
    var body: some View {
        Text(text)
            .font(SBFont.tag)
            .tracking(0.35)
            .foregroundStyle(foreground)
            .padding(.horizontal, 5)
            .frame(height: 16)
            .background(fill, in: RoundedRectangle(cornerRadius: 3, style: .continuous))
            .fixedSize()
    }
}

/// Borderless Signal Trace relationship badge placed quietly on traced rows.
struct SBRelationTag: View {
    let text: String
    var body: some View {
        // Relation tags are short and are the point of a trace, so they never truncate; neighbours give way.
        Text("↳ " + text)
            .font(SBFont.secondaryMedium)
            .foregroundStyle(Color.sbAccent)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 5)
            .frame(height: 17)
            .background(Color.sbAccentSoft, in: RoundedRectangle(cornerRadius: 3, style: .continuous))
    }
}

/// Borderless quiet secondary-grey inline link for volume mounts, images, and DNS aliases on a container's second line.
/// When `isLink` is false (unselected row), renders as plain text so clicking anywhere on the line selects the row.
struct SBInlineMetaLink: View {
    let text: String
    var truncation: Text.TruncationMode = .tail
    var isLink: Bool = true
    let action: () -> Void
    @ViewState<Bool> private var hovering = false

    var body: some View {
        Group {
            if isLink {
                Button(action: action) {
                    Text(text)
                        .font(SBFont.monoSmall)
                        .foregroundStyle(hovering ? Color.sbInk : Color.sbInk2)
                        .underline(hovering)
                        .lineLimit(1)
                        .truncationMode(truncation)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .onHover { hovering = $0 }
            } else {
                Text(text)
                    .font(SBFont.monoSmall)
                    .foregroundStyle(Color.sbInk2)
                    .lineLimit(1)
                    .truncationMode(truncation)
            }
        }
        .onChange(of: isLink) { _, active in
            if !active { hovering = false }
        }
    }
}

enum SBMicroChipKind { case plain, volume, image, dns }

/// Borderless soft-filled interactive chip for Trace links.
struct SBMicroChip<Label: View>: View {
    var kind: SBMicroChipKind = .plain
    let action: () -> Void
    @ViewBuilder var label: () -> Label
    @ViewState<Bool> private var hovering = false

    var body: some View {
        Button(action: action) {
            label()
                .font(SBFont.secondary)
                .foregroundStyle(hovering ? Color.sbInk : Color.sbInk2)
                .padding(.horizontal, 6)
                .frame(height: 20)
                .background(
                    hovering ? Color.sbControlHover : Color.sbControlFill,
                    in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                )
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

// MARK: - Liquid Glass Surface Modifiers (Centralized in Theme.swift)

private struct SBGlassSurfaceModifier<S: Shape>: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    let shape: S
    let tint: Color?
    let interactive: Bool
    let fallbackFill: Color
    let fallbackStroke: Color

    func body(content: Content) -> some View {
        // AppKit's CPU-only NSView.cacheDisplay cannot rasterize Metal-backed .glassEffect subtrees
        // (and blanks sibling SwiftUI layers in offscreen capture), so snapshot mode renders the
        // Reduce Transparency fallback while normal app execution uses live Liquid Glass.
        if reduceTransparency || SnapshotMode.outputDirectory != nil {
            content
                .background(fallbackFill, in: shape)
                .overlay {
                    shape.stroke(contrast == .increased ? Color.sbWire : fallbackStroke, lineWidth: 1)
                }
                .clipShape(shape)
        } else {
            let base: Glass = {
                var g = Glass.regular
                if let tint { g = g.tint(tint) }
                if interactive { g = g.interactive() }
                return g
            }()
            content
                .glassEffect(base, in: shape)
                .overlay {
                    if contrast == .increased {
                        shape.stroke(Color.sbWire, lineWidth: 1)
                    }
                }
        }
    }
}

private struct SBChromeMaterialModifier: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let fallback: Color

    func body(content: Content) -> some View {
        if reduceTransparency {
            content.background(fallback)
        } else {
            content
                .background(fallback.opacity(0.64))
                .background(.bar)
        }
    }
}

// MARK: - Row & Surface Modifiers

enum SBHighlightState: Equatable {
    case normal, selected, related, tracedOrigin, traced

    var isSelectedStyle: Bool { self == .selected || self == .tracedOrigin }
}

extension View {
    /// Applies macOS 27 Liquid Glass on floating/overlay chrome while falling back cleanly to Crisp opaque
    /// surfaces whenever Reduce Transparency is enabled and reinforcing borders under Increase Contrast.
    func sbGlassSurface<S: Shape>(
        in shape: S,
        tint: Color? = nil,
        interactive: Bool = false,
        fallbackFill: Color = .sbSurface,
        fallbackStroke: Color = .sbBorder
    ) -> some View {
        modifier(SBGlassSurfaceModifier(
            shape: shape,
            tint: tint,
            interactive: interactive,
            fallbackFill: fallbackFill,
            fallbackStroke: fallbackStroke
        ))
    }

    /// Vibrant macOS chrome material composited softly with Crisp palette tokens, falling back to an
    /// opaque neutral surface whenever Reduce Transparency is enabled.
    func sbChromeMaterial(fallback: Color = .sbWell) -> some View {
        modifier(SBChromeMaterialModifier(fallback: fallback))
    }

    /// Recessed segmented control track matching the Switchboard calm grammar with concentric corners.
    func sbSegmentedTrack() -> some View {
        let shape = ConcentricRectangle(corners: .concentric(minimum: .fixed(7)), isUniform: true)
        return self
            .padding(2)
            .background(Color.sbSegmentTrack, in: shape)
            .overlay {
                shape.stroke(Color.sbHairline, lineWidth: 1)
            }
            .clipShape(shape)
            .containerShape(.rect(cornerRadius: 7))
    }

    /// Calm box-free row surface for Columns 01, 02, and 03 with concentric corner geometry.
    /// - Resting: transparent (separated from siblings by spacing and faint hairlines).
    /// - Hover and selection: background fill only (no heavy outline, no red fault fill or left bar).
    /// - Related Column 02 volume/image for a selected container: soft accent fill only.
    /// - Active trace: soft accent fill + thin accent left bar.
    /// - Unused volumes and unused images (`dashedUnused: true`): single calm dashed outline.
    func sbListRow(
        dashedUnused: Bool = false,
        highlight: SBHighlightState,
        hovering: Bool,
        verticalPadding: CGFloat = 5
    ) -> some View {
        let shape = ConcentricRectangle(corners: .concentric(minimum: .fixed(6)), isUniform: true)
        let bg: Color = if highlight == .tracedOrigin {
            .sbAccentSelected
        } else if highlight == .traced || highlight == .related {
            .sbAccentSoft
        } else if highlight == .selected {
            .sbSelected
        } else if hovering {
            .sbHover
        } else {
            .clear
        }
        let barColor: Color? = if highlight == .tracedOrigin {
            .sbAccent
        } else if highlight == .traced {
            .sbAccentLine
        } else {
            nil
        }
        let barWidth: CGFloat = highlight == .tracedOrigin ? 3 : 2
        let dashedColor: Color = if highlight == .tracedOrigin {
            .sbAccent
        } else if highlight == .traced || highlight == .related {
            .sbAccentLine
        } else if hovering || highlight == .selected {
            .sbWire
        } else {
            .sbRail
        }
        return self
            .padding(.leading, 9)
            .padding(.trailing, 7)
            .padding(.vertical, verticalPadding)
            .background(bg, in: shape)
            .overlay(alignment: .leading) {
                if let barColor {
                    Rectangle().fill(barColor).frame(width: barWidth)
                }
            }
            .clipShape(shape)
            .overlay {
                if dashedUnused {
                    shape.stroke(dashedColor, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                }
            }
    }

    /// Makes the full bounds of a row (including padding and gaps) tappable while inner Buttons take precedence.
    func sbRowTap(cornerRadius: CGFloat = 6, _ action: @escaping () -> Void) -> some View {
        self
            .contentShape(.rect(cornerRadius: cornerRadius))
            .onTapGesture(perform: action)
    }

    /// Calm host tile in the Host Fabric popover (soft well fill; thin accent bar when highlighted).
    func sbHostTile(kind: SBIconKind, highlighted: Bool) -> some View {
        let shape = ConcentricRectangle(corners: .concentric(minimum: .fixed(8)), isUniform: true)
        return self
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(highlighted ? Color.sbAccentSoft : Color.sbWell, in: shape)
            .overlay(alignment: .leading) {
                if highlighted {
                    Rectangle().fill(Color.sbAccent).frame(width: 3)
                }
            }
            .clipShape(shape)
            .containerShape(.rect(cornerRadius: 8))
    }
}

/// Renders CLI preview tokens so flags (`--publish`) and placeholders (`<context-dir>`) wrap strictly at token boundaries.
struct SBCommandTokensView: View {
    let tokens: [String]
    var color: Color = .sbInk2
    var prefix: String = "$"

    var body: some View {
        let allTokens = prefix.isEmpty ? tokens : [prefix] + tokens
        FlowWrap(spacing: 5, rowSpacing: 2) {
            ForEach(Array(allTokens.enumerated()), id: \.offset) { idx, token in
                Text(token)
                    .font(SBFont.monoSmall)
                    .foregroundStyle(idx == 0 && !prefix.isEmpty ? Color.sbAccent : color)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(allTokens.joined(separator: " "))
    }
}

/// Wrapping horizontal layout for connected neighbor pills and atomic CLI tokens.
struct FlowWrap: Layout {
    var spacing: CGFloat = 5
    var rowSpacing: CGFloat? = nil

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? 400
        let vGap = rowSpacing ?? spacing
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0
        for view in subviews {
            let raw = view.sizeThatFits(.unspecified)
            let s = CGSize(width: min(raw.width, maxW), height: raw.height)
            if x > 0 && x + s.width > maxW {
                x = 0; y += rowH + vGap; rowH = 0
            }
            rowH = max(rowH, s.height)
            x += s.width + spacing
        }
        return CGSize(width: maxW, height: y + rowH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let maxW = bounds.width
        let vGap = rowSpacing ?? spacing
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for view in subviews {
            let raw = view.sizeThatFits(.unspecified)
            let s = CGSize(width: min(raw.width, maxW), height: raw.height)
            if x > bounds.minX && x + s.width > bounds.maxX {
                x = bounds.minX; y += rowH + vGap; rowH = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            rowH = max(rowH, s.height)
            x += s.width + spacing
        }
    }
}
