import Accelerate
import CoreAudio
import Synchronization

/// Values the main actor writes and the IO thread reads. Floats are stored as bit patterns.
struct DSPParameters: ~Copyable {
    let volume = Atomic<UInt32>(Float(1).bitPattern)
    let balance = Atomic<UInt32>(0)
    let isMono = Atomic<Bool>(false)
    let isMuted = Atomic<Bool>(false)
}

/// Owns the shared parameters. Must outlive every `DSPProcessor` made from it.
final class DSPControl: @unchecked Sendable {
    // The IO thread gets this pointer instead of the object, so rendering never retains anything.
    fileprivate let parameters = UnsafeMutablePointer<DSPParameters>.allocate(capacity: 1)

    init(_ settings: AppAudioSettings = .neutral) {
        parameters.initialize(to: DSPParameters())
        update(settings)
    }

    deinit {
        parameters.deinitialize(count: 1)
        parameters.deallocate()
    }

    func update(_ settings: AppAudioSettings) {
        let settings = settings.clamped
        parameters.pointee.volume.store(settings.volume.bitPattern, ordering: .relaxed)
        parameters.pointee.balance.store(settings.balance.bitPattern, ordering: .relaxed)
        parameters.pointee.isMono.store(settings.isMono, ordering: .relaxed)
        parameters.pointee.isMuted.store(settings.isMuted, ordering: .relaxed)
    }
}

/// Volume, balance, mono and mute as one stereo matrix, so a single ramp covers every change.
private struct StereoMatrix: Equatable {
    static var silent: StereoMatrix { StereoMatrix(ll: 0, rl: 0, lr: 0, rr: 0) }

    /// `rl` is how much of the right input goes to the left output.
    var ll, rl, lr, rr: Float

    init(ll: Float, rl: Float, lr: Float, rr: Float) {
        (self.ll, self.rl, self.lr, self.rr) = (ll, rl, lr, rr)
    }

    init(_ parameters: UnsafeMutablePointer<DSPParameters>) {
        guard !parameters.pointee.isMuted.load(ordering: .relaxed) else {
            self = .silent
            return
        }
        let volume = Float(bitPattern: parameters.pointee.volume.load(ordering: .relaxed))
        let balance = Float(bitPattern: parameters.pointee.balance.load(ordering: .relaxed))
        let left = volume * min(1, 1 - balance)
        let right = volume * min(1, 1 + balance)
        if parameters.pointee.isMono.load(ordering: .relaxed) {
            self.init(ll: left / 2, rl: left / 2, lr: right / 2, rr: right / 2)
        } else {
            self.init(ll: left, rl: 0, lr: 0, rr: right)
        }
    }

    var peakGain: Float { max(ll + rl, lr + rr) }
}

/// The per-app signal chain. Lives on the IO thread: `render` does not allocate, lock or retain.
struct DSPProcessor: ~Copyable {
    /// Where the audio sits in the device's buffers.
    struct Layout {
        /// Buffers before this one belong to the output device's own inputs.
        var firstInputBuffer = 0
        /// Zero-based output channels for the left and right signal.
        var left = 0
        var right = 1
    }

    // Computed, because a stored global would be initialised through a lock.
    private static var chunkFrames: Int { 512 }
    /// About 10 ms, so small device buffers do not turn a change into a click.
    private static var rampFrames: Int { 480 }

    private let parameters: UnsafeMutablePointer<DSPParameters>
    private let layout: Layout
    private let scratch: UnsafeMutablePointer<Float>
    // Starts silent, so a new tap fades in.
    private var current = StereoMatrix.silent
    private var target = StereoMatrix.silent
    private var step = StereoMatrix.silent
    private var rampRemaining = 0

    init(control: DSPControl, layout: Layout = Layout()) {
        parameters = control.parameters
        self.layout = layout
        scratch = .allocate(capacity: 4 * Self.chunkFrames)
        scratch.initialize(repeating: 0, count: 4 * Self.chunkFrames)
    }

    deinit { scratch.deallocate() }

