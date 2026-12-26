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
        let panel = MenuPanel(
            state: state, screen: screen, module: module,
            onClose: { [weak self] in self?.close() },
            onGoBack: { [weak self] in self?.goBack() }
        )
        self.panel = panel
        // Without this the panel has no keyboard when TuneBar was in the background. The plain
        // activate() is refused then, as in `OpenSettingsButton`.
        // Over Control Center the panel gets the keyboard by itself, and Control Center closes.
        if module == nil { NSApp.activate(ignoringOtherApps: true) }
        panel.open()
        closeWhenLeaving(panel)
    }

    func close() {
        take()?.fadeOut { [weak self] in self?.markAsClosed() }
    }

    /// Returns to Control Center, as a click on the title of its own Sound panel does.
    private func goBack() {
        guard let panel = take() else { return }
        Task { [weak self] in
            async let isOpen = SystemControlCenter.open()
            await panel.shrinkIntoModule()
            // The module takes over from here. Without it there is nothing to wait for.
            _ = await isOpen
            panel.fadeOut { self?.markAsClosed() }
        }
    }

    private func markAsClosed() {
        // The menu may have been opened again in the meantime.
        guard panel == nil else { return }
        state.setPopoverVisible(false, in: .controlCenter)
    }

    /// Stops following the panel, which is about to disappear.
    private func take() -> MenuPanel? {
        guard let panel else { return nil }
        self.panel = nil
        clickMonitor.map(NSEvent.removeMonitor)
        clickMonitor = nil
        observers.forEach { $0.center.removeObserver($0.token) }
        observers = []
        return panel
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
    private static let moduleCornerRadius: CGFloat = 24
    /// The distance from the menu bar and from the right edge of the screen.
    private static let inset = NSSize(width: 24, height: 20)
    /// Where macOS puts its Sound panel, measured on macOS 27: this far from the screen edge and the
    /// menu bar. It also reaches past the module by as much as it is away from the menu bar.
    private static let soundPanelInset = NSSize(width: 8, height: 6)
    /// Used where the screen does not tell, as over a full-screen app, where the menu bar is hidden.
    private static let minimumMenuBarHeight: CGFloat = 32

    private let onClose: @MainActor () -> Void
    private let targetScreen: NSScreen
    private let topRight: NSPoint
    private var contentSize = CGSize.zero
    private let glass = NSGlassEffectView()
    private let content: NSView
    private let animator = PanelAnimator()
    /// The Sound module that the panel grows out of, and a picture of what it shows.
    private let module: (frame: NSRect, image: NSView)?
    /// 1 while the panel looks like the module, 0 when it is the menu.
    private var likeModule: CGFloat = 0

    init(
        state: AppState, screen: NSScreen, module: NSRect?,
        onClose: @escaping @MainActor () -> Void, onGoBack: @escaping @MainActor () -> Void
    ) {
        self.onClose = onClose
        targetScreen = screen
        let area = screen.visibleFrame
        let menuBarHeight = max(screen.frame.maxY - area.maxY, screen.safeAreaInsets.top, Self.minimumMenuBarHeight)
        if let module {
            topRight = NSPoint(
                x: min(module.maxX + Self.soundPanelInset.height, area.maxX - Self.soundPanelInset.width),
                y: screen.frame.maxY - menuBarHeight - Self.soundPanelInset.height
            )
            self.module = (module, NSHostingView(rootView: SoundModuleImage().environment(state)))
        } else {
            topRight = NSPoint(x: area.maxX - Self.inset.width, y: screen.frame.maxY - menuBarHeight - Self.inset.height)
            self.module = nil
        }

        var sizeChanged: (CGSize) -> Void = { _ in }
        let host = NSHostingView(rootView: ControlCenterPopover()
            .environment(state)
            .environment(\.closePopover, onClose)
            .environment(\.goBackToControlCenter, module == nil ? nil : onGoBack)
            .fixedSize()
            .onGeometryChange(for: CGSize.self, of: \.size) { sizeChanged($0) }
            // Until the window has caught up, the bottom is cut off and never the top.
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top))
        contentSize = host.fittingSize
        content = host
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        sizeChanged = { [weak self] in self?.contentSizeChanged(to: $0) }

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

        // From here on `fit` sets the size, which keeps the top edge in place when apps come and go.
        host.sizingOptions = []
        // Placed by hand, so the content keeps its size while the glass around it grows.
        let clip = NSView()
        clip.wantsLayer = true
        clip.layer?.masksToBounds = true
        clip.layer?.cornerCurve = .continuous
        clip.addSubview(host)
        if let image = self.module?.image { clip.addSubview(image) }
        glass.contentView = clip
        contentView = glass
        fit()
    }

    /// Borderless windows refuse the keyboard by default, and the profile name field needs it.
    override var canBecomeKey: Bool { true }
    /// The Escape key.
    override func cancelOperation(_ sender: Any?) { onClose() }

    /// Grows out of the Sound module, or fades in when it was not opened from there.
    func open() {
        let morphs = module != nil && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        likeModule = morphs ? 1 : 0
        alphaValue = morphs ? 1 : 0
        fit()
        makeKeyAndOrderFront(nil)
        // With keyboard navigation on, the system selects a control at once. Tab still does, on request.
        makeFirstResponder(nil)
        if morphs {
            animator.run(.morph, on: targetScreen) { [weak self] in self?.setLikeModule($0) }
        } else {
            animator.run(.fade, on: targetScreen) { [weak self] in self?.alphaValue = 1 - $0 }
        }
    }

    /// The way back of `open()`. Takes no more clicks from here on.
    func shrinkIntoModule() async {
        ignoresMouseEvents = true
        guard module != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let start = likeModule
        await withCheckedContinuation { continuation in
            animator.run(.morph, on: targetScreen) { [weak self] left in
                self?.setLikeModule(1 - left * (1 - start))
            } completion: {
                continuation.resume()
            }
        }
    }

    /// Takes no more clicks while it disappears.
    func fadeOut(completion: @escaping @MainActor () -> Void) {
        ignoresMouseEvents = true
        let start = alphaValue
        animator.run(.fade, on: targetScreen) { [weak self] in self?.alphaValue = $0 * start } completion: { [weak self] in
            self?.orderOut(nil)
            completion()
        }
    }

    private func setLikeModule(_ amount: CGFloat) {
        likeModule = amount
        fit()
    }

    /// Resizes after the current layout pass. SwiftUI reports the size in the middle of it, and
    /// resizing the window right there makes it drop the pass and stop reporting sizes for good.
    private func contentSizeChanged(to size: CGSize) {
        guard size.width > 0, size.height > 0, size != contentSize else { return }
        contentSize = size
        DispatchQueue.main.async { [weak self] in self?.fit() }
    }

    /// Follows the content and keeps the top right corner in place. On the way from or to the
    /// Sound module everything is in between: the frame, the corners and the two contents.
    private func fit() {
        let menu = NSRect(x: topRight.x - contentSize.width, y: topRight.y - contentSize.height, width: contentSize.width, height: contentSize.height)
        let frame = module.map { menu.moved(by: likeModule, to: $0.frame) } ?? menu
        let radius = Self.cornerRadius + (Self.moduleCornerRadius - Self.cornerRadius) * likeModule
        glass.cornerRadius = radius
        glass.contentView?.layer?.cornerRadius = radius
        if frame != self.frame {
            setFrame(frame, display: true)
            invalidateShadow()
        }
        content.frame = NSRect(
            x: (frame.width - contentSize.width) / 2, y: frame.height - contentSize.height,
            width: contentSize.width, height: contentSize.height
        )
        content.alphaValue = 1 - likeModule
        guard let image = module?.image else { return }
        let size = SoundModuleImage.size
        image.frame = NSRect(x: (frame.width - size.width) / 2, y: (frame.height - size.height) / 2, width: size.width, height: size.height)
        image.alphaValue = likeModule
        image.isHidden = likeModule == 0
    }
}

private extension NSRect {
    /// This frame at 0, `other` at 1.
    func moved(by amount: CGFloat, to other: NSRect) -> NSRect {
        func between(_ from: CGFloat, _ to: CGFloat) -> CGFloat { from + (to - from) * amount }
        return NSRect(
            x: between(minX, other.minX), y: between(minY, other.minY),
            width: between(width, other.width), height: between(height, other.height)
        )
    }
}

private extension NSWindow {
    /// True for the window itself and for popovers and sheets that belong to it.
    func isInside(_ window: NSWindow?) -> Bool {
        sequence(first: self) { $0.parent ?? $0.sheetParent }.contains { $0 === window }
    }
}
