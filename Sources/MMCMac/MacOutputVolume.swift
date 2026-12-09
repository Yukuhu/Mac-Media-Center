import AudioToolbox
import CoreAudio
import MMCHome

/// The default output device's volume and mute through Core Audio (design §9.6;
/// docs/superpowers/specs/2026-12-09-power-display-volume-design.md). macOS cannot change an HDMI or DisplayPort
/// output's volume: it has no settable volume, and reads as nil.
public enum MacOutputVolume {
    /// The output's volume, or nil if there is no output or its volume cannot be set.
    public static func current() -> OutputVolume? {
        guard let device = defaultOutputDevice(), isSettable(kVolume, on: device),
            let level = read(kVolume, of: device, as: Float32(0))
        else { return nil }
        let muted = read(kAudioDevicePropertyMute, of: device, as: UInt32(0)) ?? 0
        return OutputVolume(level: Double(min(1, max(0, level))), muted: muted != 0)
    }

    /// Sets the output's volume, and its mute where it has one.
    public static func set(_ volume: OutputVolume) {
        guard let device = defaultOutputDevice(), isSettable(kVolume, on: device) else { return }
        write(kVolume, of: device, Float32(volume.level))
        if isSettable(kAudioDevicePropertyMute, on: device) {
            write(kAudioDevicePropertyMute, of: device, UInt32(volume.muted ? 1 : 0))
        }
    }

    /// The volume a user sets with the Mac's own keys: one value for all of the device's channels.
    private static let kVolume = kAudioHardwareServiceDeviceProperty_VirtualMainVolume

    private static func defaultOutputDevice() -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
        return status == noErr && device != AudioObjectID(kAudioObjectUnknown) ? device : nil
    }

    private static func outputAddress(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector, mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
    }

    private static func isSettable(_ selector: AudioObjectPropertySelector, on device: AudioObjectID) -> Bool {
        var address = outputAddress(selector)
        guard AudioObjectHasProperty(device, &address) else { return false }
        var settable = DarwinBoolean(false)
        return AudioObjectIsPropertySettable(device, &address, &settable) == noErr && settable.boolValue
    }

    private static func read<Value>(
        _ selector: AudioObjectPropertySelector, of device: AudioObjectID, as initial: Value
    ) -> Value? {
        var address = outputAddress(selector)
        guard AudioObjectHasProperty(device, &address) else { return nil }
        var value = initial
        var size = UInt32(MemoryLayout<Value>.size)
        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr ? value : nil
    }

    private static func write<Value>(
        _ selector: AudioObjectPropertySelector, of device: AudioObjectID, _ value: Value
    ) {
        var address = outputAddress(selector)
        var value = value
        let status = AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<Value>.size), &value)
        if status != noErr {
            Log.host.error("the output's volume could not be set: \(status, privacy: .public)")
        }
    }
}
