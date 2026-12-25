import Foundation

/// Owns every tap session and changes them one at a time off the main thread,
/// because creating or starting a device can take a noticeable fraction of a second.
final class TapWorker: @unchecked Sendable {
    private struct Slot {
        var session: any TapSession
        var spec: TapSpec
        var isActive: Bool
    }

    private let factory: any TapFactory
    private let queue = DispatchQueue(label: "com.baranyaigabor.tunebar.taps", qos: .userInitiated)
    // Only touched on `queue`.
    private var slots: [String: Slot] = [:]

    init(factory: any TapFactory) { self.factory = factory }

    /// Moves an app to `spec`, or removes its tap for `nil`. After an error the app has no tap.
    func move(
        _ bundleID: String, to spec: TapSpec?, isActive: Bool, control: DSPControl,
        completion: @escaping @MainActor @Sendable (CoreAudioError?) -> Void
    ) {
        queue.async {
            let error = self.transition(bundleID, to: spec, isActive: isActive, control: control)
            DispatchQueue.main.async { completion(error) }
        }
    }

    /// Returns once every tap is destroyed.
    func closeAll() {
        queue.sync {
            for slot in slots.values { slot.session.close() }
            slots = [:]
        }
    }

    private func transition(_ bundleID: String, to spec: TapSpec?, isActive: Bool, control: DSPControl) -> CoreAudioError? {
        guard let spec else {
            slots.removeValue(forKey: bundleID)?.session.close()
            return nil
        }
        if adjust(bundleID, to: spec, isActive: isActive) { return nil }
        do {
            // The new session starts before the old one ends, so the app is never heard at its original volume.
            let session = try factory.open(spec, control: control, isActive: isActive)
            slots.removeValue(forKey: bundleID)?.session.close()
            slots[bundleID] = Slot(session: session, spec: spec, isActive: isActive)
            return nil
        } catch {
            slots.removeValue(forKey: bundleID)?.session.close()
            return error as? CoreAudioError ?? CoreAudioError(operation: "\(error)", status: -1)
        }
    }

    /// Changes the existing session in place. Returns false if a new one is needed.
    private func adjust(_ bundleID: String, to spec: TapSpec, isActive: Bool) -> Bool {
        guard var slot = slots[bundleID], slot.spec.deviceUID == spec.deviceUID else { return false }
        do {
            if slot.spec.processes != spec.processes { try slot.session.setProcesses(spec.processes) }
            if slot.isActive != isActive { try slot.session.setActive(isActive) }
        } catch {
            return false
        }
        (slot.spec, slot.isActive) = (spec, isActive)
        slots[bundleID] = slot
        return true
    }
}
