import Accelerate
import AVFoundation
import CoreAudio
import Observation
import Synchronization

/// The microphone as the meter sees it.
@MainActor
protocol InputCapturing: AnyObject {
    /// `nil` until the user has decided.
    var isPermitted: Bool? { get }
    func requestPermission(_ completion: @escaping @MainActor () -> Void)
    /// Follows the default input until `stop()`.
    func start()
    func stop()
    /// True while the input is left closed because opening it would do harm.
    var isWaiting: Bool { get }
    /// The highest level since the last call.
    func takeLevel() -> InputLevel
}

/// Peak and RMS of the default input, measured only between `start()` and `stop()`.
@MainActor @Observable
final class InputMeterManager: InputMetering {
    private(set) var level = InputLevel.silent
    private(set) var status = InputMeterStatus.off

    @ObservationIgnored private let capture: any InputCapturing
    @ObservationIgnored private let interval: Duration
    @ObservationIgnored private var isStarted = false
    @ObservationIgnored private var updates: Task<Void, Never>?

    convenience init() { self.init(capture: CoreAudioInputCapture()) }

    /// - Parameter interval: Time between UI updates; the default gives about 30 per second.
    init(capture: any InputCapturing, interval: Duration = .milliseconds(33)) {
        self.capture = capture
        self.interval = interval
    }

    func start() {
        guard !isStarted else { return }
        isStarted = true
        if capture.isPermitted == nil {
            capture.requestPermission { [weak self] in self?.begin() }
        } else {
            begin()
        }
    }

    func stop() {
        isStarted = false
        status = .off
        guard let updates else { return }
        updates.cancel()
        self.updates = nil
        capture.stop()
        level = .silent
    }

    private func begin() {
        guard isStarted, updates == nil else { return }
        guard capture.isPermitted == true else {
            status = .denied
            return
        }
        capture.start()
        status = capture.isWaiting ? .waiting : .measuring
        updates = Task { [weak self, interval] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled, let self else { return }
                let next = Self.smoothed(level, toward: capture.takeLevel())
                if next != level { level = next }
                let status = capture.isWaiting ? InputMeterStatus.waiting : .measuring
                if status != self.status { self.status = status }
            }
        }
    }

    /// Rises at once and falls gradually, like a hardware meter.
    static func smoothed(_ current: InputLevel, toward measured: InputLevel) -> InputLevel {
        func step(_ current: Float, _ measured: Float) -> Float {
            let measured = measured.isFinite ? min(max(measured, 0), 1) : 0
            let value = max(measured, current * 0.8)
            return value < 0.001 ? 0 : value
        }
        return InputLevel(peak: step(current.peak, measured.peak), rms: step(current.rms, measured.rms))
    }
}

/// Collects levels on the IO thread for the main actor to pick up.
struct LevelAccumulator: ~Copyable {
    private let peak = Atomic<UInt32>(0)
    private let rms = Atomic<UInt32>(0)

    /// Real-time safe.
    func record(_ input: UnsafePointer<AudioBufferList>) {
        let map = ChannelMap(UnsafeMutablePointer(mutating: input), firstBuffer: 0)
        var loudest: Float = 0
        var energy: Float = 0
        var index = 0
        while index < map.channelCount {
            let channel = map.channel(index)
            if let data = channel.data, channel.frames > 0 {
                var channelPeak: Float = 0
                var channelEnergy: Float = 0
                vDSP_maxmgv(data, channel.stride, &channelPeak, vDSP_Length(channel.frames))
                vDSP_measqv(data, channel.stride, &channelEnergy, vDSP_Length(channel.frames))
                loudest = max(loudest, channelPeak)
                energy = max(energy, channelEnergy)
            }
            index += 1
        }
        Self.raise(peak, to: loudest)
        Self.raise(rms, to: energy.squareRoot())
    }

    func take() -> InputLevel {
        InputLevel(
            peak: Float(bitPattern: peak.exchange(0, ordering: .relaxed)),
            rms: Float(bitPattern: rms.exchange(0, ordering: .relaxed))
        )
    }

    private static func raise(_ value: borrowing Atomic<UInt32>, to level: Float) {
        if level > Float(bitPattern: value.load(ordering: .relaxed)) { value.store(level.bitPattern, ordering: .relaxed) }
    }
}

@MainActor
final class CoreAudioInputCapture: InputCapturing {
    private let session = InputSession()
    private var systemListeners: [PropertyListener] = []
    private var usageListener: PropertyListener?
    private var usageCheck: Task<Void, Never>?
    private(set) var isWaiting = false

