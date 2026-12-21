import Foundation
import Testing
@testable import SpeakerKeepCore

private final class MockAudioMonitor: AudioMonitorProviding {
    var devices: [AudioDeviceInfo] = []
    var defaultDevice: AudioDeviceInfo?
    var activeAppsByDeviceID: [UInt32: [String]] = [:]
    var silentAppsByDeviceID: [UInt32: [String]] = [:]

    func silentStreamApps(on deviceID: UInt32, excludingPID: pid_t) -> [String] {
        silentAppsByDeviceID[deviceID] ?? []
    }

    func listOutputDevices() -> [AudioDeviceInfo] {
        devices
    }

    func defaultOutputDevice() -> AudioDeviceInfo? {
        defaultDevice
    }

    func activeOutputApps(on deviceID: UInt32, excludingPID: pid_t) -> [String] {
        activeAppsByDeviceID[deviceID] ?? []
    }

    func startObservingChanges(_ onChange: @escaping @Sendable () -> Void) {}
    func stopObservingChanges() {}
}

private final class MockTonePlayer: KeepAliveTonePlaying, @unchecked Sendable {
    struct PlayCall: Sendable {
        let deviceID: UInt32
        let sampleRate: Double
        let waveform: KeepAliveWaveform
        let customFrequencyHz: Double
        let durationSeconds: Double
        let gainDBFS: Double
    }

    private let lock = NSLock()
    private var _calls: [PlayCall] = []

    var calls: [PlayCall] {
        lock.lock()
        defer { lock.unlock() }
        return _calls
    }

    func play(
        deviceID: UInt32,
        deviceSampleRate: Double,
        waveform: KeepAliveWaveform,
        customFrequencyHz: Double,
        durationSeconds: Double,
        gainDBFS: Double
    ) async throws {
        lock.withLock {
            _calls.append(
                PlayCall(
                    deviceID: deviceID,
                    sampleRate: deviceSampleRate,
                    waveform: waveform,
                    customFrequencyHz: customFrequencyHz,
                    durationSeconds: durationSeconds,
                    gainDBFS: gainDBFS
                )
            )
        }
    }
}

private final class MockVolumeControl: SystemVolumeControlling {
    var level: Float = 0.5
    var muted = false
    func volume() -> Float { level }
    func setVolume(_ volume: Float) { level = volume }
    func isMuted() -> Bool { muted }
    func setMuted(_ muted: Bool) { self.muted = muted }
}

private final class ClockBox {
    var now: Date
    init(_ now: Date) { self.now = now }
    func advance(by seconds: TimeInterval) { now = now.addingTimeInterval(seconds) }
}

@Suite("SpeakerKeep Core Tests")
struct SpeakerKeepTests {
    @Test("20kHz 2s tone generation has expected length, amplitude, and click-free envelope")
    func testToneGenerator20kHz() {
        let samples = ToneGenerator.generateSamples(
            sampleRate: 48_000,
            waveform: .ultrasonic20kHz,
            customFrequencyHz: 20_000,
            durationSeconds: 2.0,
            gainDBFS: -24.0
        )

        #expect(samples.count == 96_000)
        #expect(abs(samples.first ?? 1) < 1e-6)
        #expect(abs(samples.last ?? 1) < 1e-4)

        let expectedPeak = Float(pow(10.0, -24.0 / 20.0))
        let actualPeak = samples.map { abs($0) }.max() ?? 0
        #expect(abs(actualPeak - expectedPeak) < 0.002)
    }

    @Test("White noise generation stays within dBFS bound")
    func testWhiteNoiseGenerator() {
        let samples = ToneGenerator.generateSamples(
            sampleRate: 48_000,
            waveform: .microWhiteNoise,
            customFrequencyHz: 20_000,
            durationSeconds: 1.0,
            gainDBFS: -40.0
        )

        #expect(samples.count == 48_000)
        let maxAllowed = Float(pow(10.0, -40.0 / 20.0)) + 1e-5
        let peak = samples.map { abs($0) }.max() ?? 0
        #expect(peak > 0)
        #expect(peak <= maxAllowed)
    }

