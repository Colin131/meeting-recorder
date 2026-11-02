import Foundation
import CoreAudio
import os.log

private let deviceLogger = Logger(subsystem: "com.meetingrecorder", category: "AudioDevice")

/// Enumerates and resolves Core Audio input devices so the app can pick a specific
/// mic instead of always using the system default — works around macOS's default-input
/// quirks (e.g. Bluetooth headsets that show up as input but don't actually deliver
/// audio while their A2DP output is active).
enum AudioInputDeviceManager {

    struct Device: Hashable {
        let id: AudioDeviceID
        let uid: String     // stable across reboots / reconnects — what we persist
        let name: String    // user-facing label
    }

    /// All currently-attached input-capable audio devices.
    static func listInputDevices() -> [Device] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject),
                                              &address, 0, nil, &size) == noErr else {
            return []
        }

        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject),
                                          &address, 0, nil, &size, &deviceIDs) == noErr else {
            return []
        }

        return deviceIDs.compactMap { id -> Device? in
            // Filter to devices that actually have input streams
            guard hasInputStreams(deviceID: id) else { return nil }
            guard let uid = stringProperty(id, selector: kAudioDevicePropertyDeviceUID) else { return nil }
            let name = stringProperty(id, selector: kAudioObjectPropertyName) ?? uid
            return Device(id: id, uid: uid, name: name)
        }
    }

    /// Resolve a previously-saved UID back to a current device id.
    /// Returns nil if no device is saved or the saved one isn't currently attached.
    static func resolveDevice(forUID uid: String?) -> Device? {
        guard let uid, !uid.isEmpty else { return nil }
        return listInputDevices().first { $0.uid == uid }
    }

    /// Get the system default input device (what AVAudioEngine.inputNode picks by default).
    static func systemDefaultInputDevice() -> Device? {
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject),
                                          &address, 0, nil, &size, &deviceID) == noErr,
              deviceID != 0 else {
            return nil
        }
        guard let uid = stringProperty(deviceID, selector: kAudioDevicePropertyDeviceUID) else {
            return nil
        }
        let name = stringProperty(deviceID, selector: kAudioObjectPropertyName) ?? uid
        return Device(id: deviceID, uid: uid, name: name)
    }

    // MARK: - Internal helpers

    private static func hasInputStreams(deviceID: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr else {
            return false
        }
        return size > 0
    }

    private static func stringProperty(_ deviceID: AudioDeviceID,
                                        selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var ref: CFString = "" as CFString
        var size = UInt32(MemoryLayout<CFString>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &ref) == noErr else {
            return nil
        }
        return ref as String
    }
}
