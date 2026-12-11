import AppKit
import Foundation
import Observation
import ServiceManagement

@MainActor
@Observable
public final class KeepAliveCoordinator {
    public private(set) var availableDevices: [AudioDeviceInfo] = []
    public private(set) var defaultDevice: AudioDeviceInfo?
    public private(set) var resolvedTargetDevice: AudioDeviceInfo?
    public private(set) var status: MonitorStatus = .disabled
    public private(set) var logs: [ActivityLogEntry] = []
    public private(set) var lastPlayedDate: Date?
    public private(set) var totalPlayedCount: Int = 0
    public private(set) var launchAtLoginEnabled: Bool = false
    public private(set) var launchAtLoginError: String?

    public var settings: KeepAliveSettings {
        didSet {
            guard settings != oldValue else { return }
            saveSettings()
            if settings.isEnabled != oldValue.isEnabled {
                updateAppNapActivity()
                silenceStartDate = nil
                appendLog(
                    settings.isEnabled ? "모니터링 활성화됨" : "모니터링 일시정지됨",
                    kind: .system
                )
            }
            if settings.selectedDeviceUID != oldValue.selectedDeviceUID {
                silenceStartDate = nil
                refreshDevices()
            }
            evaluateState()
        }
    }

    private let audioMonitor: AudioMonitorProviding
    private let tonePlayer: KeepAliveTonePlaying
    private let userDefaults: UserDefaults
    private let nowProvider: () -> Date
    private let currentPID: pid_t

    private var timer: Timer?
    private var wakeObserver: NSObjectProtocol?
    private var activityToken: NSObjectProtocol?

    private var silenceStartDate: Date?
    private var isPlayingKeepAlive = false
    private var wasOtherAudioPlaying = false
    private var lastObservedDeviceID: UInt32?

    private static let settingsKey = "SpeakerKeep.settings.v1"
    private static let maxLogCount = 50

    public init(
        audioMonitor: AudioMonitorProviding = CoreAudioMonitor(),
        tonePlayer: KeepAliveTonePlaying = AVTonePlayer(),
        userDefaults: UserDefaults = .standard,
        nowProvider: @escaping () -> Date = { Date() },
        currentPID: pid_t = ProcessInfo.processInfo.processIdentifier,
        autoStart: Bool = true
    ) {
        self.audioMonitor = audioMonitor
        self.tonePlayer = tonePlayer
        self.userDefaults = userDefaults
        self.nowProvider = nowProvider
        self.currentPID = currentPID
        self.settings = Self.loadSettings(from: userDefaults)

        refreshLaunchAtLoginStatus()
        refreshDevices()

        if autoStart {
            startMonitoring()
        } else {
            evaluateState()
        }
    }

