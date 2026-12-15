import Foundation

/// How to switch to hands-free.
public enum HandsFreeGesture: String, CaseIterable, Codable, Sendable {
    /// Hold the key, tap Space, let go: keeps listening. Default, because some apps listen
    /// for a double-tap of Option for their own shortcuts.
    case keyPlusSpace
    /// Double-tap the key. Can clash with apps that use a double-tap of Option for their own shortcut.
    case doubleTap
    /// A short press starts hands-free at once; the next press finishes. Holding still works as before.
    case singlePress

    public var title: String {
        switch self {
        case .keyPlusSpace: return "Hold the key and tap Space"
        case .doubleTap: return "Double-tap the key"
        case .singlePress: return "One press starts, one press stops"
        }
    }
}

/// Tracks hold / tap / hands-free for one key.
///   hold (>= 0.25 s) then release            -> finish
///   hold, tap Space, release (keyPlusSpace)  -> hands-free; the next tap of the key finishes
///   double tap (doubleTap)                   -> hands-free; the next tap of the key finishes
///   one short press (singlePress)            -> hands-free at once; the next press finishes
///   a single short tap (other gestures)      -> nothing (cancelled quietly)
///   another key while holding                -> it was a shortcut (e.g. ⌥E): cancel quietly
public struct TriggerLogic {
    public enum Action: Equatable { case none, startRecording, finish, cancelQuiet, lock }
    public enum Mode: Equatable { case idle, holding, locked }

    public static let tapMax: TimeInterval = 0.25
    public static let doubleTapGap: TimeInterval = 0.40

    public var gesture: HandsFreeGesture
    public private(set) var mode: Mode = .idle
    private var pressAt: TimeInterval = 0
    private var lastTapUp: TimeInterval = -10
    private var ignoreNextUp = false

    public init(gesture: HandsFreeGesture = .keyPlusSpace) {
        self.gesture = gesture
    }

    public mutating func down(at t: TimeInterval) -> Action {
        switch mode {
        case .idle:
            mode = .holding
            pressAt = t
            return .startRecording
        case .locked, .holding:
            return .none // in hands-free, the release of this tap finishes
        }
    }

    public mutating func up(at t: TimeInterval) -> Action {
        switch mode {
        case .holding:
            let held = t - pressAt
            if held < Self.tapMax {
                if gesture == .singlePress {
                    mode = .locked
                    return .lock
                }
                if gesture == .doubleTap, pressAt - lastTapUp <= Self.doubleTapGap {
                    mode = .locked
                    lastTapUp = -10
                    return .lock
                }
                lastTapUp = t
                mode = .idle
                return .cancelQuiet
            }
            mode = .idle
            return .finish
        case .locked:
            if ignoreNextUp { ignoreNextUp = false; return .none }
            mode = .idle
            return .finish
        case .idle:
            return .none
        }
    }

    /// Space pressed while the key is held. Returns .lock when Space should be swallowed.
    public mutating func space() -> Action {
        guard gesture == .keyPlusSpace, mode == .holding else { return .none }
        mode = .locked
        ignoreNextUp = true // the release of this same hold keeps listening
        return .lock
    }

    public mutating func otherKey() -> Action {
        guard mode == .holding else { return .none }
        mode = .idle
        lastTapUp = -10
        return .cancelQuiet
    }

    public mutating func reset() {
        mode = .idle
        ignoreNextUp = false
    }
}

/// With the middle mouse button as the dictation key, Hornero keeps every middle click to itself.
/// A quick click that turned out not to be dictation is handed back to the app under the pointer
/// as an ordinary middle click (browsers open and close tabs with it).
public enum ClickPassThrough {
    public enum Decision: Equatable { case keep, replayNow, replayAfter(TimeInterval) }

    /// What to do when the button comes up. `action` is what TriggerLogic said for this release;
    /// `wasBusy`: the press came while Hornero was still writing up the last dictation, so it never started one.
    public static func onRelease(_ action: TriggerLogic.Action, gesture: HandsFreeGesture, wasBusy: Bool) -> Decision {
        // one press starts: a plain middle click is always Hornero's, never handed on
        if gesture == .singlePress { return .keep }
        if wasBusy { return .replayNow }
        guard action == .cancelQuiet else { return .keep }       // a hold, a finish or the start of hands-free
        // with double-tap hands-free, wait to see whether a second click follows
        return gesture == .doubleTap ? .replayAfter(TriggerLogic.doubleTapGap) : .replayNow
    }
}
