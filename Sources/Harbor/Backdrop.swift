import SwiftUI
import AppKit
import QuartzCore
import CoreImage
import ImageIO
import UniformTypeIdentifiers

// The picture behind the panes. Harbor draws it itself because glass needs color and shape behind it: over a plain or
// white background every glass recipe reads as a white card.
//
// Performance architecture for 60–120 Hz window dragging & scrolling (`Desktop Picture` / `Custom Picture`):
// - During server-side `WindowDragGesture()` (`NSWindow.performDrag`), macOS coalesces `NSWindow.didMoveNotification`
//   to ~30–40 Hz. `BackdropTracker` pairs a VSync-locked `CADisplayLink` (`window.displayLink`, paused at 0% CPU when
//   idle) with live `NSEvent.mouseLocation` tracking so the screen-aligned backdrop updates on every single display
//   refresh frame with zero IPC phase lag.
// - Each `BackdropLayerHostView` renders an opaque `BGRX8888` GPU texture using normalized `CALayer.contentsRect` UV
//   coordinates (never overflowing its bounds) and native Core Animation continuous `cornerRadius` (never offscreen
//   SwiftUI `.clipShape` masks). High-resolution 6K/8K `.heic` wallpapers are downsampled off-main via `ImageIO`.

/// What the window shows behind its panes.
enum BackdropStyle: String, CaseIterable, Identifiable {
    /// Restrained studio atmosphere with soft ambient light and a micro-dot coordinate field. The default.
    case spatial = "Spatial Optics"
    /// Soft blocks of violet, mint, pink and ice blue, in the Aurora Ice palette.
    case aurora = "Aurora"
    /// The design mockup's harbor of corrugated containers.
    case harbor = "Harbor"
    /// The current desktop picture, lined up with the screen as if the window were clear.
    case desktop = "Desktop Picture"
    /// A picture the user chooses, laid out on the screen like a desktop picture.
    case custom = "Custom Picture"
    var id: String { rawValue }
    /// Pictures stay put on the screen while the window moves; drawn backdrops move with the window.
    var followsScreen: Bool { self == .desktop || self == .custom }
}

/// Shared off-main Metal CoreImage context used to blur and saturate backdrop mirrors on the GPU.
private enum BackdropGPU {
    static let ciContext = CIContext(options: [
        .useSoftwareRenderer: false,
        .cacheIntermediates: false
    ])

    /// Hardware-native opaque `BGRX8888` pixel format so WindowServer skips alpha blending across the entire backdrop.
    static let opaqueBitmapInfo: UInt32 = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

    /// Decodes an image file at capped Retina density via ImageIO hardware thumbnailing so 6K/8K HEIC wallpapers
    /// never unpack 20–40 MP bitmaps on the main thread.
    static func decodeDownsampledImage(at url: URL, maxPixelDimension: Int) -> CGImage? {
        let clampedMax = max(512, min(maxPixelDimension, 2560))
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: clampedMax
            ]
            if let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                return cg
            }
        }
        return nil
    }

    /// Aspect-fills `source` into `pointSize`, applies the Aurora Ice readability veil into an opaque `BGRX8888`
    /// bitmap, and builds the half-point-resolution GPU-blurred `mirror` texture.
    static func buildPhotoTextures(
        source: CGImage,
        pointSize: CGSize,
        backingScale: CGFloat,
        dark: Bool,
        crystal: Bool
    ) -> (base: CGImage, mirror: CGImage)? {
        guard pointSize.width > 1, pointSize.height > 1 else { return nil }
        let effectiveScale = min(max(backingScale * 0.75, 1.0), 1.5)
        let rawOutW = Int(pointSize.width * effectiveScale)
        let outW = max(2, min(rawOutW, 2560))
        let outH = max(2, Int((CGFloat(outW) / pointSize.width) * pointSize.height))

        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: nil,
                  width: outW,
                  height: outH,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: colorSpace,
                  bitmapInfo: opaqueBitmapInfo
              ) else { return nil }

        ctx.interpolationQuality = .high
        let fillScale = max(CGFloat(outW) / CGFloat(source.width), CGFloat(outH) / CGFloat(source.height))
        let drawW = CGFloat(source.width) * fillScale
        let drawH = CGFloat(source.height) * fillScale
        let drawRect = CGRect(x: (CGFloat(outW) - drawW) * 0.5, y: (CGFloat(outH) - drawH) * 0.5, width: drawW, height: drawH)
        ctx.draw(source, in: drawRect)

        // Aurora Ice readability veil over arbitrary user photos.
        let veil = dark
            ? CGColor(srgbRed: 0x0E / 255.0, green: 0x10 / 255.0, blue: 0x30 / 255.0, alpha: 0.50)
            : CGColor(srgbRed: 0xE9 / 255.0, green: 0xEE / 255.0, blue: 0xFF / 255.0, alpha: 0.45)
        ctx.setFillColor(veil)
        ctx.fill(CGRect(x: 0, y: 0, width: outW, height: outH))

        guard let baseCG = ctx.makeImage(),
              let mirrorCG = blurMirror(from: baseCG, pointSize: pointSize, crystal: crystal, colorSpace: colorSpace, bitmapInfo: opaqueBitmapInfo) else {
            return nil
        }
        return (baseCG, mirrorCG)
    }

    /// Builds a half-point-resolution blurred and saturated mirror texture from a base `CGImage` on the Metal GPU.
    static func blurMirror(
        from baseCG: CGImage,
        pointSize: CGSize,
        crystal: Bool,
        colorSpace: CGColorSpace? = CGColorSpace(name: CGColorSpace.sRGB),
        bitmapInfo: UInt32 = opaqueBitmapInfo
    ) -> CGImage? {
        guard let colorSpace else { return nil }
        let mirrorScale: CGFloat = 0.5
        let mirW = max(2, Int(pointSize.width * mirrorScale))
        let mirH = max(2, Int(pointSize.height * mirrorScale))
        guard let smallCtx = CGContext(
            data: nil,
            width: mirW,
            height: mirH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else { return nil }

        smallCtx.interpolationQuality = .medium
        smallCtx.draw(baseCG, in: CGRect(x: 0, y: 0, width: mirW, height: mirH))
        guard let smallBase = smallCtx.makeImage() else { return nil }

        let extent = CGRect(x: 0, y: 0, width: mirW, height: mirH)
        let saturation: CGFloat = crystal ? 1.8 : 1.6
        let blurRadiusPx: CGFloat = (crystal ? 14.0 : 6.0) * mirrorScale
        let filtered = CIImage(cgImage: smallBase)
            .clampedToExtent()
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: saturation])
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: blurRadiusPx])
            .cropped(to: extent)
        return ciContext.createCGImage(filtered, from: extent, format: .BGRA8, colorSpace: colorSpace)
    }
}

