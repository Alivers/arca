import SwiftUI
import AppKit
import ArcaCore

// Arca Switchboard "Crisp" theme: high-contrast neutral greys, a single blue accent, and disciplined status tokens.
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
    static let sbInk3 = sbPlaceholder

    // MARK: Crisp Blue Accent (primary actions, published ports, selection tint, active trace, exec prompt)
    static let sbAccent = Color(light: 0x005AD4, dark: 0x5CAFFF)
    static let sbFill = Color(light: 0x0062E6, dark: 0x3B9EFF)
    static let sbOnFill = Color(light: 0xFFFFFF, dark: 0x02101E)
    static let sbAccentSoft = Color(light: 0x0062E6, lightAlpha: 0.06, dark: 0x3B9EFF, darkAlpha: 0.08)
    static let sbAccentSelected = Color(light: 0x0062E6, lightAlpha: 0.10, dark: 0x3B9EFF, darkAlpha: 0.15)
    static let sbAccentLine = Color(light: 0x0062E6, lightAlpha: 0.45, dark: 0x3B9EFF, darkAlpha: 0.55)
    static let sbChartFillTop = Color(light: 0x0062E6, lightAlpha: 0.11, dark: 0x3B9EFF, darkAlpha: 0.16)
    static let sbChartFillBottom = Color(light: 0x0062E6, lightAlpha: 0.0, dark: 0x3B9EFF, darkAlpha: 0.0)
    static let sbChartFillContrastTop = Color(light: 0x005AD4, lightAlpha: 0.18, dark: 0x5CAFFF, darkAlpha: 0.24)
    static let sbChartEventBand = Color(light: 0x0062E6, lightAlpha: 0.09, dark: 0x3B9EFF, darkAlpha: 0.13)
    static let sbChartEventBandContrast = Color(light: 0x005AD4, lightAlpha: 0.16, dark: 0x5CAFFF, darkAlpha: 0.22)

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

    // MARK: LED Status Indicator Tokens (fall back to flat Crisp tokens under Reduce Transparency / Increase Contrast)
    static let sbOkGlow = Color(light: 0x0B7538, lightAlpha: 0.30, dark: 0x22D37F, darkAlpha: 0.55)
    static let sbLedHighlight = Color(light: 0xFFFFFF, lightAlpha: 0.48, dark: 0xFFFFFF, darkAlpha: 0.72)
    static let sbLedOffFill = Color(light: 0xDDE1E8, dark: 0x262930)
    static let sbLedOffInnerShadow = Color(light: 0x000000, lightAlpha: 0.20, dark: 0x000000, darkAlpha: 0.48)
    // Visible ~70% sbInk2 rim so the unlit lamp bead stays clear in both light and dark modes.
    static let sbLedOffRim = Color(light: 0x464E5A, lightAlpha: 0.70, dark: 0xB5BBC4, darkAlpha: 0.70)

    // MARK: Disk Overview Stacked Bar Tokens (calm neutral greys per category + blue hatched reclaimable)
    static let sbDiskImages = Color(light: 0x3D4552, dark: 0xC6CDD7)
    static let sbDiskVolumes = Color(light: 0x626C7B, dark: 0x949DAA)
    static let sbDiskContainers = Color(light: 0x8791A0, dark: 0x6C7583)
    static let sbDiskBuildCache = Color(light: 0xAAB2BF, dark: 0x4E5562)
    static let sbDiskMachines = Color(light: 0xC9CFD9, dark: 0x373C46)
    static let sbDiskHatch = Color(light: 0xFFFFFF, lightAlpha: 0.36, dark: 0x02101E, darkAlpha: 0.34)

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
    /// The colour menu bar mark (`ArcaMark`): the app icon's graphite (white on a dark menu bar) frame and blue box;
    /// the box turns yellow while a resource alert is active and red while a container has an issue. These resolve
    /// against the menu bar's own appearance, which follows the wallpaper.
    static let sbMarkFrameNS = sbDynamic(light: 0x23272F, dark: 0xF4F6FA)
    static let sbMarkBoxNS = sbDynamic(light: 0x2F7BF5, dark: 0x5A9BFF)
    static let sbMarkWarnNS = sbDynamic(light: 0xE0A100, dark: 0xFFD23F)
    static let sbMarkBadNS = sbDynamic(light: 0xD92D45, dark: 0xFF5C6C)
}

