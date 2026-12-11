@preconcurrency import AVFAudio
import AudioToolbox
import Foundation

public protocol KeepAliveTonePlaying: Sendable {
    func play(
        deviceID: UInt32,
        deviceSampleRate: Double,
        waveform: KeepAliveWaveform,
        customFrequencyHz: Double,
        durationSeconds: Double,
        gainDBFS: Double
    ) async throws
}

public enum ToneGenerator {
    public static func generateSamples(
        sampleRate: Double,
        waveform: KeepAliveWaveform,
        customFrequencyHz: Double,
        durationSeconds: Double,
        gainDBFS: Double
    ) -> [Float] {
        let clampedDuration = min(max(durationSeconds, 0.3), 10.0)
        let clampedGainDB = min(max(gainDBFS, -60.0), -6.0)
        let linearAmplitude = Float(pow(10.0, clampedGainDB / 20.0))

        let frameCount = max(1, Int(round(sampleRate * clampedDuration)))
        let fadeSeconds = min(0.1, clampedDuration * 0.2)
        let fadeFrames = max(1, Int(round(sampleRate * fadeSeconds)))

        var samples = [Float](repeating: 0, count: frameCount)

        let frequencyHz: Double? = switch waveform {
        case .ultrasonic20kHz: 20_000
        case .ultrasonic19kHz: 19_000
        case .infrasonic18Hz: 18
        case .microWhiteNoise: nil
        case .customFrequency: min(max(customFrequencyHz, 10), max(100, sampleRate * 0.48))
        }

        if let freq = frequencyHz {
            // Clamp below Nyquist to avoid aliasing
            let safeFreq = min(freq, sampleRate * 0.48)
            let phaseStep = 2.0 * Double.pi * safeFreq / sampleRate
            for i in 0..<frameCount {
                let raw = Float(sin(Double(i) * phaseStep))
                let env = envelope(index: i, totalFrames: frameCount, fadeFrames: fadeFrames)
                samples[i] = raw * linearAmplitude * env
            }
        } else {
            // Deterministic LCG PRNG for smooth, reproducible low-level white noise
            var state: UInt64 = 0x5EED_CAFE_BABE_1234
            for i in 0..<frameCount {
                state = state &* 6364136223846793005 &+ 1442695040888963407
                let normalized = Float(Double(state >> 33) / Double(UInt32.max >> 1) - 1.0)
                let env = envelope(index: i, totalFrames: frameCount, fadeFrames: fadeFrames)
                samples[i] = normalized * linearAmplitude * env
            }
        }

        return samples
    }

    private static func envelope(index: Int, totalFrames: Int, fadeFrames: Int) -> Float {
        if index < fadeFrames {
            let t = Double(index) / Double(fadeFrames)
            return Float(0.5 * (1.0 - cos(Double.pi * t)))
        }
        let fromEnd = totalFrames - 1 - index
        if fromEnd < fadeFrames {
            let t = Double(fromEnd) / Double(fadeFrames)
            return Float(0.5 * (1.0 - cos(Double.pi * t)))
        }
        return 1.0
    }
}

public enum TonePlayerError: LocalizedError {
    case formatCreationFailed
    case bufferCreationFailed

    public var errorDescription: String? {
        switch self {
        case .formatCreationFailed:
            return "오디오 포맷을 생성할 수 없습니다."
        case .bufferCreationFailed:
            return "오디오 버퍼를 생성할 수 없습니다."
        }
    }
}

public final class AVTonePlayer: KeepAliveTonePlaying {
    public init() {}

    public func play(
        deviceID: UInt32,
        deviceSampleRate: Double,
        waveform: KeepAliveWaveform,
        customFrequencyHz: Double,
        durationSeconds: Double,
        gainDBFS: Double
    ) async throws {
        let clampedDuration = min(max(durationSeconds, 0.3), 10.0)
        let targetSampleRate = deviceSampleRate >= 44_100 ? deviceSampleRate : 48_000

        let monoSamples = ToneGenerator.generateSamples(
            sampleRate: targetSampleRate,
            waveform: waveform,
            customFrequencyHz: customFrequencyHz,
            durationSeconds: clampedDuration,
            gainDBFS: gainDBFS
        )

        guard let format = AVAudioFormat(standardFormatWithSampleRate: targetSampleRate, channels: 2) else {
            throw TonePlayerError.formatCreationFailed
        }

        let frameCount = AVAudioFrameCount(monoSamples.count)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else {
            throw TonePlayerError.bufferCreationFailed
        }
        buffer.frameLength = frameCount

        if let channelData = buffer.floatChannelData {
            monoSamples.withUnsafeBufferPointer { src in
                guard let base = src.baseAddress else { return }
                channelData[0].update(from: base, count: monoSamples.count)
                channelData[1].update(from: base, count: monoSamples.count)
            }
        }

        let engine = AVAudioEngine()
        let playerNode = AVAudioPlayerNode()

        // Route playback explicitly to the monitored output device
        try engine.outputNode.auAudioUnit.setDeviceID(AudioObjectID(deviceID))

        engine.attach(playerNode)
        engine.connect(playerNode, to: engine.mainMixerNode, format: format)

        engine.prepare()
        try engine.start()

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            final class OnceBox: @unchecked Sendable {
                private let lock = NSLock()
                private var resumed = false

                func resumeOnce(_ block: () -> Void) {
                    lock.lock()
                    defer { lock.unlock() }
                    guard !resumed else { return }
                    resumed = true
                    block()
                }
            }

            let once = OnceBox()

            // Safety timeout in case device disconnects mid-playback
            let timeoutNs = UInt64((clampedDuration + 1.5) * 1_000_000_000)
            Task.detached {
                try? await Task.sleep(nanoseconds: timeoutNs)
                once.resumeOnce {
                    continuation.resume()
                }
            }

            playerNode.scheduleBuffer(buffer, at: nil, options: [], completionCallbackType: .dataPlayedBack) { _ in
                once.resumeOnce {
                    continuation.resume()
                }
            }
            playerNode.play()
        }

        playerNode.stop()
        engine.stop()
    }
}
