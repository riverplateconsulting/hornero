import AppKit
import ApplicationServices
import HorneroCore

/// Watches the dictation key with a keyboard event tap. Needs Accessibility (not Input
/// Monitoring). Escape is swallowed only while a dictation is running; nothing else is changed.
/// With the middle mouse button as the key, middle clicks are Hornero's: they don't reach the app
/// under the pointer, and a quick one is handed back later with `replayMiddleClick`.
final class HotkeyMonitor {
    var key: DictationKey {
        didSet {
            guard key.isMouse != oldValue.isMouse, tap != nil else { return }
            stop(); _ = start()        // listen to the mouse only while it is the key
        }
    }
    var onDown: (() -> Void)?
    var onUp: (() -> Void)?
    var onOtherKey: (() -> Void)?
    var onEscape: (() -> Void)?
    /// Any ordinary key typed while Hornero isn't listening.
    var onTyped: (() -> Void)?
    /// Space while the key is held; return true to swallow it (hands-free switch).
    var onSpace: (() -> Bool)?
    /// Asked on Escape: true while Hornero is recording, so Escape is ours and not the app's.
    var isActive: (() -> Bool)?

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var down = false
    private var passThrough = false          // a ⌘/⌥/⌃/⇧ + middle click: left alone, down and up
    private var chord = false                // a Control key pressed while ⌘/⌥/⇧ is already down: a shortcut
    /// Marks the middle clicks Hornero hands back, so it doesn't catch its own.
    static let replayMark: Int64 = 0x484F524E   // "HORN"

    init(key: DictationKey) { self.key = key }

    var isRunning: Bool { tap != nil }

    func start() -> Bool {
        guard tap == nil else { return true }
        var mask = (1 << CGEventType.flagsChanged.rawValue) | (1 << CGEventType.keyDown.rawValue)
        if key.isMouse {
            mask |= (1 << CGEventType.otherMouseDown.rawValue) | (1 << CGEventType.otherMouseUp.rawValue)
                | (1 << CGEventType.otherMouseDragged.rawValue)
        }
        let me = Unmanaged.passUnretained(self).toOpaque()
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                        eventsOfInterest: CGEventMask(mask), callback: { _, type, event, ud in
            guard let ud else { return Unmanaged.passUnretained(event) }
            let m = Unmanaged<HotkeyMonitor>.fromOpaque(ud).takeUnretainedValue()
            return m.handle(type, event)
        }, userInfo: me) else { return false }
        tap = t
        source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, t, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
        return true
    }

    func stop() {
        if let s = source { CFRunLoopRemoveSource(CFRunLoopGetMain(), s, .commonModes) }
        if let t = tap { CGEvent.tapEnable(tap: t, enable: false); CFMachPortInvalidate(t) }
        tap = nil; source = nil; down = false; passThrough = false; chord = false
    }

    /// Posts an ordinary middle click where the pointer is, for the app under it. It goes in at the
    /// hardware level from a hardware-state source, with a short gap between press and release, so it
    /// looks to apps like a real quick click (a press and release with no time between can be dropped).
    static func replayMiddleClick() {
        let at = CGEvent(source: nil)?.location ?? .zero
        let src = CGEventSource(stateID: .hidSystemState)
        src?.userData = replayMark
        func post(_ type: CGEventType) {
            guard let e = CGEvent(mouseEventSource: src, mouseType: type, mouseCursorPosition: at, mouseButton: .center) else { return }
            e.setIntegerValueField(.eventSourceUserData, value: replayMark)
            e.setIntegerValueField(.mouseEventClickState, value: 1)
            e.post(tap: .cghidEventTap)
        }
        post(.otherMouseDown)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { post(.otherMouseUp) }
    }

    private func isHeld() -> Bool {
        key.isMouse ? CGEventSource.buttonState(.combinedSessionState, button: .center)
                    : CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(key.keyCode))
    }

    private func mouse(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        guard key.isMouse, event.getIntegerValueField(.mouseEventButtonNumber) == 2,
              event.getIntegerValueField(.eventSourceUserData) != Self.replayMark else { return Unmanaged.passUnretained(event) }
        switch type {
        case .otherMouseDown:
            let mods: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift]
            if !down, !event.flags.intersection(mods).isEmpty { passThrough = true; return Unmanaged.passUnretained(event) }
            passThrough = false
            if !down { down = true; onDown?() }
            return nil
        case .otherMouseUp:
            if passThrough { passThrough = false; return Unmanaged.passUnretained(event) }
            guard down else { return Unmanaged.passUnretained(event) }
            down = false
            onUp?()
            return nil
        default: // dragged
            return down ? nil : Unmanaged.passUnretained(event)
        }
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let t = tap { CGEvent.tapEnable(tap: t, enable: true) }
            // the key may have been let go while the tap was off: don't keep listening for ever
            if down, !isHeld() { down = false; onUp?() }
            return Unmanaged.passUnretained(event)
        case .otherMouseDown, .otherMouseUp, .otherMouseDragged:
            return mouse(type, event)
        case .flagsChanged:
            let code = event.getIntegerValueField(.keyboardEventKeycode)
            if !key.isMouse, code == key.keyCode {
                let isDown = (event.flags.rawValue & key.flagMask) != 0
                if key.isControl {
                    if isDown, !down, !event.flags.intersection([.maskCommand, .maskAlternate, .maskShift]).isEmpty { chord = true }
                    if chord { if !isDown { chord = false }; return Unmanaged.passUnretained(event) }
                }
                if isDown != down {
                    down = isDown
                    if isDown { onDown?() } else { onUp?() }
                }
            } else if down {
                onOtherKey?() // another modifier joined in: it is a shortcut, not dictation
            }
            return Unmanaged.passUnretained(event)
        case .keyDown:
            let code = event.getIntegerValueField(.keyboardEventKeycode)
            if code == 53, isActive?() == true {
                if down, key.isControl { onOtherKey?(); return Unmanaged.passUnretained(event) }   // Ctrl+Esc is a shortcut
                onEscape?()
                return nil
            }
            if down {
                if code == 49, onSpace?() == true { return nil }
                onOtherKey?()
            } else if event.getIntegerValueField(.eventSourceUnixProcessID) != Int64(getpid()) {
                onTyped?()
            }
            return Unmanaged.passUnretained(event)
        default:
            return Unmanaged.passUnretained(event)
        }
    }
}