    mutating func render(input: UnsafePointer<AudioBufferList>, output: UnsafeMutablePointer<AudioBufferList>) {
        let destination = ChannelMap(output, firstBuffer: 0)
        destination.clear()
        let source = ChannelMap(UnsafeMutablePointer(mutating: input), firstBuffer: layout.firstInputBuffer)
        guard source.channelCount > 0, destination.channelCount > 0 else { return }

        let inLeft = source.channel(0)
        let inRight = source.channelCount > 1 ? source.channel(1) : inLeft
        let isMonoDevice = destination.channelCount == 1
        let pairIsValid = max(layout.left, layout.right) < destination.channelCount
        let outLeft = destination.channel(isMonoDevice ? 0 : pairIsValid ? layout.left : 0)
        let outRight = isMonoDevice ? outLeft : destination.channel(pairIsValid ? layout.right : 1)
        guard let leftIn = inLeft.data, let rightIn = inRight.data,
              let leftOut = outLeft.data, let rightOut = outRight.data else { return }

        retarget()
        let frames = min(min(inLeft.frames, inRight.frames), min(outLeft.frames, outRight.frames))
        let sourceLeft = scratch
        let sourceRight = scratch + Self.chunkFrames
        let mixedLeft = scratch + 2 * Self.chunkFrames
        let mixedRight = scratch + 3 * Self.chunkFrames

        var offset = 0
        while offset < frames {
            var count = min(Self.chunkFrames, frames - offset)
            if rampRemaining > 0 { count = min(count, rampRemaining) }

            Self.copy(leftIn + offset * inLeft.stride, inLeft.stride, to: sourceLeft, 1, count)
            Self.copy(rightIn + offset * inRight.stride, inRight.stride, to: sourceRight, 1, count)
            Self.sanitize(sourceLeft, count)
            Self.sanitize(sourceRight, count)

            // The knee follows the ramped gain; a sudden change of its own would be a click.
            let knee = Self.knee(for: current.peakGain)
            mix(sourceLeft, sourceRight, mixedLeft, mixedRight, count)
            let nextKnee = Self.knee(for: current.peakGain)
            Self.limit(mixedLeft, count, from: knee, to: nextKnee)
            Self.limit(mixedRight, count, from: knee, to: nextKnee)

            if isMonoDevice {
                var half: Float = 0.5
                vDSP_vasm(mixedLeft, 1, mixedRight, 1, &half, mixedLeft, 1, vDSP_Length(count))
            } else {
                Self.copy(mixedRight, 1, to: rightOut + offset * outRight.stride, outRight.stride, count)
            }
            Self.copy(mixedLeft, 1, to: leftOut + offset * outLeft.stride, outLeft.stride, count)
            offset += count
        }
    }

    // MARK: Gain

    private mutating func retarget() {
        let wanted = StereoMatrix(parameters)
        guard wanted != target else { return }
        target = wanted
        rampRemaining = Self.rampFrames
        let scale = 1 / Float(Self.rampFrames)
        step.ll = (target.ll - current.ll) * scale
        step.rl = (target.rl - current.rl) * scale
        step.lr = (target.lr - current.lr) * scale
        step.rr = (target.rr - current.rr) * scale
    }

    private mutating func mix(
        _ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>,
        _ mixedLeft: UnsafeMutablePointer<Float>, _ mixedRight: UnsafeMutablePointer<Float>, _ count: Int
    ) {
        let length = vDSP_Length(count)
        var gain = current
        guard rampRemaining > 0 else {
            vDSP_vsmsma(left, 1, &gain.ll, right, 1, &gain.rl, mixedLeft, 1, length)
            vDSP_vsmsma(left, 1, &gain.lr, right, 1, &gain.rr, mixedRight, 1, length)
            return
        }
        var step = step
        vDSP_vclr(mixedLeft, 1, length)
        vDSP_vclr(mixedRight, 1, length)
        // Each call advances its start value to where the next chunk continues.
        vDSP_vrampmuladd(left, 1, &gain.ll, &step.ll, mixedLeft, 1, length)
        vDSP_vrampmuladd(right, 1, &gain.rl, &step.rl, mixedLeft, 1, length)
        vDSP_vrampmuladd(left, 1, &gain.lr, &step.lr, mixedRight, 1, length)
        vDSP_vrampmuladd(right, 1, &gain.rr, &step.rr, mixedRight, 1, length)
        rampRemaining -= count
        // Land exactly on the target, so mute is true silence and unity is bit-exact.
        current = rampRemaining == 0 ? target : gain
    }

