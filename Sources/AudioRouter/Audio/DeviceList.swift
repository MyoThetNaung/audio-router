import CoreAudio
import Foundation

struct OutputDevice: Identifiable, Equatable {
    let objectID: AudioObjectID
    let uid: String
    let name: String
    let transport: UInt32
    var isSystemDefault: Bool

    var id: String { uid }

    var transportLabel: String {
        switch transport {
        case kAudioDeviceTransportTypeBuiltIn:
            return "Built-in"
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE:
            return "Bluetooth"
        case kAudioDeviceTransportTypeUSB:
            return "USB"
        case kAudioDeviceTransportTypeHDMI:
            return "HDMI"
        case kAudioDeviceTransportTypeDisplayPort:
            return "DisplayPort"
        case kAudioDeviceTransportTypeAirPlay:
            return "AirPlay"
        case kAudioDeviceTransportTypeThunderbolt:
            return "Thunderbolt"
        default:
            return ""
        }
    }

    var menuTitle: String {
        let base = transportLabel.isEmpty ? name : "\(name) — \(transportLabel)"
        return isSystemDefault ? "\(base) (system)" : base
    }
}

enum DeviceList {
    static func outputDevices() -> [OutputDevice] {
        let systemDefault: AudioObjectID = CoreAudioProperty.value(
            AudioObjectID(kAudioObjectSystemObject),
            kAudioHardwarePropertyDefaultOutputDevice
        ) ?? AudioObjectID(kAudioObjectUnknown)

        return CoreAudioProperty.objectIDs(
            AudioObjectID(kAudioObjectSystemObject),
            kAudioHardwarePropertyDevices
        ).compactMap { objectID in
            makeDevice(objectID, systemDefault: systemDefault)
        }
    }

    static func defaultOutputDevice() -> OutputDevice? {
        outputDevices().first { $0.isSystemDefault }
    }

    static func device(uid: String) -> OutputDevice? {
        outputDevices().first { $0.uid == uid }
    }

    private static func makeDevice(_ objectID: AudioObjectID, systemDefault: AudioObjectID) -> OutputDevice? {
        let outputBuffers = CoreAudioProperty.streamBuffers(objectID, scope: kAudioObjectPropertyScopeOutput)
        guard CoreAudioProperty.channelCount(outputBuffers) > 0 else { return nil }
        guard let uid = CoreAudioProperty.string(objectID, kAudioDevicePropertyDeviceUID), !uid.isEmpty else {
            return nil
        }
        let name = CoreAudioProperty.string(objectID, kAudioObjectPropertyName) ?? uid
        if name.hasPrefix("Audio Router") { return nil }
        let transport: UInt32 = CoreAudioProperty.value(objectID, kAudioDevicePropertyTransportType) ?? 0
        if transport == kAudioDeviceTransportTypeAggregate || transport == kAudioDeviceTransportTypeVirtual {
            return nil
        }
        return OutputDevice(
            objectID: objectID,
            uid: uid,
            name: name,
            transport: transport,
            isSystemDefault: objectID == systemDefault
        )
    }
}
