import AppKit
import SwiftUI

/// 볼륨 키를 누를 때 화면 가운데 아래에 잠깐 뜨는 볼륨 표시(VolumeStep 에서 옮김)
struct VolumeHUDView: View {
    let volume: Float
    let isMuted: Bool

    private var iconName: String {
        if isMuted || volume <= 0.001 { return "speaker.slash.fill" }
        if volume < 0.33 { return "speaker.wave.1.fill" }
        if volume < 0.66 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }

    private var percentageText: String {
        isMuted ? "음소거" : "\(Int(round(volume * 100)))%"
    }

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: iconName)
                .font(.system(size: 52, weight: .medium))
                .foregroundStyle(.primary)
                .frame(height: 60)
                .contentTransition(.symbolEffect(.replace))

            Text(percentageText)
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .foregroundStyle(.secondary)
                .monospacedDigit()

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.18))
                        .frame(height: 8)
                    Capsule()
                        .fill(isMuted ? Color.secondary.opacity(0.4) : Color.primary)
                        .frame(
                            width: isMuted ? 0 : max(0, min(geo.size.width, geo.size.width * CGFloat(volume))),
                            height: 8
                        )
                        .animation(.easeOut(duration: 0.1), value: volume)
                }
            }
            .frame(height: 8)
            .padding(.horizontal, 4)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 20)
        .frame(width: 200, height: 170)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
        )
    }
}

@MainActor
final class VolumeHUDController {
    static let shared = VolumeHUDController()

    private var panel: NSPanel?
    private var hideWorkItem: DispatchWorkItem?

    private init() {}

    func show(volume: Float, isMuted: Bool) {
        if panel == nil {
            let newPanel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 200, height: 170),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            newPanel.level = .statusBar
            newPanel.isOpaque = false
            newPanel.backgroundColor = .clear
            newPanel.hasShadow = true
            newPanel.ignoresMouseEvents = true
            newPanel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
            panel = newPanel
        }
        guard let panel else { return }

        let hostingView = NSHostingView(rootView: VolumeHUDView(volume: volume, isMuted: isMuted))
        hostingView.frame = NSRect(x: 0, y: 0, width: 200, height: 170)
        panel.contentView = hostingView

        if let screen = NSScreen.main {
            let frame = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: frame.midX - 100, y: frame.minY + 120))
        }

        hideWorkItem?.cancel()
        panel.alphaValue = 1.0
        panel.orderFrontRegardless()

        let workItem = DispatchWorkItem { [weak self] in
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.25
                self?.panel?.animator().alphaValue = 0.0
            }, completionHandler: {
                Task { @MainActor in self?.panel?.orderOut(nil) }
            })
        }
        hideWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4, execute: workItem)
    }
}
