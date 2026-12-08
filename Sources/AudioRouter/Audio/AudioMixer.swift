import CoreAudio
import Darwin
import Foundation

/// Copies a stereo process-tap onto an output device inside one IOProc.
/// Channel maps are plain integers so the audio thread never allocates.
struct AudioMixer {
    struct ChannelMap: Equatable {
        var bufferIndex: Int
        var channelIndex: Int
        var channelCount: Int
    }

    struct Plan: Equatable {
        var tapLeft: ChannelMap
        var tapRight: ChannelMap
        var outLeft: ChannelMap
        var outRight: ChannelMap?
    }

    static func makePlan(
        inputBuffers: [AudioBuffer],
        outputBuffers: [AudioBuffer],
        skipInputChannels: Int,
        outputLeft: Int,
        outputRight: Int
    ) -> Plan? {
        let inputChannels = flatten(inputBuffers)
        let outputChannels = flatten(outputBuffers)
        let skip = min(max(skipInputChannels, 0), inputChannels.count)
        let tapChannels = Array(inputChannels.dropFirst(skip))
        guard let tapLeft = tapChannels.first, !outputChannels.isEmpty else { return nil }
        let tapRight = tapChannels.count > 1 ? tapChannels[1] : tapLeft

        if outputChannels.count == 1 {
            return Plan(tapLeft: tapLeft, tapRight: tapRight, outLeft: outputChannels[0], outRight: nil)
        }

        let leftIndex = outputChannels.indices.contains(outputLeft) ? outputLeft : 0
        var rightIndex = outputChannels.indices.contains(outputRight) ? outputRight : min(1, outputChannels.count - 1)
        if rightIndex == leftIndex && outputChannels.count > 1 {
            rightIndex = leftIndex == 0 ? 1 : 0
        }
        return Plan(
            tapLeft: tapLeft,
            tapRight: tapRight,
            outLeft: outputChannels[leftIndex],
            outRight: outputChannels[rightIndex]
        )
    }

    /// One plan per output device. Channel counts are in aggregate subdevice order.
    static func playbackPlans(
        inputBuffers: [AudioBuffer],
        outputBuffers: [AudioBuffer],
        skipInputChannels: Int,
        outputChannelCounts: [Int]
    ) -> [Plan]? {
        guard let probe = makePlan(
            inputBuffers: inputBuffers,
            outputBuffers: outputBuffers,
            skipInputChannels: skipInputChannels,
            outputLeft: 0,
            outputRight: 1
        ) else { return nil }
        let channels = flatten(outputBuffers)
        var cursor = 0
        var plans: [Plan] = []
        for count in outputChannelCounts where count > 0 && cursor < channels.count {
            let available = min(count, channels.count - cursor)
            let left = channels[cursor]
            let right: ChannelMap? = available > 1 ? channels[cursor + 1] : nil
            plans.append(Plan(
                tapLeft: probe.tapLeft,
                tapRight: probe.tapRight,
                outLeft: left,
                outRight: right
            ))
            cursor += available
        }
        return plans.isEmpty ? nil : plans
    }

    /// Returns the peak absolute tap sample before gain is applied.
    static func render(
        input: UnsafePointer<AudioBufferList>,
        output: UnsafeMutablePointer<AudioBufferList>,
        plan: Plan,
        gain: Float,
        eq: UnsafeMutablePointer<GraphicEQ>? = nil,
        eqGains: UnsafePointer<Int32>? = nil,
        eqEnabled: Bool = false
    ) -> Float {
        let inputList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        let outputList = UnsafeMutableAudioBufferListPointer(output)
        guard let tapLeft = samples(in: inputList, map: plan.tapLeft),
              let tapRight = samples(in: inputList, map: plan.tapRight),
              let outLeft = samples(in: outputList, map: plan.outLeft) else {
            return 0
        }

        if eqEnabled, let eq, let eqGains {
            eq.pointee.beginBuffer(gains: eqGains)
        }
        if let outRightMap = plan.outRight, let outRight = samples(in: outputList, map: outRightMap) {
            let frames = min(tapLeft.frames, tapRight.frames, outLeft.frames, outRight.frames)
            var peak: Float = 0
            for index in 0..<frames {
                var left = tapLeft.base[index * tapLeft.stride]
                var right = tapRight.base[index * tapRight.stride]
                peak = max(peak, abs(left), abs(right))
                if eqEnabled, let eq {
                    (left, right) = eq.pointee.process(left, right)
                }
                outLeft.base[index * outLeft.stride] = left * gain
                outRight.base[index * outRight.stride] = right * gain
            }
            return peak
        }

        let frames = min(tapLeft.frames, tapRight.frames, outLeft.frames)
        var peak: Float = 0
        for index in 0..<frames {
            var left = tapLeft.base[index * tapLeft.stride]
            var right = tapRight.base[index * tapRight.stride]
            peak = max(peak, abs(left), abs(right))
            if eqEnabled, let eq {
                (left, right) = eq.pointee.process(left, right)
            }
            outLeft.base[index * outLeft.stride] = (left + right) * 0.5 * gain
        }
        return peak
    }

