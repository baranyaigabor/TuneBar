import Testing

@Suite struct ProcessFoldingTests {
    private let bundles: [String: ProcessFolding.Bundle] = [
        "/Applications/Discord.app": .init(bundleID: "com.hnc.Discord", name: "Discord", isRunningAsRegularApp: true),
        "/Applications/Discord.app/Contents/Frameworks/Discord Helper (Renderer).app":
            .init(bundleID: "com.hnc.Discord.helper.Renderer", name: "Discord Helper (Renderer)", isRunningAsRegularApp: false),
        "/Applications/Safari.app": .init(bundleID: "com.apple.Safari", name: "Safari", isRunningAsRegularApp: true),
        "/Applications/Xcode.app": .init(bundleID: "com.apple.dt.Xcode", name: "Xcode", isRunningAsRegularApp: true),
        "/Applications/Xcode.app/Contents/Developer/Applications/Simulator.app":
            .init(bundleID: "com.apple.iphonesimulator", name: "Simulator", isRunningAsRegularApp: true),
        "/Applications/Hub.app": .init(bundleID: "com.logi.hub", name: "Hub", isRunningAsRegularApp: false)
    ]
    private let webKit = ProcessFacts(
        bundleID: "com.apple.WebKit.GPU",
        executablePath: "/System/Library/Frameworks/WebKit.framework/XPCServices/com.apple.WebKit.GPU.xpc/Contents/MacOS/com.apple.WebKit.GPU"
    )

    private func identity(_ process: ProcessFacts, responsible: ProcessFacts? = nil) -> ProcessIdentity? {
        ProcessFolding.identity(of: process, responsible: responsible) { bundles[$0] }
    }

    @Test func electronHelperBecomesItsApp() {
        let helper = ProcessFacts(
            bundleID: "com.hnc.Discord.helper.Renderer",
            executablePath: "/Applications/Discord.app/Contents/Frameworks/Discord Helper (Renderer).app/Contents/MacOS/Discord Helper (Renderer)"
        )
        #expect(identity(helper) == ProcessIdentity(bundleID: "com.hnc.Discord", name: "Discord", isRegularApp: true))
    }

    @Test func sharedWebKitHelperBecomesTheResponsibleApp() {
        let safari = ProcessFacts(bundleID: "com.apple.Safari", executablePath: "/Applications/Safari.app/Contents/MacOS/Safari")
        #expect(identity(webKit, responsible: safari)?.bundleID == "com.apple.Safari")
    }

    @Test func webKitHelperOfADaemonIsNotMixedWithOthers() {
        let daemon = ProcessFacts(bundleID: nil, executablePath: "/usr/libexec/textunderstandingd")
        #expect(identity(webKit, responsible: daemon)?.bundleID == "textunderstandingd")
    }

    @Test func nestedDockAppStaysSeparate() {
        let simulator = ProcessFacts(
            bundleID: "com.apple.iphonesimulator",
            executablePath: "/Applications/Xcode.app/Contents/Developer/Applications/Simulator.app/Contents/MacOS/Simulator"
        )
        #expect(identity(simulator)?.bundleID == "com.apple.iphonesimulator")
    }

    @Test func agentAppIsNotRegular() {
        let agent = ProcessFacts(bundleID: "com.logi.hub", executablePath: "/Applications/Hub.app/Contents/MacOS/hub")
        #expect(identity(agent)?.isRegularApp == false)
    }

    @Test func daemonKeepsItsOwnIdentity() {
        let daemon = ProcessFacts(bundleID: "systemsoundserverd", executablePath: "/usr/sbin/systemsoundserverd")
        #expect(identity(daemon) == ProcessIdentity(bundleID: "systemsoundserverd", name: "systemsoundserverd", isRegularApp: false))
        #expect(identity(ProcessFacts(bundleID: "", executablePath: "/opt/mpv"))?.bundleID == "mpv")
    }

    @Test func unknownProcessIsSkipped() {
        #expect(identity(ProcessFacts(bundleID: nil, executablePath: "")) == nil)
    }
}
