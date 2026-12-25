import CoreAudio
import Foundation

/// What one tap has to cover. Volume, mute, balance and mono are not here: they never need a rebuild.
struct TapSpec: Equatable, Sendable {
    /// Sorted Core Audio process objects.
    var processes: [AudioObjectID]
    var deviceUID: String
    /// Raised to replace a session that broke although nothing else about it changed.
    var revision = 0
}

/// A property that changes when a session can no longer be trusted.
struct AudioWatch: Hashable, Sendable {
    var object: AudioObjectID
    var property: AudioProperty
}

/// A running tap. Used only on the `TapWorker` queue.
protocol TapSession: AnyObject {
    var watches: [AudioWatch] { get }
    func setProcesses(_ processes: [AudioObjectID]) throws
    /// An inactive session keeps the app captured but lets the output device sleep.
    func setActive(_ isActive: Bool) throws
    func close()
}

protocol TapFactory: Sendable {
    /// Leaves nothing behind when it throws, so the app stays audible.
    func open(_ spec: TapSpec, control: DSPControl, isActive: Bool) throws -> any TapSession
}

struct CoreAudioTapFactory: TapFactory {
    func open(_ spec: TapSpec, control: DSPControl, isActive: Bool) throws -> any TapSession {
        let session = CoreAudioTapSession(processes: spec.processes, control: control)
        do {
            try session.build(deviceUID: spec.deviceUID, isActive: isActive)
        } catch {
            session.close()
            throw error
        }
        return session
    }
}

/// A process tap and the private aggregate device that plays it on the target output.
private final class CoreAudioTapSession: TapSession {
    private let description: CATapDescription
    /// Keeps the parameters alive for as long as the IO thread can read them.
    private let control: DSPControl
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var aggregate = AudioObjectID(kAudioObjectUnknown)
    private var ioProc: AudioDeviceIOProcID?
    private var processor: UnsafeMutablePointer<DSPProcessor>?
    private(set) var watches: [AudioWatch] = []

    init(processes: [AudioObjectID], control: DSPControl) {
        self.control = control
        description = CATapDescription(stereoMixdownOfProcesses: processes)
        description.name = "TuneBar"
        description.isPrivate = true
    }

    func build(deviceUID: String, isActive: Bool) throws {
        guard let device = AudioObjectID.device(uid: deviceUID) else {
            throw CoreAudioError(operation: "find the output device", status: kAudioHardwareBadDeviceError)
        }
        // While this session is being built the app must stay audible, unless it is not playing anyway.
        description.muteBehavior = isActive ? .mutedWhenTapped : .muted
        try CoreAudioError.check(AudioHardwareCreateProcessTap(description, &tap), "create the tap")

        let format = tap.read(AudioProperty(kAudioTapPropertyFormat), initial: AudioStreamBasicDescription())
        guard let format, format.mFormatID == kAudioFormatLinearPCM, format.mBitsPerChannel == 32,
              format.mFormatFlags & kAudioFormatFlagIsFloat != 0 else {
            throw CoreAudioError(operation: "read the tap format", status: kAudioDeviceUnsupportedFormatError)
        }

        let composition = AggregateComposition.make(
            tapUID: description.uuid.uuidString, deviceUID: deviceUID,
            nested: device.readObject(AudioProperty(kAudioAggregateDevicePropertyComposition), as: NSDictionary.self) as? [String: Any]
        )
        try CoreAudioError.check(
            AudioHardwareCreateAggregateDevice(composition as CFDictionary, &aggregate), "create the aggregate device"
        )
        let inputStreams = try waitForStreams(deviceInputs: device.streamCount(kAudioObjectPropertyScopeInput))

        let stereo = device.readArray(
            AudioProperty(kAudioDevicePropertyPreferredChannelsForStereo, scope: kAudioObjectPropertyScopeOutput), of: UInt32(0)
        )
        var layout = DSPProcessor.Layout(firstInputBuffer: inputStreams - 1)
        if stereo.count == 2, stereo.allSatisfy({ $0 > 0 }) {
            layout.left = Int(stereo[0]) - 1
            layout.right = Int(stereo[1]) - 1
        }
        let processor = UnsafeMutablePointer<DSPProcessor>.allocate(capacity: 1)
        processor.initialize(to: DSPProcessor(control: control, layout: layout))
        self.processor = processor

        try CoreAudioError.check(AudioDeviceCreateIOProcID(aggregate, renderTap, processor, &ioProc), "create the IO proc")
        aggregate.disableInputStreams(before: inputStreams - 1, for: ioProc)
        if isActive {
            try CoreAudioError.check(AudioDeviceStart(aggregate, ioProc), "start the device")
            // From here on the app is only heard through us. "Muted when tapped" would let it through at its
            // original volume whenever the IO proc stops, for example when headphones are pulled out.
            description.muteBehavior = .muted
            try? tap.writeObject(AudioProperty(kAudioTapPropertyDescription), description)
        }

        watches = [
            AudioWatch(object: aggregate, property: AudioProperty(kAudioDevicePropertyIOStoppedAbnormally)),
            AudioWatch(object: device, property: AudioProperty(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeOutput)),
            AudioWatch(object: device, property: AudioProperty(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput)),
            AudioWatch(object: device, property: AudioProperty(kAudioAggregateDevicePropertyFullSubDeviceList))
        ].filter { $0.object.has($0.property) }
    }

