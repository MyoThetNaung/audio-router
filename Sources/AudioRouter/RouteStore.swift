import AppKit
import CoreAudio
import Foundation

struct SavedRoute: Codable, Equatable {
    var deviceUIDs: [String]
    var volume: Double
    var muted: Bool

    static let maximumVolume = 1.5

    init(deviceUIDs: [String], volume: Double = 1, muted: Bool = false) {
        var seen = Set<String>()
        self.deviceUIDs = deviceUIDs.filter { !$0.isEmpty && seen.insert($0).inserted }
        self.volume = min(max(volume, 0), Self.maximumVolume)
        self.muted = muted
    }

    private enum CodingKeys: String, CodingKey {
        case deviceUID, deviceUIDs, volume, muted
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let storedIDs = try container.decodeIfPresent([String].self, forKey: .deviceUIDs) ?? []
        let legacyID = try container.decodeIfPresent(String.self, forKey: .deviceUID)
        let storedVolume = try container.decode(Double.self, forKey: .volume)
        let storedMuted = try container.decodeIfPresent(Bool.self, forKey: .muted) ?? false
        self.init(
            deviceUIDs: storedIDs.isEmpty ? [legacyID].compactMap { $0 } : storedIDs,
            volume: storedVolume,
            muted: storedMuted
        )
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(deviceUIDs, forKey: .deviceUIDs)
        try container.encode(volume, forKey: .volume)
        try container.encode(muted, forKey: .muted)
    }

    var audibleGain: Float {
        muted ? 0 : Float(volume)
    }
}

struct SavedOutputEQ: Codable, Equatable {
    var enabled: Bool
    var bands: [Double]

    init(enabled: Bool = true, bands: [Double]? = nil) {
        self.enabled = enabled
        let stored = bands ?? []
        self.bands = (0..<GraphicEQ.bandCount).map { index in
            let value = index < stored.count ? stored[index] : 0
            return min(max(value, -12), 12)
        }
    }

    var isActive: Bool {
        enabled && bands.contains { abs($0) > 0.05 }
    }
}

@MainActor
final class RouteStore: ObservableObject {
    static let shared = RouteStore()

    @Published private(set) var devices: [OutputDevice] = []
    @Published private(set) var apps: [AudioApp] = []
    @Published private(set) var routes: [String: SavedRoute] = [:]
    @Published private(set) var systemOutputName = "System output"
    @Published private(set) var status: [String: String] = [:]
    @Published private(set) var needsCapturePermission = false
    @Published private(set) var levels: [String: Float] = [:]
    @Published private(set) var outputEQ: [String: SavedOutputEQ] = [:]
    @Published private(set) var outputVolumes: [String: Double] = [:]

    private let defaultsKey = "routes"
    private let eqDefaultsKey = "outputEQ"
    private let volumeDefaultsKey = "outputVolumes"
    private var acceptingRoutes = true
    private var engine: [String: AppRoute] = [:]
    private var pending: Set<String> = []
    private var silentSince: [String: Date] = [:]
    private var timer: Timer?