/// The window's backdrop: its style, its picture path, whether a mirror texture is active, and Core Animation layer sync.
@MainActor @Observable final class Backdrop {
    static let space = "harbor.backdrop"
    /// Drawn backdrops are as large as the largest screen (within reason), so resizing never redraws them.
    static let largest: CGSize = {
        let screens = NSScreen.screens.map(\.frame.size)
        let width = min(max(screens.map(\.width).max() ?? 0, 1600), 4096)
        let height = min(max(screens.map(\.height).max() ?? 0, 1000), 2560)
        return CGSize(width: width, height: height)
    }()

    private(set) var style: BackdropStyle
    /// The custom picture's file, if one was chosen.
    private(set) var picturePath: String?
    /// True once a blurred mirror texture is resident for non-spatial styles; never mutates during window drag.
    private(set) var hasMirror = false
    /// Incremented only when style, screen size, scale or wallpaper URL actually changes (never during drag).
    private(set) var revision = 0

    @ObservationIgnored fileprivate var size: CGSize = Backdrop.largest
    @ObservationIgnored fileprivate var isDark = false
    @ObservationIgnored private var backingScale: CGFloat = NSScreen.main?.backingScaleFactor ?? 2.0
    @ObservationIgnored private weak var window: NSWindow?
    @ObservationIgnored private var resolvedURL: URL? = nil
    @ObservationIgnored private var cachedSourceURL: URL? = nil
    @ObservationIgnored private var cachedSourceMaxPx: Int = 0
    @ObservationIgnored private var cachedSourceImage: CGImage? = nil
    @ObservationIgnored fileprivate var baseCGImage: CGImage? = nil
    @ObservationIgnored fileprivate var mirrorCGImage: CGImage? = nil
    @ObservationIgnored private var renderGeneration = 0
    @ObservationIgnored private let hosts = NSHashTable<BackdropLayerHostView>.weakObjects()

    init() {
        let defaults = UserDefaults.standard
        style = defaults.string(forKey: Preference.backdrop).flatMap(BackdropStyle.init(rawValue:)) ?? .spatial
        picturePath = defaults.string(forKey: Preference.backdropPicture)
        if style.followsScreen, let main = NSScreen.main {
            size = main.frame.size
            backingScale = main.backingScaleFactor
        }
    }

    func select(_ newStyle: BackdropStyle) {
        if newStyle == .custom && picturePath == nil { choosePicture(); return }
        style = newStyle
        UserDefaults.standard.set(newStyle.rawValue, forKey: Preference.backdrop)
        resolvedURL = nil
        if newStyle == .spatial {
            baseCGImage = nil
            mirrorCGImage = nil
            hasMirror = false
        } else if newStyle.followsScreen, let window {
            checkScreenAndWallpaper(window, forceBump: false)
        } else {
            size = Backdrop.largest
            backingScale = window?.screen?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        }
        revision += 1
    }

