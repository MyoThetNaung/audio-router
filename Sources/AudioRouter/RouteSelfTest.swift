import CoreAudio
import Darwin
import Foundation

public enum RouteSelfTest {
    public static func run() -> Int32 {
        let mixerStatus = AudioMixer.runChecks()
        if mixerStatus != 0 { return mixerStatus }

        let devices = DeviceList.outputDevices()
        print("Output devices:")
        if devices.isEmpty {
            print("  (none)")
        }
        for device in devices {
            let marker = device.isSystemDefault ? " [system]" : ""
            print("  \(device.name) — \(device.transportLabel)\(marker) uid=\(device.uid)")
        }

        let apps = ProcessMonitor.audioApps()
        print("Audio apps:")
        if apps.isEmpty {
            print("  (none playing)")
        }
        for app in apps {
            let state = app.isPlaying ? "playing" : "idle"
            print("  \(app.name) [\(app.bundleID)] \(state) processes=\(app.processIDs.count)")
        }

        guard let device = devices.first(where: { !$0.isSystemDefault }) ?? devices.first else {
            print("SELF-TEST FAIL: no output device")
            return 1
        }
        fflush(stdout)

        let tone = FileManager.default.temporaryDirectory.appendingPathComponent("audio-router-tone.wav")
        do {
            try writeTone(to: tone)
        } catch {
            print("SELF-TEST FAIL: could not write a test tone")
            return 1
        }

        let player = Process()
        player.executableURL = URL(fileURLWithPath: "/usr/bin/afplay")
        player.arguments = [tone.path]
        do {
            try player.run()
        } catch {
            print("SELF-TEST FAIL: could not play a test tone")
            return 1
        }
        defer { player.terminate() }

        let deadline = Date().addingTimeInterval(3)
        var playerObject: AudioObjectID?
        while Date() < deadline {
            playerObject = processObject(pid: player.processIdentifier)
            if playerObject != nil { break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        guard let playerObject else {
            print("SELF-TEST FAIL: afplay did not register with Core Audio")
            return 1
        }

        let route = AppRoute(
            bundleID: "local.audiorouter.selftest",
            processIDs: [playerObject],
            deviceUIDs: [device.uid],
            volume: 0,
            restoreProcesses: false
        )
        let box = ResultBox()
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try route.start()
                box.finish(nil)
            } catch {
                box.finish(error.localizedDescription)
            }
        }
        let startDeadline = Date().addingTimeInterval(8)
        while box.message == nil && !box.ready && Date() < startDeadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        guard box.ready else {
            print("SELF-TEST FAIL: opening the speaker timed out")
            fflush(stdout)
            exit(1)
        }
        if let message = box.message {
            print("SELF-TEST FAIL: \(message)")
            return 1
        }

        var heard: Float = 0
        let listenDeadline = Date().addingTimeInterval(2)
        while Date() < listenDeadline {
            heard = max(heard, route.takePeak())
            if heard > 0.0001 { break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        route.stop()
        if heard <= 0.0001 {
            print("SELF-TEST FAIL: the tap produced silence. Allow Audio Router under Privacy & Security → Screen & System Audio Recording, then run this again.")
            return 1
        }
        print("SELF-TEST OK: captured afplay and stopped the route on \(device.name)")
        return 0
    }

    private static func processObject(pid: pid_t) -> AudioObjectID? {
        CoreAudioProperty.objectIDs(
            AudioObjectID(kAudioObjectSystemObject),
            kAudioHardwarePropertyProcessObjectList
        ).first { objectID in
            let found: pid_t? = CoreAudioProperty.value(objectID, kAudioProcessPropertyPID)
            return found == pid
        }
    }

    private static func writeTone(to url: URL) throws {
        let sampleRate = 48_000
        let frames = sampleRate
        var samples = [Int16](repeating: 0, count: frames)
        for index in 0..<frames {
            let angle = 2 * Double.pi * 440 * Double(index) / Double(sampleRate)
            samples[index] = Int16(sin(angle) * 8000)
        }
        var data = Data()
        func append(_ string: String) { data.append(contentsOf: string.utf8) }
        func append32(_ value: UInt32) {
            var little = value.littleEndian
            data.append(contentsOf: Swift.withUnsafeBytes(of: &little) { Data($0) })
        }
        func append16(_ value: UInt16) {
            var little = value.littleEndian
            data.append(contentsOf: Swift.withUnsafeBytes(of: &little) { Data($0) })
        }
        let dataSize = UInt32(frames * 2)
        append("RIFF")
        append32(36 + dataSize)
        append("WAVE")
        append("fmt ")
        append32(16)
        append16(1)
        append16(1)
        append32(UInt32(sampleRate))
        append32(UInt32(sampleRate * 2))
        append16(2)
        append16(16)
        append("data")
        append32(dataSize)
        samples.withUnsafeBytes { raw in
            data.append(contentsOf: raw)
        }
        try data.write(to: url)
    }

    /// Creates a public tap and waits so a kill test can prove Core Audio drops it.
    public static func holdUntilKilled() -> Never {
        let ownProcesses = CoreAudioProperty.objectIDs(
            AudioObjectID(kAudioObjectSystemObject),
            kAudioHardwarePropertyProcessObjectList
        ).filter { objectID in
            let pid: pid_t? = CoreAudioProperty.value(objectID, kAudioProcessPropertyPID)
            return pid == getpid()
        }
        let description = CATapDescription(stereoMixdownOfProcesses: ownProcesses)
        description.name = "Audio Router Hold Tap"
        description.uuid = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE") ?? UUID()
        description.muteBehavior = .unmuted
        description.isPrivate = true
        guard #available(macOS 14.2, *) else {
            print("HOLD FAIL needs macOS 14.2")
            fflush(stdout)
            exit(1)
        }
        var tapID = AudioObjectID(kAudioObjectUnknown)
        let status = AudioHardwareCreateProcessTap(description, &tapID)
        print("HOLD \(status == noErr ? "OK" : "FAIL") \(status.audioRouterDescription) id=\(tapID)")
        fflush(stdout)
        dispatchMain()
    }

    public static func listTaps() {
        let taps = CoreAudioProperty.objectIDs(
            AudioObjectID(kAudioObjectSystemObject),
            kAudioHardwarePropertyTapList
        )
        if taps.isEmpty {
            print("TAP none")
        }
        for tap in taps {
            let name = CoreAudioProperty.string(tap, kAudioObjectPropertyName) ?? "?"
            print("TAP \(name) id=\(tap)")
        }
        fflush(stdout)
    }
}

private final class ResultBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: String??

    var ready: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stored != nil
    }

    var message: String? {
        lock.lock()
        defer { lock.unlock() }
        return stored ?? nil
    }

    func finish(_ message: String?) {
        lock.lock()
        stored = .some(message)
        lock.unlock()
    }
}
