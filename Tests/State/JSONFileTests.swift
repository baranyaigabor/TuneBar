import Foundation
import Testing

@MainActor @Suite struct JSONFileTests {
    private struct Value: Codable, Equatable { var number: Int }

    private let directory: TemporaryDirectory
    private let url: URL

    init() throws {
        directory = try TemporaryDirectory()
        url = directory.url.appending(path: "TuneBar/value.json")
    }

    private func file(delay: Duration = .seconds(60)) -> JSONFile<Value> {
        JSONFile(url: url, version: 2, saveDelay: delay)
    }

    private func write(_ text: String) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    @Test func valueRoundTripsWithItsVersion() throws {
        let file = file()
        #expect(file.load() == .missing)
        file.scheduleSave(Value(number: 7))
        file.flush()
        #expect(self.file().load() == .loaded(Value(number: 7)))
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        #expect(json?["version"] as? Int == 2)
    }

    @Test func savesAreDebounced() async {
        let file = file(delay: .milliseconds(50))
        for number in 1...100 { file.scheduleSave(Value(number: number)) }
        #expect(!FileManager.default.fileExists(atPath: url.path))
        await eventually { self.file().load() == .loaded(Value(number: 100)) }
        #expect(file.writeCount == 1)
    }

    @Test func constantChangesAreStillSaved() async throws {
        let file = JSONFile<Value>(url: url, saveDelay: .milliseconds(200), maximumDelay: .milliseconds(60))
        for number in 1...30 {
            file.scheduleSave(Value(number: number))
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(file.writeCount >= 1)
    }

    @Test func aFileThatCannotBeReadIsLeftInPlace() throws {
        try write(#"{"version":2,"value":{"number":4}}"#)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)
        let locked = file()
        #expect(locked.load() == .setAside)
        locked.scheduleSave(Value(number: 1))
        locked.flush()
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        #expect(file().load() == .loaded(Value(number: 4)))
    }

    @Test func flushWritesOnceAndCancelsTheDelayedSave() async throws {
        let file = file(delay: .milliseconds(20))
        file.scheduleSave(Value(number: 1))
        file.flush()
        file.flush()
        try await Task.sleep(for: .milliseconds(60))
        #expect(file.writeCount == 1)
    }

    @Test(arguments: ["", "{", "[]", #"{"version":2}"#, #"{"version":2,"value":{"number":"x"}}"#])
    func corruptFileIsKeptAside(text: String) throws {
        try write(text)
        let file = file()
        #expect(file.load() == .setAside)
        file.scheduleSave(Value(number: 1))
        file.flush()

        let names = directory.files(in: "TuneBar")
        #expect(names.count == 2)
        let copy = try #require(names.first { $0.hasPrefix("value.corrupt-") })
        let kept = try Data(contentsOf: url.deletingLastPathComponent().appending(path: copy))
        #expect(kept == Data(text.utf8))
        #expect(self.file().load() == .loaded(Value(number: 1)))
    }

    @Test func newerFileIsKeptAsideWithItsVersion() throws {
        try write(#"{"version":3,"value":{"other":true}}"#)
        #expect(file().load() == .setAside)
        #expect(directory.files(in: "TuneBar").contains { $0.hasPrefix("value.version-3-") })
    }

    @Test func repeatedCorruptionKeepsEveryCopy() throws {
        for text in ["a", "b", "c"] {
            try write(text)
            #expect(file().load() == .setAside)
        }
        #expect(directory.files(in: "TuneBar").count == 3)
    }

    @Test func fileThatCannotBeMovedIsNeverOverwritten() throws {
        try write("precious")
        let folder = url.deletingLastPathComponent().path
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder) }
        let file = file()
        #expect(file.load() == .setAside)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder)
        file.scheduleSave(Value(number: 1))
        file.flush()
        #expect(try String(contentsOf: url, encoding: .utf8) == "precious")
    }

    @Test func failedWriteIsRetriedByTheNextFlush() throws {
        // A file where the folder should be makes the first write fail.
        let folder = url.deletingLastPathComponent()
        try Data().write(to: folder)
        let file = file()
        file.scheduleSave(Value(number: 5))
        file.flush()
        #expect(file.writeCount == 0)
        try FileManager.default.removeItem(at: folder)
        file.flush()
        #expect(self.file().load() == .loaded(Value(number: 5)))
    }

    @Test func withoutALocationNothingIsRead() {
        let file = JSONFile<Value>(url: nil, version: 1, saveDelay: .zero)
        file.scheduleSave(Value(number: 1))
        file.flush()
        #expect(file.load() == .missing)
        #expect(file.writeCount == 0)
    }
}
