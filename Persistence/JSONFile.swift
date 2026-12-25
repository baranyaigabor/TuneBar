import Foundation
import os

/// One versioned JSON file: `{"version": 1, "value": …}`.
///
/// Saves wait until changes pause, so dragging a slider writes once, but never longer than
/// `maximumDelay`, so a crash cannot lose more than that. A file that is corrupt or comes
/// from a newer TuneBar is moved aside and never overwritten.
@MainActor
final class JSONFile<Value: Codable & Equatable> {
    enum LoadResult: Equatable {
        case missing
        case loaded(Value)
        /// The file existed but could not be used. This is not a first launch.
        case setAside
    }

    private struct Envelope: Codable {
        var version: Int
        var value: Value
    }

    private struct VersionOnly: Decodable {
        var version: Int
    }

    private let url: URL?
    private let version: Int
    private let saveDelay: Duration
    private let maximumDelay: Duration
    private let logger = Logger(subsystem: "com.baranyaigabor.tunebar", category: "persistence")

    private var unsaved: Value?
    private var saveTask: Task<Void, Never>?
    private var unsavedSince: ContinuousClock.Instant?
    private var canWrite = true
    private(set) var writeCount = 0

    /// A `nil` URL keeps everything in memory, for previews and tests.
    init(url: URL?, version: Int = 1, saveDelay: Duration = .milliseconds(500), maximumDelay: Duration = .seconds(2)) {
        self.url = url
        self.version = version
        self.saveDelay = saveDelay
        self.maximumDelay = maximumDelay
    }

    func load() -> LoadResult {
        guard let url else { return .missing }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            return .missing
        } catch {
            // The content may be fine and only out of reach for now, so leave the file alone.
            logger.error("Cannot read \(url.lastPathComponent, privacy: .public): \(error)")
            canWrite = false
            return .setAside
        }

        let decoder = JSONDecoder()
        if let found = try? decoder.decode(VersionOnly.self, from: data).version, found > version {
            return setAside(url, reason: "version-\(found)")
        }
        do {
            return .loaded(try decoder.decode(Envelope.self, from: data).value)
        } catch {
            logger.error("Cannot decode \(url.lastPathComponent, privacy: .public): \(error)")
            return setAside(url, reason: "corrupt")
        }
    }

    func scheduleSave(_ value: Value) {
        unsaved = value
        saveTask?.cancel()
        let since = unsavedSince ?? .now
        unsavedSince = since
        let delay = max(.zero, min(saveDelay, maximumDelay - since.duration(to: .now)))
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    /// Writes the latest value now if it is not saved yet.
    func flush() {
        saveTask?.cancel()
        saveTask = nil
        unsavedSince = nil
        guard let url, canWrite, let value = unsaved else { return }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(Envelope(version: version, value: value))
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            unsaved = nil
            writeCount += 1
        } catch {
            // The value stays unsaved, so the next change or flush tries again.
            logger.error("Cannot save \(url.lastPathComponent, privacy: .public): \(error)")
        }
    }

    private func setAside(_ url: URL, reason: String) -> LoadResult {
        let name = url.deletingPathExtension().lastPathComponent
        let copy = url.deletingLastPathComponent()
            .appending(path: "\(name).\(reason)-\(UUID().uuidString).\(url.pathExtension)")
        do {
            try FileManager.default.moveItem(at: url, to: copy)
            logger.notice("Kept an unusable file as \(copy.lastPathComponent, privacy: .public)")
        } catch {
            // Better to lose this session's changes than the user's file.
            canWrite = false
            logger.error("Cannot move \(url.lastPathComponent, privacy: .public) aside: \(error)")
        }
        return .setAside
    }
}