    func setProcesses(_ processes: [AudioObjectID]) throws {
        description.processes = processes
        try tap.writeObject(AudioProperty(kAudioTapPropertyDescription), description)
    }

    func setActive(_ isActive: Bool) throws {
        if isActive {
            try CoreAudioError.check(AudioDeviceStart(aggregate, ioProc), "start the device")
        } else {
            try CoreAudioError.check(AudioDeviceStop(aggregate, ioProc), "stop the device")
        }
    }

    func close() {
        if let ioProc {
            AudioDeviceStop(aggregate, ioProc)
            AudioDeviceDestroyIOProcID(aggregate, ioProc)
        }
        if aggregate != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregate) }
        if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap) }
        // Last: until the calls above return, the IO thread may still be rendering.
        processor?.deinitialize(count: 1)
        processor?.deallocate()
        (ioProc, processor) = (nil, nil)
        (aggregate, tap) = (AudioObjectID(kAudioObjectUnknown), AudioObjectID(kAudioObjectUnknown))
    }

    /// A new aggregate device publishes its streams shortly after it is created. The tap's is the last input.
    /// Until it is there, the last input would be the output device's own microphone.
    private func waitForStreams(deviceInputs: Int) throws -> Int {
        for _ in 0..<100 {
            let inputs = aggregate.streamCount(kAudioObjectPropertyScopeInput)
            if inputs > deviceInputs, aggregate.streamCount(kAudioObjectPropertyScopeOutput) > 0 { return inputs }
            usleep(5_000)
        }
        throw CoreAudioError(operation: "read the aggregate device", status: kAudioHardwareNotReadyError)
    }
}

/// The real-time callback. Everything it touches was allocated before the device started.
private func renderTap(
    _: AudioObjectID, _: UnsafePointer<AudioTimeStamp>, input: UnsafePointer<AudioBufferList>,
    _: UnsafePointer<AudioTimeStamp>, output: UnsafeMutablePointer<AudioBufferList>,
    _: UnsafePointer<AudioTimeStamp>, context: UnsafeMutableRawPointer?
) -> OSStatus {
    context?.assumingMemoryBound(to: DSPProcessor.self).pointee.render(input: input, output: output)
    return noErr
}

enum AggregateComposition {
    /// - Parameter nested: The target's own composition when it is an aggregate or multi-output device.
    ///   Core Audio does not nest aggregates, so its members are used directly.
    static func make(tapUID: String, deviceUID: String, nested: [String: Any]?) -> [String: Any] {
        let members = nested?[kAudioAggregateDeviceSubDeviceListKey] as? [[String: Any]] ?? []
        let clock = nested?[kAudioAggregateDeviceMainSubDeviceKey] as? String
            ?? members.first?[kAudioSubDeviceUIDKey] as? String
        return [
            kAudioAggregateDeviceNameKey: "TuneBar",
            kAudioAggregateDeviceUIDKey: OwnedAggregate.makeUID(),
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: nested?[kAudioAggregateDeviceIsStackedKey] ?? false,
            kAudioAggregateDeviceMainSubDeviceKey: clock ?? deviceUID,
            kAudioAggregateDeviceSubDeviceListKey: members.isEmpty ? [[kAudioSubDeviceUIDKey: deviceUID]] : members,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: tapUID, kAudioSubTapDriftCompensationKey: true]]
        ]
    }
}

extension AudioObjectID {
    func streamCount(_ scope: AudioObjectPropertyScope) -> Int {
        readArray(AudioProperty(kAudioDevicePropertyStreams, scope: scope), of: AudioObjectID(0)).count
    }

    /// Keeps the output device's own microphone closed, which would otherwise run with the tap.
    func disableInputStreams(before firstUsed: Int, for ioProc: AudioDeviceIOProcID?) {
        guard firstUsed > 0, let ioProc else { return }
        let header = MemoryLayout<AudioHardwareIOProcStreamUsage>.offset(of: \.mStreamIsOn)!
        let size = header + (firstUsed + 1) * MemoryLayout<UInt32>.size
        let usage = UnsafeMutableRawPointer.allocate(
            byteCount: size, alignment: MemoryLayout<AudioHardwareIOProcStreamUsage>.alignment
        )
        defer { usage.deallocate() }
        memset(usage, 0, size)
        usage.storeBytes(of: unsafeBitCast(ioProc, to: UnsafeMutableRawPointer.self), as: UnsafeMutableRawPointer.self)
        let count = MemoryLayout<AudioHardwareIOProcStreamUsage>.offset(of: \.mNumberStreams)!
        usage.storeBytes(of: UInt32(firstUsed + 1), toByteOffset: count, as: UInt32.self)
        usage.storeBytes(of: 1, toByteOffset: header + firstUsed * MemoryLayout<UInt32>.size, as: UInt32.self)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyIOProcStreamUsage,
            mScope: kAudioObjectPropertyScopeInput, mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectSetPropertyData(self, &address, 0, nil, UInt32(size), usage)
    }
}
