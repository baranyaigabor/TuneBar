import AppKit
import SwiftUI

/// Shows the menu bar popover in a window of its own when Control Center asks for it.
///
/// `MenuBarExtra` has no way to open its window from code, and its icon may be hidden behind the notch.
@available(macOS 26, *)
@MainActor
final class MenuPanelController {
    private let state: AppState
    private var panel: MenuPanel?
    private var clickMonitor: Any?
    /// The app whose menus are in the menu bar. TuneBar has none, so this is the app under the menu.
    private var menuBarOwner: NSRunningApplication?
    private var observers: [(center: NotificationCenter, token: any NSObjectProtocol)] = []

    init(state: AppState) {
        self.state = state
    }

    /// Opens the menu near where Control Center was: at the top right of the screen with the pointer.
    /// From the Sound `module` of Control Center it opens where the system's own Sound panel would.
    func show(from module: NSRect? = nil) {
        // One click in Control Center can ask twice: it opens the app and sends the command.
        guard panel == nil else { return }
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? .main else { return }

        menuBarOwner = NSWorkspace.shared.menuBarOwningApplication
        // The content animates only while it is marked as visible.
        state.setPopoverVisible(true, in: .controlCenter)
        let panel = MenuPanel(state: state, screen: screen, module: module) { [weak self] in self?.close() }
        self.panel = panel
        // Without this the panel has no keyboard when TuneBar was in the background. The plain
        // activate() is refused then, as in `OpenSettingsButton`.
        // Over Control Center the panel gets the keyboard by itself, and Control Center closes.
        if module == nil { NSApp.activate(ignoringOtherApps: true) }
        panel.fadeIn()
        closeWhenLeaving(panel)
    }

    func close() {
        guard let panel else { return }
        self.panel = nil
        clickMonitor.map(NSEvent.removeMonitor)
        clickMonitor = nil
        observers.forEach { $0.center.removeObserver($0.token) }
        observers = []
        panel.fadeOut { [weak self] in
            // The menu may have been opened again in the meantime.
            guard let self, self.panel == nil else { return }
            state.setPopoverVisible(false, in: .controlCenter)
        }
    }

    /// Closes like a menu: on a click in another app, when a different app comes forward,
    /// and when another TuneBar window, such as Settings, takes over.
    private func closeWhenLeaving(_ panel: MenuPanel) {
        clickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
        observe(NSWorkspace.didActivateApplicationNotification, in: NSWorkspace.shared.notificationCenter) { [weak self] in
            self?.otherAppCameForward()
        }
        observe(NSWindow.didBecomeKeyNotification, in: .default) { [weak self] in
            guard let self, let key = NSApp.keyWindow, !key.isInside(self.panel) else { return }
            close()
        }
    }

    private func observe(_ name: Notification.Name, in center: NotificationCenter, _ action: @escaping @MainActor () -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { action() }
        }
        observers.append((center, token))
    }

    /// Over a full-screen app, the system brings that app forward without a click whenever its
    /// menu bar slides in or out. The menu has to survive that, so only a different app closes it.
    private func otherAppCameForward() {
        let app = NSWorkspace.shared.frontmostApplication
        guard let panel, app != .current else { return }
        if let app, app == menuBarOwner {
            // Keeps the Escape key working.
            panel.makeKey()
        } else {
            close()
        }
    }
}

/// Looks like the window of `MenuBarExtra`: Liquid Glass without a title bar, above other windows.
@available(macOS 26, *)
private final class MenuPanel: NSPanel {
    private static let cornerRadius: CGFloat = 16
    /// The distance from the menu bar and from the right edge of the screen.
    private static let inset = NSSize(width: 24, height: 20)
    /// Used where the screen does not tell, as over a full-screen app, where the menu bar is hidden.
    private static let minimumMenuBarHeight: CGFloat = 32

    /// Where macOS puts its Sound panel, measured on macOS 27: this far from the screen edge and the
    /// menu bar. It also reaches past the module by as much as it is away from the menu bar.
    private static let soundPanelInset = NSSize(width: 8, height: 6)
    private static let fadeInDuration: TimeInterval = 0.12
    private static let fadeOutDuration: TimeInterval = 0.1

    private let onClose: @MainActor () -> Void
    private let topRight: NSPoint
    private var contentSize = CGSize.zero

    init(state: AppState, screen: NSScreen, module: NSRect?, onClose: @escaping @MainActor () -> Void) {
        self.onClose = onClose
        let area = screen.visibleFrame
        let menuBarHeight = max(screen.frame.maxY - area.maxY, screen.safeAreaInsets.top, Self.minimumMenuBarHeight)
        if let module {
            topRight = NSPoint(
                x: min(module.maxX + Self.soundPanelInset.height, area.maxX - Self.soundPanelInset.width),
                y: screen.frame.maxY - menuBarHeight - Self.soundPanelInset.height
            )
        } else {
            topRight = NSPoint(x: area.maxX - Self.inset.width, y: screen.frame.maxY - menuBarHeight - Self.inset.height)
        }
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)

        title = "TuneBar"
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        // Control Center has to stay below it.
        level = module == nil ? .popUpMenu : .screenSaver
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let content = ControlCenterPopover()
            .environment(state)
            .environment(\.closePopover, onClose)
            .fixedSize()
            .onGeometryChange(for: CGSize.self, of: \.size) { [weak self] in self?.contentSizeChanged(to: $0) }
            // Until the window has caught up, the bottom is cut off and never the top.
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        let host = NSHostingView(rootView: content)
        contentSize = host.fittingSize
        fit()
        // From here on `fit` sets the size, which keeps the top edge in place when apps come and go.
        host.sizingOptions = []
        let glass = NSGlassEffectView()
        glass.cornerRadius = Self.cornerRadius
        glass.contentView = host
        contentView = glass
    }

    /// Borderless windows refuse the keyboard by default, and the profile name field needs it.
    override var canBecomeKey: Bool { true }
    /// The Escape key.
    override func cancelOperation(_ sender: Any?) { onClose() }

    func fadeIn() {
        alphaValue = 0
        makeKeyAndOrderFront(nil)
        // With keyboard navigation on, the system selects a control at once. Tab still does, on request.
        makeFirstResponder(nil)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.fadeInDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().alphaValue = 1
        }
    }

    /// Takes no more clicks while it disappears.
    func fadeOut(completion: @escaping @MainActor () -> Void) {
        ignoresMouseEvents = true
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.fadeOutDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            animator().alphaValue = 0
        } completionHandler: {
            MainActor.assumeIsolated {
                self.orderOut(nil)
                completion()
            }
        }
    }

    /// Resizes after the current layout pass. SwiftUI reports the size in the middle of it, and
    /// resizing the window right there makes it drop the pass and stop reporting sizes for good.
    private func contentSizeChanged(to size: CGSize) {
        guard size.width > 0, size.height > 0, size != contentSize else { return }
        contentSize = size
        DispatchQueue.main.async { [weak self] in self?.fit() }
    }

    /// Follows the content and keeps the top right corner in place.
    private func fit() {
        guard contentSize != frame.size else { return }
        setFrame(
            NSRect(origin: NSPoint(x: topRight.x - contentSize.width, y: topRight.y - contentSize.height), size: contentSize),
            display: true
        )
        invalidateShadow()
    }
}

private extension NSWindow {
    /// True for the window itself and for popovers and sheets that belong to it.
    func isInside(_ window: NSWindow?) -> Bool {
        sequence(first: self) { $0.parent ?? $0.sheetParent }.contains { $0 === window }
    }
}
