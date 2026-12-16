import AppKit
import Combine
import SwiftUI

/// Owns the menu bar icon and the drop-down panel.
///
/// The panel is our own borderless window rather than SwiftUI's `MenuBarExtra`, because
/// that one cannot be shaped or positioned. Here the rules are explicit:
///   - the window is transparent and its content is masked to a rounded rectangle;
///   - its top edge always sits `gap` points under the menu bar, and when the content
///     changes height the window grows or shrinks downward from that edge.
@MainActor
final class StatusItemController: NSObject {
    static let width: CGFloat = 440
    static let cornerRadius: CGFloat = 16
    static let gap: CGFloat = 0
    static let resizeDuration: TimeInterval = 0.25
    static let screenshotScale: CGFloat = 2

    private let store: PRStore
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let panel = Panel()
    private var hosting: NSHostingView<AnyView>?
    private var contentHeight: CGFloat = 0
    private var storeObserver: AnyCancellable?
    private var clickMonitor: Any?

    init(store: PRStore) {
        self.store = store
        super.init()
        configureStatusItem()
        configurePanel()

        storeObserver = store.objectWillChange.sink { [weak self] _ in
            // objectWillChange fires before the value lands; read it on the next turn.
            DispatchQueue.main.async { self?.updateStatusItem() }
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(hide), name: NSApplication.didResignActiveNotification, object: nil)
    }

    // MARK: - Menu bar icon

    private func configureStatusItem() {
        guard let button = statusItem.button else { return }
        let icon = NSImage(systemSymbolName: "arrow.triangle.pull", accessibilityDescription: "Pull requests")
        icon?.isTemplate = true
        button.image = icon
        button.imagePosition = .imageLeading
        button.target = self
        button.action = #selector(toggle)
        updateStatusItem()
    }

    private func updateStatusItem() {
        let count = store.reviewCount
        statusItem.button?.title = count > 0 ? " \(count)" : ""
    }

    // MARK: - Panel

    private func configurePanel() {
        let background = NSVisualEffectView()
        background.material = .popover
        background.blendingMode = .behindWindow
        background.state = .active
        // A mask image (rather than a layer corner radius) is what reliably clips the
        // behind-window blur; the window shadow then follows the rounded shape too.
        background.maskImage = Self.roundedMask(radius: Self.cornerRadius)

        let root = PanelView()
            .environmentObject(store)
            .onPreferenceChange(PanelHeightKey.self) { [weak self] height in
                Task { @MainActor in self?.contentHeightChanged(height) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

        let hosting = NSHostingView(rootView: AnyView(root))
        hosting.frame = background.bounds
        hosting.autoresizingMask = [.width, .height]
        hosting.wantsLayer = true
        hosting.layer?.cornerRadius = Self.cornerRadius
        hosting.layer?.cornerCurve = .continuous
        hosting.layer?.masksToBounds = true
        background.addSubview(hosting)
        self.hosting = hosting

        panel.contentView = background
        panel.onCancel = { [weak self] in self?.hide() }
    }

    private func contentHeightChanged(_ height: CGFloat) {
        let height = ceil(height)
        guard height > 0, abs(height - contentHeight) > 0.5 else { return }
        contentHeight = height
        if panel.isVisible { layoutPanel(animated: true) }
    }

    /// Top edge fixed under the menu bar, horizontally centered on the icon, kept on screen.
    private func layoutPanel(animated: Bool = false) {
        guard let buttonWindow = statusItem.button?.window,
              let screen = buttonWindow.screen ?? NSScreen.main else { return }
        let icon = buttonWindow.frame
        let visible = screen.visibleFrame

        let top = min(icon.minY, visible.maxY) - Self.gap
        let height = min(max(contentHeight, 120), top - visible.minY - 12)
        let x = min(max(icon.midX - Self.width / 2, visible.minX + 8), visible.maxX - Self.width - 8)

        let frame = NSRect(x: x, y: top - height, width: Self.width, height: height)
        guard animated else {
            panel.setFrame(frame, display: true)
            panel.invalidateShadow()
            return
        }
        // Origin and height interpolate together, so the top edge stays put throughout.
        // A new target mid-flight simply retargets the running animation.
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = Self.resizeDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            panel.animator().setFrame(frame, display: true)
        }, completionHandler: { [weak panel] in
            panel?.invalidateShadow()
        })
    }

    @objc private func toggle() {
        panel.isVisible ? hide() : show()
    }

