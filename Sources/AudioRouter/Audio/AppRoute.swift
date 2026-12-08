import CoreAudio
import Darwin
import Foundation

/// One app, one private process tap, played on every chosen speaker.
final class AppRoute {
    let bundleID: String
    let deviceUIDs: [String]
    private(set) var processIDs: [AudioObjectID]
    let startedAt = Date()
    private let restoreProcesses: Bool

    private var tapID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private var legs: [OutputLeg] = []
    private let gainBits = UnsafeMutablePointer<Int32>.allocate(capacity: 1)
    private let peakBits = UnsafeMutablePointer<Int32>.allocate(capacity: 1)
    private var running = false

    init(
        bundleID: String,
        processIDs: [AudioObjectID],
        deviceUIDs: [String],
        volume: Float,
        restoreProcesses: Bool = true
    ) {
        self.bundleID = bundleID
        self.processIDs = processIDs
        self.deviceUIDs = deviceUIDs
        self.restoreProcesses = restoreProcesses
        gainBits.initialize(to: Int32(bitPattern: Self.clampedGain(volume).bitPattern))
        peakBits.initialize(to: 0)
    }

    deinit {
        stop()
        gainBits.deinitialize(count: 1)
        gainBits.deallocate()
        peakBits.deinitialize(count: 1)
        peakBits.deallocate()
    }

    func updateVolume(_ volume: Float) {
        let bits = Int32(bitPattern: Self.clampedGain(volume).bitPattern)
        peakStore(gainBits, bits)
    }

    private static func clampedGain(_ volume: Float) -> Float {
        min(max(volume, 0), Float(SavedRoute.maximumVolume))
    }

    /// Peak absolute sample seen since the last call. Used to notice a denied capture permission.
    func takePeak() -> Float {
        Float(bitPattern: UInt32(bitPattern: atomicExchange(peakBits, 0)))
    }

    func start() throws {
        if running { return }
        guard !processIDs.isEmpty else {
            throw RouteError("No audio process is running for \(bundleID).")
        }
        let outputs = deviceUIDs.compactMap { DeviceList.device(uid: $0) }
        guard !outputs.isEmpty else {
            throw RouteError("The selected speaker is not connected.")
        }

        guard #available(macOS 14.2, *) else {
            throw RouteError("Audio Router needs macOS 14.2 or later.")
        }
        let description = Self.makeDescription(
            bundleID: bundleID,
            processIDs: processIDs,
            restoreProcesses: restoreProcesses
        )
        var createdTap = AudioObjectID(kAudioObjectUnknown)
        let tapStatus = AudioHardwareCreateProcessTap(description, &createdTap)
        guard tapStatus == noErr, createdTap != AudioObjectID(kAudioObjectUnknown) else {
            throw RouteError("Could not capture \(bundleID): \(tapStatus.audioRouterDescription).")
        }
        tapID = createdTap

