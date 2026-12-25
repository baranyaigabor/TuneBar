import ServiceManagement

@MainActor
protocol LoginItemControlling: AnyObject {
    /// Read from the system each time, because the user can change it in System Settings.
    var isEnabled: Bool { get }
    func setEnabled(_ enabled: Bool) throws
}

@MainActor
final class SystemLoginItem: LoginItemControlling {
    enum LoginItemError: LocalizedError {
        case needsApproval

        var errorDescription: String? { "Allow TuneBar in System Settings > General > Login Items." }
    }

    var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    func setEnabled(_ enabled: Bool) throws {
        let service = SMAppService.mainApp
        guard enabled else {
            if service.status != .notRegistered { try service.unregister() }
            return
        }
        if service.status != .enabled, service.status != .requiresApproval { try service.register() }
        // Registering succeeds even when the user turned the item off; only they can turn it on again.
        if service.status == .requiresApproval { throw LoginItemError.needsApproval }
    }
}

/// For previews and tests. Never touches the user's login items.
@MainActor
final class InMemoryLoginItem: LoginItemControlling {
    var isEnabled = false
    var error: (any Error)?

    func setEnabled(_ enabled: Bool) throws {
        if let error { throw error }
        isEnabled = enabled
    }
}
