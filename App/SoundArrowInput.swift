import AppKit
import ApplicationServices
import Observation
import os

/// Experimental: opens the menu with the arrow of the Sound module in Control Center.
///
/// The system has no extension point there. With the Accessibility permission TuneBar sees the
/// click first, asks Control Center what is under it, and keeps only a click on that arrow.
/// Every other click, such as on the slider or the AirPlay button, goes through untouched.
@MainActor
final class SoundArrowInput {
    private let state: AppState
    private let onClick: @MainActor (_ module: NSRect) -> Void
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var keepsMouseUp = false
    private var permissionCheck: Task<Void, Never>?
    private var recorder: ControlCenterRecorder?

    /// `onClick` receives the frame of the Sound module in AppKit coordinates.
    init(state: AppState, onClick: @escaping @MainActor (_ module: NSRect) -> Void) {
        self.state = state
        self.onClick = onClick
    }

    /// Follows the setting from now on.
    func start() {
        withObservationTracking { _ = state.opensFromSoundArrow } onChange: { [weak self] in
            // Called before the value changes, so read it in the next turn.
            Task { @MainActor in self?.start() }
        }
        state.opensFromSoundArrow ? turnOn() : stop()
    }

    func stop() {
        permissionCheck?.cancel()
        permissionCheck = nil
        recorder = nil
        state.soundArrowNeedsPermission = false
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
        state.soundArrowNeedsPermission = true
        permissionCheck = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, let self else { return }
                if AXIsProcessTrusted(), listen() {
                    state.soundArrowNeedsPermission = false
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
                let input = Unmanaged<SoundArrowInput>.fromOpaque(context).takeUnretainedValue()
                let location = event.location
                // The tap runs on the main run loop.
                let isKept = MainActor.assumeIsolated { input.keeps(type, at: location) }
                return isKept ? nil : Unmanaged.passUnretained(event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        )
        guard let tap, let source = CFMachPortCreateRunLoopSource(nil, tap, 0) else { return false }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        self.source = source
        recorder = ControlCenterRecorder()
        soundArrowLog.notice("listening")
        return true
    }

    /// Returns true when the event is used up and must not reach Control Center.
    private func keeps(_ type: CGEventType, at location: CGPoint) -> Bool {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            soundArrowLog.error("tap was disabled: \(type.rawValue, privacy: .public)")
            return false
        case .leftMouseDown:
            guard let module = SoundModule.frame(at: location), SoundModule.arrowArea(in: module).contains(location) else { return false }
            keepsMouseUp = true
            let frame = module.flippedForAppKit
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

let soundArrowLog = Logger(subsystem: "com.baranyaigabor.tunebar", category: "soundArrow")

/// Finds the Sound module through the accessibility tree of Control Center.
/// All frames have their origin in the top left corner of the main screen.
@MainActor
enum SoundModule {
    private static let identifier = "controlcenter-volume"
    /// A higher element is not the module but the whole of Control Center.
    private static let heights: ClosedRange<CGFloat> = 40...160

    /// The arrow shows in the top right corner while the pointer is over the module, above the AirPlay button.
    nonisolated static func arrowArea(in module: CGRect) -> CGRect {
        CGRect(x: module.maxX - 44, y: module.minY, width: 44, height: 28)
    }

    static func frame(at location: CGPoint) -> CGRect? {
        guard let app = controlCenter() else { return nil }
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(location.x), Float(location.y), &hit) == .success, let hit else { return nil }
        let chain = Array(sequence(first: hit) { $0.element(kAXParentAttribute) }.prefix(12))
        let module = chain.first { element in
            guard let frame = element.frame, heights.contains(frame.height) else { return false }
            return element.holdsIdentifier(startingWith: identifier, depth: 4)
        }
        let path = chain.map(\.summary).joined(separator: " < ")
        soundArrowLog.notice("click \(location.debugDescription, privacy: .public) module \(module?.summary ?? "none", privacy: .public) in \(path, privacy: .public)")
        return module?.frame
    }

    static func controlCenter() -> AXUIElement? {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.controlcenter").first else { return nil }
        let element = AXUIElementCreateApplication(app.processIdentifier)
        // A click must never wait for a Control Center that does not answer.
        AXUIElementSetMessagingTimeout(element, 0.2)
        return element
    }
}

/// Writes the structure of an open Control Center to the log: roles, identifiers and frames, no text.
/// Only for finding out how macOS builds it; to be removed when the experiment is done.
@MainActor
private final class ControlCenterRecorder {
    private var remaining = 8
    private var task: Task<Void, Never>?

    init() {
        task = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(700))
                guard let self, remaining > 0 else { return }
                record()
            }
        }
    }

    deinit { task?.cancel() }

    private func record() {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.controlcenter").first,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return }
        let open = windows.filter {
            $0[kCGWindowOwnerPID as String] as? pid_t == app.processIdentifier
                && (($0[kCGWindowBounds as String] as? [String: CGFloat])?["Height"] ?? 0) > 100
        }
        guard !open.isEmpty, let root = SoundModule.controlCenter() else { return }
        remaining -= 1
        for window in open {
            soundArrowLog.notice("window layer \(String(describing: window[kCGWindowLayer as String] ?? "-"), privacy: .public) \(String(describing: window[kCGWindowBounds as String] ?? "-"), privacy: .public)")
        }
        var left = 250
        write(root, depth: 0, left: &left)
        soundArrowLog.notice("end of tree, pointer \(CGEvent(source: nil)?.location.debugDescription ?? "-", privacy: .public)")
    }

    private func write(_ element: AXUIElement, depth: Int, left: inout Int) {
        guard left > 0, depth < 14 else { return }
        left -= 1
        soundArrowLog.notice("\(String(repeating: "  ", count: depth), privacy: .public)\(element.summary, privacy: .public)")
        for child in element.children { write(child, depth: depth + 1, left: &left) }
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

    func holdsIdentifier(startingWith prefix: String, depth: Int) -> Bool {
        if identifier?.hasPrefix(prefix) == true { return true }
        return depth > 0 && children.contains { $0.holdsIdentifier(startingWith: prefix, depth: depth - 1) }
    }

    var summary: String {
        let box = frame.map { "\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))x\(Int($0.height))" } ?? "-"
        return "\(value(kAXRoleAttribute) as? String ?? "?")[\(identifier ?? "")](\(box))"
    }
}

private extension CGRect {
    /// AppKit measures from the bottom left corner of the main screen.
    @MainActor var flippedForAppKit: NSRect {
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        return NSRect(x: minX, y: top - maxY, width: width, height: height)
    }
}
