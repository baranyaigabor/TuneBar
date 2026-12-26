import AppKit
import ApplicationServices
import Observation
import os

/// Experimental: opens the menu instead of the panel that the Sound module in Control Center opens.
///
/// The system has no extension point there. With the Accessibility permission TuneBar sees the
/// click first, asks Control Center what is under it, and keeps only a click that would open that
/// panel. Every other click, such as on the slider or the AirPlay button, goes through untouched.
@MainActor
final class SoundModuleInput {
    private let state: AppState
    private let onClick: @MainActor (_ module: NSRect) -> Void
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var keepsMouseUp = false
    private var permissionCheck: Task<Void, Never>?

    /// `onClick` receives the frame of the Sound module in AppKit coordinates.
    init(state: AppState, onClick: @escaping @MainActor (_ module: NSRect) -> Void) {
        self.state = state
        self.onClick = onClick
    }

    /// Follows the setting from now on.
    func start() {
        withObservationTracking { _ = state.opensFromSoundModule } onChange: { [weak self] in
            // Called before the value changes, so read it in the next turn.
            Task { @MainActor in self?.start() }
        }
        state.opensFromSoundModule ? turnOn() : stop()
    }

    func stop() {
        permissionCheck?.cancel()
        permissionCheck = nil
        state.soundModuleNeedsPermission = false
        keepsMouseUp = false
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        source = nil
        tap = nil
    }

    private func turnOn() {
        guard tap == nil, permissionCheck == nil else { return }
        // Shows the system's request once; later calls only read the answer.
        let isTrusted = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        if isTrusted, listen() { return }
        state.soundModuleNeedsPermission = true
        permissionCheck = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, let self else { return }
                if AXIsProcessTrusted(), listen() {
                    state.soundModuleNeedsPermission = false
                    permissionCheck = nil
                    return
                }
            }
        }
    }

    private func listen() -> Bool {
        let mask = CGEventMask(1 << CGEventType.leftMouseDown.rawValue | 1 << CGEventType.leftMouseUp.rawValue)
        let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask,
            callback: { _, type, event, context in
                guard let context else { return Unmanaged.passUnretained(event) }
                let input = Unmanaged<SoundModuleInput>.fromOpaque(context).takeUnretainedValue()
                let location = event.location
                // The tap runs on the main run loop.
                let hasControl = event.flags.contains(.maskControl)
                let isKept = MainActor.assumeIsolated { input.keeps(type, at: location, hasControl: hasControl) }
                return isKept ? nil : Unmanaged.passUnretained(event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        )
        guard let tap, let source = CFMachPortCreateRunLoopSource(nil, tap, 0) else { return false }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        self.source = source
        logger.notice("Listening for clicks on the Sound module")
        return true
    }

    /// Returns true when the event is used up and must not reach Control Center.
    private func keeps(_ type: CGEventType, at location: CGPoint, hasControl: Bool) -> Bool {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            logger.error("The system paused the event tap: \(type.rawValue, privacy: .public)")
            return false
        case .leftMouseDown:
            // Control-click is for a context menu.
            guard !hasControl, let module = SoundModule.at(location), module.opensPanel(at: location) else { return false }
            keepsMouseUp = true
            let frame = module.frame.flippedForAppKit
            // Answer the event first; opening the menu takes longer than a tap may.
            DispatchQueue.main.async { [weak self] in self?.onClick(frame) }
            return true
        case .leftMouseUp where keepsMouseUp:
            keepsMouseUp = false
            return true
        default:
            return false
        }
    }
}

private let logger = Logger(subsystem: "com.baranyaigabor.tunebar", category: "soundModule")

/// The Sound module, found through the accessibility tree of Control Center.
/// All frames have their origin in the top left corner of the main screen.
struct SoundModule: Equatable {
    var frame: CGRect
    /// The slider, the speaker buttons and the AirPlay button, which keep working as before.
    var controls: [CGRect]

    /// True where a click makes Control Center show its own Sound panel: on the title, the arrow and the empty parts.
    func opensPanel(at location: CGPoint) -> Bool {
        frame.contains(location) && !controls.contains { $0.contains(location) }
    }

    @MainActor static func at(_ location: CGPoint) -> SoundModule? {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.controlcenter").first else { return nil }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        // A click must never wait for a Control Center that does not answer.
        AXUIElementSetMessagingTimeout(root, 0.2)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(root, Float(location.x), Float(location.y), &hit) == .success, let hit else { return nil }
        let path = Array(sequence(first: hit) { $0.element(kAXParentAttribute) }.prefix(8))
        guard let module = path.first(where: { $0.identifier == "module-Sound" }), let frame = module.frame else { return nil }
        // While the user edits Control Center, a press on a module starts to move it.
        if path.last(where: { $0.role == kAXWindowRole })?.contains(depth: 4, where: { $0.identifier == "controlcenter-resize-grabber" }) == true {
            return nil
        }
        return SoundModule(frame: frame, controls: module.controls(depth: 3))
    }
}

private extension AXUIElement {
    func value(_ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(self, attribute as CFString, &value) == .success ? value : nil
    }

    func element(_ attribute: String) -> AXUIElement? {
        guard let value = value(attribute), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    var children: [AXUIElement] { value(kAXChildrenAttribute) as? [AXUIElement] ?? [] }
    var identifier: String? { value(kAXIdentifierAttribute) as? String }

    var frame: CGRect? {
        guard let value = value("AXFrame"), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var frame = CGRect.zero
        return AXValueGetValue(unsafeDowncast(value, to: AXValue.self), .cgRect, &frame) ? frame : nil
    }

    var role: String? { value(kAXRoleAttribute) as? String }

    func contains(depth: Int, where matches: (AXUIElement) -> Bool) -> Bool {
        children.contains { matches($0) || (depth > 1 && $0.contains(depth: depth - 1, where: matches)) }
    }

    /// Frames of everything inside that reacts to a click by itself.
    func controls(depth: Int) -> [CGRect] {
        children.flatMap { child -> [CGRect] in
            switch child.role {
            case kAXSliderRole:
                // The knob is taller than the frame that the slider reports.
                child.frame.map { [$0.insetBy(dx: -4, dy: -4)] } ?? []
            case kAXButtonRole, kAXCheckBoxRole:
                child.frame.map { [$0] } ?? []
            default:
                depth > 1 ? child.controls(depth: depth - 1) : []
            }
        }
    }
}

private extension CGRect {
    /// AppKit measures from the bottom left corner of the main screen.
    @MainActor var flippedForAppKit: NSRect {
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        return NSRect(x: minX, y: top - maxY, width: width, height: height)
    }
}