    var isPermitted: Bool? {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: true
        case .notDetermined: nil
        default: false
        }
    }

    func requestPermission(_ completion: @escaping @MainActor () -> Void) {
        AVCaptureDevice.requestAccess(for: .audio) { @Sendable _ in
            DispatchQueue.main.async { completion() }
        }
    }

    func start() {
        systemListeners = [
            PropertyListener(.system, AudioProperty(kAudioHardwarePropertyDefaultInputDevice)) { [weak self] in self?.follow() },
            PropertyListener(.system, AudioProperty(kAudioHardwarePropertyServiceRestarted)) { [weak self] in
                // The new server knows neither our listeners nor our IO proc.
                self?.stop()
                self?.start()
            }
        ]
        follow()
    }

    func stop() {
        systemListeners.forEach { $0.cancel() }
        systemListeners = []
        stopWatchingUsage()
        isWaiting = false
        session.move(to: nil)
    }

    func takeLevel() -> InputLevel { session.takeLevel() }

    /// Opening a Bluetooth microphone switches the headset to low-quality call audio. Showing a meter is
    /// not worth that, so a Bluetooth input is metered only once another app is already using it.
    static func mayOpen(transport: AudioTransport, isInUse: Bool) -> Bool {
        transport != .bluetooth || isInUse
    }

    private func stopWatchingUsage() {
        usageListener?.cancel()
        usageListener = nil
        usageCheck?.cancel()
        usageCheck = nil
    }

    private func follow() {
        stopWatchingUsage()
        isWaiting = false
        let input = AudioObjectID.system.read(AudioProperty(kAudioHardwarePropertyDefaultInputDevice), initial: AudioObjectID(0))
        guard let input, input != kAudioObjectUnknown else {
            session.move(to: nil)
            return
        }
        let inUse = AudioProperty(kAudioDevicePropertyDeviceIsRunningSomewhere)
        let transport = input.transport
        guard Self.mayOpen(transport: transport, isInUse: transport == .bluetooth && Self.isAnotherAppRecording()) else {
            isWaiting = true
            session.move(to: nil)
            usageListener = PropertyListener(input, inUse) { [weak self] in self?.follow() }
            return
        }
        session.move(to: input)
        if transport == .bluetooth { closeWhenUnused() }
    }

    /// Our own IO proc keeps the device "in use", so only asking the other processes tells when a call ended.
    /// Runs only while the popover is open and a Bluetooth microphone is metered.
    private func closeWhenUnused() {
        usageCheck = Task { [weak self] in
            repeat {
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
            } while Self.isAnotherAppRecording()
            self?.follow()
        }
    }

    private static func isAnotherAppRecording() -> Bool {
        AudioObjectID.system.readArray(AudioProperty(kAudioHardwarePropertyProcessObjectList), of: AudioObjectID(0)).contains {
            $0.readFlag(AudioProperty(kAudioProcessPropertyIsRunningInput)) == true
                && $0.read(AudioProperty(kAudioProcessPropertyPID), initial: pid_t(0)) != getpid()
        }
    }
}

/// The IO proc on one input device. Devices are opened and closed off the main thread.
private final class InputSession: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.baranyaigabor.tunebar.meter", qos: .userInitiated)
    private let accumulator = UnsafeMutablePointer<LevelAccumulator>.allocate(capacity: 1)
    // Only touched on `queue`.
    private var device: AudioObjectID?
    private var ioProc: AudioDeviceIOProcID?

    init() { accumulator.initialize(to: LevelAccumulator()) }

    deinit {
        close()
        accumulator.deinitialize(count: 1)
        accumulator.deallocate()
    }

    func takeLevel() -> InputLevel { accumulator.pointee.take() }

    func move(to next: AudioObjectID?) {
        queue.async {
            guard next != self.device else { return }
            self.close()
            _ = self.accumulator.pointee.take()
            guard let next else { return }
            self.device = next
            guard AudioDeviceCreateIOProcID(next, measureInput, self.accumulator, &self.ioProc) == noErr,
                  AudioDeviceStart(next, self.ioProc) == noErr else {
                self.close()
                return
            }
        }
    }

    private func close() {
        if let device, let ioProc {
            AudioDeviceStop(device, ioProc)
            AudioDeviceDestroyIOProcID(device, ioProc)
        }
        (device, ioProc) = (nil, nil)
    }
}

/// The real-time callback.
private func measureInput(
    _: AudioObjectID, _: UnsafePointer<AudioTimeStamp>, input: UnsafePointer<AudioBufferList>,
    _: UnsafePointer<AudioTimeStamp>, _: UnsafeMutablePointer<AudioBufferList>,
    _: UnsafePointer<AudioTimeStamp>, context: UnsafeMutableRawPointer?
) -> OSStatus {
    context?.assumingMemoryBound(to: LevelAccumulator.self).pointee.record(input)
    return noErr
}
