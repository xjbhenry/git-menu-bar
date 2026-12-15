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
    static let gap: CGFloat = 6
    static let resizeDuration: TimeInterval = 0.25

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
