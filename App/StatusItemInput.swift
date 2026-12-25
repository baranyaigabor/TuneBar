import AppKit

/// Adds what `MenuBarExtra` cannot do: scrolling on the menu bar icon changes the main volume,
/// and Option-click mutes the microphone without opening the popover.
///
/// Before macOS 27 the app receives these events itself. From macOS 27 the menu bar can keep
/// them and only ask the app to open its window, so each gesture also has a second way in.
@MainActor
final class StatusItemInput {
    private let state: AppState
    private var monitors: [Any] = []
    private var lastOptionClick: TimeInterval?
    private var scrollTarget = ScrollTarget()

    init(state: AppState) {
        self.state = state
    }

    func start() {
        guard monitors.isEmpty else { return }
        // AppKit calls both kinds of monitor on the main thread. An event reaches only one of them.
        let local = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .leftMouseDown]) { [weak self] event in
            let isHandled = MainActor.assumeIsolated { self?.handle(event) ?? false }
            return isHandled ? nil : event
        }
        let global = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, Self.isStatusItem(at: NSEvent.mouseLocation) else { return }
                self.scroll(event)
            }
        }
        monitors = [local, global].compactMap(\.self)
    }

    func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
    }

    /// Call when the popover opens. Returns true if an Option-click opened it, so it must close again.
    func isOptionClickOpeningPopover() -> Bool {
        guard Self.isOnlyOption(NSEvent.modifierFlags) else { return false }
        toggleMicrophone(at: ProcessInfo.processInfo.systemUptime)
        return true
    }

    /// Returns true when the event is used up and must not reach the status item.
    private func handle(_ event: NSEvent) -> Bool {
        guard let window = event.window, Self.isStatusItem(window) else { return false }
        switch event.type {
        case .scrollWheel:
            scroll(event)
            return true
        case .leftMouseDown where Self.isOnlyOption(event.modifierFlags):
            toggleMicrophone(at: event.timestamp)
            return true
        default:
            return false
        }
    }

    /// One click can arrive both as an event and as an opening popover.
    private func toggleMicrophone(at time: TimeInterval) {
        defer { lastOptionClick = time }
        if let lastOptionClick, abs(time - lastOptionClick) < 0.3 { return }
        guard state.canMuteInput else {
            // Silence here would look like a muted microphone.
            NSSound.beep()
            return
        }
        state.setInputMuted(!state.isInputMuted)
    }

    private func scroll(_ event: NSEvent) {
        let change = ScrollAdjustment(event).fraction
        // Momentum would keep changing the volume after the fingers lift.
        guard event.momentumPhase.isEmpty, state.canSetOutputVolume, change != 0 else { return }
        let scale = SliderScale.volume
        let volume = scrollTarget.moved(by: change, from: state.outputVolume, in: scale, at: event.timestamp)
        guard volume != state.outputVolume else { return }
        if scale.reachesDetent(from: state.outputVolume, to: volume) {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
        state.setOutputVolume(volume)
    }

    /// VoiceOver opens menu bar items with Control-Option-Space, so other modifiers must be up.
    private static func isOnlyOption(_ flags: NSEvent.ModifierFlags) -> Bool {
        flags.intersection([.option, .control, .command, .shift]) == .option
    }

    private static func isStatusItem(at point: NSPoint) -> Bool {
        NSApp.windows.contains { $0.isVisible && $0.frame.contains(point) && isStatusItem($0) }
    }

    private static func isStatusItem(_ window: NSWindow) -> Bool {
        window.contentView?.containsStatusBarButton == true
    }
}

private extension NSView {
    var containsStatusBarButton: Bool {
        self is NSStatusBarButton || subviews.contains { $0.containsStatusBarButton }
    }
}
