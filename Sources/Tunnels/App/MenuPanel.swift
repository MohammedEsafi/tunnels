import AppKit
import SwiftUI

/// A Control Center style panel: borderless, the system's menu background,
/// rounded corners, shadow, closes on click outside or Escape. It can become
/// key without activating the app, so the text field works.
@MainActor
final class MenuPanel: NSPanel, NSWindowDelegate {
    static let width: CGFloat = 300
    static let cornerRadius: CGFloat = 13
    static let gapBelowMenuBar: CGFloat = 5
    /// How far the shadow's own window reaches past the panel on every side.
    static let shadowMargin: CGFloat = 32

    private let hostingView: NSHostingView<AnyView>
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var anchorTopLeft: NSPoint = .zero
    /// Room between the anchor and the bottom of the screen's visible area.
    private var heightBudget: CGFloat = .infinity
    private let onClose: () -> Void
    /// The shadow on macOS 26, where the system's does not fit the glass.
    private var shadowWindow: NSWindow?

    init<Content: View>(rootView: Content, onClose: @escaping () -> Void) {
        self.onClose = onClose
        let sized =
            rootView
            .frame(width: MenuPanel.width)
            .background(SizeReporter())
        hostingView = NSHostingView(rootView: AnyView(sized))

        super.init(
            contentRect: NSRect(x: 0, y: 0, width: MenuPanel.width, height: 200),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = .popUpMenu
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .transient, .fullScreenAuxiliary]
        isReleasedWhenClosed = false
        delegate = self

        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = MenuPanel.cornerRadius
            glass.contentView = hostingView
            contentView = glass
            // The system shadow does not follow the glass: it outlines the
            // window with tighter corners, a second edge beside the glass's
            // own rim. Draw the shadow ourselves instead.
            hasShadow = false
            shadowWindow = MenuPanel.makeShadowWindow()
        } else {
            contentView = MenuPanel.vibrantBackground(holding: hostingView)
        }

