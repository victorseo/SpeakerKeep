import Foundation
import Observation

/// 볼륨 키를 원하는 단계(기본 2%)로 조절한다(VolumeStep 에서 옮김).
@MainActor
@Observable
public final class VolumeStepController {
    public private(set) var currentVolume: Float = 0
    public private(set) var isMuted: Bool = false
    public private(set) var hasAccessibility: Bool = false
    public private(set) var isTapActive: Bool = false

    public var stepPercent: Double {
        didSet {
            let clamped = Self.clampStep(stepPercent)
            if clamped != stepPercent { stepPercent = clamped; return }
            userDefaults.set(stepPercent, forKey: Self.stepKey)
        }
    }

    public var mediaKeysEnabled: Bool {
        didSet {
            guard mediaKeysEnabled != oldValue else { return }
            userDefaults.set(mediaKeysEnabled, forKey: Self.mediaKeysKey)
            updateTap()
        }
    }

    /// 볼륨을 바꿀 때마다 불린다(화면 가운데 아래 볼륨 표시용)
    public var onVolumeChanged: ((Float, Bool) -> Void)?

    private let volumeControl: SystemVolumeControlling
    private let userDefaults: UserDefaults
    private let permissionChecker: (Bool) -> Bool
    private var mediaKeyTap: MediaKeyTap?
    private var permissionTimer: Timer?

    public static let stepKey = "SpeakerKeep.volumeStepPercent"
    public static let mediaKeysKey = "SpeakerKeep.volumeMediaKeysEnabled"
    public static let presets: [Double] = [1, 2, 3, 5, 6.25, 10]

    public init(
        volumeControl: SystemVolumeControlling = CoreAudioVolumeControl(),
        userDefaults: UserDefaults = .standard,
        permissionChecker: @escaping (Bool) -> Bool = { MediaKeyTap.hasAccessibilityPermission(prompt: $0) },
        autoStart: Bool = true
    ) {
        self.volumeControl = volumeControl
        self.userDefaults = userDefaults
        self.permissionChecker = permissionChecker
        let savedStep = userDefaults.double(forKey: Self.stepKey)
        self.stepPercent = savedStep > 0 ? Self.clampStep(savedStep) : 2.0
        self.mediaKeysEnabled = userDefaults.object(forKey: Self.mediaKeysKey) as? Bool ?? true
        refresh()
        if autoStart {
            mediaKeyTap = MediaKeyTap { [weak self] action in
                Task { @MainActor [weak self] in self?.handle(action) }
            }
            updateTap()
        }
    }

    private static func clampStep(_ value: Double) -> Double {
        min(25, max(0.5, value))
    }

    public func refresh() {
        let volume = volumeControl.volume()
        if volume != currentVolume { currentVolume = volume }
        let muted = volumeControl.isMuted()
        if muted != isMuted { isMuted = muted }
    }

    public func stepUp() { adjust(by: Float(stepPercent / 100)) }
    public func stepDown() { adjust(by: -Float(stepPercent / 100)) }

    public func toggleMute() {
        let newMuted = !volumeControl.isMuted()
        volumeControl.setMuted(newMuted)
        currentVolume = volumeControl.volume()
        isMuted = newMuted
        onVolumeChanged?(currentVolume, isMuted)
    }

    public func setVolumeDirect(_ value: Float) {
        let clamped = max(0, min(1, value))
        volumeControl.setVolume(clamped)
        if clamped > 0 && volumeControl.isMuted() {
            volumeControl.setMuted(false)
        }
        currentVolume = clamped
        isMuted = clamped == 0 ? true : volumeControl.isMuted()
    }

    public func requestAccessibilityPermission() {
        _ = permissionChecker(true)
        updateTap()
    }

    private func adjust(by delta: Float) {
        let result = VolumeStepMath.next(current: volumeControl.volume(), delta: delta)
        if result.muted == false && volumeControl.isMuted() {
            volumeControl.setMuted(false)
        }
        volumeControl.setVolume(result.volume)
        if result.muted == true {
            volumeControl.setMuted(true)
        }
        currentVolume = result.volume
        isMuted = result.muted ?? volumeControl.isMuted()
        onVolumeChanged?(currentVolume, isMuted)
    }

    private func handle(_ action: MediaKeyTap.KeyAction) {
        switch action {
        case .volumeUp: stepUp()
        case .volumeDown: stepDown()
        case .mute: toggleMute()
        }
    }

    /// 권한이 생길 때까지만 2초마다 확인하고, 키 가로채기가 시작되면 확인을 멈춘다(에너지 절약)
    private func updateTap() {
        guard let mediaKeyTap else { return }
        let trusted = permissionChecker(false)
        if trusted != hasAccessibility { hasAccessibility = trusted }

        if mediaKeysEnabled && trusted {
            let active = mediaKeyTap.start()
            if active != isTapActive { isTapActive = active }
        } else {
            mediaKeyTap.stop()
            if isTapActive { isTapActive = false }
        }

        let needsPolling = mediaKeysEnabled && !isTapActive
        if needsPolling && permissionTimer == nil {
            let timer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in self?.updateTap() }
            }
            timer.tolerance = 0.5
            permissionTimer = timer
        } else if !needsPolling {
            permissionTimer?.invalidate()
            permissionTimer = nil
        }
    }
}