    /// Asks for a picture and shows it; cancelling keeps the current backdrop.
    func choosePicture() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.message = "Choose a picture to show behind Harbor's panes."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        picturePath = url.path
        UserDefaults.standard.set(url.path, forKey: Preference.backdropPicture)
        cachedSourceURL = nil
        cachedSourceImage = nil
        select(.custom)
    }

    /// VSync-locked fast path called at 60–120 Hz during window translation: updates normalized `contentsRect` UVs
    /// across mounted `CALayer`s directly in Core Animation with zero IPC and zero SwiftUI invalidation.
    fileprivate func syncWindowPosition(_ window: NSWindow, liveOrigin: CGPoint) {
        self.window = window
        guard style.followsScreen else { return }
        syncAllHosts(contentsChanged: false, liveWindowOrigin: liveOrigin)
    }

    /// Fast path called on `NSWindow.didResizeNotification`.
    fileprivate func windowDidResize(_ window: NSWindow) {
        self.window = window
        guard style != .spatial else { return }
        syncAllHosts(contentsChanged: false, liveWindowOrigin: window.frame.origin)
    }

    /// Slow path called ONLY on attach, screen change, space change, or window activation:
    /// checks if screen dimensions or desktop wallpaper URL changed.
    fileprivate func checkScreenAndWallpaper(_ window: NSWindow, forceBump: Bool = true) {
        self.window = window
        guard style.followsScreen, let screen = window.screen ?? NSScreen.main else {
            syncAllHosts(contentsChanged: false, liveWindowOrigin: window.frame.origin)
            return
        }
        var changed = false
        if screen.frame.size != size {
            size = screen.frame.size
            changed = true
        }
        if screen.backingScaleFactor != backingScale {
            backingScale = screen.backingScaleFactor
            changed = true
        }
        let url = style == .desktop
            ? NSWorkspace.shared.desktopImageURL(for: screen)
            : picturePath.map { URL(fileURLWithPath: $0) }
        if url != resolvedURL {
            resolvedURL = url
            changed = true
        }
        if changed && forceBump {
            revision += 1
        } else {
            syncAllHosts(contentsChanged: false, liveWindowOrigin: window.frame.origin)
        }
    }

    /// Builds `baseCGImage` and `mirrorCGImage` asynchronously off the main thread for photo backdrops,
    /// then swaps `CALayer.contents` atomically across all mounted panes.
    func renderTextures(dark: Bool, glass: GlassStyle) async {
        isDark = dark
        renderGeneration += 1
        let generation = renderGeneration

        guard style != .spatial else {
            baseCGImage = nil
            mirrorCGImage = nil
            if hasMirror { hasMirror = false }
            return
        }

        let currentStyle = style
        let targetSize = size
        let scale = backingScale
        let crystal = glass == .crystal

        if currentStyle.followsScreen {
            let screen = window?.screen ?? NSScreen.main
            let effectiveSize = screen?.frame.size ?? targetSize
            let effectiveScale = screen?.backingScaleFactor ?? scale
            if size != effectiveSize { size = effectiveSize }
            if backingScale != effectiveScale { backingScale = effectiveScale }
            let url = currentStyle == .desktop
                ? screen.flatMap { NSWorkspace.shared.desktopImageURL(for: $0) }
                : picturePath.map { URL(fileURLWithPath: $0) }
            resolvedURL = url

            let cappedScale = min(max(effectiveScale * 0.75, 1.0), 1.5)
            let maxPx = Int(min(max(effectiveSize.width, effectiveSize.height) * cappedScale, 2560))
            let cachedRaw: CGImage? = (url != nil && url == cachedSourceURL && cachedSourceMaxPx == maxPx) ? cachedSourceImage : nil

            let decoded: (raw: CGImage?, textures: (base: CGImage, mirror: CGImage)?) = await Task.detached(priority: .userInitiated) {
                let rawImage: CGImage?
                if let cachedRaw {
                    rawImage = cachedRaw
                } else if let url {
                    rawImage = BackdropGPU.decodeDownsampledImage(at: url, maxPixelDimension: maxPx)
                } else {
                    rawImage = nil
                }
                guard let rawImage else { return (nil, nil) }
                let pair = BackdropGPU.buildPhotoTextures(
                    source: rawImage,
                    pointSize: effectiveSize,
                    backingScale: effectiveScale,
                    dark: dark,
                    crystal: crystal
                )
                return (rawImage, pair)
            }.value

            guard generation == renderGeneration else { return }

            if let raw = decoded.raw, let pair = decoded.textures {
                cachedSourceURL = url
                cachedSourceMaxPx = maxPx
                cachedSourceImage = raw
                applyTextures(base: pair.base, mirror: pair.mirror)
                return
            }
            // Fallback to Aurora if the desktop picture is a video wallpaper or unreadable file.
        }

        // Vector drawn backdrops (Aurora, Harbor, or unreadable photo fallback): rasterize base once, GPU-blur mirror off-main.
        let vectorStyle: BackdropStyle = currentStyle == .harbor ? .harbor : .aurora
        let drawSize = currentStyle.followsScreen ? size : Backdrop.largest
        let renderer = ImageRenderer(content: VectorBackdropCanvas(style: vectorStyle, size: drawSize, dark: dark))
        renderer.scale = 1.0
        renderer.isOpaque = true
        guard let baseCG = renderer.cgImage else { return }

        let mirrorCG = await Task.detached(priority: .userInitiated) {
            BackdropGPU.blurMirror(from: baseCG, pointSize: drawSize, crystal: crystal)
        }.value

        guard generation == renderGeneration, let mirrorCG else { return }
        applyTextures(base: baseCG, mirror: mirrorCG)
    }

    private func applyTextures(base: CGImage, mirror: CGImage) {
        baseCGImage = base
        mirrorCGImage = mirror
        if !hasMirror { hasMirror = true }
        syncAllHosts(contentsChanged: true, liveWindowOrigin: window?.frame.origin)
    }

    fileprivate func register(_ host: BackdropLayerHostView) {
        hosts.add(host)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        host.updateContents(base: baseCGImage, mirror: mirrorCGImage, dark: isDark)
        host.syncLayerFrame(liveWindowOrigin: window?.frame.origin)
        CATransaction.commit()
    }

    fileprivate func unregister(_ host: BackdropLayerHostView) {
        hosts.remove(host)
    }

    private func syncAllHosts(contentsChanged: Bool, liveWindowOrigin: CGPoint?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for host in hosts.allObjects {
            if contentsChanged {
                host.updateContents(base: baseCGImage, mirror: mirrorCGImage, dark: isDark)
            }
            host.syncLayerFrame(liveWindowOrigin: liveWindowOrigin)
        }
        CATransaction.commit()
    }
}