    static func runChecks() -> Int32 {
        var failures = GraphicEQ.runChecks()
        func expect(_ condition: Bool, _ message: String) {
            if !condition { failures.append(message) }
        }

        let skipped = makePlan(
            inputBuffers: [buffer(channels: 1), buffer(channels: 1), buffer(channels: 1)],
            outputBuffers: [buffer(channels: 1), buffer(channels: 1)],
            skipInputChannels: 1,
            outputLeft: 0,
            outputRight: 1
        )
        expect(skipped?.tapLeft.bufferIndex == 1, "tap left should skip the microphone buffer")
        expect(skipped?.tapRight.bufferIndex == 2, "tap right should be the third buffer")
        expect(skipped?.outRight?.bufferIndex == 1, "stereo output should use the second buffer")

        let mono = makePlan(
            inputBuffers: [buffer(channels: 2)],
            outputBuffers: [buffer(channels: 1)],
            skipInputChannels: 0,
            outputLeft: 0,
            outputRight: 1
        )
        expect(mono?.tapLeft.channelIndex == 0 && mono?.tapRight.channelIndex == 1, "interleaved tap channels")
        expect(mono?.outRight == nil, "mono output has one channel")
        expect(
            skipInputChannels(hardwareInputChannels: 1, aggregateInputChannels: 3, tapChannels: 2) == 1,
            "microphone channel is skipped when the tap is appended"
        )
        expect(
            skipInputChannels(hardwareInputChannels: 2, aggregateInputChannels: 2, tapChannels: 2) == 0,
            "tap-only input is not skipped"
        )

        var inputLeft: [Float] = [0.25, -0.5]
        var inputRight: [Float] = [0.125, 0.25]
        var outputLeft = [Float](repeating: 0, count: 2)
        var outputRight = [Float](repeating: 0, count: 2)
        let stereo = Plan(
            tapLeft: ChannelMap(bufferIndex: 0, channelIndex: 0, channelCount: 1),
            tapRight: ChannelMap(bufferIndex: 1, channelIndex: 0, channelCount: 1),
            outLeft: ChannelMap(bufferIndex: 0, channelIndex: 0, channelCount: 1),
            outRight: ChannelMap(bufferIndex: 1, channelIndex: 0, channelCount: 1)
        )
        let peak = inputLeft.withUnsafeMutableBufferPointer { left in
            inputRight.withUnsafeMutableBufferPointer { right in
                outputLeft.withUnsafeMutableBufferPointer { outLeft in
                    outputRight.withUnsafeMutableBufferPointer { outRight in
                        withAudioBufferList(buffers: [(1, left.baseAddress, 2), (1, right.baseAddress, 2)]) { inputList in
                            withAudioBufferList(buffers: [(1, outLeft.baseAddress, 2), (1, outRight.baseAddress, 2)]) { outputList in
                                render(input: inputList, output: outputList, plan: stereo, gain: 0.5)
                            }
                        }
                    }
                }
            }
        }
        expect(abs(peak - 0.5) < 0.0001, "peak should be the loudest tap sample")
        expect(abs(outputLeft[0] - 0.125) < 0.0001 && abs(outputLeft[1] - (-0.25)) < 0.0001, "left channel gain")
        expect(abs(outputRight[1] - 0.125) < 0.0001, "right channel gain")

        let fanOut = playbackPlans(
            inputBuffers: [buffer(channels: 2)],
            outputBuffers: [buffer(channels: 2), buffer(channels: 2)],
            skipInputChannels: 0,
            outputChannelCounts: [2, 2]
        )
        expect(fanOut?.count == 2, "two speakers get two playback plans")
        expect(fanOut?.first?.outLeft.bufferIndex == 0, "first speaker uses the first buffer")
        expect(fanOut?.last?.outLeft.bufferIndex == 1, "second speaker uses the second buffer")

        if failures.isEmpty {
            print("MIXER CHECKS OK")
            fflush(stdout)
            return 0
        }
        for failure in failures {
            print("MIXER CHECK FAIL: \(failure)")
        }
        fflush(stdout)
        return 1
    }

