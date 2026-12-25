extension AppState {
    /// The composition root. The audio module replaces the preview engine with the real one.
    static func live() -> AppState { preview() }

    static func preview() -> AppState {
        AppState(
            devices: PreviewDeviceController(),
            processes: PreviewProcessController(),
            meter: PreviewInputMeter()
        )
    }
}
