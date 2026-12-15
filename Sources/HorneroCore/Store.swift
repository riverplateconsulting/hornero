import Foundation

/// Where Hornero keeps its files: ~/Library/Application Support/Hornero
public enum AppPaths {
    public static var support: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Hornero", isDirectory: true)
    }
    public static var vocabulary: URL { support.appendingPathComponent("vocabulary.txt") }
    public static var history: URL { support.appendingPathComponent("history.json") }
    /// The name checker's own Python (venv/) and model (model/), set up by names/install.sh.
    public static var names: URL { support.appendingPathComponent("names", isDirectory: true) }

    public static func ensureSupport() {
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
    }

    /// Writes the default word list the first time; never overwrites the user's file.
    public static func seedVocabularyIfNeeded() {
        ensureSupport()
        if !FileManager.default.fileExists(atPath: vocabulary.path) {
            try? DefaultVocabulary.text.write(to: vocabulary, atomically: true, encoding: .utf8)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: vocabulary.path)
        }
    }
}

public struct HistoryEntry: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var date: Date
    public var text: String
    public var words: Int
    public var app: String?
    public var seconds: Double
    public var language: String

    public init(id: UUID = UUID(), date: Date = Date(), text: String, words: Int, app: String?, seconds: Double, language: String) {
        self.id = id; self.date = date; self.text = text; self.words = words
        self.app = app; self.seconds = seconds; self.language = language
    }
}

/// The last 200 dictations, newest first, in a private JSON file. Text only, never audio.
public final class HistoryStore {
    public static let limit = 200
    public let url: URL
    public private(set) var entries: [HistoryEntry] = []

    public init(url: URL) {
        self.url = url
        load()
    }

    public func load() {
        guard let d = try? Data(contentsOf: url) else { entries = []; return }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        entries = (try? dec.decode([HistoryEntry].self, from: d)) ?? []
    }

    public func add(_ e: HistoryEntry) {
        entries.insert(e, at: 0)
        if entries.count > Self.limit { entries.removeLast(entries.count - Self.limit) }
        save()
    }

    public func clear() {
        entries = []
        try? FileManager.default.removeItem(at: url)
    }

    func save() {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted]
        guard let d = try? enc.encode(entries) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? d.write(to: url, options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

// MARK: - Settings

public enum DictationKey: String, CaseIterable, Codable, Sendable {
    case rightOption, rightCommand, rightControl, leftControl, fn, middleMouse

    /// The middle mouse button (button number 2) rather than a key on the keyboard.
    public var isMouse: Bool { self == .middleMouse }

    /// A Control key: used in shortcuts all day, so clicks and scrolls while it's held mean a shortcut too.
    public var isControl: Bool { self == .rightControl || self == .leftControl }

    public var keyCode: Int64 {
        switch self {
        case .rightOption: return 61
        case .rightCommand: return 54
        case .rightControl: return 62
        case .leftControl: return 59
        case .fn: return 63
        case .middleMouse: return -1
        }
    }

    /// Device-dependent modifier bit in CGEventFlags (NX_DEVICER*KEYMASK), or the Fn flag.
    public var flagMask: UInt64 {
        switch self {
        case .rightOption: return 0x40
        case .rightCommand: return 0x10
        case .rightControl: return 0x2000
        case .leftControl: return 0x1
        case .fn: return 0x800000
        case .middleMouse: return 0
        }
    }

    public var title: String {
        switch self {
        case .rightOption: return "Right Option ⌥"
        case .rightCommand: return "Right Command ⌘"
        case .rightControl: return "Right Control ⌃"
        case .leftControl: return "Left Control ⌃ (Ctrl on a Windows keyboard)"
        case .fn: return "Fn / Globe"
        case .middleMouse: return "Middle mouse button"
        }
    }

    public var short: String {
        switch self {
        case .rightOption: return "right ⌥"
        case .rightCommand: return "right ⌘"
        case .rightControl: return "right ⌃"
        case .leftControl: return "left ⌃"
        case .fn: return "Fn"
        case .middleMouse: return "the middle button"
        }
    }
}

public enum LanguageSetting: String, CaseIterable, Codable, Sendable {
    case english = "en", spanish = "es", automatic = "auto"
    public var title: String {
        switch self {
        case .english: return "English"
        case .spanish: return "Spanish"
        case .automatic: return "Automatic (English or Spanish)"
        }
    }
}

public enum EngineSetting: String, CaseIterable, Codable, Sendable {
    case whisper, apple
    public var title: String {
        switch self {
        case .whisper: return "Whisper large-v3 turbo (best, default)"
        case .apple: return "Apple on-device (lighter, English)"
        }
    }
}

public struct HorneroSettings: Equatable, Sendable {
    public var key: DictationKey = .rightOption
    public var language: LanguageSetting = .english
    public var cleanup = true
    public var history = true
    public var sound = true
    /// nil = the system default input
    public var microphoneUID: String? = nil
    public var engine: EngineSetting = .whisper
    public var handsFree: HandsFreeGesture = .keyPlusSpace
    /// A second local model listens for names from the word list (see NameCheck).
    public var nameCheck = true

    public init() {}

    public static func load(_ d: UserDefaults = .standard) -> HorneroSettings {
        var s = HorneroSettings()
        if let k = d.string(forKey: "key"), let v = DictationKey(rawValue: k) { s.key = v }
        if let k = d.string(forKey: "language"), let v = LanguageSetting(rawValue: k) { s.language = v }
        if let k = d.string(forKey: "engine"), let v = EngineSetting(rawValue: k) { s.engine = v }
        if let k = d.string(forKey: "handsFree"), let v = HandsFreeGesture(rawValue: k) { s.handsFree = v }
        if d.object(forKey: "cleanup") != nil { s.cleanup = d.bool(forKey: "cleanup") }
        if d.object(forKey: "history") != nil { s.history = d.bool(forKey: "history") }
        if d.object(forKey: "sound") != nil { s.sound = d.bool(forKey: "sound") }
        if d.object(forKey: "nameCheck") != nil { s.nameCheck = d.bool(forKey: "nameCheck") }
        s.microphoneUID = d.string(forKey: "microphoneUID")
        return s
    }

    public func save(_ d: UserDefaults = .standard) {
        d.set(key.rawValue, forKey: "key")
        d.set(language.rawValue, forKey: "language")
        d.set(engine.rawValue, forKey: "engine")
        d.set(handsFree.rawValue, forKey: "handsFree")
        d.set(cleanup, forKey: "cleanup")
        d.set(history, forKey: "history")
        d.set(sound, forKey: "sound")
        d.set(nameCheck, forKey: "nameCheck")
        if let m = microphoneUID { d.set(m, forKey: "microphoneUID") } else { d.removeObject(forKey: "microphoneUID") }
    }
}

// MARK: - Live text stability

public enum LiveText {
    /// Splits a new partial into the part that matches the previous partial (settled)
    /// and the rest (fresh, still likely to change). Word-based.
    public static func split(previous: String, current: String) -> (settled: String, fresh: String) {
        let a = previous.split(separator: " ", omittingEmptySubsequences: false)
        let b = current.split(separator: " ", omittingEmptySubsequences: false)
        var n = 0
        while n < a.count, n < b.count, a[n] == b[n] { n += 1 }
        // the last matching word may still grow ("estim" -> "estimate"), keep it fresh
        if n == b.count, n > 0 { n -= 1 }
        let settled = b[..<n].joined(separator: " ")
        let fresh = b[n...].joined(separator: " ")
        return (settled, fresh)
    }
}