    // MARK: Limiter

    /// Full-scale music at unity should stay untouched, so the knee only drops as boost is applied.
    private static func knee(for gain: Float) -> Float {
        0.995 - 0.195 * min(max((gain - 1) * 4, 0), 1)
    }

    /// Linear up to `knee`, then a `tanh` curve that approaches full scale.
    static func limited(_ sample: Float, knee: Float) -> Float {
        let magnitude = abs(sample)
        guard magnitude > knee else { return sample }
        let room = 1 - knee
        let shaped = min(knee + room * tanhf((magnitude - knee) / room), 1)
        return sample < 0 ? -shaped : shaped
    }

    private static func limit(_ samples: UnsafeMutablePointer<Float>, _ count: Int, from knee: Float, to nextKnee: Float) {
        var peak: Float = 0
        vDSP_maxmgv(samples, 1, &peak, vDSP_Length(count))
        guard peak > min(knee, nextKnee) else { return }
        let step = (nextKnee - knee) / Float(count)
        var index = 0
        while index < count {
            samples[index] = limited(samples[index], knee: knee + step * Float(index))
            index += 1
        }
    }

    // MARK: Buffers

    /// Replaces NaN and infinity, which would otherwise reach the speakers or poison the ramp.
    private static func sanitize(_ samples: UnsafeMutablePointer<Float>, _ count: Int) {
        var energy: Float = 0
        vDSP_svesq(samples, 1, &energy, vDSP_Length(count))
        guard !energy.isFinite else { return }
        var index = 0
        while index < count {
            let sample = samples[index]
            samples[index] = sample.isFinite ? min(max(sample, -1_000), 1_000) : 0
            index += 1
        }
    }

    private static func copy(
        _ source: UnsafeMutablePointer<Float>, _ sourceStride: Int,
        to destination: UnsafeMutablePointer<Float>, _ destinationStride: Int, _ count: Int
    ) {
        vDSP_mmov(source, destination, 1, vDSP_Length(count), vDSP_Length(sourceStride), vDSP_Length(destinationStride))
    }
}

/// Numbers the channels of a buffer list from zero, whether they are interleaved or not.
struct ChannelMap {
    struct Channel {
        var data: UnsafeMutablePointer<Float>?
        var stride = 1
        var frames = 0
    }

    private let buffers: UnsafeMutablePointer<AudioBuffer>
    private let bufferCount: Int
    let channelCount: Int

    init(_ list: UnsafeMutablePointer<AudioBufferList>, firstBuffer: Int) {
        // `mBuffers` is the trailing member. `UnsafeMutableAudioBufferListPointer` would do, but its
        // collection accessors may allocate in unoptimised builds.
        let offset = MemoryLayout<AudioBufferList>.size - MemoryLayout<AudioBuffer>.size
        buffers = (UnsafeMutableRawPointer(list) + offset).assumingMemoryBound(to: AudioBuffer.self) + firstBuffer
        bufferCount = max(Int(list.pointee.mNumberBuffers) - firstBuffer, 0)
        var channels = 0
        var index = 0
        while index < bufferCount {
            channels += Int(buffers[index].mNumberChannels)
            index += 1
        }
        channelCount = channels
    }

    func channel(_ number: Int) -> Channel {
        var remaining = number
        var index = 0
        while index < bufferCount {
            let buffer = buffers[index]
            let channels = Int(buffer.mNumberChannels)
            if remaining < channels {
                guard let data = buffer.mData else { return Channel() }
                return Channel(
                    data: data.assumingMemoryBound(to: Float.self) + remaining,
                    stride: channels,
                    frames: Int(buffer.mDataByteSize) / (channels * MemoryLayout<Float>.size)
                )
            }
            remaining -= channels
            index += 1
        }
        return Channel()
    }

    func clear() {
        var index = 0
        while index < bufferCount {
            if let data = buffers[index].mData { memset(data, 0, Int(buffers[index].mDataByteSize)) }
            index += 1
        }
    }
}