    @MainActor
    @Test("Other app playback is logged but never resets the countdown; tone plays on schedule")
    func testCoordinatorTimingIgnoresOtherAudio() async throws {
        let suiteName = "SpeakerKeepTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let clock = ClockBox(Date(timeIntervalSince1970: 1_000_000))
        let edifier = AudioDeviceInfo(id: 42, uid: "edifier-m90-uid", name: "EDIFIER M90", sampleRate: 48_000)

        let monitor = MockAudioMonitor()
        monitor.devices = [edifier]
        monitor.defaultDevice = edifier

        let player = MockTonePlayer()
        let coordinator = KeepAliveCoordinator(
            audioMonitor: monitor,
            tonePlayer: player,
            userDefaults: defaults,
            nowProvider: { clock.now },
            logFileURL: nil,
            autoStart: false
        )
        coordinator.settings.intervalSeconds = 600
        #expect(coordinator.status == .countingDown(remainingSeconds: 600, totalSeconds: 600))

        // 1. 7분 뒤 helper 가 장치를 돌리지만(무음일 수 있음) 타이머는 그대로 간다
        clock.advance(by: 420)
        monitor.activeAppsByDeviceID[edifier.id] = ["helper"]
        coordinator.tick()
        #expect(coordinator.status == .countingDown(remainingSeconds: 180, totalSeconds: 600))
        #expect(coordinator.logs.first?.kind == .audioDetected)
        #expect(coordinator.logs.first?.message.contains("타이머 유지, 다음 유지음까지 3분") == true)

        // 2. 재생이 끝나도 카운트다운은 처음부터 다시 세지 않는다
        clock.advance(by: 30)
        monitor.activeAppsByDeviceID[edifier.id] = []
        coordinator.tick()
        #expect(coordinator.status == .countingDown(remainingSeconds: 150, totalSeconds: 600))
        #expect(coordinator.logs.first?.message.hasPrefix("재생 끝남 — 다음 유지음까지 2분 30초") == true)

        // 3. 다른 앱이 계속 재생 중이어도 10분이 되면 유지음을 낸다
        monitor.activeAppsByDeviceID[edifier.id] = ["Google Chrome"]
        coordinator.tick()
        clock.advance(by: 150)
        coordinator.tick()
        try await Task.sleep(nanoseconds: 50_000_000)

        #expect(player.calls.count == 1)
        let call = try #require(player.calls.first)
        #expect(call.deviceID == 42)
        #expect(call.waveform == .ultrasonic20kHz)
        #expect(call.durationSeconds == 2.0)
        #expect(coordinator.status == .countingDown(remainingSeconds: 600, totalSeconds: 600))
        #expect(!coordinator.logs.contains { $0.message.contains("타이머 리셋") })
    }

    @MainActor
    @Test("Selecting specific device monitors that device even when another device is system default")
    func testSpecificDeviceSelection() async throws {
        let suiteName = "SpeakerKeepTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let clock = ClockBox(Date(timeIntervalSince1970: 2_000_000))
        let builtIn = AudioDeviceInfo(id: 10, uid: "builtin-uid", name: "MacBook Pro Speakers", sampleRate: 48_000)
        let edifier = AudioDeviceInfo(id: 77, uid: "edifier-m90-uid", name: "EDIFIER M90", sampleRate: 96_000)

        let monitor = MockAudioMonitor()
        monitor.devices = [builtIn, edifier]
        monitor.defaultDevice = builtIn
        monitor.activeAppsByDeviceID[builtIn.id] = ["Zoom"] // playing on MacBook speakers, NOT Edifier!

        let player = MockTonePlayer()
        let coordinator = KeepAliveCoordinator(
            audioMonitor: monitor,
            tonePlayer: player,
            userDefaults: defaults,
            nowProvider: { clock.now },
            logFileURL: nil,
            autoStart: false
        )

        coordinator.settings.intervalSeconds = 60
        coordinator.selectDevice(uid: edifier.uid)

        // Edifier itself is silent, so it counts down despite Zoom playing on MacBook speakers
        #expect(coordinator.status == .countingDown(remainingSeconds: 60, totalSeconds: 60))

        clock.advance(by: 60)
        coordinator.tick()
        try await Task.sleep(nanoseconds: 50_000_000)

        #expect(player.calls.count == 1)
        #expect(player.calls.first?.deviceID == 77)
        #expect(player.calls.first?.sampleRate == 96_000)

        // If Edifier disconnects, status reflects unavailable
        monitor.devices = [builtIn]
        coordinator.refreshDevices()
        coordinator.evaluateState()
        #expect(coordinator.status == .deviceUnavailable(deviceName: "EDIFIER M90"))
    }