/// The backdrop as the window shows it, behind everything.
struct BackdropView: View {
    @Environment(Backdrop.self) private var backdrop
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        Group {
            if backdrop.style == .spatial {
                Canvas { context, size in
                    SpatialOpticsPainter.draw(in: &context, size: size, dark: scheme == .dark)
                }
                .drawingGroup(opaque: true)
            } else {
                BackdropLayerRepresentable(backdrop: backdrop, isMirror: false, cornerRadius: 0)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The part of the blurred backdrop behind a pane, lined up with the backdrop around it via Core Animation.
struct BackdropMirror: View {
    var radius: CGFloat = 0
    @Environment(Backdrop.self) private var backdrop: Backdrop?
    var body: some View {
        if let backdrop, backdrop.hasMirror {
            BackdropLayerRepresentable(backdrop: backdrop, isMirror: true, cornerRadius: radius)
                .allowsHitTesting(false)
        }
    }
}

/// Lightweight Core Animation host view that displays either `baseCGImage` or `mirrorCGImage` and aligns it
/// to the screen (or window top-left) via `CALayer.contentsRect` without waking SwiftUI during drags or scrolls.
private struct BackdropLayerRepresentable: NSViewRepresentable {
    let backdrop: Backdrop
    let isMirror: Bool
    let cornerRadius: CGFloat

    func makeNSView(context: Context) -> BackdropLayerHostView {
        BackdropLayerHostView(backdrop: backdrop, isMirror: isMirror, cornerRadius: cornerRadius)
    }

    func updateNSView(_ view: BackdropLayerHostView, context: Context) {
        view.updateConfiguration(backdrop: backdrop, isMirror: isMirror, cornerRadius: cornerRadius)
    }
}

final class BackdropLayerHostView: NSView {
    private weak var backdrop: Backdrop?
    private var isMirror: Bool
    private var cornerRadius: CGFloat
    private let pictureLayer = CALayer()
    private var ancestorObservers: [NSObjectProtocol] = []

    private static let darkFallback = CGColor(srgbRed: 0x0E / 255.0, green: 0x10 / 255.0, blue: 0x30 / 255.0, alpha: 1.0)
    private static let lightFallback = CGColor(srgbRed: 0xE9 / 255.0, green: 0xEE / 255.0, blue: 0xFF / 255.0, alpha: 1.0)

    init(backdrop: Backdrop, isMirror: Bool, cornerRadius: CGFloat) {
        self.backdrop = backdrop
        self.isMirror = isMirror
        self.cornerRadius = cornerRadius
        super.init(frame: .zero)
        let root = CALayer()
        root.masksToBounds = true
        root.cornerCurve = .continuous
        root.cornerRadius = cornerRadius
        root.isOpaque = (cornerRadius == 0)
        root.backgroundColor = backdrop.isDark ? Self.darkFallback : Self.lightFallback
        // Disable every implicit Core Animation transition (including contentsRect) so dragging stays locked at 0 lag.
        let disabled: [String: CAAction] = [
            "position": NSNull(),
            "bounds": NSNull(),
            "frame": NSNull(),
            "contents": NSNull(),
            "contentsRect": NSNull(),
            "cornerRadius": NSNull(),
            "backgroundColor": NSNull(),
            "hidden": NSNull(),
            "sublayers": NSNull()
        ]
        root.actions = disabled
        pictureLayer.actions = disabled
        pictureLayer.contentsGravity = .resize
        pictureLayer.isOpaque = true
        root.addSublayer(pictureLayer)
        self.layer = root
        self.wantsLayer = true
    }

    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func updateConfiguration(backdrop: Backdrop, isMirror: Bool, cornerRadius: CGFloat) {
        let changed = (self.backdrop !== backdrop) || (self.isMirror != isMirror)
        self.backdrop = backdrop
        self.isMirror = isMirror
        if self.cornerRadius != cornerRadius {
            self.cornerRadius = cornerRadius
            if let root = self.layer {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                root.cornerRadius = cornerRadius
                root.isOpaque = (cornerRadius == 0)
                CATransaction.commit()
            }
        }
        if changed {
            backdrop.register(self)
        }
    }

    func updateContents(base: CGImage?, mirror: CGImage?, dark: Bool) {
        self.layer?.backgroundColor = dark ? Self.darkFallback : Self.lightFallback
        pictureLayer.contents = isMirror ? mirror : base
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        rebuildAncestorObservers()
        if window != nil, let backdrop {
            backdrop.register(self)
        } else {
            backdrop?.unregister(self)
        }
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        rebuildAncestorObservers()
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        syncLayerFrame(liveWindowOrigin: window?.frame.origin)
        CATransaction.commit()
    }

    deinit {
        ancestorObservers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    private func rebuildAncestorObservers() {
        ancestorObservers.forEach { NotificationCenter.default.removeObserver($0) }
        ancestorObservers = []
        guard window != nil else { return }

        // Observe the immediate SwiftUI hosting wrapper so sibling layout shifts (e.g. toggling WorkbenchBlade) stay aligned.
        if let directHost = superview, isMirror {
            directHost.postsFrameChangedNotifications = true
            ancestorObservers.append(
                NotificationCenter.default.addObserver(
                    forName: NSView.frameDidChangeNotification,
                    object: directHost,
                    queue: nil
                ) { [weak self] _ in
                    guard Thread.isMainThread else { return }
                    MainActor.assumeIsolated {
                        self?.syncImmediately()
                    }
                }
            )
        }

        var node = superview
        while let current = node {
            if let clip = current as? NSClipView {
                clip.postsBoundsChangedNotifications = true
                ancestorObservers.append(
                    NotificationCenter.default.addObserver(
                        forName: NSView.boundsDidChangeNotification,
                        object: clip,
                        queue: nil
                    ) { [weak self] _ in
                        guard Thread.isMainThread else { return }
                        MainActor.assumeIsolated {
                            self?.syncImmediately()
                        }
                    }
                )
            }
            node = current.superview
        }
    }

    private func syncImmediately() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        syncLayerFrame(liveWindowOrigin: window?.frame.origin)
        CATransaction.commit()
    }

    func syncLayerFrame(liveWindowOrigin: CGPoint?) {
        guard let backdrop, let window else { return }
        let viewSize = bounds.size
        guard viewSize.width > 0, viewSize.height > 0 else { return }

        let pWin = convert(NSPoint.zero, to: nil)
        let canvasRect: CGRect
        let viewRect: CGRect

        if backdrop.style.followsScreen, let screen = window.screen ?? NSScreen.main {
            let winOrigin = liveWindowOrigin ?? window.frame.origin
            canvasRect = screen.frame
            viewRect = CGRect(
                x: winOrigin.x + pWin.x,
                y: winOrigin.y + pWin.y,
                width: viewSize.width,
                height: viewSize.height
            )
        } else {
            let bSize = backdrop.size
            let winHeight = window.frame.height
            canvasRect = CGRect(x: 0, y: winHeight - bSize.height, width: bSize.width, height: bSize.height)
            viewRect = CGRect(origin: pWin, size: viewSize)
        }

        let visible = viewRect.intersection(canvasRect)
        guard !visible.isNull, visible.width > 0, visible.height > 0, canvasRect.width > 0, canvasRect.height > 0 else {
            if !pictureLayer.isHidden { pictureLayer.isHidden = true }
            return
        }
        if pictureLayer.isHidden { pictureLayer.isHidden = false }

        let localFrame = CGRect(
            x: visible.minX - viewRect.minX,
            y: visible.minY - viewRect.minY,
            width: visible.width,
            height: visible.height
        )
        let uvRect = CGRect(
            x: (visible.minX - canvasRect.minX) / canvasRect.width,
            y: (visible.minY - canvasRect.minY) / canvasRect.height,
            width: visible.width / canvasRect.width,
            height: visible.height / canvasRect.height
        )
        if pictureLayer.frame != localFrame {
            pictureLayer.frame = localFrame
        }
        if pictureLayer.contentsRect != uvRect {
            pictureLayer.contentsRect = uvRect
        }
    }
}

/// Vector canvas used only once when rasterizing `Aurora` or `Harbor` into static GPU textures.
private struct VectorBackdropCanvas: View {
    let style: BackdropStyle
    let size: CGSize
    let dark: Bool
    var body: some View {
        Canvas { context, size in
            if style == .harbor {
                HarborPainter.draw(in: &context, size: size, dark: dark)
            } else {
                AuroraPainter.draw(in: &context, size: size, dark: dark)
            }
        }
        .frame(width: size.width, height: size.height)
    }
}

/// Drives 60–120 Hz VSync-locked screen alignment during window drags via `NSWindow.displayLink` + hardware cursor
/// position, while keeping idle CPU strictly at 0% and separating screen/space wallpaper checks.
struct BackdropTracker: NSViewRepresentable {
    let backdrop: Backdrop
    func makeNSView(context: Context) -> TrackerView { TrackerView(backdrop: backdrop) }
    func updateNSView(_ view: TrackerView, context: Context) {}

    final class TrackerView: NSView {
        private let backdrop: Backdrop
        private var observers: [NSObjectProtocol] = []
        private var workspaceObservers: [NSObjectProtocol] = []
        private var mouseMonitor: Any?
        private var displayLink: CADisplayLink?
        private var registeredExtraModes: Set<RunLoop.Mode> = []

        private var mouseIsDown = false
        private var hadExplicitMouseDown = false
        private var activeWindowTranslation = false
        private var activeWindowResize = false
        private var mouseDownWindowSize: CGSize = .zero
        private var grabOffset: CGPoint = .zero
        private var lastMouse: CGPoint = .zero
        private var lastSyncedOrigin: CGPoint = .zero
        private var stationaryTicks = 0
        private var idleTicks = 0

        private static let standardCommonModes: Set<RunLoop.Mode> = [.common, .default, .eventTracking, .modalPanel]

        init(backdrop: Backdrop) { self.backdrop = backdrop; super.init(frame: .zero) }
        required init?(coder: NSCoder) { nil }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            tearDownTracking()
            guard let window else { return }

            let link = window.displayLink(target: self, selector: #selector(onDisplayLink(_:)))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            link.isPaused = true
            link.add(to: .main, forMode: .common)
            displayLink = link
            lastSyncedOrigin = window.frame.origin

            mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] event in
                self?.handleMouseEvent(event)
                return event
            }

            let nc = NotificationCenter.default
            observers.append(nc.addObserver(forName: NSWindow.didMoveNotification, object: window, queue: nil) { [weak self] _ in
                guard Thread.isMainThread else { return }
                MainActor.assumeIsolated { self?.handleWindowDidMove() }
            })
            observers.append(nc.addObserver(forName: NSWindow.didResizeNotification, object: window, queue: nil) { [weak self] _ in
                guard Thread.isMainThread else { return }
                MainActor.assumeIsolated { self?.handleWindowDidResize() }
            })
            for name in [NSWindow.didChangeScreenNotification, NSWindow.didBecomeKeyNotification] {
                observers.append(nc.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        if let self, let win = self.window { self.backdrop.checkScreenAndWallpaper(win) }
                    }
                })
            }
            let wnc = NSWorkspace.shared.notificationCenter
            workspaceObservers.append(wnc.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    if let self, let win = self.window { self.backdrop.checkScreenAndWallpaper(win) }
                }
            })
            backdrop.checkScreenAndWallpaper(window)
        }

        deinit {
            tearDownTracking()
        }

        private func tearDownTracking() {
            displayLink?.invalidate()
            displayLink = nil
            registeredExtraModes.removeAll()
            if let mouseMonitor {
                NSEvent.removeMonitor(mouseMonitor)
                self.mouseMonitor = nil
            }
            observers.forEach { NotificationCenter.default.removeObserver($0) }
            observers = []
            workspaceObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
            workspaceObservers = []
        }

        private func ensureCurrentRunLoopModeRegistered() {
            guard let link = displayLink,
                  let mode = RunLoop.main.currentMode,
                  !Self.standardCommonModes.contains(mode),
                  !registeredExtraModes.contains(mode) else { return }
            registeredExtraModes.insert(mode)
            link.add(to: .main, forMode: mode)
        }

        private func handleMouseEvent(_ event: NSEvent) {
            guard let win = self.window else { return }
            switch event.type {
            case .leftMouseDown:
                guard event.window === win else { return }
                let mouse = NSEvent.mouseLocation
                mouseIsDown = true
                hadExplicitMouseDown = true
                activeWindowTranslation = false
                activeWindowResize = false
                stationaryTicks = 0
                idleTicks = 0
                lastMouse = mouse
                mouseDownWindowSize = win.frame.size
                grabOffset = CGPoint(x: win.frame.minX - mouse.x, y: win.frame.minY - mouse.y)
                lastSyncedOrigin = win.frame.origin
                if backdrop.style.followsScreen, displayLink?.isPaused == true {
                    displayLink?.isPaused = false
                }
            case .leftMouseUp:
                finishMouseSession(for: win)
            default:
                break
            }
        }

        private func handleWindowDidResize() {
            guard let win = self.window else { return }
            ensureCurrentRunLoopModeRegistered()
            activeWindowResize = true
            activeWindowTranslation = false
            idleTicks = 0
            lastSyncedOrigin = win.frame.origin
            backdrop.windowDidResize(win)
        }

        private func handleWindowDidMove() {
            guard let win = self.window else { return }
            ensureCurrentRunLoopModeRegistered()
            guard backdrop.style.followsScreen else { return }

            idleTicks = 0
            let leftPressed = (NSEvent.pressedMouseButtons & 1) != 0
            if leftPressed && !activeWindowResize {
                if !mouseIsDown {
                    mouseIsDown = true
                    hadExplicitMouseDown = false
                    mouseDownWindowSize = win.frame.size
                }
                if win.frame.size == mouseDownWindowSize {
                    let mouse = NSEvent.mouseLocation
                    let observedOffset = CGPoint(x: win.frame.minX - mouse.x, y: win.frame.minY - mouse.y)
                    if !activeWindowTranslation {
                        activeWindowTranslation = true
                        if hadExplicitMouseDown {
                            // Absorb small gesture-start hysteresis (0–4 pt) without introducing fast-flick IPC lag.
                            grabOffset.x += min(max(observedOffset.x - grabOffset.x, -4), 4)
                            grabOffset.y += min(max(observedOffset.y - grabOffset.y, -4), 4)
                        } else {
                            grabOffset = observedOffset
                        }
                    }
                    if displayLink?.isPaused == true {
                        displayLink?.isPaused = false
                    }
                    let live = computeLiveOrigin(for: win, mouse: mouse)
                    lastSyncedOrigin = live
                    backdrop.syncWindowPosition(win, liveOrigin: live)
                    return
                }
            }

            activeWindowTranslation = false
            let actual = win.frame.origin
            lastSyncedOrigin = actual
            backdrop.syncWindowPosition(win, liveOrigin: actual)
        }

        private func finishMouseSession(for win: NSWindow) {
            let wasDragging = activeWindowTranslation || activeWindowResize
            mouseIsDown = false
            hadExplicitMouseDown = false
            activeWindowTranslation = false
            activeWindowResize = false
            stationaryTicks = 0
            if wasDragging && backdrop.style.followsScreen {
                let exact = win.frame.origin
                lastSyncedOrigin = exact
                backdrop.syncWindowPosition(win, liveOrigin: exact)
            }
        }

        private func computeLiveOrigin(for win: NSWindow, mouse: CGPoint) -> CGPoint {
            var origin = CGPoint(x: mouse.x + grabOffset.x, y: mouse.y + grabOffset.y)
            if let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? win.screen ?? NSScreen.main {
                let maxOriginY = screen.visibleFrame.maxY - win.frame.height
                if origin.y > maxOriginY {
                    origin.y = maxOriginY
                }
            }
            return origin
        }

        @objc private func onDisplayLink(_ link: CADisplayLink) {
            guard let win = self.window, backdrop.style.followsScreen else {
                link.isPaused = true
                return
            }

            let leftPressed = (NSEvent.pressedMouseButtons & 1) != 0
            if !leftPressed {
                if mouseIsDown || activeWindowTranslation || activeWindowResize {
                    finishMouseSession(for: win)
                }
                let actual = win.frame.origin
                if actual != lastSyncedOrigin {
                    lastSyncedOrigin = actual
                    idleTicks = 0
                    backdrop.syncWindowPosition(win, liveOrigin: actual)
                } else {
                    idleTicks += 1
                    if idleTicks > 15 {
                        link.isPaused = true
                    }
                }
                return
            }

            if activeWindowTranslation {
                let mouse = NSEvent.mouseLocation
                let moved = hypot(mouse.x - lastMouse.x, mouse.y - lastMouse.y)
                lastMouse = mouse
                if moved < 0.25 {
                    stationaryTicks += 1
                    if stationaryTicks >= 3 {
                        let actual = win.frame.origin
                        let predicted = computeLiveOrigin(for: win, mouse: mouse)
                        if hypot(actual.x - predicted.x, actual.y - predicted.y) > 1.5 {
                            grabOffset = CGPoint(x: actual.x - mouse.x, y: actual.y - mouse.y)
                        }
                    }
                } else {
                    stationaryTicks = 0
                }

                let live = computeLiveOrigin(for: win, mouse: mouse)
                if live != lastSyncedOrigin {
                    lastSyncedOrigin = live
                    backdrop.syncWindowPosition(win, liveOrigin: live)
                }
            } else if activeWindowResize {
                backdrop.windowDidResize(win)
            } else {
                // Mouse is pressed inside an ordinary control without moving the window; pause until didMove fires.
                idleTicks += 1
                if idleTicks > 30 {
                    link.isPaused = true
                }
            }
        }
    }
}

