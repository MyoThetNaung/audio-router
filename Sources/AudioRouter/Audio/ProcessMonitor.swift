import AppKit
import CoreAudio
import Darwin
import Foundation

struct AudioApp: Identifiable, Equatable {
    let bundleID: String
    let name: String
    let processIDs: [AudioObjectID]
    let isPlaying: Bool
    let isUserApp: Bool

    var id: String { bundleID }

    static func == (lhs: AudioApp, rhs: AudioApp) -> Bool {
        lhs.bundleID == rhs.bundleID
            && lhs.name == rhs.name
            && lhs.processIDs == rhs.processIDs
            && lhs.isPlaying == rhs.isPlaying
            && lhs.isUserApp == rhs.isUserApp
    }
}

enum ProcessMonitor {
    private static let ownBundleID = "local.audiorouter"
    private static let ignoredPrefixes = [
        "com.apple.audio.",
        "com.apple.coreaudio",
        "com.apple.audioanalytics"
    ]

    static func audioApps() -> [AudioApp] {
        let records = CoreAudioProperty.objectIDs(
            AudioObjectID(kAudioObjectSystemObject),
            kAudioHardwarePropertyProcessObjectList
        ).compactMap(processRecord)

        var groups: [String: Group] = [:]
        for record in records {
            guard let bundleID = responsibleBundleID(for: record), shouldShow(bundleID) else { continue }
            var group = groups[bundleID] ?? Group(bundleID: bundleID, name: record.name, processIDs: [], isPlaying: false)
            group.processIDs.append(record.objectID)
            group.isPlaying = group.isPlaying || record.isPlaying
            if group.name == bundleID || group.name.isEmpty {
                group.name = record.name
            }
            groups[bundleID] = group
        }

        return groups.values.map { group in
            let application = NSRunningApplication.runningApplications(withBundleIdentifier: group.bundleID).first
            let name = application?.localizedName ?? group.name
            return AudioApp(
                bundleID: group.bundleID,
                name: name.isEmpty ? group.bundleID : name,
                processIDs: group.processIDs.sorted(),
                isPlaying: group.isPlaying,
                isUserApp: application?.activationPolicy == .regular
            )
        }
        .sorted { lhs, rhs in
            if lhs.isPlaying != rhs.isPlaying { return lhs.isPlaying && !rhs.isPlaying }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    private struct ProcessRecord {
        let objectID: AudioObjectID
        let pid: pid_t
        let bundleID: String?
        let name: String
        let isPlaying: Bool
    }

    private struct Group {
        var bundleID: String
        var name: String
        var processIDs: [AudioObjectID]
        var isPlaying: Bool
    }

    private static func processRecord(_ objectID: AudioObjectID) -> ProcessRecord? {
        guard let pid: pid_t = CoreAudioProperty.value(objectID, kAudioProcessPropertyPID) else { return nil }
        if pid == getpid() { return nil }
        let running: UInt32 = CoreAudioProperty.value(objectID, kAudioProcessPropertyIsRunningOutput) ?? 0
        let bundleID = CoreAudioProperty.string(objectID, kAudioProcessPropertyBundleID)
        let name = CoreAudioProperty.string(objectID, kAudioObjectPropertyName) ?? bundleID ?? "pid \(pid)"
        return ProcessRecord(
            objectID: objectID,
            pid: pid,
            bundleID: bundleID,
            name: name,
            isPlaying: running != 0
        )
    }

    /// Groups helper processes under the .app that owns them.
    private static func responsibleBundleID(for record: ProcessRecord) -> String? {
        var pid = record.pid
        var visited = Set<pid_t>()
        for _ in 0..<8 {
            if pid <= 1 || !visited.insert(pid).inserted { break }
            if let application = NSRunningApplication(processIdentifier: pid),
               let bundleID = application.bundleIdentifier,
               !bundleID.isEmpty {
                return bundleID
            }
            pid = parentPID(pid)
        }
        if let bundleID = record.bundleID, !bundleID.isEmpty {
            return bundleID
        }
        return nil
    }

    private static func parentPID(_ pid: pid_t) -> pid_t {
        var info = proc_bsdshortinfo()
        let size = proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdshortinfo>.stride))
        guard size > 0 else { return 0 }
        return pid_t(info.pbsi_ppid)
    }

    private static func shouldShow(_ bundleID: String) -> Bool {
        if bundleID == ownBundleID { return false }
        return !ignoredPrefixes.contains { bundleID.hasPrefix($0) }
    }
}