    @MainActor
    @Test("Silent stream (device not running) does not reset countdown and is logged")
    func testSilentStreamDoesNotReset() async throws {
        let suiteName = "SpeakerKeepTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let clock = ClockBox(Date(timeIntervalSince1970: 3_000_000))
        let edifier = AudioDeviceInfo(id: 5, uid: "edifier-m90-uid", name: "EDIFIER M90", sampleRate: 48_000)
        let monitor = MockAudioMonitor()
        monitor.devices = [edifier]
        monitor.defaultDevice = edifier

        let player = MockTonePlayer()
        let coordinator = KeepAliveCoordinator(
            audioMonitor: monitor,
            tonePlayer: player,
            userDefaults: defaults,
            nowProvider: { clock.now },
            logFileURL: nil,
            autoStart: false
        )
        coordinator.settings.intervalSeconds = 600
        #expect(coordinator.status == .countingDown(remainingSeconds: 600, totalSeconds: 600))

        // 10분 중 7분 지났을 때 크롬이 음소거 영상으로 스트림만 연다
        clock.advance(by: 420)
        monitor.silentAppsByDeviceID[edifier.id] = ["Google Chrome"]
        coordinator.tick()
        #expect(coordinator.status == .countingDown(remainingSeconds: 180, totalSeconds: 600))
        #expect(coordinator.logs.contains { $0.message.hasPrefix("무음 스트림 무시 (Google Chrome)") })
        #expect(!coordinator.logs.contains { $0.kind == .audioDetected })

        monitor.silentAppsByDeviceID[edifier.id] = []
        clock.advance(by: 180)
        coordinator.tick()
        try await Task.sleep(nanoseconds: 50_000_000)
        #expect(player.calls.count == 1)
    }

    @MainActor
    @Test("Device disconnect and reconnect are logged with time since last keep-alive tone")
    func testDeviceUnavailableIsLogged() async throws {
        let suiteName = "SpeakerKeepTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let clock = ClockBox(Date(timeIntervalSince1970: 4_000_000))
        let edifier = AudioDeviceInfo(id: 9, uid: "edifier-m90-uid", name: "EDIFIER M90", sampleRate: 48_000)
        let monitor = MockAudioMonitor()
        monitor.devices = [edifier]
        monitor.defaultDevice = edifier
        monitor.activeAppsByDeviceID[edifier.id] = ["Google Chrome"]

        let coordinator = KeepAliveCoordinator(
            audioMonitor: monitor,
            tonePlayer: MockTonePlayer(),
            userDefaults: defaults,
            nowProvider: { clock.now },
            logFileURL: nil,
            autoStart: false
        )
        coordinator.selectDevice(uid: edifier.uid)

        monitor.activeAppsByDeviceID[edifier.id] = []
        coordinator.playTestNow()
        try await Task.sleep(nanoseconds: 50_000_000)
        clock.advance(by: 900)
        monitor.devices = []
        coordinator.refreshDevices()
        coordinator.evaluateState()
        coordinator.evaluateState()

        let disconnectLogs = coordinator.logs.filter { $0.message.hasPrefix("대상 장치 연결 끊김: EDIFIER M90") }
        #expect(disconnectLogs.count == 1)
        #expect(disconnectLogs.first?.message.contains("마지막 유지음 이후 15분") == true)

        let reconnected = AudioDeviceInfo(id: 19, uid: "edifier-m90-uid", name: "EDIFIER M90", sampleRate: 48_000)
        monitor.devices = [reconnected]
        coordinator.refreshDevices()
        coordinator.evaluateState()
        #expect(coordinator.logs.first?.message.hasPrefix("대상 장치 다시 연결됨: EDIFIER M90") == true)
    }

