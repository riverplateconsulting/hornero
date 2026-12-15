import Foundation

/// "Fix a Word": the user types what Hornero heard and what it should have written. This decides
/// which lines to add to the end of the word list, and says what it did in plain words.
/// It only ever appends; his file is never rewritten or reordered.
public enum WordFix {
    public struct Plan: Equatable, Sendable {
        public var lines: [String]       // to append, in this order
        public var message: String
        public var ok: Bool              // false: nothing to add, message says why
    }

    /// Small words that only lean on the next one ("the pets", "a call", "mi escuela"). They don't
    /// make an everyday word safe to swap.
    static let leaning: Set<String> = [
        "the", "a", "an", "my", "your", "his", "her", "its", "our", "their", "this", "that", "these", "those",
        "to", "at", "in", "on", "for", "with", "of", "from", "by", "and", "or", "some", "any", "no",
        "el", "la", "los", "las", "un", "una", "unos", "unas", "mi", "tu", "su", "mis", "tus", "sus",
        "de", "del", "al", "en", "con", "por", "para", "y", "o", "lo",
    ]

    public static let sectionHeader = "# Added with Fix a Word"

    /// `existing`: the word list as it is now. `isOrdinary`: whether a single word is an everyday
    /// English or Spanish word.
    public static func plan(heard rawHeard: String, written rawWritten: String, existing: String,
                            isOrdinary: (String) -> Bool) -> Plan {
        let heard = clean(rawHeard), written = clean(rawWritten)
        guard !written.isEmpty else { return Plan(lines: [], message: "Type what it should be.", ok: false) }
        guard !written.contains("=>"), !heard.contains("=>"), !written.hasPrefix("#"), !heard.hasPrefix("#") else {
            return Plan(lines: [], message: "Leave out “=>” and “#”: just the words.", ok: false)
        }
        let v = Vocabulary.parse(existing)
        let haveName = v.terms.contains { $0.lowercased() == written.lowercased() }
        let nameLine: [String] = haveName ? [] : [written]
        let nameSaid = haveName ? "“\(written)” is already on your word list." : "Added “\(written)” to your word list."

        func onlyName(_ why: String) -> Plan {
            if nameLine.isEmpty { return Plan(lines: [], message: nameSaid + " " + why, ok: false) }
            return Plan(lines: nameLine, message: nameSaid + " " + why, ok: true)
        }

        if heard.isEmpty || heard.lowercased() == written.lowercased() {
            return onlyName(heard.isEmpty ? "" : "Hornero will now write it with these capitals.")
                .trimmed()
        }
        if let c = v.corrections.first(where: { $0.heard.lowercased() == heard.lowercased() }) {
            if c.written.lowercased() == written.lowercased() {
                return onlyName("Your list already turns “\(heard)” into “\(written)”.")
            }
            return onlyName("Your list already turns “\(heard)” into “\(c.written)”, so I left that alone. Change it in the word list if you want.")
        }
        if v.terms.contains(where: { $0.lowercased() == heard.lowercased() }) {
            return onlyName("I didn't make “\(heard)” turn into “\(written)”, because “\(heard)” is also on your list.")
        }
        if let word = everydayWord(heard, isOrdinary: isOrdinary) {
            return onlyName("I didn't add “\(heard) => \(written)”: “\(word)” is an everyday word, so every “\(word)” you say would turn into “\(written)”. Having the name on the list still helps Hornero hear it.")
        }
        let swap = "\(heard) => \(written)"
        let words = nameLine.isEmpty ? "" : "“\(written)” and "
        return Plan(lines: nameLine + [swap],
                    message: "Added \(words)“\(swap)” to your word list. Next time it hears “\(heard)” it writes “\(written)”.",
                    ok: true)
    }

    /// The everyday word that makes a swap unsafe, or nil if the heard words are unusual enough.
    /// One word: unsafe when it is an everyday word. Several: unsafe when, leaving out small
    /// leaning words ("the", "a", "mi"), only one everyday word is left ("the pets").
    static func everydayWord(_ heard: String, isOrdinary: (String) -> Bool) -> String? {
        let ws = NameCheck.words(heard).map { String(heard[$0.range]) }
        let core = ws.filter { !leaning.contains($0.lowercased()) }
        if core.isEmpty { return ws.first ?? heard }
        if core.count == 1, isOrdinary(core[0]) { return core[0] }
        return nil
    }

    static func clean(_ s: String) -> String {
        s.components(separatedBy: .newlines).joined(separator: " ")
            .replacingOccurrences(of: "[ \\t]+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    /// The text to append to the file: a newline first if the file doesn't end with one, and the
    /// section note the first time.
    public static func appendix(_ lines: [String], existing: String) -> String {
        guard !lines.isEmpty else { return "" }
        var out = ""
        if !existing.isEmpty && !existing.hasSuffix("\n") { out += "\n" }
        if !existing.contains(sectionHeader) { out += "\n" + sectionHeader + "\n" }
        return out + lines.joined(separator: "\n") + "\n"
    }

    /// Appends to the word list file without touching what is there.
    public static func append(_ lines: [String], to url: URL) throws {
        guard !lines.isEmpty else { return }
        let existing = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        let add = appendix(lines, existing: existing)
        if !FileManager.default.fileExists(atPath: url.path) {
            try add.write(to: url, atomically: false, encoding: .utf8)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return
        }
        let h = try FileHandle(forWritingTo: url)
        defer { try? h.close() }
        try h.seekToEnd()
        try h.write(contentsOf: Data(add.utf8))
    }
}

extension WordFix.Plan {
    func trimmed() -> WordFix.Plan {
        var p = self
        p.message = p.message.trimmingCharacters(in: .whitespaces)
        return p
    }
}

/// The everyday-word list (one lowercase word per line, # notes).
public enum WordList {
    public static func parse(_ text: String) -> Set<String> {
        Set(text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !$0.hasPrefix("#") })
    }

    /// Whether a word is everyday: in the list, lowercased, with a trailing 's taken off.
    public static func isOrdinary(_ word: String, in list: Set<String>) -> Bool {
        var w = NameCheck.key(word.trimmingCharacters(in: .whitespacesAndNewlines))
        if w.hasSuffix("'s") { w.removeLast(2) }
        return list.contains(w)
    }
}