    public func startMonitoring() {
        updateAppNapActivity()
        audioMonitor.startObservingChanges { [weak self] in
            Task { @MainActor [weak self] in
                self?.handleAudioSystemChange()
            }
        }

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleSystemWake()
            }
        }

        timer?.invalidate()
        let newTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.tick()
            }
        }
        newTimer.tolerance = 0.1
        RunLoop.main.add(newTimer, forMode: .common)
        timer = newTimer

        appendLog("SpeakerKeep 시작됨", kind: .system)
        evaluateState()
    }

    public func stopMonitoring() {
        timer?.invalidate()
        timer = nil
        audioMonitor.stopObservingChanges()
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
        endAppNapActivity()
    }

    public func refreshDevices() {
        availableDevices = audioMonitor.listOutputDevices()
        defaultDevice = audioMonitor.defaultOutputDevice()
        resolvedTargetDevice = resolveTargetDevice()

        if let uid = settings.selectedDeviceUID,
           let matched = availableDevices.first(where: { $0.uid == uid }),
           settings.selectedDeviceLastKnownName != matched.name {
            settings.selectedDeviceLastKnownName = matched.name
        }
    }

    public func selectDevice(uid: String?) {
        settings.selectedDeviceUID = uid
        if let uid, let matched = availableDevices.first(where: { $0.uid == uid }) {
            settings.selectedDeviceLastKnownName = matched.name
            appendLog("모니터링 장치 지정: \(matched.name)", kind: .system)
        } else {
            settings.selectedDeviceLastKnownName = nil
            appendLog("모니터링 장치 지정: 시스템 기본 출력 장치", kind: .system)
        }
        silenceStartDate = nil
        wasOtherAudioPlaying = false
        refreshDevices()
        evaluateState()
    }

    public func tick() {
        evaluateState()
    }

    public func resetCountdown() {
        silenceStartDate = nowProvider()
        evaluateState()
    }

    public func playTestNow() {
        refreshDevices()
        guard let target = resolvedTargetDevice else {
            appendLog("테스트 재생 실패: 연결된 대상 출력 장치가 없습니다.", kind: .error)
            return
        }
        triggerKeepAlivePlayback(on: target, isManualTest: true)
    }

    public func clearLogs() {
        logs.removeAll()
    }

    public func setLaunchAtLogin(_ enabled: Bool) {
        launchAtLoginError = nil
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            refreshLaunchAtLoginStatus()
        } catch {
            launchAtLoginError = "로그인 항목 설정 실패: \(error.localizedDescription)"
            refreshLaunchAtLoginStatus()
        }
    }

    public func refreshLaunchAtLoginStatus() {
        launchAtLoginEnabled = (SMAppService.mainApp.status == .enabled)
    }

    // MARK: - State Machine

    public func evaluateState() {
        let now = nowProvider()

        guard settings.isEnabled else {
            silenceStartDate = nil
            wasOtherAudioPlaying = false
            status = .disabled
            return
        }

        if isPlayingKeepAlive {
            status = .playingKeepAlive
            return
        }

        resolvedTargetDevice = resolveTargetDevice()
        guard let target = resolvedTargetDevice else {
            let missingName = settings.selectedDeviceLastKnownName ?? "선택된 오디오 장치"
            silenceStartDate = nil
            wasOtherAudioPlaying = false
            status = .deviceUnavailable(deviceName: missingName)
            return
        }

        if lastObservedDeviceID != target.id {
            lastObservedDeviceID = target.id
            silenceStartDate = nil
            wasOtherAudioPlaying = false
        }

        let activeApps = audioMonitor.activeOutputApps(on: target.id, excludingPID: currentPID)
        if !activeApps.isEmpty {
            if !wasOtherAudioPlaying {
                appendLog("재생 감지 (\(activeApps.joined(separator: ", "))) — 타이머 리셋", kind: .audioDetected)
            }
            wasOtherAudioPlaying = true
            silenceStartDate = nil
            status = .otherAudioPlaying(appNames: activeApps)
            return
        }

        if wasOtherAudioPlaying {
            wasOtherAudioPlaying = false
            silenceStartDate = now
            appendLog(
                "음성 출력 중단 — \(TimeFormatting.formatIntervalKorean(settings.clampedIntervalSeconds)) 카운트다운 시작",
                kind: .silenceStarted
            )
        } else if silenceStartDate == nil {
            silenceStartDate = now
        }

        let interval = TimeInterval(settings.clampedIntervalSeconds)
        let elapsed = max(0, now.timeIntervalSince(silenceStartDate ?? now))
        let remaining = max(0, interval - elapsed)

        if remaining <= 0 {
            triggerKeepAlivePlayback(on: target, isManualTest: false)
        } else {
            status = .countingDown(remainingSeconds: remaining, totalSeconds: interval)
        }
    }

    // MARK: - Private Helpers

    private func resolveTargetDevice() -> AudioDeviceInfo? {
        if let uid = settings.selectedDeviceUID {
            return availableDevices.first { $0.uid == uid }
        }
        return defaultDevice ?? availableDevices.first
    }

    private func triggerKeepAlivePlayback(on device: AudioDeviceInfo, isManualTest: Bool) {
        guard !isPlayingKeepAlive else { return }
        isPlayingKeepAlive = true
        status = .playingKeepAlive

        let waveform = settings.waveform
        let customFreq = settings.customFrequencyHz
        let duration = settings.clampedDurationSeconds
        let gainDB = settings.clampedGainDBFS

        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.tonePlayer.play(
                    deviceID: device.id,
                    deviceSampleRate: device.sampleRate,
                    waveform: waveform,
                    customFrequencyHz: customFreq,
                    durationSeconds: duration,
                    gainDBFS: gainDB
                )
                await MainActor.run {
                    self.isPlayingKeepAlive = false
                    self.lastPlayedDate = self.nowProvider()
                    self.totalPlayedCount += 1
                    self.silenceStartDate = self.nowProvider()
                    self.wasOtherAudioPlaying = false
                    let prefix = isManualTest ? "테스트 유지음 재생" : "유지음 출력 완료"
                    let freqText: String
                    if waveform == .customFrequency {
                        freqText = "\(Int(customFreq)) Hz"
                    } else {
                        freqText = waveform.shortLabel
                    }
                    self.appendLog(
                        "\(prefix) (\(freqText), \(String(format: "%.1f", duration))초, \(Int(gainDB)) dBFS) → \(device.name)",
                        kind: .played
                    )
                    self.evaluateState()
                }
            } catch {
                await MainActor.run {
                    self.isPlayingKeepAlive = false
                    self.silenceStartDate = self.nowProvider()
                    self.appendLog("유지음 재생 오류: \(error.localizedDescription)", kind: .error)
                    self.evaluateState()
                }
            }
        }
    }

    private func handleAudioSystemChange() {
        refreshDevices()
        evaluateState()
    }

    private func handleSystemWake() {
        silenceStartDate = nil
        wasOtherAudioPlaying = false
        refreshDevices()
        appendLog("시스템 깨어남 감지 — 카운트다운 초기화", kind: .system)
        evaluateState()
    }

    private func updateAppNapActivity() {
        if settings.isEnabled {
            if activityToken == nil {
                activityToken = ProcessInfo.processInfo.beginActivity(
                    options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
                    reason: "Monitor speaker audio output and prevent auto-standby"
                )
            }
        } else {
            endAppNapActivity()
        }
    }

    private func endAppNapActivity() {
        if let token = activityToken {
            ProcessInfo.processInfo.endActivity(token)
            activityToken = nil
        }
    }

    private func appendLog(_ message: String, kind: ActivityLogEntry.Kind) {
        let entry = ActivityLogEntry(date: nowProvider(), message: message, kind: kind)
        logs.insert(entry, at: 0)
        if logs.count > Self.maxLogCount {
            logs.removeLast(logs.count - Self.maxLogCount)
        }
    }

    private func saveSettings() {
        if let data = try? JSONEncoder().encode(settings) {
            userDefaults.set(data, forKey: Self.settingsKey)
        }
    }

    private static func loadSettings(from userDefaults: UserDefaults) -> KeepAliveSettings {
        guard let data = userDefaults.data(forKey: settingsKey),
              let decoded = try? JSONDecoder().decode(KeepAliveSettings.self, from: data) else {
            return KeepAliveSettings()
        }
        return decoded
    }
}
