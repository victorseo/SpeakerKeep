import AppKit
import CoreAudio
import Foundation

public protocol AudioMonitorProviding: AnyObject {
    func listOutputDevices() -> [AudioDeviceInfo]
    func defaultOutputDevice() -> AudioDeviceInfo?
    func activeOutputApps(on deviceID: UInt32, excludingPID: pid_t) -> [String]
    func startObservingChanges(_ onChange: @escaping @Sendable () -> Void)
    func stopObservingChanges()
}

public final class CoreAudioMonitor: AudioMonitorProviding {
    private var listenerBlocks: [(AudioObjectID, AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
    private let listenerQueue = DispatchQueue(label: "com.speakerkeep.coreaudio.listener", qos: .utility)

    public init() {}

    deinit {
        stopObservingChanges()
    }

    public func listOutputDevices() -> [AudioDeviceInfo] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize
        ) == noErr, dataSize > 0 else {
            return []
        }

        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize,
            &deviceIDs
        ) == noErr else {
            return []
        }

        return deviceIDs.compactMap { deviceID in
            guard hasOutputChannels(deviceID: deviceID) else { return nil }
            guard let uid = stringProperty(objectID: deviceID, selector: kAudioDevicePropertyDeviceUID),
                  let name = stringProperty(objectID: deviceID, selector: kAudioObjectPropertyName)
            else {
                return nil
            }
            let sampleRate = nominalSampleRate(deviceID: deviceID) ?? 48000
            return AudioDeviceInfo(id: deviceID, uid: uid, name: name, sampleRate: sampleRate)
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public func defaultOutputDevice() -> AudioDeviceInfo? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID: AudioDeviceID = kAudioObjectUnknown
        var dataSize = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize,
            &deviceID
        ) == noErr, deviceID != kAudioObjectUnknown else {
            return nil
        }

