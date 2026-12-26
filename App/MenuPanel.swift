import AppKit
import SwiftUI

/// Shows the menu bar popover in a window of its own when Control Center asks for it.
///
/// `MenuBarExtra` has no way to open its window from code, and its icon may be hidden behind the notch.
@available(macOS 26, *)
@MainActor
final class MenuPanelController {
    private let state: AppState
    /// Kept between openings, because building the menu takes long enough to be seen.
    private lazy var panel = MenuPanel(
        state: state,
        onClose: { [weak self] in self?.close() },
        onGoBack: { [weak self] in self?.goBack() }
    )
    private var isOpen = false
    private var clickMonitor: Any?
    /// The app whose menus are in the menu bar. TuneBar has none, so this is the app under the menu.
    private var menuBarOwner: NSRunningApplication?
    private var observers: [(center: NotificationCenter, token: any NSObjectProtocol)] = []

    init(state: AppState) {
        self.state = state
    }

    /// Builds the menu ahead of the first opening.
    func prepare() {
        _ = panel
        FullScreenMenuBar.prepare()
    }

    /// Opens the menu near where Control Center was: at the top right of the screen with the pointer.
    /// From the Sound `module` of Control Center it opens where the system's own Sound panel would.
    func show(from module: NSRect? = nil) {
        // One click in Control Center can ask twice: it opens the app and sends the command.
        guard !isOpen else { return }
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? .main else { return }

        isOpen = true
        FullScreenMenuBar.hold()
        menuBarOwner = NSWorkspace.shared.menuBarOwningApplication
        // Without this the panel has no keyboard when TuneBar was in the background. The plain
        // activate() is refused then, as in `OpenSettingsButton`.
        // Over Control Center the panel gets the keyboard by itself, and Control Center closes.
        if module == nil { NSApp.activate(ignoringOtherApps: true) }
        panel.open(on: screen, from: module) { [weak self] in
            // Starts the microphone meter, which would make the motion stutter.
            guard let self, isOpen else { return }
            state.setPopoverVisible(true, in: .controlCenter)
        }
        closeWhenLeaving()
    }

    func close() {
        guard isOpen else { return }
        stopFollowing()
        FullScreenMenuBar.release()
        panel.fadeOut { [weak self] in self?.markAsClosed() }
    }

    /// Returns to Control Center, as a click on the title of its own Sound panel does.
    private func goBack() {
        guard isOpen, panel.canGoBack else { return }
        stopFollowing()
        Task {
            async let isBack = SystemControlCenter.open()
            await panel.shrinkIntoModule()
            // The module takes over from here. If it does not come, there is nothing to wait for.
            _ = await isBack
            // Only now, because Control Center waits for a hidden menu bar before it shows.
            if !isOpen { FullScreenMenuBar.release() }
            guard !isOpen else { return }
            panel.fadeOut { self.markAsClosed() }
        }
    }

    private func markAsClosed() {
        // The menu may have been opened again in the meantime.
        guard !isOpen else { return }
        state.setPopoverVisible(false, in: .controlCenter)
    }

    private func stopFollowing() {
        isOpen = false
        clickMonitor.map(NSEvent.removeMonitor)
        clickMonitor = nil
        observers.forEach { $0.center.removeObserver($0.token) }
        observers = []
    }

