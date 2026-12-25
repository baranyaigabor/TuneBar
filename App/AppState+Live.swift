extension AppState {
    /// The composition root.
    static func live() -> AppState {
        AppState(
            devices: PreviewDeviceController(),
            processes: ProcessTapManager(),
            meter: InputMeterManager()
        )
    }

    static func preview() -> AppState {
        AppState(
            devices: PreviewDeviceController(),
            processes: PreviewProcessController(),
            meter: PreviewInputMeter()
        )
    }
}
