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
    private var observers: [any NSObjectProtocol] = []

    init(state: AppState) {
        self.state = state
    }

    /// Opens the menu where Control Center was: in the top right corner of the screen with the pointer.
    func show() {
        close()
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? .main else { return }

        // The content animates only while it is marked as visible.
        state.setPopoverVisible(true, in: .controlCenter)
        let panel = MenuPanel(state: state, screen: screen) { [weak self] in self?.close() }
        self.panel = panel
        // Without this the panel has no keyboard when TuneBar was in the background. The plain
        // activate() is refused then, as in `OpenSettingsButton`.
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        closeWhenLeaving(panel)
    }

    func close() {
        guard let panel else { return }
        self.panel = nil
        clickMonitor.map(NSEvent.removeMonitor)
        clickMonitor = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        panel.orderOut(nil)
        state.setPopoverVisible(false, in: .controlCenter)
    }

    /// Closes like a menu: on a click in another app, when another app comes forward,
    /// and when another TuneBar window, such as Settings, takes over.
    private func closeWhenLeaving(_ panel: MenuPanel) {
        clickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.close() }
            },
            center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let key = NSApp.keyWindow, !key.isInside(self.panel) else { return }
                    self.close()
                }
            },
        ]
    }
}

/// Looks like the window of `MenuBarExtra`: Liquid Glass without a title bar, above other windows.
@available(macOS 26, *)
private final class MenuPanel: NSPanel {
    private static let cornerRadius: CGFloat = 16
    private static let screenMargin: CGFloat = 8

    private let onClose: @MainActor () -> Void
    private let topRight: NSPoint

    init(state: AppState, screen: NSScreen, onClose: @escaping @MainActor () -> Void) {
        self.onClose = onClose
        let area = screen.visibleFrame
        topRight = NSPoint(x: area.maxX - Self.screenMargin, y: area.maxY - Self.screenMargin)
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)

        title = "TuneBar"
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let content = ControlCenterPopover()
            .environment(state)
            .environment(\.closePopover, onClose)
            .fixedSize()
            .onGeometryChange(for: CGSize.self, of: \.size) { [weak self] in self?.fit($0) }
        let host = NSHostingView(rootView: content)
        fit(host.fittingSize)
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

    private func fit(_ size: CGSize) {
        guard size.width > 0, size.height > 0, size != frame.size else { return }
        setFrame(NSRect(origin: NSPoint(x: topRight.x - size.width, y: topRight.y - size.height), size: size), display: true)
    }
}

private extension NSWindow {
    /// True for the window itself and for popovers and sheets that belong to it.
    func isInside(_ window: NSWindow?) -> Bool {
        sequence(first: self) { $0.parent ?? $0.sheetParent }.contains { $0 === window }
    }
}