    @Test("Helper bundle IDs resolve to the running owner app; unknown ones resolve to nil")
    func testHelperOwnerName() {
        #expect(CoreAudioMonitor.owningAppName(forHelperBundleID: "com.apple.finder.helper") == "Finder")
        #expect(CoreAudioMonitor.owningAppName(forHelperBundleID: "com.example.nonexistent.helper") == nil)
    }

    @MainActor
    @Test("Startup tone plays even while another app plays, and not without a device")
    func testStartupTone() async throws {
        let suiteName = "SpeakerKeepTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let clock = ClockBox(Date(timeIntervalSince1970: 5_000_000))
        let edifier = AudioDeviceInfo(id: 3, uid: "edifier-m90-uid", name: "EDIFIER M90", sampleRate: 48_000)
        let monitor = MockAudioMonitor()
        monitor.devices = [edifier]
        monitor.defaultDevice = edifier
        monitor.activeAppsByDeviceID[edifier.id] = ["Spotify"]

        let player = MockTonePlayer()
        let coordinator = KeepAliveCoordinator(
            audioMonitor: monitor,
            tonePlayer: player,
            userDefaults: defaults,
            nowProvider: { clock.now },
            logFileURL: nil,
            autoStart: false
        )
        coordinator.settings.intervalSeconds = 600

        // 다른 앱 재생이 실제 소리인지 알 수 없으므로 재생 중이어도 한 번 내고, 카운트다운을 처음부터 센다
        coordinator.playStartupTone()
        try await Task.sleep(nanoseconds: 50_000_000)
        #expect(player.calls.count == 1)
        #expect(player.calls.first?.deviceID == 3)
        #expect(coordinator.logs.first?.message.hasPrefix("시작 유지음 출력 완료") == true)
        #expect(coordinator.status == .countingDown(remainingSeconds: 600, totalSeconds: 600))

        // 장치가 없으면 내지 않는다
        monitor.devices = []
        monitor.defaultDevice = nil
        coordinator.refreshDevices()
        coordinator.evaluateState()
        #expect(coordinator.status == .deviceUnavailable(deviceName: "선택된 오디오 장치"))
        coordinator.playStartupTone()
        try await Task.sleep(nanoseconds: 50_000_000)
        #expect(player.calls.count == 1)
    }

    @MainActor
    @Test("Volume step adjusts by the chosen percent, mutes at zero, and unmutes on step up")
    func testVolumeStep() {
        let suiteName = "SpeakerKeepTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let control = MockVolumeControl()
        control.level = 0.05
        let volume = VolumeStepController(
            volumeControl: control,
            userDefaults: defaults,
            permissionChecker: { _ in false },
            autoStart: false
        )
        #expect(volume.stepPercent == 2.0)
        var shown: [(Float, Bool)] = []
        volume.onVolumeChanged = { shown.append(($0, $1)) }

        volume.stepDown()
        #expect(abs(control.level - 0.03) < 0.0001)
        volume.stepPercent = 5
        volume.stepDown()
        #expect(control.level == 0)
        #expect(control.muted)
        #expect(volume.isMuted)

        volume.stepUp()
        #expect(abs(control.level - 0.05) < 0.0001)
        #expect(!control.muted)
        #expect(shown.count == 3)

        volume.toggleMute()
        #expect(control.muted)
        #expect(defaults.double(forKey: VolumeStepController.stepKey) == 5)

        volume.stepPercent = 100
        #expect(volume.stepPercent == 25)
        #expect(VolumeStepMath.next(current: 0.99, delta: 0.05).volume == 1)
    }
}
