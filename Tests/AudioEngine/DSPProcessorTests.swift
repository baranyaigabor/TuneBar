import CoreAudio
import Foundation
import Testing

/// Audio buffers with a chosen layout, for calling the render path as Core Audio would.
final class TestBuffers {
    let list: UnsafeMutableAudioBufferListPointer
    let frames: Int

    /// `layout` holds the channel count of each buffer: `[2]` is interleaved stereo, `[1, 1]` is planar.
    init(layout: [Int], frames: Int, fill: Float = 0) {
        self.frames = frames
        list = AudioBufferList.allocate(maximumBuffers: max(layout.count, 1))
        list.count = layout.count
        for (index, channels) in layout.enumerated() {
            let data = UnsafeMutablePointer<Float>.allocate(capacity: channels * frames)
            data.initialize(repeating: fill, count: channels * frames)
            list[index] = AudioBuffer(
                mNumberChannels: UInt32(channels),
                mDataByteSize: UInt32(channels * frames * MemoryLayout<Float>.size),
                mData: UnsafeMutableRawPointer(data)
            )
        }
    }

    deinit {
        for buffer in list { buffer.mData?.deallocate() }
        free(list.unsafeMutablePointer)
    }

    subscript(channel: Int, frame: Int) -> Float {
        get { let (data, index) = locate(channel, frame); return data[index] }
        set { let (data, index) = locate(channel, frame); data[index] = newValue }
    }

    func channel(_ channel: Int) -> [Float] { (0..<frames).map { self[channel, $0] } }

    func fill(_ channel: Int, _ value: (Int) -> Float) {
        for frame in 0..<frames { self[channel, frame] = value(frame) }
    }

    private func locate(_ channel: Int, _ frame: Int) -> (UnsafeMutablePointer<Float>, Int) {
        var remaining = channel
        for buffer in list {
            let channels = Int(buffer.mNumberChannels)
            if remaining < channels {
                return (buffer.mData!.assumingMemoryBound(to: Float.self), frame * channels + remaining)
            }
            remaining -= channels
        }
        fatalError("No channel \(channel)")
    }
}

@Suite struct DSPProcessorTests {
    private func sine(_ amplitude: Float) -> (Int) -> Float {
        { amplitude * sin(Float($0) * 2 * .pi * 440 / 48_000) }
    }

    /// Keeps both buffers alive during the call; `render` only sees raw pointers.
    private func render(_ processor: inout DSPProcessor, _ input: TestBuffers, _ output: TestBuffers) {
        withExtendedLifetime((input, output)) {
            processor.render(input: input.list.unsafePointer, output: output.list.unsafeMutablePointer)
        }
    }

    /// Renders until the ramps are done, then returns the output of the last buffer.
    private func settled(
        _ settings: AppAudioSettings,
        input: TestBuffers,
        outputLayout: [Int] = [2],
        options: DSPProcessor.Layout = .init()
    ) -> TestBuffers {
        let control = DSPControl(settings)
        defer { withExtendedLifetime(control) {} }
        var processor = DSPProcessor(control: control, layout: options)
        let output = TestBuffers(layout: outputLayout, frames: input.frames, fill: 9)
        for _ in 0..<4 { render(&processor, input, output) }
        return output
    }

    private func stereo(_ left: Float, _ right: Float, layout: [Int] = [2], frames: Int = 512) -> TestBuffers {
        let buffers = TestBuffers(layout: layout, frames: frames)
        buffers.fill(0) { _ in left }
        buffers.fill(1) { _ in right }
        return buffers
    }

    @Test(arguments: [[2], [1, 1]], [[2], [1, 1]])
    func quietSignalsPassUnchangedAtUnity(inputLayout: [Int], outputLayout: [Int]) {
        let input = TestBuffers(layout: inputLayout, frames: 700)
        input.fill(0, sine(0.5))
        input.fill(1, sine(-0.25))
        let output = settled(.neutral, input: input, outputLayout: outputLayout)
        #expect(output.channel(0) == input.channel(0))
        #expect(output.channel(1) == input.channel(1))
    }

