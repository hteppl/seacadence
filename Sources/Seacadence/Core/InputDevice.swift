import AVFoundation
import AudioToolbox
import CoreAudio

struct InputDevice: Identifiable, Equatable {
    let id: String
    let name: String

    static func available() -> [InputDevice] {
        let types: [AVCaptureDevice.DeviceType]
        if #available(macOS 14.0, *) { types = [.microphone, .external] }
        else { types = [.builtInMicrophone, .externalUnknown] }
        let discovery = AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .audio, position: .unspecified)
        return discovery.devices.map { InputDevice(id: $0.uniqueID, name: $0.localizedName) }
    }

    // Only configure the audio unit of this engine. Never change the system default.
    static func select(uid: String, on input: AVAudioInputNode) throws {
        enum DeviceError: Error { case unavailable }
        var uid = uid as CFString
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout.size(ofValue: device))
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        let result = withUnsafePointer(to: &uid) { pointer in
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                       UInt32(MemoryLayout<CFString>.size), pointer, &size, &device)
        }
        guard result == noErr, device != kAudioObjectUnknown, let unit = input.audioUnit,
              AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                   &device, size) == noErr else { throw DeviceError.unavailable }
    }
}