        NotificationCenter.default.addObserver(forName: SizeReporter.changed, object: nil, queue: .main) { [weak self] note in
            guard let self, let size = note.object as? NSValue else { return }
            Task { @MainActor in self.resize(to: size.sizeValue) }
        }
    }

    /// Before macOS 26: the popover material, clipped to the rounded shape.
    private static func vibrantBackground(holding content: NSView) -> NSView {
        let effect = NSVisualEffectView()
        effect.material = .popover
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = cornerRadius
        effect.layer?.cornerCurve = .continuous
        effect.layer?.masksToBounds = true

        content.translatesAutoresizingMaskIntoConstraints = false
        effect.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            content.topAnchor.constraint(equalTo: effect.topAnchor),
            content.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
        ])
        return effect
    }

    /// A clear window under the panel that only draws the shadow. Clicks go
    /// through it, so one beside the menu still reaches what is there.
    private static func makeShadowWindow() -> NSWindow {
        let window = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.collectionBehavior = [.canJoinAllSpaces, .transient, .fullScreenAuxiliary]
        window.contentView = PanelShadowView(inset: shadowMargin, cornerRadius: cornerRadius)
        return window
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    // MARK: Showing

    func show(below buttonRect: NSRect) {
        let size = hostingView.fittingSize
        let screen = NSScreen.screens.first { $0.frame.contains(NSPoint(x: buttonRect.midX, y: buttonRect.midY)) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        var x = buttonRect.midX - size.width / 2
        x = min(max(x, visible.minX + 8), visible.maxX - size.width - 8)
        let top = buttonRect.minY - MenuPanel.gapBelowMenuBar
        heightBudget = top - visible.minY - 8
        show(topLeft: NSPoint(x: x, y: top))
    }

    func show(topLeft: NSPoint) {
        anchorTopLeft = topLeft
        let height = min(hostingView.fittingSize.height, heightBudget)
        setFrame(NSRect(x: topLeft.x, y: topLeft.y - height, width: MenuPanel.width, height: height), display: false)
        alphaValue = 0
        makeKeyAndOrderFront(nil)
        if let shadowWindow {
            placeShadow()
            shadowWindow.alphaValue = 0
            // A child window stays just below the panel and leaves with it.
            addChildWindow(shadowWindow, ordered: .below)
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            animator().alphaValue = 1
            shadowWindow?.animator().alphaValue = 1
        }
        installMonitors()
    }

    override func close() {
        let wasVisible = isVisible
        removeMonitors()
        if let shadowWindow {
            removeChildWindow(shadowWindow)
            shadowWindow.orderOut(nil)
        }
        super.close()
        if wasVisible { onClose() }
    }

    private func resize(to size: CGSize) {
        guard isVisible, size.height > 0 else { return }
        let height = min(size.height, heightBudget)
        let frame = NSRect(x: anchorTopLeft.x, y: anchorTopLeft.y - height, width: MenuPanel.width, height: height)
        if frame != self.frame { setFrame(frame, display: true) }
    }

    /// The panel also resizes on its own, following its content's layout,
    /// so the shadow follows the window rather than `resize(to:)`.
    func windowDidResize(_ notification: Notification) {
        placeShadow()
    }

    private func placeShadow() {
        shadowWindow?.setFrame(frame.insetBy(dx: -MenuPanel.shadowMargin, dy: -MenuPanel.shadowMargin), display: true)
    }

    // MARK: Dismissal

    private func installMonitors() {
        removeMonitors()
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in self.close() }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self, event.keyCode == 53 else { return event }  // Escape
            // An inline editor owns Escape while it is active: it cancels the edit.
            if let editor = self.firstResponder as? NSTextView, editor.isFieldEditor,
                (editor.delegate as? NSTextField)?.delegate is InlineTextField.Coordinator
            {
                return event
            }
            Task { @MainActor in self.close() }
            return nil
        }
    }

    private func removeMonitors() {
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        globalMonitor = nil
        localMonitor = nil
    }

    func windowDidResignKey(_ notification: Notification) {
        // Switching to another app, or a system alert: behave like a menu.
        if isVisible { close() }
    }
}

/// The menu's drop shadow, drawn around a rounded rectangle inset from the
/// view's edges and cut out underneath it, so nothing darkens the glass.
/// It fills its own window, which sits under the panel.
final class PanelShadowView: NSView {
    private let inset: CGFloat
    private let cornerRadius: CGFloat
    private let shadowLayer = CALayer()
    private let cutout = CAShapeLayer()

    init(inset: CGFloat, cornerRadius: CGFloat) {
        self.inset = inset
        self.cornerRadius = cornerRadius
        super.init(frame: .zero)
        wantsLayer = true
        shadowLayer.shadowColor = NSColor.black.cgColor
        shadowLayer.shadowOpacity = 0.3
        shadowLayer.shadowRadius = 12
        shadowLayer.shadowOffset = CGSize(width: 0, height: -5)
        layer?.addSublayer(shadowLayer)
        // The mask is on the parent, so it clips the sublayer's shadow too.
        cutout.fillRule = .evenOdd
        layer?.mask = cutout
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func layout() {
        super.layout()
        let shape = CGPath(
            roundedRect: bounds.insetBy(dx: inset, dy: inset), cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
        shadowLayer.frame = bounds
        shadowLayer.shadowPath = shape
        let ring = CGMutablePath()
        ring.addRect(bounds)
        ring.addPath(shape)
        cutout.frame = bounds
        cutout.path = ring
    }
}

/// Reports the SwiftUI content size so the panel can follow it.
struct SizeReporter: View {
    static let changed = Notification.Name("tunnels.panel.size")

    var body: some View {
        GeometryReader { proxy in
            Color.clear
                .onAppear { post(proxy.size) }
                .onChange(of: proxy.size) { _, next in post(next) }
        }
    }

    private func post(_ size: CGSize) {
        NotificationCenter.default.post(name: SizeReporter.changed, object: NSValue(size: size))
    }
}
