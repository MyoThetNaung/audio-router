import Darwin
import Foundation

/// Ten-band peaking EQ. Filter state stays on the audio thread.
/// Band gains are read from a shared pointer the UI updates.
struct GraphicEQ {
    static let bandCount = 10
    static let frequencies: [Float] = [32, 64, 125, 250, 500, 1_000, 2_000, 4_000, 8_000, 16_000]
    static let labels = ["32", "64", "125", "250", "500", "1k", "2k", "4k", "8k", "16k"]

    private var sampleRate: Float = 48_000
    private var appliedGains = [Float](repeating: 0, count: bandCount)
    private var coefficients = [Biquad](repeating: .identity, count: bandCount)
    private var left = [BiquadState](repeating: .init(), count: bandCount)
    private var right = [BiquadState](repeating: .init(), count: bandCount)
    private var bypass = true

    mutating func prepare(sampleRate: Float) {
        let rate = sampleRate > 1 ? sampleRate : 48_000
        guard abs(rate - self.sampleRate) > 0.5 else { return }
        self.sampleRate = rate
        appliedGains = [Float](repeating: .nan, count: Self.bandCount)
        left = [BiquadState](repeating: .init(), count: Self.bandCount)
        right = [BiquadState](repeating: .init(), count: Self.bandCount)
    }

    mutating func beginBuffer(gains: UnsafePointer<Int32>) {
        var changed = false
        var flat = true
        for index in 0..<Self.bandCount {
            let gain = Float(bitPattern: UInt32(bitPattern: gains[index]))
            if abs(gain) > 0.05 { flat = false }
            if abs(gain - appliedGains[index]) > 0.01 || appliedGains[index].isNaN {
                appliedGains[index] = gain
                changed = true
            }
        }
        bypass = flat
        guard changed, !flat else { return }
        for index in 0..<Self.bandCount {
            coefficients[index] = Biquad.peaking(
                frequency: Self.frequencies[index],
                gainDB: appliedGains[index],
                q: 1.41,
                sampleRate: sampleRate
            )
        }
    }

    mutating func process(_ leftSample: Float, _ rightSample: Float) -> (Float, Float) {
        if bypass { return (leftSample, rightSample) }
        var leftOut = leftSample
        var rightOut = rightSample
        for index in 0..<Self.bandCount {
            leftOut = coefficients[index].process(leftOut, state: &left[index])
            rightOut = coefficients[index].process(rightOut, state: &right[index])
        }
        return (leftOut, rightOut)
    }

    static func runChecks() -> [String] {
        var failures: [String] = []
        var eq = GraphicEQ()
        eq.prepare(sampleRate: 48_000)
        var flatBits = [Int32](repeating: Int32(bitPattern: Float(0).bitPattern), count: bandCount)
        let passed = flatBits.withUnsafeMutableBufferPointer { buffer -> Float in
            eq.beginBuffer(gains: buffer.baseAddress!)
            return eq.process(0.25, -0.5).0
        }
        if abs(passed - 0.25) > 0.0001 {
            failures.append("flat equalizer should leave the sample unchanged")
        }

        var boost = flatBits
        boost[5] = Int32(bitPattern: Float(12).bitPattern)
        var peak: Float = 0
        boost.withUnsafeMutableBufferPointer { buffer in
            eq.beginBuffer(gains: buffer.baseAddress!)
            let step = 2 * Float.pi * 1_000 / 48_000
            for frame in 0..<4_000 {
                let sample = sinf(step * Float(frame)) * 0.1
                let output = eq.process(sample, sample).0
                if frame > 2_000 { peak = max(peak, abs(output)) }
            }
        }
        if peak < 0.25 {
            failures.append("1 kHz boost should raise a 1 kHz tone")
        }
        return failures
    }
}

/// Stable gain storage for one speaker. The audio thread only reads the pointers.
final class OutputEQBox {
    let gainBits: UnsafeMutablePointer<Int32>
    let enabledBits: UnsafeMutablePointer<Int32>
    let volumeBits: UnsafeMutablePointer<Int32>

    init() {
        gainBits = .allocate(capacity: GraphicEQ.bandCount)
        gainBits.initialize(repeating: Int32(bitPattern: Float(0).bitPattern), count: GraphicEQ.bandCount)
        enabledBits = .allocate(capacity: 1)
        enabledBits.initialize(to: 1)
        volumeBits = .allocate(capacity: 1)
        volumeBits.initialize(to: Int32(bitPattern: Float(1).bitPattern))
    }

    func setVolume(_ volume: Float) {
        let clamped = min(max(volume, 0), 1)
        volumeBits.pointee = Int32(bitPattern: clamped.bitPattern)
    }

    func apply(_ saved: SavedOutputEQ) {
        enabledBits.pointee = saved.enabled ? 1 : 0
        for index in 0..<GraphicEQ.bandCount {
            let gain = Float(index < saved.bands.count ? saved.bands[index] : 0)
            gainBits[index] = Int32(bitPattern: min(max(gain, -12), 12).bitPattern)
        }
    }
}

enum OutputEQMemory {
    private static let lock = NSLock()
    private static var boxes: [String: OutputEQBox] = [:]

    static func box(for deviceUID: String) -> OutputEQBox {
        lock.lock()
        defer { lock.unlock() }
        if let box = boxes[deviceUID] { return box }
        let box = OutputEQBox()
        boxes[deviceUID] = box
        return box
    }
}

private struct Biquad {
    var b0: Float = 1
    var b1: Float = 0
    var b2: Float = 0
    var a1: Float = 0
    var a2: Float = 0

    static let identity = Biquad()

    static func peaking(frequency: Float, gainDB: Float, q: Float, sampleRate: Float) -> Biquad {
        if abs(gainDB) < 0.05 || sampleRate < 1 || frequency <= 0 { return .identity }
        let amplitude = powf(10, gainDB / 40)
        let omega = 2 * Float.pi * frequency / sampleRate
        let sine = sinf(omega)
        let cosine = cosf(omega)
        let alpha = sine / (2 * q)
        let a0 = 1 + alpha / amplitude
        guard a0 != 0 else { return .identity }
        return Biquad(
            b0: (1 + alpha * amplitude) / a0,
            b1: (-2 * cosine) / a0,
            b2: (1 - alpha * amplitude) / a0,
            a1: (-2 * cosine) / a0,
            a2: (1 - alpha / amplitude) / a0
        )
    }

    func process(_ sample: Float, state: inout BiquadState) -> Float {
        let output = b0 * sample + b1 * state.x1 + b2 * state.x2 - a1 * state.y1 - a2 * state.y2
        state.x2 = state.x1
        state.x1 = sample
        guard output.isFinite else {
            state = .init()
            return sample
        }
        state.y2 = state.y1
        state.y1 = output
        return output
    }
}

private struct BiquadState {
    var x1: Float = 0
    var x2: Float = 0
    var y1: Float = 0
    var y2: Float = 0
}
