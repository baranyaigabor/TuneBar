import Foundation
import Synchronization

enum TapOutcome: Sendable {
    /// A new session is running; it is broken once one of these properties changes.
    case opened([AudioWatch])
    case adjusted
    case closed
    /// The previous session, if any, is still in place.
    case failed(CoreAudioError)
}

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
    /// Raised by `closeAll`, so moves still waiting in the queue are skipped instead of delaying it.
    private let epoch = Atomic<Int>(0)

    init(factory: any TapFactory) { self.factory = factory }

    /// Moves an app to `spec`, or removes its tap for `nil`. After an error the old session is kept: it still
    /// holds the app at the user's volume, while without one it would play at its original volume.
    /// Moves that `closeAll` overtakes do nothing and never complete.
    func move(
        _ bundleID: String, to spec: TapSpec?, isActive: Bool, control: DSPControl,
        completion: @escaping @MainActor @Sendable (TapOutcome) -> Void
    ) {
        let submitted = epoch.load(ordering: .acquiring)
        queue.async {
            guard self.epoch.load(ordering: .acquiring) == submitted else { return }
            let outcome = self.transition(bundleID, to: spec, isActive: isActive, control: control)
            DispatchQueue.main.async { completion(outcome) }
        }
    }

    /// Returns once every tap is destroyed.
    func closeAll() {
        epoch.add(1, ordering: .acquiringAndReleasing)
        queue.sync {
            for slot in slots.values { slot.session.close() }
            slots = [:]
        }
    }

    private func transition(_ bundleID: String, to spec: TapSpec?, isActive: Bool, control: DSPControl) -> TapOutcome {
        guard let spec else {
            slots.removeValue(forKey: bundleID)?.session.close()
            return .closed
        }
        if adjust(bundleID, to: spec, isActive: isActive) { return .adjusted }
        do {
            // The new session starts before the old one ends, so the app is never heard at its original volume.
            let session = try factory.open(spec, control: control, isActive: isActive)
            slots.removeValue(forKey: bundleID)?.session.close()
            slots[bundleID] = Slot(session: session, spec: spec, isActive: isActive)
            return .opened(session.watches)
        } catch {
            return .failed(error as? CoreAudioError ?? CoreAudioError(operation: "\(error)", status: -1))
        }
    }

    /// Changes the existing session in place. Returns false if a new one is needed.
    private func adjust(_ bundleID: String, to spec: TapSpec, isActive: Bool) -> Bool {
        guard var slot = slots[bundleID], slot.spec.deviceUID == spec.deviceUID,
              slot.spec.revision == spec.revision else { return false }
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