/// Soft blocks of color in the Aurora Ice palette: circles and pills with crisp edges, so the glass has shapes to bend.
private enum AuroraPainter {
    /// x, y, width, height, corner radius (half the height for a pill), rotation in degrees, color index.
    private typealias Block = (CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, Double, Int)
    /// One 1600 × 1000 tile, repeated for larger windows.
    private static let tile = CGSize(width: 1600, height: 1000)
    private static let blocks: [Block] = [
        (40, 10, 300, 300, 150, 0, 0),
        (330, -90, 560, 210, 105, 12, 1),
        (800, 30, 380, 380, 190, 0, 3),
        (1160, -40, 480, 200, 100, -10, 2),
        (-60, 360, 640, 190, 95, -12, 2),
        (620, 380, 270, 270, 135, 0, 4),
        (960, 400, 470, 300, 70, 8, 1),
        (1380, 330, 330, 330, 165, 0, 0),
        (120, 640, 400, 400, 200, 0, 3),
        (560, 760, 700, 200, 100, -6, 0),
        (1200, 700, 460, 460, 230, 0, 2),
        (900, 620, 200, 200, 100, 0, 5)]
    private static let light: [UInt32] = [0xB9A8FF, 0x8CF0D0, 0xFFC7DD, 0xA8D8FF, 0x6B5BFF, 0xDCE6FF]
    private static let dark: [UInt32] = [0x3D2F9E, 0x16806A, 0x8B3A68, 0x24589C, 0x6656F0, 0x232A5E]