    @Test(arguments: [Float(1), 1.5, 2])
    func outputNeverExceedsFullScale(volume: Float) {
        let input = TestBuffers(layout: [2], frames: 512)
        input.fill(0, sine(1))
        input.fill(1, sine(40))
        let output = settled(AppAudioSettings(volume: volume), input: input)
        for channel in 0...1 { #expect(output.channel(channel).allSatisfy { abs($0) <= 1 }) }
    }

    @Test func boostDoublesQuietSignals() {
        #expect(settled(AppAudioSettings(volume: 2), input: stereo(0.2, 0.3))[1, 100] == 0.6)
    }

    @Test func limiterIsMonotonicAndContinuous() {
        var previous = DSPProcessor.limited(-3, knee: 0.8)
        for step in -2_999...3_000 {
            let value = DSPProcessor.limited(Float(step) / 1_000, knee: 0.8)
            #expect(value >= previous && value - previous < 0.0011)
            previous = value
        }
        #expect(DSPProcessor.limited(0.79, knee: 0.8) == 0.79)
    }

    @Test func raisingTheVolumeIntoBoostDoesNotClick() {
        let control = DSPControl(AppAudioSettings(volume: 1))
        var processor = DSPProcessor(control: control)
        let input = TestBuffers(layout: [2], frames: 2_048, fill: 0.98)
        let output = TestBuffers(layout: [2], frames: 2_048)
        withExtendedLifetime((input, output, control)) {
            processor.render(input: input.list.unsafePointer, output: output.list.unsafeMutablePointer)
            var last = output[0, 2_047]
            control.update(AppAudioSettings(volume: 1.25))
            processor.render(input: input.list.unsafePointer, output: output.list.unsafeMutablePointer)
            var largest: Float = 0
            for sample in output.channel(0) {
                largest = max(largest, abs(sample - last))
                last = sample
            }
            #expect(largest < 0.002)
        }
    }

    @Test func balanceAttenuatesOnlyTheOppositeSide() {
        let left = settled(AppAudioSettings(balance: -1), input: stereo(0.5, 0.5))
        #expect(left[0, 0] == 0.5 && left[1, 0] == 0)
        let right = settled(AppAudioSettings(balance: 0.5), input: stereo(0.5, 0.5))
        #expect(right[0, 0] == 0.25 && right[1, 0] == 0.5)
    }

    @Test func monoAveragesBothSides() {
        let output = settled(AppAudioSettings(isMono: true), input: stereo(0.6, 0.2))
        #expect(abs(output[0, 0] - 0.4) < 1e-6 && output[0, 0] == output[1, 0])
    }

    @Test func changesAreRampedAndMuteReachesZero() {
        let control = DSPControl(.neutral)
        defer { withExtendedLifetime(control) {} }
        var processor = DSPProcessor(control: control)
        let input = stereo(0.5, 0.5, frames: 256)
        let output = TestBuffers(layout: [2], frames: 256)
        var samples: [Float] = []
        func run(_ count: Int) {
            for _ in 0..<count {
                render(&processor, input, output)
                samples += output.channel(0)
            }
        }
        run(4)
        control.update(AppAudioSettings(volume: 2, balance: 1))
        run(4)
        control.update(AppAudioSettings(isMuted: true))
        run(4)
        let largestStep = zip(samples, samples.dropFirst()).map { abs($1 - $0) }.max()!
        #expect(largestStep < 0.005)
        #expect(samples.suffix(256).allSatisfy { $0 == 0 })
    }

    @Test func startsSilentAndFadesIn() {
        let control = DSPControl(.neutral)
        defer { withExtendedLifetime(control) {} }
        var processor = DSPProcessor(control: control)
        let output = TestBuffers(layout: [2], frames: 64)
        render(&processor, stereo(0.5, 0.5, frames: 64), output)
        #expect(output[0, 0] == 0 && output[0, 63] > 0 && output[0, 63] < 0.1)
    }

    @Test(arguments: [Float.nan, .infinity, -.infinity, .greatestFiniteMagnitude])
    func badSamplesDoNotSpread(bad: Float) {
        let input = stereo(0.25, 0.25)
        input[0, 10] = bad
        let output = settled(AppAudioSettings(volume: 2, isMono: true), input: input)
        #expect(output.channel(0).allSatisfy { $0.isFinite && abs($0) <= 1 })
        #expect(output[0, 11] == 0.5)
    }

    @Test func badSettingsAreIgnored() {
        let output = settled(AppAudioSettings(volume: .nan, balance: .infinity), input: stereo(0.5, 0.5))
        #expect(output[0, 0] == 0.5 && output[1, 0] == 0.5)
    }

    @Test func monoInputFeedsBothSides() {
        let output = settled(.neutral, input: TestBuffers(layout: [1], frames: 512, fill: 0.5))
        #expect(output[0, 0] == 0.5 && output[1, 0] == 0.5)
    }

    @Test func monoDeviceGetsBothSides() {
        #expect(settled(.neutral, input: stereo(0.6, 0.2), outputLayout: [1])[0, 0] == 0.4)
    }

    @Test func multichannelDeviceUsesItsStereoPairOnly() {
        let output = settled(.neutral, input: stereo(0.1, 0.2), outputLayout: [4, 2], options: .init(left: 3, right: 4))
        #expect((0..<6).map { output[$0, 5] } == [0, 0, 0, 0.1, 0.2, 0])
    }

    @Test func invalidStereoPairFallsBackToTheFirstChannels() {
        let output = settled(.neutral, input: stereo(0.1, 0.2), options: .init(left: 8, right: 9))
        #expect(output[0, 0] == 0.1 && output[1, 0] == 0.2)
    }

    @Test func deviceInputsBeforeTheTapAreSkipped() {
        let input = TestBuffers(layout: [1, 2], frames: 512)
        input.fill(0) { _ in 0.9 }
        input.fill(1) { _ in 0.1 }
        input.fill(2) { _ in 0.2 }
        let output = settled(.neutral, input: input, options: .init(firstInputBuffer: 1))
        #expect(output[0, 0] == 0.1 && output[1, 0] == 0.2)
    }

    @Test func missingOrShortInputIsSilent() {
        let none = TestBuffers(layout: [], frames: 128)
        #expect(settled(.neutral, input: none).channel(0).allSatisfy { $0 == 0 })
        let disabled = stereo(0.5, 0.5, frames: 128)
        let data = disabled.list[0].mData
        disabled.list[0].mData = nil
        #expect(settled(.neutral, input: disabled).channel(1).allSatisfy { $0 == 0 })
        disabled.list[0].mData = data

        let control = DSPControl(.neutral)
        defer { withExtendedLifetime(control) {} }
        var processor = DSPProcessor(control: control)
        let short = stereo(0.5, 0.5, frames: 100)
        let output = TestBuffers(layout: [2], frames: 512, fill: 9)
        for _ in 0..<20 { render(&processor, short, output) }
        #expect(output[0, 99] == 0.5 && output[0, 100] == 0 && output[1, 511] == 0)
    }

    @Test func parametersMayChangeWhileAnotherThreadRenders() async {
        let control = DSPControl(.neutral)
        let rendering = Task.detached {
            var processor = DSPProcessor(control: control)
            let input = TestBuffers(layout: [2], frames: 128, fill: 0.9)
            let output = TestBuffers(layout: [2], frames: 128)
            var isBounded = true
            for _ in 0..<5_000 {
                withExtendedLifetime((control, input, output)) {
                    processor.render(input: input.list.unsafePointer, output: output.list.unsafeMutablePointer)
                }
                isBounded = isBounded && abs(output[0, 127]) <= 1 && abs(output[1, 0]) <= 1
            }
            return isBounded
        }
        for step in 0..<5_000 {
            control.update(AppAudioSettings(volume: Float(step % 200) / 100, isMuted: step % 7 == 0, isMono: step % 3 == 0))
        }
        #expect(await rendering.value)
    }

    @Test func renderingDoesNotAllocate() {
        let control = DSPControl(AppAudioSettings(volume: 2))
        defer { withExtendedLifetime(control) {} }
        var processor = DSPProcessor(control: control)
        let input = TestBuffers(layout: [2], frames: 1_024)
        input.fill(0, sine(1))
        input.fill(1, sine(1))
        input[1, 7] = .nan
        let output = TestBuffers(layout: [2], frames: 1_024)
        let settings = [AppAudioSettings(volume: 0.3, balance: 0.4), AppAudioSettings(volume: 2, isMono: true)]

        let inputList = input.list.unsafePointer
        let outputList = output.list.unsafeMutablePointer
        let allocations = AllocationCounter.count {
            // Not `for-in`: its range iterator allocates in unoptimised builds.
            var index = 0
            while index < 2_000 {
                control.update(settings[index % 2])
                processor.render(input: inputList, output: outputList)
                index += 1
            }
        }
        #expect(allocations == 0)
        // The counter itself must work, or the check above proves nothing.
        #expect(AllocationCounter.count { free(malloc(64)) } > 0)
    }
}
