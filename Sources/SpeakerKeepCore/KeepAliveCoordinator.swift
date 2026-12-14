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
    /// 스피커에 마지막으로 실제 신호가 간 시각(다른 앱 재생 중이거나 유지음 출력 완료)
    private var lastAudibleDate: Date?
    private var isDeviceUnavailable = false
    private var silentStreamAppsLogged: [String] = []
    private var lastTickDate: Date?
    private let logFileURL: URL?
    private let logDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ko_KR")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    public static let defaultLogFileURL: URL = FileManager.default
        .homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/SpeakerKeep/activity.log")
    private static let maxLogFileBytes = 1_000_000
    private static let tickGapWarningSeconds: TimeInterval = 10

    private static let settingsKey = "SpeakerKeep.settings.v1"
    private static let maxLogCount = 50

    public init(
        audioMonitor: AudioMonitorProviding = CoreAudioMonitor(),
        tonePlayer: KeepAliveTonePlaying = AVTonePlayer(),
        userDefaults: UserDefaults = .standard,
        nowProvider: @escaping () -> Date = { Date() },
        currentPID: pid_t = ProcessInfo.processInfo.processIdentifier,
        logFileURL: URL? = KeepAliveCoordinator.defaultLogFileURL,
        autoStart: Bool = true
    ) {
        self.logFileURL = logFileURL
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
        playStartupTone()
    }

    /// 앱이 켜지기 전에 스피커가 얼마나 오래 무음이었는지 알 수 없으므로,
    /// 시작하자마자 유지음을 한 번 내서 스피커의 대기 타이머를 확실히 초기화한다.
    /// 다른 앱이 이미 소리를 내고 있으면 스피커에 신호가 가고 있으므로 건너뛴다.
    public func playStartupTone() {
        guard settings.isEnabled, !isPlayingKeepAlive else { return }
        guard case .countingDown = status, let target = resolvedTargetDevice else { return }
        triggerKeepAlivePlayback(on: target, reason: .startup)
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
        let now = nowProvider()
        // 앱이 멈췄거나(App Nap, 메인 스레드 지연) 시스템이 잠들었던 흔적을 남긴다
        if let last = lastTickDate, now.timeIntervalSince(last) > Self.tickGapWarningSeconds {
            appendLog(
                "타이머 지연 감지 — \(Int(now.timeIntervalSince(last)))초 동안 점검이 멈춰 있었습니다",
                kind: .error
            )
        }
        lastTickDate = now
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
        triggerKeepAlivePlayback(on: target, reason: .manualTest)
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
            if !isDeviceUnavailable {
                isDeviceUnavailable = true
                var message = "대상 장치 연결 끊김: \(missingName)"
                if let lastAudibleDate {
                    let gap = Int(now.timeIntervalSince(lastAudibleDate))
                    message += " — 마지막 소리 이후 \(TimeFormatting.formatIntervalKorean(gap)) (스피커 대기 진입 추정)"
                }
                appendLog(message, kind: .error)
            }
            silenceStartDate = nil
            wasOtherAudioPlaying = false
            status = .deviceUnavailable(deviceName: missingName)
            return
        }

        if isDeviceUnavailable {
            isDeviceUnavailable = false
            appendLog("대상 장치 다시 연결됨: \(target.name) — 카운트다운 처음부터", kind: .system)
        } else if let previousID = lastObservedDeviceID, previousID != target.id {
            appendLog("대상 장치 바뀜: \(target.name) — 카운트다운 처음부터", kind: .system)
        }

        if lastObservedDeviceID != target.id {
            lastObservedDeviceID = target.id
            silenceStartDate = nil
            wasOtherAudioPlaying = false
        }

        let activeApps = audioMonitor.activeOutputApps(on: target.id, excludingPID: currentPID)
        if activeApps.isEmpty {
            // 출력 스트림만 열고 장치는 돌리지 않는 앱(음소거 영상 등)은 재생으로 보지 않는다
            let silentApps = audioMonitor.silentStreamApps(on: target.id, excludingPID: currentPID)
            if !silentApps.isEmpty && silentApps != silentStreamAppsLogged {
                appendLog(
                    "무음 스트림 무시 (\(silentApps.joined(separator: ", "))) — 장치 미동작, 타이머 유지",
                    kind: .system
                )
            }
            silentStreamAppsLogged = silentApps
        }
        if !activeApps.isEmpty {
            lastAudibleDate = now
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
            lastAudibleDate = now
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
            triggerKeepAlivePlayback(on: target, reason: .scheduled)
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

    private enum PlaybackReason {
        case scheduled
        case manualTest
        case startup

        var logPrefix: String {
            switch self {
            case .scheduled: return "유지음 출력 완료"
            case .manualTest: return "테스트 유지음 재생"
            case .startup: return "시작 유지음 출력 완료"
            }
        }
    }

    private func triggerKeepAlivePlayback(on device: AudioDeviceInfo, reason: PlaybackReason) {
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
                    self.lastAudibleDate = self.nowProvider()
                    self.totalPlayedCount += 1
                    self.silenceStartDate = self.nowProvider()
                    self.wasOtherAudioPlaying = false
                    let prefix = reason.logPrefix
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
        writeLogToFile(entry)
    }

    /// 화면 로그는 메모리에 50건만 남고 앱을 다시 켜면 사라지므로 파일에도 남긴다
    private func writeLogToFile(_ entry: ActivityLogEntry) {
        guard let logFileURL else { return }
        let line = "\(logDateFormatter.string(from: entry.date)) [\(entry.kind.rawValue)] \(entry.message)\n"
        guard let data = line.data(using: .utf8) else { return }
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: logFileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let attrs = try? fm.attributesOfItem(atPath: logFileURL.path),
               let size = attrs[.size] as? Int, size > Self.maxLogFileBytes {
                let rotated = logFileURL.appendingPathExtension("1")
                try? fm.removeItem(at: rotated)
                try? fm.moveItem(at: logFileURL, to: rotated)
            }
            if !fm.fileExists(atPath: logFileURL.path) {
                fm.createFile(atPath: logFileURL.path, contents: nil)
            }
            let handle = try FileHandle(forWritingTo: logFileURL)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
        } catch {
            // 파일 기록 실패는 화면 로그에 영향을 주지 않는다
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
