import AppKit
import SpeakerKeepCore
import SwiftUI

@main
struct SpeakerKeepApp: App {
    @State private var coordinator = KeepAliveCoordinator()
    @State private var volume: VolumeStepController

    init() {
        // Ensure menu-bar-only accessory behavior even if launched directly as binary
        NSApplication.shared.setActivationPolicy(.accessory)
        let volume = VolumeStepController()
        volume.onVolumeChanged = { level, muted in
            VolumeHUDController.shared.show(volume: level, isMuted: muted)
        }
        _volume = State(initialValue: volume)
    }

    var body: some Scene {
        MenuBarExtra {
            MenuBarPopoverView(coordinator: coordinator, volume: volume)
        } label: {
            MenuBarLabelView(coordinator: coordinator)
        }
        .menuBarExtraStyle(.window)
    }
}

private struct MenuBarLabelView: View {
    let coordinator: KeepAliveCoordinator

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: iconName)
            if coordinator.settings.showCountdownInMenuBar, let text = statusText {
                Text(text)
                    .monospacedDigit()
            }
        }
    }

    private var iconName: String {
        switch coordinator.status {
        case .disabled:
            return "speaker.slash"
        case .deviceUnavailable:
            return "speaker.badge.exclamationmark"
        case .otherAudioPlaying:
            return "speaker.wave.2.fill"
        case .countingDown:
            return "speaker.wave.1"
        case .playingKeepAlive:
            return "waveform"
        }
    }

    private var statusText: String? {
        switch coordinator.status {
        case .disabled:
            return "꺼짐"
        case .deviceUnavailable:
            return "미연결"
        case .otherAudioPlaying:
            return "재생중"
        case .countingDown(let remaining, _):
            return TimeFormatting.formatCountdown(remaining)
        case .playingKeepAlive:
            return "유지음"
        }
    }
}