// MARK: - Typography Scale (macOS text styles: 13 pt .body, 12 pt .callout, 11 pt .subheadline; fixed 11.5 / 10.5 pt where
// Arca's compact density sits between two styles: buttons, the default monospace, and kind tags)

enum SBFont {
    static let wordmark = Font.system(.body, weight: .semibold)
    static let deckTitle = Font.system(.body, weight: .semibold)
    static let name = Font.system(.body, weight: .medium)
    static let nameBold = Font.system(.body, weight: .semibold)
    static let rowName = Font.system(.body, weight: .medium)
    static let body = Font.system(.callout, weight: .regular)
    static let bodyMedium = Font.system(.callout, weight: .medium)
    static let bodySemibold = Font.system(.callout, weight: .semibold)
    static let button = Font.system(size: 11.5, weight: .medium)
    static let buttonCompact = Font.system(.subheadline, weight: .medium)
    static let mono = Font.system(size: 11.5, weight: .regular, design: .monospaced).monospacedDigit()
    static let monoMedium = Font.system(size: 11.5, weight: .medium, design: .monospaced).monospacedDigit()
    static let monoSmall = Font.system(.subheadline, design: .monospaced, weight: .regular).monospacedDigit()
    static let monoSmallMedium = Font.system(.subheadline, design: .monospaced, weight: .medium).monospacedDigit()
    static let secondary = Font.system(.subheadline, weight: .regular)
    static let secondaryMedium = Font.system(.subheadline, weight: .medium)
    static let sectionTitle = Font.system(.subheadline, weight: .semibold)
    static let tag = Font.system(size: 10.5, weight: .semibold)
    static let microLabel = Font.system(size: 10, weight: .semibold)
    /// The menu bar panel's totals (CPU, memory, network).
    static let metric = Font.system(size: 17, weight: .semibold).monospacedDigit()
    static let chartAxis = Font.system(size: 9.5, weight: .regular, design: .monospaced).monospacedDigit()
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

private enum SBLed {
    static let glowRadiusLight: CGFloat = 1.6
    static let glowRadiusDark: CGFloat = 2.5
    static let highlightMidOpacity: Double = 0.24
    static let highlightRadiusScale: CGFloat = 0.42
    static let shapeHighlightRadiusScale: CGFloat = 0.34
    static let offInnerShadowRadius: CGFloat = 1.1
    static let offInnerShadowOffset = CGSize(width: 0.4, height: 0.6)
    static let offRimWidth: CGFloat = 1.0
}

enum SBStatusKind: Equatable {
    case ok, idle, bad, warn, none
}

struct SBStatusGlyph: View {
    let status: SBStatusKind
    var size: CGFloat = 8.5
    var label: String? = nil
    var decorative: Bool = false
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var colorScheme

    private var useFlatLook: Bool { reduceTransparency || contrast == .increased }
    private var ledGlowRadius: CGFloat {
        colorScheme == .dark ? SBLed.glowRadiusDark : SBLed.glowRadiusLight
    }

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

    private func ledHighlight(center: UnitPoint, radius: CGFloat) -> RadialGradient {
        RadialGradient(
            stops: [
                .init(color: .sbLedHighlight, location: 0),
                .init(color: .sbLedHighlight.opacity(SBLed.highlightMidOpacity), location: 0.45),
                .init(color: .clear, location: 1)
            ],
            center: center,
            startRadius: 0,
            endRadius: radius
        )
    }

