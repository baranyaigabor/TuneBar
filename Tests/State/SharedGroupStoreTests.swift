import Foundation
import Testing

@Suite struct SharedGroupStoreTests {
    private let directory: TemporaryDirectory
    private let store: SharedGroupStore

    init() throws {
        directory = try TemporaryDirectory()
        store = SharedGroupStore(directory: directory.url)
    }

    @Test func snapshotRoundTrips() throws {
        let id = UUID()
        let snapshot = SharedSnapshot(
            isMicMuted: true,
            isMicLockEnabled: true,
            profiles: [SharedProfile(id: id, name: "Work", symbolName: "briefcase.fill")],
            activeProfileID: id
        )
        try store.saveSnapshot(snapshot)
        #expect(SharedGroupStore(directory: directory.url).loadSnapshot() == snapshot)
    }

    @Test func missingOrMalformedSnapshotIsEmpty() throws {
        #expect(store.loadSnapshot() == SharedSnapshot())
        try store.saveSnapshot(SharedSnapshot(isMicMuted: true))
        try Data("{".utf8).write(to: directory.url.appending(path: "snapshot.json"))
        #expect(store.loadSnapshot() == SharedSnapshot())
    }

    @Test func commandsDrainOldestFirstAndOnlyOnce() throws {
        let commands: [SharedCommand] = [
            .setMicMuted(true), .setMicLock(true), .switchProfile(UUID()), .setMicMuted(false), .setMicLock(false)
        ]
        for command in commands { try store.send(command) }
        #expect(store.drainCommands().map(\.command) == commands)
        #expect(store.drainCommands().isEmpty)
    }

    @Test func orderFollowsTheSendTimeNotTheFileName() throws {
        let now = Date()
        for age in [1, 3, 2] {
            try store.send(.switchProfile(uuid(age)), at: now.addingTimeInterval(-Double(age)))
        }
        #expect(store.drainCommands(now: now).map(\.command) == [3, 2, 1].map { .switchProfile(uuid($0)) })
    }

    @Test func staleCommandsAreDroppedAndDeleted() throws {
        let now = Date()
        let lifetime = SharedGroupStore.commandLifetime
        try store.send(.setMicMuted(true), at: now.addingTimeInterval(-lifetime - 1))
        try store.send(.setMicMuted(true), at: now.addingTimeInterval(lifetime + 1))
        try store.send(.setMicLock(true), at: now.addingTimeInterval(-lifetime + 1))
        #expect(store.drainCommands(now: now).map(\.command) == [.setMicLock(true)])
        #expect(directory.files(in: "Commands").isEmpty)
    }

    @Test func malformedCommandDoesNotBlockTheOthers() throws {
        try store.send(.setMicLock(true))
        let commands = directory.url.appending(path: "Commands")
        try Data("not json".utf8).write(to: commands.appending(path: "bad.json"))
        #expect(store.drainCommands().map(\.command) == [.setMicLock(true)])
    }

    @Test func concurrentSendersDoNotLoseCommands() async throws {
        let store = store
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<50 { group.addTask { try store.send(.switchProfile(UUID())) } }
            try await group.waitForAll()
        }
        #expect(store.drainCommands().count == 50)
    }

    @Test func deliveryWaitsForTheAnswerToItsOwnCommand() async throws {
        let store = store
        async let result = store.deliver(.setMicMuted(true), pollInterval: .milliseconds(2))
        var received: [ReceivedCommand] = []
        while received.isEmpty {
            received = store.drainCommands()
            try await Task.sleep(for: .milliseconds(1))
        }
        // The state already matches, but the command has not been carried out yet.
        try store.saveSnapshot(SharedSnapshot(isMicMuted: true, handledCommands: [UUID()]))
        try await Task.sleep(for: .milliseconds(20))
        try store.saveSnapshot(SharedSnapshot(isMicMuted: false, handledCommands: received.map(\.id)))
        #expect(try await result?.isMicMuted == false)
    }

    @Test func anUnansweredCommandIsWithdrawn() async throws {
        let result = try await store.deliver(.setMicMuted(false), timeout: .milliseconds(30), pollInterval: .milliseconds(5))
        #expect(result == nil)
        #expect(store.drainCommands().isEmpty)
    }

    @Test func withoutAnAppGroupNothingIsWritten() {
        // The test bundle has no TuneBarAppGroup key, so the default store has no container.
        #expect(SharedGroupStore.appGroupDirectory == nil)
        #expect(!SharedGroupStore().isAvailable)
        #expect(SharedGroupStore().loadSnapshot() == SharedSnapshot())
        #expect(throws: SharedGroupStore.StoreError.self) { try SharedGroupStore().send(.setMicMuted(true)) }
    }

    @Test func groupIdentifierNeedsATeamPrefix() {
        #expect(!SharedGroupStore.isUsableGroupIdentifier(nil))
        #expect(!SharedGroupStore.isUsableGroupIdentifier(""))
        #expect(!SharedGroupStore.isUsableGroupIdentifier(".com.baranyaigabor.tunebar"))
        #expect(SharedGroupStore.isUsableGroupIdentifier("TEAM.com.baranyaigabor.tunebar"))
    }

    @MainActor @Test func observerHearsCommandsUntilCancelled() async throws {
        let counter = Counter()
        let observer = SharedSignalObserver(.commandPosted) { counter.increment() }
        try store.send(.setMicMuted(true))
        await eventually { counter.value > 0 }

        observer.cancel()
        observer.cancel()
        // Other tests post the same signal, so check this handler is gone rather than the count.
        #expect(!observer.isActive)
    }

    @MainActor @Test func releasingAnObserverReleasesItsHandler() async throws {
        weak var captured: Counter?
        do {
            let counter = Counter()
            captured = counter
            let observer = SharedSignalObserver(.snapshotChanged) { counter.increment() }
            #expect(observer.isActive)
        }
        #expect(captured == nil)
        // A late notification must not reach freed memory.
        SharedSignal.snapshotChanged.post()
        try await Task.sleep(for: .milliseconds(50))
    }

    private func uuid(_ number: Int) -> UUID {
        UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", number))!
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func increment() { lock.withLock { count += 1 } }
}
