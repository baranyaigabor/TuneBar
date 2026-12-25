import AppIntents

struct SetMicMutedIntent: SetValueIntent {
    static let title: LocalizedStringResource = "Mute Microphone"

    @Parameter(title: "Muted") var value: Bool

    func perform() async throws -> some IntentResult {
        try SharedGroupStore().send(.setMicMuted(value))
        return .result()
    }
}
