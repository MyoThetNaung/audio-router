import CoreAudio
import Foundation

enum CoreAudioProperty {
    static func address(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    static func value<T>(
        _ objectID: AudioObjectID,
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) -> T? {
        var address = address(selector, scope: scope, element: element)
        var size = UInt32(MemoryLayout<T>.stride)
        let pointer = UnsafeMutablePointer<T>.allocate(capacity: 1)
        defer { pointer.deallocate() }
        let status = AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, pointer)
        guard status == noErr else { return nil }
        return pointer.pointee
    }

    static func string(
        _ objectID: AudioObjectID,
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) -> String? {
        var address = address(selector, scope: scope, element: element)
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.stride)
        var reference: Unmanaged<CFString>?
        let status = withUnsafeMutablePointer(to: &reference) { pointer in
            AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, pointer)
        }
        guard status == noErr, let reference else { return nil }
        return reference.takeRetainedValue() as String
    }

    static func objectIDs(
        _ objectID: AudioObjectID,
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) -> [AudioObjectID] {
        var address = address(selector, scope: scope, element: element)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(objectID, &address, 0, nil, &size) == noErr, size > 0 else {
            return []
        }
        let count = Int(size) / MemoryLayout<AudioObjectID>.stride
        guard count > 0 else { return [] }
        var values = [AudioObjectID](repeating: 0, count: count)
        let status = AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &values)
        guard status == noErr else { return [] }
        let liveCount = Int(size) / MemoryLayout<AudioObjectID>.stride
        return Array(values.prefix(liveCount))
    }

    static func streamBuffers(
        _ objectID: AudioObjectID,
        scope: AudioObjectPropertyScope
    ) -> [AudioBuffer] {
        var address = address(kAudioDevicePropertyStreamConfiguration, scope: scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(objectID, &address, 0, nil, &size) == noErr, size > 0 else {
            return []
        }
        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: Int(size),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, raw) == noErr else {
            return []
        }
        let list = raw.assumingMemoryBound(to: AudioBufferList.self)
        return Array(UnsafeMutableAudioBufferListPointer(list))
    }

    static func streamFormat(
        _ objectID: AudioObjectID,
        scope: AudioObjectPropertyScope
    ) -> AudioStreamBasicDescription? {
        value(objectID, kAudioDevicePropertyStreamFormat, scope: scope)
    }

    static func channelCount(_ buffers: [AudioBuffer]) -> Int {
        buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
    }
}

extension OSStatus {
    var audioRouterDescription: String {
        if self == noErr { return "OK" }
        let value = UInt32(bitPattern: self)
        let bytes = [
            UInt8((value >> 24) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8(value & 0xFF)
        ]
        if bytes.allSatisfy({ $0 >= 32 && $0 < 127 }), let code = String(bytes: bytes, encoding: .utf8) {
            return "'\(code)' (\(self))"
        }
        return "\(self)"
    }
}
