import AudioToolbox
import CoreAudio
import Foundation

/// 시스템 기본 출력 장치의 볼륨과 음소거를 읽고 바꾼다(VolumeStep 에서 옮김).
public protocol SystemVolumeControlling: AnyObject {
    func volume() -> Float
    func setVolume(_ volume: Float)
    func isMuted() -> Bool
    func setMuted(_ muted: Bool)
}

public enum VolumeStepMath {
    /// 현재 볼륨에 delta 를 더한 값(0~1). 0 이 되면 음소거, 0 보다 커지면 음소거 해제.
    public static func next(current: Float, delta: Float) -> (volume: Float, muted: Bool?) {
        let value = max(0, min(1, current + delta))
        if value <= 0 { return (0, true) }
        return (value, false)
    }
}

public final class CoreAudioVolumeControl: SystemVolumeControlling {
    public init() {}

    private func defaultOutputDeviceID() -> AudioDeviceID? {
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID
        )
        guard status == noErr, deviceID != kAudioObjectUnknown else { return nil }
        return deviceID
    }

    private static let volumeAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
        mScope: kAudioDevicePropertyScopeOutput,
        mElement: kAudioObjectPropertyElementMain
    )

    private static let muteAddress = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyMute,
        mScope: kAudioDevicePropertyScopeOutput,
        mElement: kAudioObjectPropertyElementMain
    )

    public func volume() -> Float {
        guard let deviceID = defaultOutputDeviceID() else { return 0 }
        var value: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        var address = Self.volumeAddress
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value) == noErr else { return 0 }
        return max(0, min(1, value))
    }

    public func setVolume(_ volume: Float) {
        guard let deviceID = defaultOutputDeviceID() else { return }
        var value = max(0, min(1, volume))
        var address = Self.volumeAddress
        AudioObjectSetPropertyData(deviceID, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &value)
    }

    public func isMuted() -> Bool {
        guard let deviceID = defaultOutputDeviceID() else { return false }
        var muted: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var address = Self.muteAddress
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &muted) == noErr else { return false }
        return muted != 0
    }

    public func setMuted(_ muted: Bool) {
        guard let deviceID = defaultOutputDeviceID() else { return }
        var value: UInt32 = muted ? 1 : 0
        var address = Self.muteAddress
        AudioObjectSetPropertyData(deviceID, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value)
    }
}