        do {
            guard let tapUID = CoreAudioProperty.string(tapID, kAudioTapPropertyUID) else {
                throw RouteError("The audio tap did not return an identifier.")
            }
            let aggregateStatus = createAggregate(devices: outputs, tapUID: tapUID)
            guard aggregateStatus == noErr, aggregateID != AudioObjectID(kAudioObjectUnknown) else {
                throw RouteError("Could not open the speaker: \(aggregateStatus.audioRouterDescription).")
            }
            guard let playback = makeLegs(devices: outputs) else {
                throw RouteError("This speaker's audio format is not supported.")
            }
            let sampleRate = CoreAudioProperty.streamFormat(aggregateID, scope: kAudioObjectPropertyScopeOutput)?.mSampleRate ?? 48_000
            legs = playback.map { device, plan in
                let leg = OutputLeg(deviceUID: device.uid, plan: plan, eqBox: OutputEQMemory.box(for: device.uid))
                leg.equalizer.prepare(sampleRate: Float(sampleRate))
                return leg
            }
            try installIOProc()
            running = true
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        if aggregateID != AudioObjectID(kAudioObjectUnknown) {
            if let ioProcID {
                AudioDeviceStop(aggregateID, ioProcID)
                AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
                self.ioProcID = nil
            } else {
                AudioDeviceStop(aggregateID, nil)
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = AudioObjectID(kAudioObjectUnknown)
        }
        if tapID != AudioObjectID(kAudioObjectUnknown) {
            if #available(macOS 14.2, *) {
                AudioHardwareDestroyProcessTap(tapID)
            }
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
        legs = []
        running = false
    }

    private func createAggregate(devices: [OutputDevice], tapUID: String) -> OSStatus {
        guard let clock = devices.first else { return kAudioHardwareBadDeviceError }
        let subdevices: [[String: Any]] = devices.enumerated().map { index, device in
            var entry: [String: Any] = [kAudioSubDeviceUIDKey: device.uid]
            if index > 0 {
                entry[kAudioSubDeviceDriftCompensationKey] = 1
                entry[kAudioSubDeviceDriftCompensationQualityKey] = kAudioAggregateDriftCompensationHighQuality
            }
            return entry
        }
        let composition: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Audio Router \(bundleID)",
            kAudioAggregateDeviceUIDKey: "local.audiorouter.\(UUID().uuidString)",
            kAudioAggregateDeviceMainSubDeviceKey: clock.uid,
            kAudioAggregateDeviceIsPrivateKey: 1,
            kAudioAggregateDeviceIsStackedKey: 0,
            kAudioAggregateDeviceTapAutoStartKey: 0,
            kAudioAggregateDeviceSubDeviceListKey: subdevices,
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapUIDKey: tapUID,
                    kAudioSubTapDriftCompensationKey: 1,
                    kAudioSubTapDriftCompensationQualityKey: kAudioAggregateDriftCompensationHighQuality
                ]
            ]
        ]
        var aggregate = AudioObjectID(kAudioObjectUnknown)
        let status = AudioHardwareCreateAggregateDevice(composition as CFDictionary, &aggregate)
        if status == noErr {
            aggregateID = aggregate
        }
        return status
    }

    private func makeLegs(devices: [OutputDevice]) -> [(OutputDevice, AudioMixer.Plan)]? {
        if let format = CoreAudioProperty.streamFormat(aggregateID, scope: kAudioObjectPropertyScopeOutput),
           !Self.isFloat32(format) {
            return nil
        }
        let hardwareInputs = devices.reduce(0) { total, device in
            total + CoreAudioProperty.channelCount(
                CoreAudioProperty.streamBuffers(device.objectID, scope: kAudioObjectPropertyScopeInput)
            )
        }
        let aggregateInputs = CoreAudioProperty.streamBuffers(aggregateID, scope: kAudioObjectPropertyScopeInput)
        let aggregateOutputs = CoreAudioProperty.streamBuffers(aggregateID, scope: kAudioObjectPropertyScopeOutput)
        let tapChannels = Int(
            CoreAudioProperty.streamFormat(tapID, scope: kAudioObjectPropertyScopeGlobal)?.mChannelsPerFrame ?? 2
        )
        let skip = AudioMixer.skipInputChannels(
            hardwareInputChannels: hardwareInputs,
            aggregateInputChannels: CoreAudioProperty.channelCount(aggregateInputs),
            tapChannels: tapChannels
        )
        if devices.count == 1, let only = devices.first {
            let preferred = preferredStereoChannels()
            guard let plan = AudioMixer.makePlan(
                inputBuffers: aggregateInputs,
                outputBuffers: aggregateOutputs,
                skipInputChannels: skip,
                outputLeft: preferred.left,
                outputRight: preferred.right
            ) else { return nil }
            return [(only, plan)]
        }
        let counts = devices.map {
            CoreAudioProperty.channelCount(
                CoreAudioProperty.streamBuffers($0.objectID, scope: kAudioObjectPropertyScopeOutput)
            )
        }
        guard let plans = AudioMixer.playbackPlans(
            inputBuffers: aggregateInputs,
            outputBuffers: aggregateOutputs,
            skipInputChannels: skip,
            outputChannelCounts: counts
        ) else { return nil }
        return Array(zip(devices, plans))
    }

    private func preferredStereoChannels() -> (left: Int, right: Int) {
        var address = CoreAudioProperty.address(
            kAudioDevicePropertyPreferredChannelsForStereo,
            scope: kAudioObjectPropertyScopeOutput
        )
        var channels = [UInt32](repeating: 0, count: 2)
        var size = UInt32(MemoryLayout<UInt32>.stride * 2)
        let status = AudioObjectGetPropertyData(aggregateID, &address, 0, nil, &size, &channels)
        guard status == noErr, size >= UInt32(MemoryLayout<UInt32>.stride * 2) else {
            return (0, 1)
        }
        return (max(0, Int(channels[0]) &- 1), max(0, Int(channels[1]) &- 1))
    }

    private func installIOProc() throws {
        var created: AudioDeviceIOProcID?
        let context = Unmanaged.passUnretained(self).toOpaque()
        let status = AudioDeviceCreateIOProcID(aggregateID, Self.render, context, &created)
        guard status == noErr, let created else {
            throw RouteError("Could not start playback: \(status.audioRouterDescription).")
        }
        ioProcID = created
        let startStatus = AudioDeviceStart(aggregateID, created)
        guard startStatus == noErr else {
            throw RouteError("Could not start playback: \(startStatus.audioRouterDescription).")
        }
    }

    private static let render: AudioDeviceIOProc = { _, _, inputData, _, outputData, _, clientData in
        guard let clientData else { return noErr }
        let route = Unmanaged<AppRoute>.fromOpaque(clientData).takeUnretainedValue()
        guard !route.legs.isEmpty else { return noErr }
        let appGain = Float(bitPattern: UInt32(bitPattern: route.gainBits.pointee))
        var peak: Float = 0
        for leg in route.legs {
            let enabled = leg.eqBox.enabledBits.pointee == 1
            let speakerGain = Float(bitPattern: UInt32(bitPattern: leg.eqBox.volumeBits.pointee))
            let legPeak = AudioMixer.render(
                input: inputData,
                output: outputData,
                plan: leg.plan,
                gain: appGain * speakerGain,
                eq: &leg.equalizer,
                eqGains: leg.eqBox.gainBits,
                eqEnabled: enabled
            )
            peak = max(peak, legPeak)
        }
        route.storePeakIfHigher(peak)
        return noErr
    }

    private func storePeakIfHigher(_ peak: Float) {
        let bits = Int32(bitPattern: peak.bitPattern)
        while true {
            let current = peakBits.pointee
            let currentPeak = Float(bitPattern: UInt32(bitPattern: current))
            if peak <= currentPeak { return }
            if OSAtomicCompareAndSwap32Barrier(current, bits, peakBits) { return }
        }
    }

    private func peakStore(_ pointer: UnsafeMutablePointer<Int32>, _ bits: Int32) {
        while true {
            let current = pointer.pointee
            if OSAtomicCompareAndSwap32Barrier(current, bits, pointer) { return }
        }
    }

    private func atomicExchange(_ pointer: UnsafeMutablePointer<Int32>, _ newValue: Int32) -> Int32 {
        while true {
            let current = pointer.pointee
            if OSAtomicCompareAndSwap32Barrier(current, newValue, pointer) { return current }
        }
    }

    private static func makeDescription(
        bundleID: String,
        processIDs: [AudioObjectID],
        restoreProcesses: Bool
    ) -> CATapDescription {
        let description = CATapDescription(stereoMixdownOfProcesses: processIDs)
        description.name = "Audio Router \(bundleID)"
        description.uuid = UUID()
        description.muteBehavior = .mutedWhenTapped
        description.isPrivate = true
        if #available(macOS 26.0, *), restoreProcesses {
            description.bundleIDs = [bundleID]
            description.isProcessRestoreEnabled = true
        }
        return description
    }

    private static func isFloat32(_ format: AudioStreamBasicDescription) -> Bool {
        let flags = format.mFormatFlags
        let isFloat = flags & kAudioFormatFlagIsFloat != 0
        return format.mFormatID == kAudioFormatLinearPCM && isFloat && format.mBitsPerChannel == 32
    }
}

final class OutputLeg {
    let deviceUID: String
    let plan: AudioMixer.Plan
    var equalizer = GraphicEQ()
    let eqBox: OutputEQBox

    init(deviceUID: String, plan: AudioMixer.Plan, eqBox: OutputEQBox) {
        self.deviceUID = deviceUID
        self.plan = plan
        self.eqBox = eqBox
    }
}

struct RouteError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
