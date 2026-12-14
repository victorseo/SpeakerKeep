import Foundation

public struct AudioDeviceInfo: Identifiable, Hashable, Sendable {
    public let id: UInt32
    public let uid: String
    public let name: String
    public let sampleRate: Double

    public init(id: UInt32, uid: String, name: String, sampleRate: Double) {
        self.id = id
        self.uid = uid
        self.name = name
        self.sampleRate = sampleRate
    }
}

public enum KeepAliveWaveform: String, CaseIterable, Identifiable, Codable, Sendable {
    case ultrasonic20kHz
    case ultrasonic19kHz
    case infrasonic18Hz
    case microWhiteNoise
    case customFrequency

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .ultrasonic20kHz:
            return "20 kHz 초고주파 (기본)"
        case .ultrasonic19kHz:
            return "19 kHz 초고주파"
        case .infrasonic18Hz:
            return "18 Hz 초저주파 (블루투스 권장)"
        case .microWhiteNoise:
            return "초미세 화이트 노이즈"
        case .customFrequency:
            return "직접 주파수 지정"
        }
    }

    public var shortLabel: String {
        switch self {
        case .ultrasonic20kHz: return "20 kHz"
        case .ultrasonic19kHz: return "19 kHz"
        case .infrasonic18Hz: return "18 Hz"
        case .microWhiteNoise: return "화이트 노이즈"
        case .customFrequency: return "사용자 지정"
        }
    }
}

public struct KeepAliveSettings: Codable, Equatable, Sendable {
    public var isEnabled: Bool = true
    public var intervalSeconds: Int = 600 // 10분 (스피커 15분 대기 기준 5분 여유)
    public var waveform: KeepAliveWaveform = .ultrasonic20kHz
    public var customFrequencyHz: Double = 20000
    public var durationSeconds: Double = 2.0
    public var gainDBFS: Double = -24.0
    public var selectedDeviceUID: String? = nil // nil = 시스템 기본 출력 장치
    public var selectedDeviceLastKnownName: String? = nil
    public var showCountdownInMenuBar: Bool = true

    public init(
        isEnabled: Bool = true,
        intervalSeconds: Int = 600,
        waveform: KeepAliveWaveform = .ultrasonic20kHz,
        customFrequencyHz: Double = 20000,
        durationSeconds: Double = 2.0,
        gainDBFS: Double = -24.0,
        selectedDeviceUID: String? = nil,
        selectedDeviceLastKnownName: String? = nil,
        showCountdownInMenuBar: Bool = true
    ) {
        self.isEnabled = isEnabled
        self.intervalSeconds = intervalSeconds
        self.waveform = waveform
        self.customFrequencyHz = customFrequencyHz
        self.durationSeconds = durationSeconds
        self.gainDBFS = gainDBFS
        self.selectedDeviceUID = selectedDeviceUID
        self.selectedDeviceLastKnownName = selectedDeviceLastKnownName
        self.showCountdownInMenuBar = showCountdownInMenuBar
    }

    public var effectiveFrequencyHz: Double? {
        switch waveform {
        case .ultrasonic20kHz: return 20000
        case .ultrasonic19kHz: return 19000
        case .infrasonic18Hz: return 18
        case .microWhiteNoise: return nil
        case .customFrequency: return min(max(customFrequencyHz, 10), 22000)
        }
    }

    public var clampedIntervalSeconds: Int {
        min(max(intervalSeconds, 10), 3600)
    }

    public var clampedDurationSeconds: Double {
        min(max(durationSeconds, 0.3), 10.0)
    }

    public var clampedGainDBFS: Double {
        min(max(gainDBFS, -60.0), -6.0)
    }
}

public enum MonitorStatus: Equatable, Sendable {
    case disabled
    case deviceUnavailable(deviceName: String)
    case otherAudioPlaying(appNames: [String])
    case countingDown(remainingSeconds: TimeInterval, totalSeconds: TimeInterval)
    case playingKeepAlive
}

public struct ActivityLogEntry: Identifiable, Equatable, Sendable {
    public enum Kind: String, Sendable {
        case played
        case audioDetected
        case silenceStarted
        case system
        case error
    }

    public let id: UUID
    public let date: Date
    public let message: String
    public let kind: Kind

    public init(id: UUID = UUID(), date: Date = Date(), message: String, kind: Kind) {
        self.id = id
        self.date = date
        self.message = message
        self.kind = kind
    }
}

public enum TimeFormatting {
    public static func formatCountdown(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(ceil(seconds)))
        let minutes = total / 60
        let secs = total % 60
        return String(format: "%02d:%02d", minutes, secs)
    }

    public static func formatIntervalKorean(_ seconds: Int) -> String {
        let mins = seconds / 60
        let secs = seconds % 60
        if mins > 0 && secs > 0 {
            return "\(mins)분 \(secs)초"
        } else if mins > 0 {
            return "\(mins)분"
        } else {
            return "\(secs)초"
        }
    }
}
