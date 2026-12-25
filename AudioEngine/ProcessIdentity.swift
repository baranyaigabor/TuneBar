import Foundation

/// What is known about one process that Core Audio lists.
struct ProcessFacts: Equatable, Sendable {
    /// `nil` for processes without a bundle.
    var bundleID: String?
    var executablePath: String
    /// The regular (Dock) app this very process is, if it is one.
    var isRegularApp = false
}

/// The app a process is shown as in the mixer.
struct ProcessIdentity: Equatable, Sendable {
    var bundleID: String
    var name: String
    /// Apps from the Dock are always listed. Agents and daemons are listed once they made a sound.
    var isRegularApp: Bool
}

/// Folds helper processes into the app the user knows.
enum ProcessFolding {
    /// Reads an app bundle; injected so the rules can be tested without files.
    struct Bundle: Equatable, Sendable {
        var bundleID: String
        var name: String
        var isRunningAsRegularApp: Bool
    }

    /// - Parameters:
    ///   - responsible: The process macOS holds responsible for this one, e.g. Safari for its WebKit helpers.
    ///   - bundle: Describes the `.app` at a path, or returns `nil` if it is not an app with a bundle ID.
    static func identity(
        of process: ProcessFacts, responsible: ProcessFacts?, bundle: (String) -> Bundle?
    ) -> ProcessIdentity? {
        if let app = enclosingApp(of: process, bundle: bundle) { return app }
        // Shared system helpers such as WebKit's live outside the app that uses them.
        if let responsible {
            if let app = enclosingApp(of: responsible, bundle: bundle) { return app }
            if let daemon = background(responsible) { return daemon }
        }
        return background(process)
    }

    /// Paths of the app bundles around an executable, outermost first.
    static func appPaths(around executablePath: String) -> [String] {
        var paths: [String] = []
        var current = ""
        for component in executablePath.split(separator: "/") {
            current += "/" + component
            if component.hasSuffix(".app") { paths.append(current) }
        }
        return paths
    }

    private static func enclosingApp(of process: ProcessFacts, bundle: (String) -> Bundle?) -> ProcessIdentity? {
        let bundles = appPaths(around: process.executablePath).compactMap(bundle)
        // An app shipped inside another, like Simulator in Xcode, is its own app when it has a Dock icon.
        // Everything else nested is a helper of the outermost app.
        guard let app = bundles.last(where: \.isRunningAsRegularApp) ?? bundles.first else { return nil }
        return ProcessIdentity(bundleID: app.bundleID, name: app.name, isRegularApp: app.isRunningAsRegularApp)
    }

    private static func background(_ process: ProcessFacts) -> ProcessIdentity? {
        let executable = (process.executablePath as NSString).lastPathComponent
        let bundleID = process.bundleID.flatMap { $0.isEmpty ? nil : $0 } ?? executable
        guard !bundleID.isEmpty else { return nil }
        return ProcessIdentity(
            bundleID: bundleID, name: executable.isEmpty ? bundleID : executable, isRegularApp: process.isRegularApp
        )
    }
}
