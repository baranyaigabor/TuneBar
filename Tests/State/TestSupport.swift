import Foundation
import Testing

/// A unique directory per test, removed afterwards, so nothing reaches the user's real data.
final class TemporaryDirectory: Sendable {
    let url = FileManager.default.temporaryDirectory.appending(path: "TuneBarTests-\(UUID().uuidString)")

    init() throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    func files(in subdirectory: String = "") -> [String] {
        let path = subdirectory.isEmpty ? url : url.appending(path: subdirectory)
        return ((try? FileManager.default.contentsOfDirectory(atPath: path.path)) ?? []).sorted()
    }
}

/// Waits for work that finishes in a later main actor turn, such as observation or a notification.
@MainActor
func eventually(
    timeout: Duration = .seconds(2),
    _ condition: @MainActor () -> Bool,
    sourceLocation: SourceLocation = #_sourceLocation
) async {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
        guard ContinuousClock.now < deadline else {
            Issue.record("The condition did not become true in time", sourceLocation: sourceLocation)
            return
        }
        try? await Task.sleep(for: .milliseconds(5))
    }
}