    /// Closes like a menu: on a click in another app, when a different app comes forward,
    /// and when another TuneBar window, such as Settings, takes over.
    private func closeWhenLeaving() {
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
        guard isOpen, app != .current else { return }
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
    private var targetScreen: NSScreen?
    private var topRight = NSPoint.zero
    private var contentSize = CGSize.zero
    /// Moves inside the window, which stays as it is while it is open. Resizing the window itself for
    /// every frame makes the window server wait for the app each time.
    private let glass = NSGlassEffectView()
    private let content: NSView
    private let measureContent: () -> CGSize
    private let animator = PanelAnimator()
    /// The Sound module that the panel grows out of.
    private var module: NSRect?
    /// A picture of what that module shows.
    private let moduleImage: NSView
    /// 1 while the panel looks like the module, 0 when it is the menu.
    private var likeModule: CGFloat = 0
    private var shrinking: CheckedContinuation<Void, Never>?

    init(state: AppState, onClose: @escaping @MainActor () -> Void, onGoBack: @escaping @MainActor () -> Void) {
        self.onClose = onClose
        var sizeChanged: (CGSize) -> Void = { _ in }
        let host = NSHostingView(rootView: ControlCenterPopover()
            .environment(state)
            .environment(\.closePopover, onClose)
            .environment(\.goBackToControlCenter, onGoBack)
            .fixedSize()
            .onGeometryChange(for: CGSize.self, of: \.size) { sizeChanged($0) }
            // Until the window has caught up, the bottom is cut off and never the top.
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top))
        measureContent = {
            host.sizingOptions = .intrinsicContentSize
            defer { host.sizingOptions = [] }
            return host.fittingSize
        }
        content = host
        moduleImage = NSHostingView(rootView: SoundModuleImage().environment(state))
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        sizeChanged = { [weak self] in self?.contentSizeChanged(to: $0) }

        title = "TuneBar"
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        // The window server draws it as an outline that stays behind when the glass moves.
        hasShadow = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        // `fit` sets the size, which keeps the top edge in place when apps come and go.
        contentSize = measureContent()
        // Placed by hand, so the content keeps its size while the glass around it grows.
        let clip = NSView()
        clip.wantsLayer = true
        clip.layer?.masksToBounds = true
        clip.layer?.cornerCurve = .continuous
        clip.addSubview(host)
        clip.addSubview(moduleImage)
        glass.contentView = clip
        let space = OutsideView()
        space.onClick = onClose
        space.addSubview(glass)
        contentView = space
    }

    /// Borderless windows refuse the keyboard by default, and the profile name field needs it.
    override var canBecomeKey: Bool { true }
    /// The Escape key.
    override func cancelOperation(_ sender: Any?) { onClose() }

    /// True when it was opened from the Sound module, which it can then shrink back into.
    var canGoBack: Bool { module != nil }

    /// Grows out of the Sound `module`, or fades in when there is none.
    func open(on screen: NSScreen, from module: NSRect?, completion: @escaping @MainActor () -> Void) {
        // It may be on its way back.
        finishShrinking()
        targetScreen = screen
        self.module = module
        topRight = Self.topRight(on: screen, from: module)
        // Control Center has to stay below it.
        level = module == nil ? .popUpMenu : .screenSaver
        ignoresMouseEvents = false
        // Hidden views are not laid out, so the size may be from the last time.
        contentSize = measureContent()

        let morphs = module != nil && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        // While it still disappears it turns around where it is.
        let startLikeModule: CGFloat = morphs ? (isVisible ? likeModule : 1) : 0
        let startAlpha: CGFloat = isVisible ? alphaValue : morphs ? 1 : 0
        likeModule = startLikeModule
        alphaValue = startAlpha
        let highestMenu = NSRect(
            x: topRight.x - contentSize.width, y: topRight.y - Metrics.popoverMaxHeight,
            width: contentSize.width, height: Metrics.popoverMaxHeight
        )
        setFrame(module.map(highestMenu.union) ?? highestMenu, display: false)
        fit()
        makeKeyAndOrderFront(nil)
        // With keyboard navigation on, the system selects a control at once. Tab still does, on request.
        makeFirstResponder(nil)
        animator.run(morphs ? .morph : .fade, on: screen, step: { [weak self] left in
            guard let self else { return }
            alphaValue = 1 - left * (1 - startAlpha)
            if morphs { setLikeModule(left * startLikeModule) }
        }, completion: completion)
    }

    private static func topRight(on screen: NSScreen, from module: NSRect?) -> NSPoint {
        let area = screen.visibleFrame
        let menuBarHeight = max(screen.frame.maxY - area.maxY, screen.safeAreaInsets.top, minimumMenuBarHeight)
        let menuBarBottom = screen.frame.maxY - menuBarHeight
        guard let module else { return NSPoint(x: area.maxX - inset.width, y: menuBarBottom - inset.height) }
        return NSPoint(
            x: min(module.maxX + soundPanelInset.height, area.maxX - soundPanelInset.width),
            y: menuBarBottom - soundPanelInset.height
        )
    }

    /// The way back of `open()`. Returns when the panel is as good as there, while it still moves
    /// the last points, so that it can fade out at the same time. Takes no more clicks from here on.
    func shrinkIntoModule() async {
        ignoresMouseEvents = true
        guard module != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let start = likeModule
        await withCheckedContinuation { continuation in
            shrinking = continuation
            animator.run(.morph, on: targetScreen) { [weak self] left in
                self?.setLikeModule(1 - left * (1 - start))
                if left < 0.03 { self?.finishShrinking() }
            }
        }
    }