    var body: some View {
        let bead = size * 0.78
        Group {
            switch status {
            case .ok:
                if useFlatLook {
                    Circle()
                        .fill(Color.sbOk)
                        .frame(width: bead, height: bead)
                        .frame(width: size, height: size)
                } else {
                    Circle()
                        .fill(Color.sbOk)
                        .shadow(color: Color.sbOkGlow, radius: ledGlowRadius)
                        .overlay {
                            Circle().fill(ledHighlight(
                                center: UnitPoint(x: 0.32, y: 0.28),
                                radius: bead * SBLed.highlightRadiusScale
                            ))
                        }
                        .frame(width: bead, height: bead)
                        .frame(width: size, height: size)
                }
            case .idle:
                if useFlatLook {
                    Circle()
                        .stroke(Color.sbInk2, lineWidth: 1.5)
                        .frame(width: size * 0.72, height: size * 0.72)
                        .frame(width: size, height: size)
                } else {
                    Circle()
                        .fill(
                            Color.sbLedOffFill.shadow(
                                .inner(
                                    color: .sbLedOffInnerShadow,
                                    radius: SBLed.offInnerShadowRadius,
                                    x: SBLed.offInnerShadowOffset.width,
                                    y: SBLed.offInnerShadowOffset.height
                                )
                            )
                        )
                        .overlay {
                            Circle().strokeBorder(Color.sbLedOffRim, lineWidth: SBLed.offRimWidth)
                        }
                        .frame(width: bead, height: bead)
                        .frame(width: size, height: size)
                }
            case .bad:
                if useFlatLook {
                    TriangleShape()
                        .fill(Color.sbBad)
                        .frame(width: size, height: size)
                } else {
                    TriangleShape()
                        .fill(Color.sbBad)
                        .overlay {
                            TriangleShape().fill(ledHighlight(
                                center: UnitPoint(x: 0.48, y: 0.44),
                                radius: bead * SBLed.shapeHighlightRadiusScale
                            ))
                        }
                        .frame(width: size, height: size)
                }
            case .warn:
                if useFlatLook {
                    DiamondShape()
                        .fill(Color.sbWarn)
                        .frame(width: size, height: size)
                } else {
                    DiamondShape()
                        .fill(Color.sbWarn)
                        .overlay {
                            DiamondShape().fill(ledHighlight(
                                center: UnitPoint(x: 0.39, y: 0.36),
                                radius: bead * SBLed.shapeHighlightRadiusScale
                            ))
                        }
                        .frame(width: size, height: size)
                }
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

// MARK: - Kind Icons (Optically Matched Hierarchical SF Symbols)

enum SBIconKind {
    case container, network, volume, image, cluster, node, machine, builder, engine, dns, registry, stack

    var symbolName: String {
        switch self {
        case .container: "shippingbox"
        case .network: "network"
        case .volume: "cylinder"
        case .image: "square.stack.3d.up"
        case .cluster: "point.3.connected.trianglepath.dotted"
        case .node: "hexagon"
        case .machine: "desktopcomputer"
        case .builder: "hammer"
        case .engine: "cpu"
        case .dns: "globe"
        case .registry: "key"
        case .stack: "square.3.layers.3d"
        }
    }
}

struct SBIcon: View {
    let kind: SBIconKind
    var size: CGFloat = 12
    var color: Color = .sbInk2

    var body: some View {
        Image(systemName: kind.symbolName)
            .font(.system(size: size, weight: .medium))
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(color)
            .frame(width: size + 2, height: size + 2)
            .accessibilityHidden(true)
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

private struct SBValueAnimation<Value: Equatable>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let animation: Animation
    let value: Value

    func body(content: Content) -> some View {
        content.animation(reduceMotion ? nil : animation, value: value)
    }
}

private struct SBDim: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let opacity: Double

    func body(content: Content) -> some View {
        content.animation(reduceMotion || opacity == 1 ? nil : .easeOut(duration: 0.15)) { $0.opacity(opacity) }
    }
}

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
        @Environment(\.isFocused) private var isFocused
        @Environment(\.colorSchemeContrast) private var contrast

        var body: some View {
            let isPlug = tone == .plug
            let isGhost = tone == .ghost
            let rectShape = RoundedRectangle(cornerRadius: compact ? 4 : 5, style: .continuous)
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
                        rectShape.fill(background(pressed: configuration.isPressed))
                            .brightness(tone == .primary && hovering && enabled ? 0.05 : 0)
                    }
                }
                .overlay {
                    if isPlug {
                        DPlugShape().strokeBorder(hovering || contrast == .increased ? Color.sbAccent : Color.sbAccentLine, lineWidth: 1)
                    } else if let border = borderColor {
                        rectShape.strokeBorder(border, lineWidth: 1)
                    }
                }
                .overlay {
                    if isFocused {
                        if isPlug {
                            DPlugShape().stroke(Color.sbAccent, lineWidth: contrast == .increased ? 2 : 1.5)
                        } else {
                            rectShape.stroke(Color.sbAccent, lineWidth: contrast == .increased ? 2 : 1.5)
                        }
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
            case .primary, .plug, .ghost: return contrast == .increased && tone == .ghost ? .sbHairline : nil
            case .normal:
                if contrast == .increased { return .sbWire }
                return compact ? nil : (hovering ? .sbWire : .sbBorder)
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

/// Applies a Liquid Glass or Crisp opaque active thumb directly onto a segmented control label so the
/// label is always composited above the glass surface in active and inactive windows, Light and Dark modes,
/// Reduce Transparency, and Increase Contrast.
struct SBSegmentThumbModifier<S: Shape>: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    let active: Bool
    let hovering: Bool
    var inToolbar: Bool = false
    let shape: S
    let namespace: Namespace.ID?
    let id: String

    func body(content: Content) -> some View {
        let useGlass = active && !inToolbar && !reduceTransparency && !SnapshotMode.usesOpaqueFallback
        if useGlass {
            let glass = Glass.regular.tint(Color.sbSegmentActive.opacity(0.45)).interactive()
            if let namespace {
                content
                    .glassEffect(glass, in: shape)
                    .glassEffectID(id, in: namespace)
                    .overlay {
                        if contrast == .increased {
                            shape.stroke(Color.sbWire, lineWidth: 1)
                        }
                    }
            } else {
                content
                    .glassEffect(glass, in: shape)
                    .overlay {
                        if contrast == .increased {
                            shape.stroke(Color.sbWire, lineWidth: 1)
                        }
                    }
            }
        } else {
            content
                .background {
                    if active {
                        let thumb = shape
                            .fill(Color.sbSegmentActive)
                            .overlay {
                                shape.stroke(contrast == .increased ? Color.sbWire : Color.sbBorder, lineWidth: 1)
                            }
                            .shadow(color: Color.sbControlShadow, radius: 1, y: 0.5)
                        if let namespace {
                            thumb.matchedGeometryEffect(id: id, in: namespace)
                        } else {
                            thumb
                        }
                    } else if hovering {
                        shape.fill(Color.sbHover)
                    }
                }
        }
    }
}

struct SBSegmentButton: View {
    let label: String
    let active: Bool
    let action: () -> Void
    @ViewState<Bool> private var hovering = false
    @FocusState private var isFocused: Bool
    @Environment(\.sbSegmentNamespace) private var namespace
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
                .modifier(SBSegmentThumbModifier(
                    active: active,
                    hovering: hovering,
                    shape: shape,
                    namespace: namespace,
                    id: "sb.segment.active"
                ))
                .sbFocusRing(isFocused, in: shape)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .focused($isFocused)
        .focusEffectDisabled()
        .onHover { hovering = $0 }
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

struct SBPillButton<Label: View>: View {
    var active: Bool = false
    let action: () -> Void
    @ViewBuilder var label: () -> Label
    @ViewState<Bool> private var hovering = false
    @FocusState private var isFocused: Bool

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
                .sbFocusRing(isFocused, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .focused($isFocused)
        .focusEffectDisabled()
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

/// Compact capsule chip marking an in-use OCI image with an LED status dot and user count / role (`3`, `builder`, `k8s`).
struct SBImageUsageChip: View {
    let label: String
    let running: Bool
    var isNumeric: Bool = true
    var accessibilityText: String? = nil
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        HStack(spacing: 4) {
            SBStatusGlyph(status: running ? .ok : .idle, size: 7.5, decorative: true)
            Text(label)
                .font(isNumeric ? SBFont.monoSmallMedium : SBFont.secondaryMedium)
                .foregroundStyle(Color.sbInk)
                .lineLimit(1)
        }
        .padding(.horizontal, 6)
        .frame(height: 17)
        .background(Color.sbControlFill, in: Capsule())
        .overlay {
            if contrast == .increased {
                Capsule().stroke(Color.sbWire, lineWidth: 1)
            }
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText ?? "\(label), \(running ? "running" : "stopped")")
    }
}

/// Thin hairline usage meter for Volume capacity and Network IP pool rows in the Deck Overview.
struct SBUsageBar: View {
    let fraction: Double
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let clamped = min(1, max(0, fraction))
        GeometryReader { geo in
            let w = max(geo.size.width, 0)
            let fillWidth: CGFloat = clamped > 0 ? max(2, w * clamped) : 0
            ZStack(alignment: .leading) {
                Capsule().fill(Color.sbControlFill)
                if fillWidth > 0 {
                    Capsule()
                        .fill(Color.sbInk2)
                        .frame(width: min(w, fillWidth))
                }
            }
            .overlay {
                if contrast == .increased {
                    Capsule().stroke(Color.sbBorder, lineWidth: 0.5)
                }
            }
        }
        .frame(height: 3.5)
        .accessibilityHidden(true)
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
    @FocusState private var isFocused: Bool

    var body: some View {
        Group {
            if isLink {
                Button(action: action) {
                    Text(text)
                        .font(SBFont.monoSmall)
                        .foregroundStyle(hovering || isFocused ? Color.sbInk : Color.sbInk2)
                        .underline(hovering || isFocused)
                        .lineLimit(1)
                        .truncationMode(truncation)
                        .padding(.horizontal, isFocused ? 2 : 0)
                        .sbFocusRing(isFocused, in: RoundedRectangle(cornerRadius: 3, style: .continuous))
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .focused($isFocused)
                .focusEffectDisabled()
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
    @FocusState private var isFocused: Bool
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
        Button(action: action) {
            label()
                .font(SBFont.secondary)
                .foregroundStyle(hovering || isFocused ? Color.sbInk : Color.sbInk2)
                .padding(.horizontal, 6)
                .frame(height: 20)
                .background(
                    hovering ? Color.sbControlHover : Color.sbControlFill,
                    in: shape
                )
                .overlay {
                    if contrast == .increased {
                        shape.stroke(Color.sbWire, lineWidth: 1)
                    }
                }
                .sbFocusRing(isFocused, in: shape)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .focused($isFocused)
        .focusEffectDisabled()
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
        if reduceTransparency || SnapshotMode.usesOpaqueFallback {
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
    let fallback: Color

    func body(content: Content) -> some View {
        // Opaque on purpose: `.bar` picks up the wallpaper through desktop tinting, which turned the
        // Crisp near-white / near-black Deck into a tinted grey that no longer matched the columns.
        content.background(fallback)
    }
}

private struct SBFocusRingModifier<S: Shape>: ViewModifier {
    @Environment(\.colorSchemeContrast) private var contrast
    let focused: Bool
    let shape: S

    func body(content: Content) -> some View {
        content.overlay {
            if focused {
                shape.stroke(Color.sbAccent, lineWidth: contrast == .increased ? 2 : 1.5)
            }
        }
    }
}

private struct SBSegmentedTrackModifier: ViewModifier {
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = ConcentricRectangle(corners: .concentric(minimum: .fixed(7)), isUniform: true)
        content
            .padding(2)
            .background(Color.sbSegmentTrack, in: shape)
            .overlay {
                shape.stroke(contrast == .increased ? Color.sbWire : Color.sbHairline, lineWidth: 1)
            }
            .clipShape(shape)
            .containerShape(.rect(cornerRadius: 7))
    }
}

private struct SBListRowModifier: ViewModifier {
    @Environment(\.colorSchemeContrast) private var contrast
    let dashedUnused: Bool
    let highlight: SBHighlightState
    let hovering: Bool
    let focused: Bool
    let verticalPadding: CGFloat

    func body(content: Content) -> some View {
        let shape = ConcentricRectangle(corners: .concentric(minimum: .fixed(6)), isUniform: true)
        let bg: Color = if highlight == .tracedOrigin {
            .sbAccentSelected
        } else if highlight == .traced {
            .sbAccentSoft
        } else if highlight == .selected || highlight == .related {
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
        } else if contrast == .increased || hovering || highlight == .selected {
            .sbWire
        } else {
            .sbRail
        }
        content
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
                if dashedUnused && contrast == .increased {
                    shape.stroke(dashedColor, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                } else if contrast == .increased && (highlight.isSelectedStyle || highlight == .traced || highlight == .related) {
                    shape.stroke(Color.sbAccentLine, lineWidth: 1)
                }
            }
            .sbFocusRing(focused, in: shape)
    }
}

private struct SBHostTileModifier: ViewModifier {
    @Environment(\.colorSchemeContrast) private var contrast
    let highlighted: Bool

    func body(content: Content) -> some View {
        let shape = ConcentricRectangle(corners: .concentric(minimum: .fixed(8)), isUniform: true)
        content
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(highlighted ? Color.sbAccentSoft : Color.sbWell, in: shape)
            .overlay(alignment: .leading) {
                if highlighted {
                    Rectangle().fill(Color.sbAccent).frame(width: 3)
                }
            }
            .overlay {
                if contrast == .increased {
                    shape.stroke(highlighted ? Color.sbAccentLine : Color.sbWire, lineWidth: 1)
                }
            }
            .clipShape(shape)
            .containerShape(.rect(cornerRadius: 8))
    }
}

// MARK: - Row & Surface Modifiers

typealias SBHighlightState = SwitchboardHighlight

extension SBHighlightState {
    var isSelectedStyle: Bool { self == .selected || self == .tracedOrigin }

    /// The selection and everything related to it carry the Crisp accent in their names and glyphs,
    /// so blue says "this is what you picked and what it touches" instead of being a faint wash only.
    var isAccented: Bool { self != .normal }

    /// Row name ink: accent when selected, traced, or related; primary ink otherwise.
    var nameInk: Color { isAccented ? .sbAccent : .sbInk }

    /// Row kind glyph ink (volume, image, cluster, machine icons): accent when accented, secondary otherwise.
    var glyphInk: Color { isAccented ? .sbAccent : .sbInk2 }
}

extension View {
    /// Draws a visible keyboard focus ring matching the Crisp blue accent (thicker under Increase Contrast).
    /// Pair it with `.focusEffectDisabled()` on the focusable view so the system does not draw a second ring.
    func sbFocusRing<S: Shape>(_ focused: Bool, in shape: S) -> some View {
        modifier(SBFocusRingModifier(focused: focused, shape: shape))
    }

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

    /// Docked chrome surface (the Deck). Always the opaque Crisp token: a vibrant material would take on
    /// the wallpaper's tint and drift away from the design palette.
    func sbChromeMaterial(fallback: Color = .sbWell) -> some View {
        modifier(SBChromeMaterialModifier(fallback: fallback))
    }

    /// Recessed segmented control track matching the Switchboard calm grammar with concentric corners.
    func sbSegmentedTrack() -> some View {
        modifier(SBSegmentedTrackModifier())
    }

    /// Animates only what changes together with `value` (folding a group, a counter's digits), and not at all under
    /// Reduce Motion.
    func sbAnimation<Value: Equatable>(_ animation: Animation = .snappy(duration: 0.20, extraBounce: 0), value: Value) -> some View {
        modifier(SBValueAnimation(animation: animation, value: value))
    }

    /// Dims a row or group that isn't part of the current trace or ⌘K query, fading instead of snapping. Only the
    /// opacity animates, so the selection fill and the row's text still change at once, and rows come back to full
    /// opacity at once: clearing a query would otherwise redraw every row for the length of the fade.
    func sbDim(_ opacity: Double) -> some View {
        modifier(SBDim(opacity: opacity))
    }

    /// Calm box-free row surface for Columns 01, 02, and 03 with concentric corner geometry and focus ring.
    /// - Resting: transparent (separated from siblings by spacing only).
    /// - Hover and selection: background fill only (no heavy outline, no red fault fill or left bar).
    /// - Related Column 02 volume/image for a selected container: same accent fill as the selection.
    /// - Active trace: soft accent fill + thin accent left bar.
    /// - Unused volumes and unused images (`dashedUnused: true`): no outline (the row says "unused");
    ///   a dashed outline returns only under Increase Contrast.
    func sbListRow(
        dashedUnused: Bool = false,
        highlight: SBHighlightState,
        hovering: Bool,
        focused: Bool = false,
        verticalPadding: CGFloat = 5
    ) -> some View {
        modifier(SBListRowModifier(
            dashedUnused: dashedUnused,
            highlight: highlight,
            hovering: hovering,
            focused: focused,
            verticalPadding: verticalPadding
        ))
    }

    /// Makes the full bounds of a row (including padding and gaps) tappable while inner Buttons take precedence.
    func sbRowTap(cornerRadius: CGFloat = 6, _ action: @escaping () -> Void) -> some View {
        self
            .contentShape(.rect(cornerRadius: cornerRadius))
            .onTapGesture(perform: action)
    }

    /// Calm host tile in the Host Fabric popover (soft well fill; thin accent bar when highlighted).
    func sbHostTile(kind: SBIconKind, highlighted: Bool) -> some View {
        modifier(SBHostTileModifier(highlighted: highlighted))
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