    static func draw(in context: inout GraphicsContext, size: CGSize, dark: Bool) {
        let background: Color = Color(hex: dark ? 0x0E1030 : 0xE9EEFF)
        context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(background))
        let colors: [Color] = (dark ? Self.dark : Self.light).map { Color(hex: $0) }
        let columns: Int = Int(size.width / tile.width) + 1
        let rows: Int = Int(size.height / tile.height) + 1
        for row in 0..<rows {
            for column in 0..<columns {
                let origin = CGPoint(x: CGFloat(column) * tile.width, y: CGFloat(row) * tile.height)
                for block in blocks { drawBlock(block, at: origin, in: &context, colors: colors, dark: dark) }
            }
        }
        context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(background.opacity(dark ? 0.18 : 0.12)))
    }
    private static func drawBlock(_ block: Block, at origin: CGPoint, in context: inout GraphicsContext, colors: [Color], dark: Bool) {
        let (x, y, width, height, radius, degrees, index) = block
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        var layer = context
        layer.translateBy(x: origin.x + x + width / 2, y: origin.y + y + height / 2)
        layer.rotate(by: .degrees(degrees))
        layer.translateBy(x: -width / 2, y: -height / 2)
        let color: Color = colors[index % colors.count]
        let gradient = Gradient(colors: [color.mix(with: .white, by: dark ? 0.12 : 0.35), color])
        layer.fill(Path(roundedRect: rect, cornerRadius: radius),
                   with: .linearGradient(gradient, startPoint: .zero, endPoint: CGPoint(x: width, y: height)))
    }
}

