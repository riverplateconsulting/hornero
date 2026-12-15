import AppKit
import HorneroCore
import ServiceManagement

/// Open at login, through macOS's own login items (SMAppService). Off until switched on in Settings.
enum LoginItem {
    static var status: SMAppService.Status { SMAppService.mainApp.status }
    static var isOn: Bool { status == .enabled || status == .requiresApproval }

    static func set(_ on: Bool) -> String? {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            return nil
        } catch { return error.localizedDescription }
    }

    static var note: String {
        switch status {
        case .enabled: return "Hornero opens by itself when you log in."
        case .requiresApproval: return "macOS is waiting for your OK: System Settings › General › Login Items & Extensions, switch Hornero on."
        case .notFound: return "macOS can't find Hornero.app to add it. Open it from its folder and try again."
        default: return "Off. Open Hornero yourself after you log in."
        }
    }
}

/// Everyday words: lowercase words that are one token in Whisper's vocabulary
/// (Resources/everyday-words.txt, made with `Hornero --everyday`).
enum EverydayWords {
    static let shared: Set<String>? = {
        var c: [URL] = []
        if let r = Bundle.main.resourceURL { c.append(r.appendingPathComponent("everyday-words.txt")) }
        let exe = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent()
        c.append(exe.appendingPathComponent("../../../Resources/everyday-words.txt").standardized)
        guard let u = c.first(where: { FileManager.default.fileExists(atPath: $0.path) }),
              let t = try? String(contentsOf: u, encoding: .utf8) else { return nil }
        return WordList.parse(t)
    }()

    /// Without the list, every word counts as everyday: no swap is made from a guess.
    static func isOrdinary(_ word: String) -> Bool {
        guard let s = shared else { return true }
        return WordList.isOrdinary(word, in: s)
    }
}
