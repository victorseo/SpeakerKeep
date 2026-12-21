import AppKit
import ApplicationServices

/// 키보드 볼륨 키(올림, 내림, 음소거)를 가로채 macOS 기본 처리 대신 넘겨준다(VolumeStep 에서 옮김).
/// 손쉬운 사용 권한이 있어야 동작한다.
public final class MediaKeyTap: @unchecked Sendable {
    public enum KeyAction: Sendable {
        case volumeUp
        case volumeDown
        case mute
    }

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private let onKey: @Sendable (KeyAction) -> Void

    public init(onKey: @escaping @Sendable (KeyAction) -> Void) {
        self.onKey = onKey
    }

    deinit {
        stop()
    }

    public var isActive: Bool { eventTap != nil }

    public static func hasAccessibilityPermission(prompt: Bool = false) -> Bool {
        // kAXTrustedCheckOptionPrompt 의 값. Swift 6 에서 전역 var 참조가 막혀 문자열로 쓴다
        let options = ["AXTrustedCheckOptionPrompt": prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    @discardableResult
    public func start() -> Bool {
        guard eventTap == nil else { return true }

        // NX_SYSDEFINED = 14
        let eventMask = CGEventMask(1 << 14)
        let userInfo = Unmanaged.passUnretained(self).toOpaque()

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: eventMask,
            callback: { _, type, event, userInfo in
                guard let userInfo else { return Unmanaged.passUnretained(event) }
                let instance = Unmanaged<MediaKeyTap>.fromOpaque(userInfo).takeUnretainedValue()
                return instance.handleEvent(type: type, event: event)
            },
            userInfo: userInfo
        ) else {
            return false
        }

        eventTap = tap
        runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        if let runLoopSource {
            CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        }
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    public func stop() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        eventTap = nil
        runLoopSource = nil
    }

    private func handleEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        guard let nsEvent = NSEvent(cgEvent: event),
              nsEvent.type == .systemDefined,
              nsEvent.subtype.rawValue == 8 else {
            return Unmanaged.passUnretained(event)
        }

        let data1 = nsEvent.data1
        let keyCode = (data1 & 0xFFFF0000) >> 16
        let keyFlags = data1 & 0x0000FFFF
        let keyState = (keyFlags & 0xFF00) >> 8
        let isKeyDown = keyState == 0xA

        // NX_KEYTYPE_SOUND_UP = 0, NX_KEYTYPE_SOUND_DOWN = 1, NX_KEYTYPE_MUTE = 7
        let action: KeyAction
        switch keyCode {
        case 0: action = .volumeUp
        case 1: action = .volumeDown
        case 7: action = .mute
        default: return Unmanaged.passUnretained(event)
        }

        if isKeyDown {
            let onKey = self.onKey
            DispatchQueue.main.async { onKey(action) }
        }

        // 가로챈 키는 누름과 뗌 모두 삼켜 macOS 기본 볼륨 단계와 화면 표시가 같이 뜨지 않게 한다
        return nil
    }
}