    private func show() {
        if contentHeight == 0, let hosting {
            contentHeight = ceil(hosting.fittingSize.height)
        }
        layoutPanel()
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        store.refreshIfStale()

        // Clicks in other apps deactivate us (handled above); this catches the ones that
        // don't, such as clicking another menu bar icon.
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in self?.hide() }
        }
    }

    @objc private func hide() {
        guard panel.isVisible else { return }
        panel.orderOut(nil)
        if let clickMonitor {
            NSEvent.removeMonitor(clickMonitor)
            self.clickMonitor = nil
        }
    }

    // MARK: - Screenshots (demo mode)

    /// Renders each tab and Settings to `<folder>/<name>.png`, then quits. The panel is
    /// drawn off-screen onto a plain backdrop with a shadow, since the real blurred
    /// background only exists when composited over the desktop.
    func writeScreenshots(to folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        panel.appearance = NSAppearance(named: .aqua)
        panel.ignoresMouseEvents = true  // or a row under the pointer is captured in its hover state
        panel.forcedBackingScale = Self.screenshotScale
        NotificationCenter.default.post(name: NSWindow.didChangeBackingPropertiesNotification, object: panel)
        hosting?.viewDidChangeBackingProperties()
        panel.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        panel.orderFrontRegardless()

        let shots: [(name: String, prepare: () -> Void)] = [
            // The PR tabs are shown as they look by default, with the opt-in Actions tab off.
            ("needs-review", { [store] in
                store.showActions = false
                store.selectedTab = .review
            }),
            ("my-prs", { [store] in store.selectedTab = .created }),
            ("landed", { [store] in store.selectedTab = .landed }),
            ("actions", { [store] in
                store.showActions = true
                store.selectedTab = .actions
            }),
            // Settings is captured with the Actions tab on, so every option is visible.
            ("settings", { [store] in store.showingSettings = true }),
        ]
        func capture(_ index: Int) {
            guard index < shots.count, let hosting else { return NSApp.terminate(nil) }
            shots[index].prepare()
            // Give SwiftUI a moment to lay the new content out before measuring it.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [self] in
                let size = NSSize(width: Self.width, height: ceil(hosting.fittingSize.height))
                panel.setFrame(NSRect(origin: panel.frame.origin, size: size), display: true)
                hosting.layoutSubtreeIfNeeded()
                // Fixed scale, whatever display the off-screen window happens to be associated with.
                if let content = NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: Int(size.width * Self.screenshotScale),
                    pixelsHigh: Int(size.height * Self.screenshotScale),
                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) {
                    content.size = size
                    hosting.cacheDisplay(in: hosting.bounds, to: content)
                    let png = Self.frameForScreenshot(content, size: size)
                    try? png?.write(to: folder.appendingPathComponent("\(shots[index].name).png"))
                }
                capture(index + 1)
            }
        }
        capture(0)
    }

    private static func frameForScreenshot(_ content: NSBitmapImageRep, size: NSSize) -> Data? {
        let margin: CGFloat = 36
        let scale = CGFloat(content.pixelsWide) / size.width
        let canvas = NSSize(width: size.width + margin * 2, height: size.height + margin * 2)
        guard let output = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(canvas.width * scale), pixelsHigh: Int(canvas.height * scale),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
            let graphics = NSGraphicsContext(bitmapImageRep: output) else { return nil }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        graphics.cgContext.scaleBy(x: scale, y: scale)  // draw in points onto the pixel canvas
        let body = NSRect(x: margin, y: margin, width: size.width, height: size.height)
        let shape = NSBezierPath(roundedRect: body, xRadius: cornerRadius, yRadius: cornerRadius)

        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.28)
        shadow.shadowBlurRadius = 22
        shadow.shadowOffset = NSSize(width: 0, height: -8)
        NSGraphicsContext.saveGraphicsState()
        shadow.set()
        NSColor(white: 0.94, alpha: 1).setFill()
        shape.fill()
        NSGraphicsContext.restoreGraphicsState()

        shape.addClip()
        content.draw(in: body)
        NSGraphicsContext.restoreGraphicsState()
        return output.representation(using: .png, properties: [:])
    }

    private static func roundedMask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}

/// Borderless windows refuse keyboard focus by default; this one needs it for the
/// host and token fields and for the ⌘R / ⌘, shortcuts.
final class Panel: NSPanel {
    var onCancel: (() -> Void)?

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .statusBar
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        isReleasedWhenClosed = false
        isMovable = false
        hidesOnDeactivate = false
        animationBehavior = .none
    }

    /// Screenshots set this so content is rasterised at a fixed scale regardless of the
    /// display. Without it, a 1x monitor yields 1x text stretched to fit, which looks soft.
    var forcedBackingScale: CGFloat?
    override var backingScaleFactor: CGFloat { forcedBackingScale ?? super.backingScaleFactor }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Escape closes the panel.
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}

/// Total height the panel wants: every view marked with `reportPanelHeight()` adds its own.
struct PanelHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value += nextValue()
    }
}

extension View {
    func reportPanelHeight() -> some View {
        background(GeometryReader { proxy in
            Color.clear.preference(key: PanelHeightKey.self, value: proxy.size.height)
        })
    }
}
