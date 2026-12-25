import SwiftUI

struct DeviceSettings: View {
    @Environment(AppState.self) private var state

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Toggle("Switch devices automatically", isOn: Binding(
                    get: { state.isAutoSwitchEnabled },
                    set: { state.setAutoSwitchEnabled($0) }
                ))
                Text("When a device connects or disconnects, TuneBar uses the highest one available. Drag to reorder.")
                    .font(.metadata)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 20)
            }
            HStack(spacing: 16) {
                PriorityList(
                    title: "Outputs",
                    devices: DevicePriorities.ordered(state.knownDevices.filter(\.hasOutput), by: state.priorities.outputs),
                    connected: Set(state.outputs.map(\.uid)),
                    onForget: { state.forgetDevice(uid: $0.uid) }
                ) { devices in
                    var priorities = state.priorities
                    priorities.outputs = DevicePriorities.saved(visible: devices, previous: priorities.outputs)
                    state.setPriorities(priorities)
                }
                PriorityList(
                    title: "Inputs",
                    devices: DevicePriorities.ordered(state.knownDevices.filter(\.hasInput), by: state.priorities.inputs),
                    connected: Set(state.inputs.map(\.uid)),
                    isInput: true,
                    onForget: { state.forgetDevice(uid: $0.uid) }
                ) { devices in
                    var priorities = state.priorities
                    priorities.inputs = DevicePriorities.saved(visible: devices, previous: priorities.inputs)
                    state.setPriorities(priorities)
                }
            }
            Divider()
            micLock
        }
        .padding(20)
    }

    private var micLock: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Toggle("Mic Lock", isOn: lockBinding(\.isEnabled))
                Spacer()
                Picker("Microphone to keep", selection: lockBinding(\.inputUID)) {
                    Text("Microphone in Use").tag(String?.none)
                    Divider()
                    ForEach(state.knownDevices.filter(\.hasInput)) { device in
                        let isConnected = state.inputs.contains { $0.uid == device.uid }
                        Text(isConnected ? device.name : "\(device.name) (Not Connected)").tag(Optional(device.uid))
                    }
                    if let uid = state.micLock.inputUID, !state.knownDevices.contains(where: { $0.uid == uid }) {
                        Text("Saved Microphone (Not Connected)").tag(Optional(uid))
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 260, alignment: .trailing)
            }
            Text("Keeps this microphone selected when Bluetooth headphones connect, so they stay in high quality.")
                .font(.metadata)
                .foregroundStyle(.secondary)
                .padding(.leading, 20)
        }
    }

    private func lockBinding<Value>(_ keyPath: WritableKeyPath<MicLockConfiguration, Value>) -> Binding<Value> {
        Binding(
            get: { state.micLock[keyPath: keyPath] },
            set: { value in
                var configuration = state.micLock
                configuration[keyPath: keyPath] = value
                state.setMicLock(configuration)
            }
        )
    }
}

private struct PriorityList: View {
    let title: String
    let devices: [AudioDevice]
    let connected: Set<String>
    var isInput = false
    let onForget: (AudioDevice) -> Void
    let onReorder: ([AudioDevice]) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.sectionTitle)
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            List {
                ForEach(Array(devices.enumerated()), id: \.element.id) { index, device in
                    row(device, at: index)
                }
                .onMove { source, destination in
                    var reordered = devices
                    reordered.move(fromOffsets: source, toOffset: destination)
                    onReorder(reordered)
                }
            }
            .listStyle(.bordered)
        }
    }

    private func row(_ device: AudioDevice, at index: Int) -> some View {
        let isConnected = connected.contains(device.uid)
        return HStack(spacing: 8) {
            Text("\(index + 1)")
                .font(.metadata)
                .foregroundStyle(.secondary)
                .frame(width: 14, alignment: .trailing)
            Image(systemName: device.symbolName(asInput: isInput))
                .symbolRenderingMode(.hierarchical)
                .frame(width: 20)
            Text(device.name)
                .font(.itemName)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 4)
            Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary)
        }
        .opacity(isConnected ? 1 : 0.5)
        .padding(.vertical, 2)
        .help(isConnected ? device.name : "\(device.name) is not connected")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(device.name)
        .accessibilityValue("Priority \(index + 1) of \(devices.count)\(isConnected ? "" : ", not connected")")
        // Dragging is not available to VoiceOver.
        .accessibilityActions {
            if index > 0 { Button("Move Up") { swap(index, index - 1) } }
            if index < devices.count - 1 { Button("Move Down") { swap(index, index + 1) } }
            if !isConnected { Button("Forget Device") { onForget(device) } }
        }
        .contextMenu {
            Button("Move Up") { swap(index, index - 1) }.disabled(index == 0)
            Button("Move Down") { swap(index, index + 1) }.disabled(index == devices.count - 1)
            if !isConnected {
                Divider()
                Button("Forget Device") { onForget(device) }
            }
        }
    }

    private func swap(_ first: Int, _ second: Int) {
        var reordered = devices
        reordered.swapAt(first, second)
        onReorder(reordered)
    }
}
