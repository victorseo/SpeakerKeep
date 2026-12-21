import AppKit
import SpeakerKeepCore
import SwiftUI

struct MenuBarPopoverView: View {
    @Bindable var coordinator: KeepAliveCoordinator
    @Bindable var volume: VolumeStepController
    @State private var selectedTab: PopoverTab = .monitor

    enum PopoverTab: String, CaseIterable, Identifiable {
        case monitor = "모니터링"
        case volume = "볼륨"
        case settings = "설정"
        case logs = "로그"

        var id: String { rawValue }
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()

            Picker("", selection: $selectedTab) {
                ForEach(PopoverTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 8)

            Group {
                switch selectedTab {
                case .monitor:
                    monitorTab
                case .volume:
                    volumeTab
                case .settings:
                    settingsTab
                case .logs:
                    logsTab
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

            Divider()
            footerBar
        }
        .frame(width: 370, height: 470)
    }

    // MARK: - Header & Footer

    private var headerBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "hifispeaker.2.fill")
                .font(.title3)
                .foregroundStyle(coordinator.settings.isEnabled ? .blue : .secondary)

            VStack(alignment: .leading, spacing: 1) {
                Text("SpeakerKeep")
                    .font(.headline)
                Text("스피커 자동 절전 방지")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Toggle("", isOn: $coordinator.settings.isEnabled)
                .toggleStyle(.switch)
                .labelsHidden()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var footerBar: some View {
        HStack {
            if let lastPlayed = coordinator.lastPlayedDate {
                Text("최근 유지음: \(lastPlayed, format: .dateTime.hour().minute().second()) (\(coordinator.totalPlayedCount)회)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else {
                Text("주기: \(TimeFormatting.formatIntervalKorean(coordinator.settings.clampedIntervalSeconds))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button("종료") {
                NSApplication.shared.terminate(nil)
            }
            .buttonStyle(.borderless)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    // MARK: - Tab 1: Monitor

    private var monitorTab: some View {
        ScrollView {
            VStack(spacing: 12) {
                statusCard
                deviceSelectionCard
                currentRuleCard
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
        }
    }

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 10, height: 10)

                Text(statusTitle)
                    .font(.subheadline.weight(.semibold))

                Spacer()

                if case .countingDown(let remaining, _) = coordinator.status {
                    Text(TimeFormatting.formatCountdown(remaining))
                        .font(.system(.title3, design: .rounded).weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                }
            }

            Text(statusDescription)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if case .countingDown(let remaining, let total) = coordinator.status, total > 0 {
                let progress = min(max(1.0 - (remaining / total), 0.0), 1.0)
                ProgressView(value: progress)
                    .tint(statusColor)
            }

            HStack(spacing: 8) {
                Button {
                    coordinator.playTestNow()
                } label: {
                    Label("지금 테스트 재생", systemImage: "play.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(coordinator.resolvedTargetDevice == nil || coordinator.status == .playingKeepAlive)

                Button {
                    coordinator.resetCountdown()
                } label: {
                    Label("타이머 리셋", systemImage: "arrow.counterclockwise")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!coordinator.settings.isEnabled)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(statusColor.opacity(0.25), lineWidth: 1)
        )
    }

    private var deviceSelectionCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("체크할 사운드 출력 장치", systemImage: "speaker.wave.3")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                Spacer()

                Button {
                    coordinator.refreshDevices()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .help("장치 목록 새로고침")
            }

            Picker("출력 장치", selection: Binding(
                get: { coordinator.settings.selectedDeviceUID ?? "__system_default__" },
                set: { newValue in
                    coordinator.selectDevice(uid: newValue == "__system_default__" ? nil : newValue)
                }
            )) {
                Text("시스템 기본 출력 장치 (자동)")
                    .tag("__system_default__")

                if !coordinator.availableDevices.isEmpty {
                    Divider()
                    ForEach(coordinator.availableDevices) { device in
                        Text("\(device.name) (\(Int(device.sampleRate / 1000))kHz)")
                            .tag(device.uid)
                    }
                }

                if let selectedUID = coordinator.settings.selectedDeviceUID,
                   !coordinator.availableDevices.contains(where: { $0.uid == selectedUID }) {
                    Divider()
                    Text("\(coordinator.settings.selectedDeviceLastKnownName ?? "알 수 없는 장치") (연결 끊김)")
                        .tag(selectedUID)
                }
            }
            .labelsHidden()
            .frame(maxWidth: .infinity)

            if let target = coordinator.resolvedTargetDevice {
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .font(.caption2)
                    Text("감시 중: \(target.name) · \(Int(target.sampleRate)) Hz")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            } else {
                HStack(spacing: 4) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.caption2)
                    Text("대상 출력 장치가 연결되어 있지 않습니다.")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
    }

    private var currentRuleCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("현재 유지음 설정 요약")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            HStack {
                ruleBadge(title: "대기 주기", value: TimeFormatting.formatIntervalKorean(coordinator.settings.clampedIntervalSeconds))
                ruleBadge(title: "주파수/파형", value: waveformLabel)
                ruleBadge(title: "길이 / 음량", value: "\(String(format: "%.1f", coordinator.settings.clampedDurationSeconds))초 / \(Int(coordinator.settings.clampedGainDBFS))dB")
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
    }

    private func ruleBadge(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption.weight(.medium))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Tab 2: Settings

    private var settingsTab: some View {
        ScrollView {
            VStack(spacing: 12) {
                intervalSettingsCard
                soundSettingsCard
                appOptionsCard
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
        }
    }

    private var intervalSettingsCard: some View {
        let total = coordinator.settings.clampedIntervalSeconds
        let minutesBinding = Binding<Int>(
            get: { coordinator.settings.clampedIntervalSeconds / 60 },
            set: { newMinutes in
                let secs = coordinator.settings.clampedIntervalSeconds % 60
                coordinator.settings.intervalSeconds = max(10, newMinutes * 60 + secs)
            }
        )
        let secondsBinding = Binding<Int>(
            get: { coordinator.settings.clampedIntervalSeconds % 60 },
            set: { newSeconds in
                let mins = coordinator.settings.clampedIntervalSeconds / 60
                coordinator.settings.intervalSeconds = max(10, mins * 60 + newSeconds)
            }
        )

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("무음 대기 시간", systemImage: "timer")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(TimeFormatting.formatIntervalKorean(total))
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
            }

            HStack(spacing: 12) {
                Stepper(value: minutesBinding, in: 0...59) {
                    Text("\(minutesBinding.wrappedValue)분")
                        .monospacedDigit()
                        .font(.callout)
                }
                Stepper(value: secondsBinding, in: 0...59) {
                    Text("\(secondsBinding.wrappedValue)초")
                        .monospacedDigit()
                        .font(.callout)
                }
            }

            HStack(spacing: 6) {
                presetButton(title: "1분", seconds: 60)
                presetButton(title: "5분", seconds: 300)
                presetButton(title: "10분", seconds: 600)
                presetButton(title: "12분", seconds: 720)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
    }

    private func presetButton(title: String, seconds: Int) -> some View {
        let isSelected = coordinator.settings.clampedIntervalSeconds == seconds
        return Button(title) {
            coordinator.settings.intervalSeconds = seconds
        }
        .buttonStyle(.bordered)
        .tint(isSelected ? .blue : .secondary)
        .controlSize(.mini)
    }

    private var soundSettingsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("출력 사운드 설정", systemImage: "waveform")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            Picker("사운드 종류", selection: $coordinator.settings.waveform) {
                ForEach(KeepAliveWaveform.allCases) { waveform in
                    Text(waveform.displayName).tag(waveform)
                }
            }
            .labelsHidden()
            .frame(maxWidth: .infinity)

            if coordinator.settings.waveform == .customFrequency {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("주파수")
                            .font(.caption)
                        Spacer()
                        Text("\(Int(coordinator.settings.customFrequencyHz)) Hz")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: $coordinator.settings.customFrequencyHz, in: 15...22000, step: 100)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("재생 길이")
                        .font(.caption)
                    Spacer()
                    Text("\(String(format: "%.1f", coordinator.settings.durationSeconds))초")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Slider(value: $coordinator.settings.durationSeconds, in: 0.5...5.0, step: 0.5)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("출력 레벨 (음량)")
                        .font(.caption)
                    Spacer()
                    Text("\(Int(coordinator.settings.gainDBFS)) dBFS")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Slider(value: $coordinator.settings.gainDBFS, in: -60...(-6), step: 1)
                Text("참고: 너무 낮으면(-50 이하) 스피커가 무음으로 인식할 수 있고, 기본값(-24 dBFS)은 20kHz에서 귀에 들리지 않으면서 절전을 방지합니다.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Button {
                coordinator.playTestNow()
            } label: {
                Label("이 설정으로 테스트 재생", systemImage: "play.circle")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(coordinator.resolvedTargetDevice == nil || coordinator.status == .playingKeepAlive)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
    }

    private var appOptionsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("일반 옵션", systemImage: "gearshape")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            Toggle("메뉴 막대에 남은 시간 / 상태 표시", isOn: $coordinator.settings.showCountdownInMenuBar)
                .font(.caption)

            Toggle("Mac 로그인 시 자동 실행", isOn: Binding(
                get: { coordinator.launchAtLoginEnabled },
                set: { coordinator.setLaunchAtLogin($0) }
            ))
            .font(.caption)

            if let error = coordinator.launchAtLoginError {
                Text(error)
                    .font(.caption2)
                    .foregroundStyle(.red)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
    }

    // MARK: - Tab: Volume (VolumeStep 에서 옮김)

    private var volumeTab: some View {
        ScrollView {
            VStack(spacing: 12) {
                volumeLevelCard
                volumeStepCard
                mediaKeyCard
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
        }
        .onAppear { volume.refresh() }
    }

    private var volumeLevelCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("현재 볼륨 (시스템 기본 출력 장치)", systemImage: "speaker.wave.2")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(volume.isMuted ? "음소거" : "\(Int(round(volume.currentVolume * 100)))%")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                Button {
                    volume.toggleMute()
                } label: {
                    Image(systemName: volume.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .frame(width: 24)
                }
                .buttonStyle(.borderless)
                .help(volume.isMuted ? "음소거 해제" : "음소거")

                Slider(
                    value: Binding(
                        get: { Double(volume.currentVolume) },
                        set: { volume.setVolumeDirect(Float($0)) }
                    ),
                    in: 0...1
                )
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
    }

    private var volumeStepCard: some View {
        let stepText = String(format: "%.2g%%", volume.stepPercent)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("볼륨 키 한 번에 바뀌는 양", systemImage: "plusminus")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(stepText)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Slider(value: $volume.stepPercent, in: 1...25, step: 0.5)

            HStack(spacing: 6) {
                ForEach(VolumeStepController.presets, id: \.self) { preset in
                    Button {
                        volume.stepPercent = preset
                    } label: {
                        Text(String(format: "%.2g%%", preset))
                            .font(.caption2)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(abs(volume.stepPercent - preset) < 0.01 ? .accentColor : .secondary)
                }
            }

            HStack(spacing: 8) {
                Button {
                    volume.stepDown()
                } label: {
                    Label("-\(stepText)", systemImage: "minus").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)

                Button {
                    volume.stepUp()
                } label: {
                    Label("+\(stepText)", systemImage: "plus").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
    }

    private var mediaKeyCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("키보드 볼륨 키를 위 단계로 조절", isOn: $volume.mediaKeysEnabled)
                .font(.caption)

            if volume.mediaKeysEnabled {
                if !volume.hasAccessibility {
                    Label("볼륨 키를 쓰려면 손쉬운 사용 권한이 필요합니다", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                    Button("손쉬운 사용 권한 요청") {
                        volume.requestAccessibilityPermission()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                } else if volume.isTapActive {
                    Label("볼륨 키 동작 중", systemImage: "checkmark.circle.fill")
                        .font(.caption2)
                        .foregroundStyle(.green)
                } else {
                    Label("권한은 있지만 볼륨 키를 가로채지 못했습니다. 앱을 다시 켜 주세요", systemImage: "exclamationmark.circle")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
    }

    // MARK: - Tab 3: Logs

    private var logsTab: some View {
        VStack(spacing: 8) {
            HStack {
                Text("최근 활동 기록 (\(coordinator.logs.count))")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("지우기") {
                    coordinator.clearLogs()
                }
                .buttonStyle(.borderless)
                .font(.caption)
                .disabled(coordinator.logs.isEmpty)
            }
            .padding(.horizontal, 14)
            .padding(.top, 4)

            if coordinator.logs.isEmpty {
                Spacer()
                Text("기록된 활동이 없습니다.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(coordinator.logs) { entry in
                            HStack(alignment: .top, spacing: 8) {
                                Circle()
                                    .fill(logColor(entry.kind))
                                    .frame(width: 7, height: 7)
                                    .padding(.top, 5)

                                VStack(alignment: .leading, spacing: 1) {
                                    Text(entry.message)
                                        .font(.caption)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Text(entry.date, format: .dateTime.hour().minute().second())
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .monospacedDigit()
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 3)
                            Divider()
                        }
                    }
                    .padding(.horizontal, 14)
                }
            }
        }
    }

    // MARK: - Helpers

    private var statusColor: Color {
        switch coordinator.status {
        case .disabled: return .gray
        case .deviceUnavailable: return .orange
        case .otherAudioPlaying: return .blue
        case .countingDown: return .green
        case .playingKeepAlive: return .purple
        }
    }

    private var statusTitle: String {
        switch coordinator.status {
        case .disabled:
            return "모니터링 일시정지"
        case .deviceUnavailable(let name):
            return "장치 연결 대기 중 (\(name))"
        case .otherAudioPlaying:
            return "다른 앱 오디오 재생 중"
        case .countingDown:
            return "무음 감지 · 카운트다운 중"
        case .playingKeepAlive:
            return "유지음 재생 중..."
        }
    }

    private var statusDescription: String {
        switch coordinator.status {
        case .disabled:
            return "상단 스위치를 켜면 선택한 출력 장치의 무음 상태를 감시합니다."
        case .deviceUnavailable(let name):
            return "\(name) 장치가 연결되면 자동으로 무음 감시를 재개합니다."
        case .otherAudioPlaying(let apps):
            let appList = apps.joined(separator: ", ")
            return "감지된 앱: \(appList)\n소리가 멈추는 시점부터 타이머가 0에서 다시 시작됩니다."
        case .countingDown:
            return "현재 음성 출력이 없습니다. 카운트가 끝나면 들리지 않는 유지음을 재생하며, 중간에 다른 앱이 소리를 내면 즉시 리셋됩니다."
        case .playingKeepAlive:
            return "스피커 절전 방지를 위해 설정된 유지음을 출력하고 있습니다."
        }
    }

    private var waveformLabel: String {
        if coordinator.settings.waveform == .customFrequency {
            return "\(Int(coordinator.settings.customFrequencyHz)) Hz"
        }
        return coordinator.settings.waveform.shortLabel
    }

    private func logColor(_ kind: ActivityLogEntry.Kind) -> Color {
        switch kind {
        case .played: return .purple
        case .audioDetected: return .blue
        case .silenceStarted: return .green
        case .system: return .gray
        case .error: return .red
        }
    }
}
