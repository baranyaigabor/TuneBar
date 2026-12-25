import SwiftUI

/// The native pop-up list of audio devices, with a checkmark on the current one.
struct DevicePickerMenu: View {
    enum Style {
        /// Device symbol and name across the card.
        case row
        /// Only a round symbol button, for app rows.
        case compact
    }

    let label: String
    let devices: [AudioDevice]
    let selection: String?
    /// The device behind `selection` when it is known but not connected.
    var disconnected: AudioDevice?
    /// Adds a first item that clears the selection, for example "Default Output".
    var defaultTitle: String?
    var isInput = false
    var style = Style.row
    let onSelect: (String?) -> Void

    private var selectedDevice: AudioDevice? { devices.first { $0.uid == selection } }
    private var isMissing: Bool { selection != nil && selectedDevice == nil }

    var body: some View {
        Menu {
            Picker(label, selection: Binding(get: { selection }, set: { onSelect($0) })) {
                if let defaultTitle {
                    Text(defaultTitle).tag(String?.none)
                    Divider()
                }
                ForEach(devices) { device in
                    Label(device.name, systemImage: device.symbolName(asInput: isInput)).tag(Optional(device.uid))
                }
                if isMissing {
                    Text("\(disconnected?.name ?? "Saved Device") (Not Connected)").tag(selection)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Group {
                switch style {
                case .row: rowLabel
                case .compact: Image(systemName: symbolName)
                }
            }
            // Without this, VoiceOver finds one unnamed button for each part of the label.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            .accessibilityValue(selectionName)
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .modifier(PickerButtonStyle(style: style))
        .help(style == .compact ? "\(label): \(selectionName)" : "")
    }

    private var rowLabel: some View {
        HStack(spacing: 8) {
            Image(systemName: symbolName)
                .font(.system(size: 13))
                .symbolRenderingMode(.hierarchical)
                .frame(width: 20)
            Text(selectionName)
                .font(.itemName)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 4)
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.secondary)
        }
        .frame(height: Metrics.iconButton)
        .contentShape(Rectangle())
    }

    private var symbolName: String {
        if isMissing { return "exclamationmark.triangle.fill" }
        if let selectedDevice { return selectedDevice.symbolName(asInput: isInput) }
        return isInput ? "mic.fill" : style == .compact ? "airplayaudio" : "hifispeaker.fill"
    }

    private var selectionName: String {
        if let selectedDevice { return selectedDevice.name }
        if isMissing { return "\(disconnected?.name ?? "Saved Device"), not connected" }
        return defaultTitle ?? (isInput ? "No Input Device" : "No Output Device")
    }
}

private struct PickerButtonStyle: ViewModifier {
    let style: DevicePickerMenu.Style

    func body(content: Content) -> some View {
        switch style {
        case .row: content.buttonStyle(.plain)
        case .compact: content.buttonStyle(IconButtonStyle()).fixedSize()
        }
    }
}
