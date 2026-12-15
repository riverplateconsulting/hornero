import AppKit
import ApplicationServices
import Carbon
import HorneroCore

/// Puts the final text at the cursor of the app in front: one paste through the clipboard,
/// then the old clipboard is put back. Typed key events are the fallback.
enum Inserter {
    enum Target: Equatable {
        case field(app: String?)   // something that takes text
        case secure                // a password field, or secure input is on
        case nothing               // no focused element, or one that does not take text
    }

    enum Outcome: Equatable {
        case pasted(app: String?)
        case typed(app: String?)
        case clipboard            // left on the clipboard, nothing to type into
        case refusedSecure
    }

    static var secureInputOn: Bool { IsSecureEventInputEnabled() }

    static let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField", "AXSecureTextField"]
    static let nonTextRoles: Set<String> = ["AXButton", "AXCheckBox", "AXRadioButton", "AXMenuItem", "AXMenuBar", "AXMenuBarItem",
                                           "AXList", "AXOutline", "AXTable", "AXRow", "AXImage", "AXWindow", "AXApplication",
                                           "AXToolbar", "AXSlider", "AXPopUpButton", "AXTabGroup", "AXDockItem"]

    static func attr(_ el: AXUIElement, _ name: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success ? v : nil
    }

    static func focusedElement() -> AXUIElement? {
        let sys = AXUIElementCreateSystemWide()
        if let v = attr(sys, kAXFocusedUIElementAttribute) { return (v as! AXUIElement) }
        // Chromium and Electron apps (Slack, browsers) build their tree on request
        if let app = NSWorkspace.shared.frontmostApplication {
            let ax = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetAttributeValue(ax, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            if let v = attr(ax, kAXFocusedUIElementAttribute) { return (v as! AXUIElement) }
        }
        return nil
    }

    static func currentTarget() -> Target {
        if secureInputOn { return .secure }
        let appName = NSWorkspace.shared.frontmostApplication?.localizedName
        guard let el = focusedElement() else { return .nothing }
        let role = attr(el, kAXRoleAttribute) as? String ?? ""
        let sub = attr(el, kAXSubroleAttribute) as? String ?? ""
        if role == "AXSecureTextField" || sub == "AXSecureTextField" { return .secure }
        if textRoles.contains(role) { return .field(app: appName) }
        var settable = DarwinBoolean(false)
        if AXUIElementIsAttributeSettable(el, kAXValueAttribute as CFString, &settable) == .success, settable.boolValue {
            return .field(app: appName)
        }
        if attr(el, kAXSelectedTextRangeAttribute) != nil { return .field(app: appName) }
        if nonTextRoles.contains(role) { return .nothing }
        return .field(app: appName) // web areas and groups: try the paste
    }

    /// Where the last dictation went, for apps that don't say what is left of the cursor. Cleared by any typed key.
    private static var last: (element: AXUIElement, at: Date, end: Character)?
    static func keyTyped() { last = nil }

    /// The space a second dictation needs after the first one, or "".
    private static func leadingSpace(for text: String) -> String {
        guard let el = focusedElement() else { return "" }
        AXUIElementSetMessagingTimeout(el, 0.25)
        var range = CFRange()
        if let r = attr(el, kAXSelectedTextRangeAttribute), CFGetTypeID(r) == AXValueGetTypeID(),
           AXValueGetValue(r as! AXValue, .cfRange, &range), let value = attr(el, kAXValueAttribute) as? String,
           range.location <= value.utf16.count, !(range.location == 0 && !value.isEmpty && last != nil) {
            return Spacing.needsSpace(before: Spacing.character(before: range.location, in: value), text: text) ? " " : ""
        }
        if let l = last, CFEqual(l.element, el), Date().timeIntervalSince(l.at) < 120 {
            return Spacing.needsSpace(before: l.end, text: text) ? " " : ""
        }
        return ""
    }

    private static func remember(_ text: String) {
        if let el = focusedElement(), let end = text.last { last = (el, Date(), end) } else { last = nil }
    }

    /// Inserts `text`. Calls back on the main thread once the clipboard is restored.
    static func insert(_ bare: String, completion: @escaping (Outcome) -> Void) {
        let target = currentTarget()
        var text = bare
        if case .field = target { text = leadingSpace(for: bare) + bare }
        switch target {
        case .secure:
            completion(.refusedSecure)
        case .nothing:
            ClipboardSwap.leave(text, on: .general)
            completion(.clipboard)
        case .field(let app):
            defer { remember(text) }
            let swap = ClipboardSwap(pasteboard: .general)
            if swap.put(text) {
                postCommandV()
                // give the app time to read the clipboard before putting the old contents back
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                    swap.restore()
                    completion(.pasted(app: app))
                }
            } else {
                type(text)
                completion(.typed(app: app))
            }
        }
    }

    static func postCommandV() {
        let src = CGEventSource(stateID: .combinedSessionState)
        let down = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true)
        let up = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false)
        down?.flags = .maskCommand
        up?.flags = .maskCommand
        down?.post(tap: .cgAnnotatedSessionEventTap)
        up?.post(tap: .cgAnnotatedSessionEventTap)
    }

    /// Fallback: types the text as Unicode key events. Line breaks go in as Shift-Return,
    /// so chat apps add a line instead of sending the message.
    static func type(_ text: String) {
        let src = CGEventSource(stateID: .combinedSessionState)
        let lines = text.components(separatedBy: "\n")
        for (i, line) in lines.enumerated() {
            let units = Array(line.utf16)
            var k = 0
            while k < units.count {
                let chunk = Array(units[k..<min(units.count, k + 16)])
                let d = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: true)
                let u = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: false)
                chunk.withUnsafeBufferPointer { p in
                    d?.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: p.baseAddress)
                    u?.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: p.baseAddress)
                }
                d?.flags = []
                u?.flags = []
                d?.post(tap: .cgAnnotatedSessionEventTap)
                u?.post(tap: .cgAnnotatedSessionEventTap)
                k += 16
                usleep(2000)
            }
            if i < lines.count - 1 {
                let d = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_Return), keyDown: true)
                let u = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_Return), keyDown: false)
                d?.flags = .maskShift; u?.flags = .maskShift
                d?.post(tap: .cgAnnotatedSessionEventTap); u?.post(tap: .cgAnnotatedSessionEventTap)
                usleep(2000)
            }
        }
    }
}