        guard let uid = stringProperty(objectID: deviceID, selector: kAudioDevicePropertyDeviceUID),
              let name = stringProperty(objectID: deviceID, selector: kAudioObjectPropertyName)
        else {
            return nil
        }
        let sampleRate = nominalSampleRate(deviceID: deviceID) ?? 48000
        return AudioDeviceInfo(id: deviceID, uid: uid, name: name, sampleRate: sampleRate)
    }

    public func activeOutputApps(on deviceID: UInt32, excludingPID: pid_t) -> [String] {
        var apps: [String] = []
        var seen = Set<String>()

        let processIDs = listProcessObjects()
        for processObjectID in processIDs {
            guard let pid = pidProperty(objectID: processObjectID), pid != excludingPID else {
                continue
            }
            guard uint32Property(objectID: processObjectID, selector: kAudioProcessPropertyIsRunningOutput) == 1 else {
                continue
            }

            let processDevices = outputDevicesForProcess(processObjectID: processObjectID)
            if !processDevices.isEmpty && !processDevices.contains(deviceID) {
                continue
            }

            let friendlyName = resolveFriendlyAppName(pid: pid, processObjectID: processObjectID)
            if seen.insert(friendlyName).inserted {
                apps.append(friendlyName)
            }
        }

        // Fallback: if process list didn't catch a system daemon / AirPlay / helper,
        // verify kAudioDevicePropertyDeviceIsRunningSomewhere on the target device.
        if apps.isEmpty && isDeviceRunningSomewhere(deviceID: deviceID) {
            apps.append("시스템 또는 다른 앱 오디오")
        }

        return apps
    }

    public func startObservingChanges(_ onChange: @escaping @Sendable () -> Void) {
        stopObservingChanges()

        let selectors: [AudioObjectPropertySelector] = [
            kAudioHardwarePropertyDevices,
            kAudioHardwarePropertyDefaultOutputDevice,
            kAudioHardwarePropertyProcessObjectList
        ]

        let systemObject = AudioObjectID(kAudioObjectSystemObject)
        for selector in selectors {
            var address = AudioObjectPropertyAddress(
                mSelector: selector,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            let block: AudioObjectPropertyListenerBlock = { _, _ in
                onChange()
            }
            let status = AudioObjectAddPropertyListenerBlock(systemObject, &address, listenerQueue, block)
            if status == noErr {
                listenerBlocks.append((systemObject, address, block))
            }
        }
    }

    public func stopObservingChanges() {
        for (objectID, var address, block) in listenerBlocks {
            AudioObjectRemovePropertyListenerBlock(objectID, &address, listenerQueue, block)
        }
        listenerBlocks.removeAll()
    }

    // MARK: - Private CoreAudio Helpers

    private func hasOutputChannels(deviceID: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )

        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &dataSize) == noErr,
              dataSize >= UInt32(MemoryLayout<AudioBufferList>.size) else {
            return false
        }

        let rawBuffer = UnsafeMutableRawPointer.allocate(
            byteCount: Int(dataSize),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawBuffer.deallocate() }

        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, rawBuffer) == noErr else {
            return false
        }

        let bufferList = rawBuffer.assumingMemoryBound(to: AudioBufferList.self)
        let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
        return buffers.contains { $0.mNumberChannels > 0 }
    }

    private func isDeviceRunningSomewhere(deviceID: AudioDeviceID) -> Bool {
        uint32Property(objectID: deviceID, selector: kAudioDevicePropertyDeviceIsRunningSomewhere) == 1
    }

    private func listProcessObjects() -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize
        ) == noErr, dataSize > 0 else {
            return []
        }

        let count = Int(dataSize) / MemoryLayout<AudioObjectID>.size
        var objects = [AudioObjectID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize,
            &objects
        ) == noErr else {
            return []
        }
        return objects
    }

    private func outputDevicesForProcess(processObjectID: AudioObjectID) -> [AudioDeviceID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyDevices,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )

        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(processObjectID, &address, 0, nil, &dataSize) == noErr,
              dataSize > 0 else {
            return []
        }

        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var devices = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(processObjectID, &address, 0, nil, &dataSize, &devices) == noErr else {
            return []
        }
        return devices
    }

    private func pidProperty(objectID: AudioObjectID) -> pid_t? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyPID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var pid: pid_t = 0
        var size = UInt32(MemoryLayout<pid_t>.size)
        guard AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &pid) == noErr else {
            return nil
        }
        return pid
    }

    private func uint32Property(objectID: AudioObjectID, selector: AudioObjectPropertySelector) -> UInt32? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &value) == noErr else {
            return nil
        }
        return value
    }

    private func nominalSampleRate(deviceID: AudioDeviceID) -> Double? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var rate: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &rate) == noErr, rate > 0 else {
            return nil
        }
        return rate
    }

    private func stringProperty(objectID: AudioObjectID, selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var unmanagedString: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &unmanagedString) == noErr,
              let cfString = unmanagedString?.takeRetainedValue() else {
            return nil
        }
        return cfString as String
    }

    private func resolveFriendlyAppName(pid: pid_t, processObjectID: AudioObjectID) -> String {
        if let app = NSRunningApplication(processIdentifier: pid),
           let localized = app.localizedName,
           !localized.isEmpty {
            return localized
        }

        if let bundleID = stringProperty(objectID: processObjectID, selector: kAudioProcessPropertyBundleID),
           !bundleID.isEmpty {
            let lower = bundleID.lowercased()
            if lower.contains("webkit") { return "Safari / WebKit" }
            if lower.contains("chrome") { return "Google Chrome" }
            if lower.contains("firefox") { return "Firefox" }
            if lower.contains("edge") { return "Microsoft Edge" }
            if lower.contains("brave") { return "Brave" }
            if lower.contains("arc") { return "Arc" }
            if lower.contains("spotify") { return "Spotify" }
            if lower.contains("music") { return "Apple Music" }
            if let last = bundleID.split(separator: ".").last {
                return String(last)
            }
            return bundleID
        }

        return "앱 (PID \(pid))"
    }
}