    private init() {
        routes = Self.load(defaultsKey)
        outputEQ = Self.loadEQ(eqDefaultsKey)
        outputVolumes = Self.loadVolumes(volumeDefaultsKey)
        for (uid, saved) in outputEQ {
            OutputEQMemory.box(for: uid).apply(saved)
        }
        for (uid, volume) in outputVolumes {
            OutputEQMemory.box(for: uid).setVolume(Float(volume))
        }
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refresh()
            }
        }
    }

    func addConnection(bundleID: String, deviceUID: String) {
        var saved = routes[bundleID] ?? SavedRoute(deviceUIDs: [])
        guard !saved.deviceUIDs.contains(deviceUID) else { return }
        saved.deviceUIDs.append(deviceUID)
        routes[bundleID] = saved
        save()
        refresh()
    }

    func removeConnection(bundleID: String, deviceUID: String) {
        guard var saved = routes[bundleID] else { return }
        saved.deviceUIDs.removeAll { $0 == deviceUID }
        if saved.deviceUIDs.isEmpty {
            routes[bundleID] = nil
            silentSince[bundleID] = nil
        } else {
            routes[bundleID] = saved
        }
        save()
        refresh()
    }

    func setVolume(bundleID: String, volume: Double) {
        guard var saved = routes[bundleID] else { return }
        saved.volume = min(max(volume, 0), SavedRoute.maximumVolume)
        routes[bundleID] = saved
        engine[bundleID]?.updateVolume(saved.audibleGain)
        save()
    }

    func setMuted(bundleID: String, muted: Bool) {
        guard var saved = routes[bundleID] else { return }
        saved.muted = muted
        routes[bundleID] = saved
        engine[bundleID]?.updateVolume(saved.audibleGain)
        save()
    }

    func disconnect(deviceUID: String) {
        let bundleIDs = routes.keys.filter { routes[$0]?.deviceUIDs.contains(deviceUID) == true }
        for bundleID in bundleIDs {
            removeConnection(bundleID: bundleID, deviceUID: deviceUID)
        }
    }

    func savedRoute(for bundleID: String) -> SavedRoute? {
        routes[bundleID]
    }

    func outputVolume(for deviceUID: String) -> Double {
        outputVolumes[deviceUID] ?? 1
    }

    func setOutputVolume(deviceUID: String, volume: Double) {
        let clamped = min(max(volume, 0), 1)
        outputVolumes[deviceUID] = clamped
        OutputEQMemory.box(for: deviceUID).setVolume(Float(clamped))
        if let data = try? JSONEncoder().encode(outputVolumes) {
            UserDefaults.standard.set(data, forKey: volumeDefaultsKey)
        }
    }

    func equalizer(for deviceUID: String) -> SavedOutputEQ {
        outputEQ[deviceUID] ?? SavedOutputEQ()
    }

    func setEqualizerEnabled(deviceUID: String, enabled: Bool) {
        var saved = equalizer(for: deviceUID)
        saved.enabled = enabled
        storeEqualizer(deviceUID, saved)
    }

    func setEqualizerBand(deviceUID: String, index: Int, decibels: Double) {
        guard GraphicEQ.frequencies.indices.contains(index) else { return }
        var saved = equalizer(for: deviceUID)
        saved.bands[index] = min(max(decibels, -12), 12)
        storeEqualizer(deviceUID, saved)
    }

    func resetEqualizer(deviceUID: String) {
        var saved = equalizer(for: deviceUID)
        saved.bands = Array(repeating: 0, count: GraphicEQ.bandCount)
        storeEqualizer(deviceUID, saved)
    }

    func applyEqualizerPreset(deviceUID: String, bands: [Double]) {
        var saved = SavedOutputEQ(enabled: equalizer(for: deviceUID).enabled, bands: bands)
        if saved.bands.contains(where: { abs($0) > 0.05 }) {
            saved.enabled = true
        }
        storeEqualizer(deviceUID, saved)
    }

    private func storeEqualizer(_ deviceUID: String, _ saved: SavedOutputEQ) {
        outputEQ[deviceUID] = saved
        OutputEQMemory.box(for: deviceUID).apply(saved)
        if let data = try? JSONEncoder().encode(outputEQ) {
            UserDefaults.standard.set(data, forKey: eqDefaultsKey)
        }
    }

    func stopAll() {
        acceptingRoutes = false
        timer?.invalidate()
        timer = nil
        for route in engine.values {
            route.stop()
        }
        engine.removeAll()
        pending.removeAll()
    }

    func openPrivacySettings() {
        let urls = [
            "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture",
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_ScreenCapture"
        ]
        for candidate in urls {
            guard let url = URL(string: candidate) else { continue }
            if NSWorkspace.shared.open(url) { return }
        }
    }

    func refresh() {
        let foundDevices = DeviceList.outputDevices()
        devices = foundDevices
        systemOutputName = foundDevices.first { $0.isSystemDefault }?.name ?? "System output"
        let foundApps = ProcessMonitor.audioApps().filter { $0.isPlaying || $0.isUserApp }
        apps = visibleApps(playing: foundApps)

        let connected = Set(foundDevices.map(\.uid))
        var nextStatus: [String: String] = [:]
        var nextLevels: [String: Float] = [:]
        var captureLooksDenied = false

        for (bundleID, saved) in routes {
            let active = saved.deviceUIDs.filter { connected.contains($0) }
            guard let app = foundApps.first(where: { $0.bundleID == bundleID }) else {
                stopEngine(bundleID)
                nextStatus[bundleID] = active.isEmpty
                    ? "Waiting for the speaker to reconnect."
                    : "Waiting for the app to play audio."
                continue
            }
            guard !active.isEmpty else {
                stopEngine(bundleID)
                nextStatus[bundleID] = "Waiting for the speaker to reconnect."
                continue
            }

            if let route = engine[bundleID],
               route.deviceUIDs.sorted() == active.sorted(),
               route.processIDs == app.processIDs {
                route.updateVolume(saved.audibleGain)
                if app.isPlaying {
                    let peak = route.takePeak()
                    nextLevels[bundleID] = peak
                    noteCaptureLevel(bundleID, peak: peak, now: Date())
                } else {
                    silentSince[bundleID] = nil
                    nextLevels[bundleID] = 0
                    _ = route.takePeak()
                }
            } else if pending.contains(bundleID) {
                nextStatus[bundleID] = "Starting…"
                continue
            } else {
                stopEngine(bundleID)
                beginRoute(
                    bundleID: bundleID,
                    processIDs: app.processIDs,
                    deviceUIDs: active,
                    volume: saved.audibleGain
                )
                nextStatus[bundleID] = "Starting…"
                continue
            }

            if let silenceStart = silentSince[bundleID], app.isPlaying, Date().timeIntervalSince(silenceStart) > 5 {
                captureLooksDenied = true
                nextStatus[bundleID] = "No audio captured yet."
            } else if nextStatus[bundleID] == nil {
                let names = active.compactMap { uid in foundDevices.first { $0.uid == uid }?.name }
                var message = "Playing through \(names.joined(separator: ", "))."
                if active.count < saved.deviceUIDs.count {
                    message += " Waiting for a speaker to reconnect."
                }
                nextStatus[bundleID] = message
            }
        }

        for bundleID in Array(engine.keys) where routes[bundleID] == nil {
            stopEngine(bundleID)
        }

        status = nextStatus
        levels = nextLevels
        needsCapturePermission = captureLooksDenied && !engine.isEmpty
    }

    private func beginRoute(bundleID: String, processIDs: [AudioObjectID], deviceUIDs: [String], volume: Float) {
        pending.insert(bundleID)
        let started = deviceUIDs
        Task.detached { [weak self] in
            let route = AppRoute(
                bundleID: bundleID,
                processIDs: processIDs,
                deviceUIDs: started,
                volume: volume
            )
            do {
                try route.start()
                await self?.finishStart(bundleID: bundleID, route: route, deviceUIDs: started)
            } catch {
                await self?.failStart(bundleID: bundleID, message: error.localizedDescription)
            }
        }
    }

    private func finishStart(bundleID: String, route: AppRoute, deviceUIDs: [String]) {
        pending.remove(bundleID)
        let current = routes[bundleID]?.deviceUIDs.filter { uid in
            devices.contains { $0.uid == uid }
        } ?? []
        guard acceptingRoutes, current.sorted() == deviceUIDs.sorted() else {
            route.stop()
            return
        }
        engine[bundleID]?.stop()
        engine[bundleID] = route
        silentSince[bundleID] = Date()
        refresh()
    }

    private func failStart(bundleID: String, message: String) {
        pending.remove(bundleID)
        status[bundleID] = message
    }

    private func noteCaptureLevel(_ bundleID: String, peak: Float, now: Date) {
        if peak > 0.0001 {
            silentSince[bundleID] = nil
        } else if silentSince[bundleID] == nil {
            silentSince[bundleID] = now
        }
    }

    private func visibleApps(playing: [AudioApp]) -> [AudioApp] {
        var byID = Dictionary(uniqueKeysWithValues: playing.map { ($0.bundleID, $0) })
        for bundleID in routes.keys where byID[bundleID] == nil {
            let name = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.localizedName
                ?? bundleID
            byID[bundleID] = AudioApp(bundleID: bundleID, name: name, processIDs: [], isPlaying: false, isUserApp: true)
        }
        return byID.values.sorted { lhs, rhs in
            let lhsRouted = routes[lhs.bundleID] != nil
            let rhsRouted = routes[rhs.bundleID] != nil
            if lhsRouted != rhsRouted { return lhsRouted && !rhsRouted }
            if lhs.isPlaying != rhs.isPlaying { return lhs.isPlaying && !rhs.isPlaying }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    private func stopEngine(_ bundleID: String) {
        engine[bundleID]?.stop()
        engine[bundleID] = nil
        silentSince[bundleID] = nil
    }

    private func save() {
        if let data = try? JSONEncoder().encode(routes) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        }
    }

    private static func loadVolumes(_ key: String) -> [String: Double] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let stored = try? JSONDecoder().decode([String: Double].self, from: data) else {
            return [:]
        }
        return stored.mapValues { min(max($0, 0), 1) }
    }

    private static func loadEQ(_ key: String) -> [String: SavedOutputEQ] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let stored = try? JSONDecoder().decode([String: SavedOutputEQ].self, from: data) else {
            return [:]
        }
        return stored
    }

    private static func load(_ key: String) -> [String: SavedRoute] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let routes = try? JSONDecoder().decode([String: SavedRoute].self, from: data) else {
            return [:]
        }
        return routes
    }
}