    private func finishShrinking() {
        shrinking?.resume()
        shrinking = nil
    }

    /// Takes no more clicks while it disappears.
    func fadeOut(completion: @escaping @MainActor () -> Void) {
        ignoresMouseEvents = true
        let startAlpha = alphaValue
        let startLikeModule = likeModule
        // On the way back the rest of the shrinking goes on; otherwise the panel stays as it is.
        let endLikeModule: CGFloat = likeModule > 0.9 ? 1 : likeModule
        animator.run(.fade, on: targetScreen) { [weak self] left in
            guard let self else { return }
            alphaValue = left * startAlpha
            if startLikeModule != endLikeModule { setLikeModule(endLikeModule + (startLikeModule - endLikeModule) * left) }
        } completion: { [weak self] in
            self?.orderOut(nil)
            completion()
        }
    }

    private func setLikeModule(_ amount: CGFloat) {
        likeModule = amount
        fit()
    }

    /// Resizes after the current layout pass. SwiftUI reports the size in the middle of it, and
    /// resizing right there makes it drop the pass and stop reporting sizes for good.
    private func contentSizeChanged(to size: CGSize) {
        guard size.width > 0, size.height > 0, size != contentSize else { return }
        contentSize = size
        DispatchQueue.main.async { [weak self] in self?.fit() }
    }

    /// Follows the content and keeps the top right corner in place. On the way from or to the
    /// Sound module everything is in between: the frame, the corners and the two contents.
    private func fit() {
        let menu = NSRect(x: topRight.x - contentSize.width, y: topRight.y - contentSize.height, width: contentSize.width, height: contentSize.height)
        let frame = module.map { menu.moved(by: likeModule, to: $0) } ?? menu
        let radius = Self.cornerRadius + (Self.moduleCornerRadius - Self.cornerRadius) * likeModule
        glass.cornerRadius = radius
        glass.contentView?.layer?.cornerRadius = radius
        glass.frame = frame.offsetBy(dx: -self.frame.minX, dy: -self.frame.minY)
        content.frame = NSRect(
            x: (frame.width - contentSize.width) / 2, y: frame.height - contentSize.height,
            width: contentSize.width, height: contentSize.height
        )
        content.alphaValue = 1 - likeModule
        let size = SoundModuleImage.size
        moduleImage.frame = NSRect(x: (frame.width - size.width) / 2, y: (frame.height - size.height) / 2, width: size.width, height: size.height)
        moduleImage.alphaValue = likeModule
        moduleImage.isHidden = likeModule == 0
    }
}

/// The empty part of the window around the menu. A click there is a click beside the menu.
private final class OutsideView: NSView {
    var onClick: @MainActor () -> Void = {}

    override func mouseDown(with event: NSEvent) { onClick() }
    override func rightMouseDown(with event: NSEvent) { onClick() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Keeps the menu bar of a full-screen app in view, as the system does while a menu of its own is
/// open. Control Center can then also come back without waiting for it. Elsewhere it does nothing.
@MainActor
private enum FullScreenMenuBar {
    private typealias Request = @convention(c) (
        AnyClass, Selector, Bool, Bool, UnsafeMutablePointer<ObjCBool>?, @escaping @convention(block) () -> Void
    ) -> Bool

    /// Not in the public headers. Without it the menu bar slides away under the menu.
    private static let selector = NSSelectorFromString("_requestMenuBarVisibility:lock:alreadyInState:completionBlock:")
    private static let request = class_getClassMethod(NSMenu.self, selector)
        .map { unsafeBitCast(method_getImplementation($0), to: Request.self) }
    /// The system counts requests, so each one needs its release.
    private static var isHeld = false

    /// The first request of an app only connects it to the menu bar and is lost otherwise.
    /// Taken back at once, it shows nothing.
    static func prepare() {
        hold()
        release()
    }

    static func hold() { set(true) }
    static func release() { set(false) }

    private static func set(_ hold: Bool) {
        guard hold != isHeld, let request else { return }
        isHeld = hold
        var isAlready = ObjCBool(false)
        _ = request(NSMenu.self, selector, hold, true, &isAlready) {}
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