/// The design mockup's harbor: rows of corrugated containers under a soft glow.
private enum HarborPainter {
    private static let light: [UInt32] = [0xB9A8FF, 0x8CF0D0, 0xFFC7DD, 0xA8D8FF, 0x6B5BFF, 0xDCE6FF]
    private static let dark: [UInt32] = [0x3D2F9E, 0x16806A, 0x8B3A68, 0x24589C, 0x6656F0, 0x232A5E]

    static func draw(in context: inout GraphicsContext, size: CGSize, dark: Bool) {
        let bounds = CGRect(origin: .zero, size: size)
        let background: Color = Color(hex: dark ? 0x0E1030 : 0xE9EEFF)
        context.fill(Path(bounds), with: .color(background))
        let glow: Color = Color(hex: dark ? 0x4B3BB8 : 0xD5CCFF)
        let center = CGPoint(x: 764, y: 90)
        let circle = CGRect(x: center.x - 280, y: center.y - 280, width: 560, height: 560)
        context.fill(Path(ellipseIn: circle), with: .radialGradient(Gradient(colors: [glow, glow.opacity(0)]), center: center, startRadius: 0, endRadius: 277))
        drawBlocks(in: &context, size: size, dark: dark)
        context.fill(Path(bounds), with: .color(background.opacity(dark ? 0.18 : 0.12)))
    }
    private static func drawBlocks(in context: inout GraphicsContext, size: CGSize, dark: Bool) {
        let colors: [Color] = (dark ? Self.dark : Self.light).map { Color(hex: $0) }
        let rib: Color = Color.black.opacity(dark ? 0.24 : 0.13)
        let height: CGFloat = 54
        let rows: Int = Int((size.height + 30) / 62) + 1
        for r in 0..<rows {
            let y: CGFloat = CGFloat(r) * 62 - 22
            let start: Int = (r * 53) % 120
            var x: CGFloat = -CGFloat(start) - 36
            var i: Int = 0
            while x < size.width {
                let step: Int = (r * 31 + i * 47) % 4
                let width: CGFloat = CGFloat(120 + step * 30)
                if (r * 7 + i * 3) % 9 != 0 {
                    let block = CGRect(x: x, y: y, width: width, height: height)
                    let shape = Path(roundedRect: block, cornerRadius: 4)
                    context.fill(shape, with: .color(colors[(r * 3 + i * 5) % colors.count]))
                    var ribs = Path()
                    var groove: CGFloat = block.minX + 10
                    while groove < block.maxX {
                        ribs.addRect(CGRect(x: groove, y: block.minY, width: min(3, block.maxX - groove), height: height))
                        groove += 13
                    }
                    var inside = context
                    inside.clip(to: shape)
                    inside.fill(ribs, with: .color(rib))
                }
                x += width + 8
                i += 1
            }
        }
    }
}