    static func skipInputChannels(hardwareInputChannels: Int, aggregateInputChannels: Int, tapChannels: Int) -> Int {
        if tapChannels <= 0 { return 0 }
        if aggregateInputChannels == hardwareInputChannels + tapChannels {
            return hardwareInputChannels
        }
        if aggregateInputChannels == tapChannels {
            return 0
        }
        if aggregateInputChannels > tapChannels {
            return aggregateInputChannels - tapChannels
        }
        return 0
    }

    private static func buffer(channels: UInt32) -> AudioBuffer {
        AudioBuffer(mNumberChannels: channels, mDataByteSize: 0, mData: nil)
    }

    private static func withAudioBufferList(
        buffers: [(UInt32, UnsafeMutablePointer<Float>?, Int)],
        body: (UnsafeMutablePointer<AudioBufferList>) -> Float
    ) -> Float {
        let count = buffers.count
        let size = MemoryLayout<AudioBufferList>.stride + max(0, count - 1) * MemoryLayout<AudioBuffer>.stride
        let raw = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        let list = raw.assumingMemoryBound(to: AudioBufferList.self)
        list.pointee.mNumberBuffers = UInt32(count)
        let audioBuffers = UnsafeMutableAudioBufferListPointer(list)
        for (index, buffer) in buffers.enumerated() {
            audioBuffers[index] = AudioBuffer(
                mNumberChannels: buffer.0,
                mDataByteSize: UInt32(MemoryLayout<Float>.stride * buffer.2 * Int(max(buffer.0, 1))),
                mData: buffer.1
            )
        }
        return body(list)
    }

    private struct SampleView {
        let base: UnsafeMutablePointer<Float>
        let stride: Int
        let frames: Int
    }

    private static func flatten(_ buffers: [AudioBuffer]) -> [ChannelMap] {
        var channels: [ChannelMap] = []
        for (index, buffer) in buffers.enumerated() {
            let count = Int(buffer.mNumberChannels)
            if count <= 1 {
                channels.append(ChannelMap(bufferIndex: index, channelIndex: 0, channelCount: 1))
            } else {
                for channel in 0..<count {
                    channels.append(ChannelMap(bufferIndex: index, channelIndex: channel, channelCount: count))
                }
            }
        }
        return channels
    }

    private static func samples(
        in list: UnsafeMutableAudioBufferListPointer,
        map: ChannelMap
    ) -> SampleView? {
        guard list.indices.contains(map.bufferIndex) else { return nil }
        let buffer = list[map.bufferIndex]
        guard let data = buffer.mData else { return nil }
        let channelCount = max(Int(buffer.mNumberChannels), 1)
        guard map.channelIndex >= 0, map.channelIndex < channelCount else { return nil }
        let bytesPerFrame = MemoryLayout<Float>.stride * channelCount
        guard bytesPerFrame > 0 else { return nil }
        let frames = Int(buffer.mDataByteSize) / bytesPerFrame
        guard frames > 0 else { return nil }
        let base = data.assumingMemoryBound(to: Float.self).advanced(by: map.channelIndex)
        return SampleView(base: base, stride: channelCount, frames: frames)
    }
}
