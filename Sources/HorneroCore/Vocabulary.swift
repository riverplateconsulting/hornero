import Foundation

/// The word list: a plain text file the user edits.
///   Kubernetes                   -> a term: helps the model, and fixes its capitals
///   cube or netties => Kubernetes -> a correction: what was heard => what to write
///   # anything after a hash at the start of a line is a note
public struct Vocabulary: Sendable, Equatable {
    public struct Correction: Sendable, Equatable {
        public var heard: String
        public var written: String
    }

    public var terms: [String]
    public var corrections: [Correction]
    /// Every written word or name (terms and the written side of corrections), once each, in file order.
    public var writtenInOrder: [String]

    public init(terms: [String] = [], corrections: [Correction] = [], writtenInOrder: [String]? = nil) {
        self.terms = terms
        self.corrections = corrections
        var seen = Set<String>()
        self.writtenInOrder = writtenInOrder ?? (terms + corrections.map(\.written)).filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    public static func parse(_ text: String) -> Vocabulary {
        var terms: [String] = []
        var corrections: [Correction] = []
        var seen = Set<String>()
        var written: [String] = []
        var seenWritten = Set<String>()
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if let r = line.range(of: "=>") {
                let heard = line[..<r.lowerBound].trimmingCharacters(in: .whitespaces)
                let w = line[r.upperBound...].trimmingCharacters(in: .whitespaces)
                if !heard.isEmpty { corrections.append(Correction(heard: heard, written: w)) }
                if !w.isEmpty, seenWritten.insert(w.lowercased()).inserted { written.append(w) }
            } else {
                if seen.insert(line.lowercased()).inserted { terms.append(line) }
                if seenWritten.insert(line.lowercased()).inserted { written.append(line) }
            }
        }
        return Vocabulary(terms: terms, corrections: corrections, writtenInOrder: written)
    }

    public static func load(from url: URL) -> Vocabulary {
        guard let s = try? String(contentsOf: url, encoding: .utf8) else { return Vocabulary() }
        return parse(s)
    }

    /// Words to hint to the speech model (terms plus the written side of corrections).
    public var hintTerms: [String] {
        var out: [String] = []
        var seen = Set<String>()
        for t in terms + corrections.map(\.written) where !t.isEmpty {
            if seen.insert(t.lowercased()).inserted { out.append(t) }
        }
        return out
    }

    /// Applies corrections, then term capitals. Whole words only, case-insensitive,
    /// spaces in a phrase also match a hyphen ("note pad" matches "note-pad").
    public func apply(to text: String) -> String {
        var s = text
        for c in corrections.sorted(by: { $0.heard.count > $1.heard.count }) {
            s = Self.replaceWhole(c.heard, with: c.written, in: s)
        }
        for t in terms.sorted(by: { $0.count > $1.count }) {
            s = Self.replaceWhole(t, with: t, in: s)
        }
        if corrections.contains(where: { $0.written.isEmpty }) {
            s = s.replacingOccurrences(of: "[ ]{2,}", with: " ", options: .regularExpression)
        }
        return s
    }

    static func pattern(for phrase: String) -> String {
        let parts = phrase.split(whereSeparator: { $0 == " " || $0 == "-" }).map { NSRegularExpression.escapedPattern(for: String($0)) }
        return "(?<![\\p{L}\\p{N}])" + parts.joined(separator: "[ \\-]+") + "(?![\\p{L}\\p{N}])"
    }

    static func replaceWhole(_ phrase: String, with replacement: String, in s: String) -> String {
        guard let re = try? NSRegularExpression(pattern: pattern(for: phrase), options: [.caseInsensitive]) else { return s }
        let template = NSRegularExpression.escapedTemplate(for: replacement)
        return re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: template)
    }
}

/// The word list Hornero writes the first time it runs. After that the file is the user's.
/// A build can ship its own first list as the resource seed-vocabulary.txt; otherwise the starter below.
public enum DefaultVocabulary {
    public static var text: String {
        if let u = Bundle.main.url(forResource: "seed-vocabulary", withExtension: "txt"),
           let t = try? String(contentsOf: u, encoding: .utf8) { return t }
        return starter
    }

    public static let starter = """
    # Your Hornero word list. Private, stays on this Mac.
    #
    # Write the names and words you use, one per line, spelled the way you want them
    # written. Hornero listens for them and fixes their capitals. For example:
    #   Kubernetes
    #
    # If Hornero keeps writing something wrong, write what it hears => what it should write:
    #   cube or netties => Kubernetes
    #
    # Lines starting with # are notes. Save the file; Hornero reads it again before each dictation.

    """
}