/// Restrained architectural studio backdrop: deep obsidian/alabaster atmosphere, soft ambient optical light
/// and a quiet micro-dot coordinate field that never competes with topology wires.
private enum SpatialOpticsPainter {
    static func draw(in context: inout GraphicsContext, size: CGSize, dark: Bool) {
        let bounds = CGRect(origin: .zero, size: size)
        let bgStops: [Gradient.Stop] = dark
            ? [.init(color: Color(hex: 0x090D18), location: 0),
               .init(color: Color(hex: 0x070A13), location: 0.60),
               .init(color: Color(hex: 0x0C1121), location: 1)]
            : [.init(color: Color(hex: 0xEEF2FB), location: 0),
               .init(color: Color(hex: 0xE5ECF9), location: 0.60),
               .init(color: Color(hex: 0xDCE5F6), location: 1)]
        context.fill(Path(bounds), with: .linearGradient(Gradient(stops: bgStops),
                                                         startPoint: CGPoint(x: size.width / 2, y: 0),
                                                         endPoint: CGPoint(x: size.width / 2, y: size.height)))
        drawAmbientGlows(in: &context, size: size, dark: dark)
        drawDotField(in: &context, size: size, dark: dark)
    }

    private static func drawAmbientGlows(in context: inout GraphicsContext, size: CGSize, dark: Bool) {
        let span: CGFloat = max(size.width, size.height)
        let glows: [(CGPoint, CGFloat, Color)]
        if dark {
            glows = [
                (CGPoint(x: size.width * 0.25, y: size.height * 0.30), span * 0.45, Color(hex: 0x5868FF).opacity(0.16)),
                (CGPoint(x: size.width * 0.68, y: size.height * 0.56), span * 0.42, Color(hex: 0x2DC3DC).opacity(0.11)),
                (CGPoint(x: size.width * 0.50, y: size.height * 0.92), span * 0.44, Color(hex: 0x7C4DFF).opacity(0.10))
            ]
        } else {
            glows = [
                (CGPoint(x: size.width * 0.22, y: size.height * 0.28), span * 0.45, Color(hex: 0xA498FF).opacity(0.30)),
                (CGPoint(x: size.width * 0.72, y: size.height * 0.54), span * 0.42, Color(hex: 0x7DE2DA).opacity(0.24))
            ]
        }
        for (center, radius, color) in glows {
            let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
            context.fill(Path(ellipseIn: rect),
                         with: .radialGradient(Gradient(colors: [color, color.opacity(0)]),
                                               center: center, startRadius: 0, endRadius: radius))
        }
    }

    private static func drawDotField(in context: inout GraphicsContext, size: CGSize, dark: Bool) {
        let step: CGFloat = 24
        let dotColor = dark ? Color.white.opacity(0.055) : Color(hex: 0x1E2C56).opacity(0.065)
        var dots = Path()
        var y: CGFloat = 16
        while y < size.height {
            var x: CGFloat = 16
            while x < size.width {
                dots.addEllipse(in: CGRect(x: x - 0.75, y: y - 0.75, width: 1.5, height: 1.5))
                x += step
            }
            y += step
        }
        context.fill(dots, with: .color(dotColor))
    }
}
