import Foundation

/// The name checker's rule (tested on 200 everyday recordings: 6 changes, none of them making the text worse).
/// Whisper writes the text. A second model (Qwen3-ASR, told the user's word list) hears the same audio.
/// Its text is used for one thing only: where it differs from Whisper's by a short stretch (up to
/// three words each side), its stretch is a name from the word list, Whisper's stretch has no name
/// in it, and the two sound alike, Whisper's stretch is replaced by the name, spelled as in the list.
/// Everything else in Whisper's text stays exactly as it was, punctuation included.
public enum NameCheck {
    public struct Swap: Equatable, Sendable {
        public var heard: String     // Whisper's words, as they were in the text
        public var name: String      // what went in instead
    }

    /// A word of a text: its key (lowercase, curly apostrophes made straight) and where it sits.
    struct Word {
        var key: String
        var range: Range<String.Index>
    }

    static func isWordChar(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "'" || c == "\u{2019}" }

    static func words(_ s: String) -> [Word] {
        var out: [Word] = []
        var i = s.startIndex
        while i < s.endIndex {
            guard isWordChar(s[i]) else { i = s.index(after: i); continue }
            var j = i
            while j < s.endIndex, isWordChar(s[j]) { j = s.index(after: j) }
            // apostrophes at the edges are quote marks, not part of the word
            var a = i, b = j
            while a < b, s[a] == "'" || s[a] == "\u{2019}" { a = s.index(after: a) }
            while b > a, s[s.index(before: b)] == "'" || s[s.index(before: b)] == "\u{2019}" { b = s.index(before: b) }
            if a < b { out.append(Word(key: key(s[a..<b]), range: a..<b)) }
            i = j
        }
        return out
    }

    static func key<S: StringProtocol>(_ w: S) -> String { w.lowercased().replacingOccurrences(of: "\u{2019}", with: "'") }

    // MARK: names from the word list

    /// The words that count as names: every one-word entry of the word list, and the unusual words
    /// of longer entries ("Ozarov" in "Nick Ozarov", "Varnel" but not "Air" in "Varnel Air").
    /// Key -> spelling as written in the list. `isOrdinary` says whether a word is an everyday word.
    public static func names(in v: Vocabulary, isOrdinary: (String) -> Bool) -> [String: String] {
        var out: [String: String] = [:]
        for w in v.writtenInOrder {
            let ws = words(w)
            if ws.count == 1 {
                let k = ws[0].key
                if out[k] == nil { out[k] = String(w[ws[0].range]) }
            } else {
                for x in ws where out[x.key] == nil && x.key.count >= 3 && !isOrdinary(String(w[x.range])) {
                    out[x.key] = String(w[x.range])
                }
            }
        }
        return out
    }

    /// The written context Qwen gets: a template where {words} becomes the word list. A build can ship
    /// its own as the resource name-context.txt (a sentence about the user helps); otherwise this one.
    public static let defaultTemplate = "Names and words the speaker uses: {words}."

    public static let template: String = {
        if let u = Bundle.main.url(forResource: "name-context", withExtension: "txt"),
           let t = try? String(contentsOf: u, encoding: .utf8) {
            let line = t.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.contains("{words}") { return line }
        }
        return defaultTemplate
    }()

    public static func context(_ v: Vocabulary, template: String = template) -> String {
        template.replacingOccurrences(of: "{words}", with: v.writtenInOrder.joined(separator: ", "))
    }

    /// Where Qwen's text starts repeating the template: every run of three words of its fixed part.
    public static func marks(for template: String) -> [[String]] {
        let k = words(template.replacingOccurrences(of: "{words}", with: " ")).map(\.key)
        guard k.count >= 3 else { return k.isEmpty ? [] : [k] }
        return (0...(k.count - 3)).map { Array(k[$0..<($0 + 3)]) }
    }

    public static let defaultMarks = marks(for: template)

    // MARK: the rule

    /// Whisper's text with the name swaps made, and the list of swaps.
    public static func merge(whisper: String, qwen: String, names: [String: String],
                             marks: [[String]] = defaultMarks) -> (text: String, swaps: [Swap]) {
        let h = words(whisper)
        var q = words(qwen)
        q = Array(q[..<contextStart(q, names, marks: marks)])        // anything from where Qwen types its context is dropped
        guard !h.isEmpty, !q.isEmpty, !names.isEmpty else { return (whisper, []) }
        let hk = h.map(\.key), qk = q.map(\.key)
        let m = Matcher(hk, qk)
        // Qwen must have heard broadly the same thing; a different reading is not trusted at all
        guard m.ratio >= 0.5 else { return (whisper, []) }
        var edits: [(Range<String.Index>, String, String)] = []
        for op in m.opcodes() where op.tag == .replace {
            let H = Array(h[op.a]), Q = Array(qk[op.b])
            guard H.count <= 3, Q.count <= 3 else { continue }
            guard !H.contains(where: { isName($0.key, names) }) else { continue }
            var spelled: [String] = []
            for w in Q { if let s = spelling(w, names) { spelled.append(s) } else { break } }
            guard spelled.count == Q.count else { continue }          // every word Qwen offers must be from the list
            guard similarity(H.map(\.key).joined(), Q.joined()) >= 0.4 else { continue }
            let r = H.first!.range.lowerBound..<H.last!.range.upperBound
            // only spaces or hyphens between Whisper's words: never take punctuation away
            guard whisper[r].allSatisfy({ isWordChar($0) || $0 == " " || $0 == "-" }) else { continue }
            var name = spelled.joined(separator: " ")
            if let f = whisper[r].first, f.isUppercase, let g = name.first, g.isLowercase {
                name = g.uppercased() + name.dropFirst()
            }
            if String(whisper[r]) != name { edits.append((r, String(whisper[r]), name)) }
        }
        var out = whisper
        for (r, _, name) in edits.reversed() { out.replaceSubrange(r, with: name) }
        return (out, edits.map { Swap(heard: $0.1, name: $0.2) })
    }

    static func isName(_ k: String, _ names: [String: String]) -> Bool {
        names[k] != nil || (k.hasSuffix("'s") && names[String(k.dropLast(2))] != nil)
    }

    static func spelling(_ k: String, _ names: [String: String]) -> String? {
        if let s = names[k] { return s }
        if k.hasSuffix("'s"), let s = names[String(k.dropLast(2))] { return s + "'s" }
        return nil
    }

    /// Qwen sometimes types its own context back, on silence or after the speech. Where that starts
    /// (three words in a row of the context sentence, or four names in a row as in the list), its text ends.
    static func contextStart(_ q: [Word], _ names: [String: String], marks: [[String]]) -> Int {
        let k = q.map(\.key)
        var cut = q.count
        for m in marks where !m.isEmpty && k.count >= m.count {
            for i in 0...(k.count - m.count) where Array(k[i..<(i + m.count)]) == m { cut = min(cut, i); break }
        }
        var run = 0
        for (i, w) in q.enumerated() where i < cut {
            run = isName(w.key, names) ? run + 1 : 0
            if run >= 4 { cut = i - 3; break }
        }
        return cut
    }

    /// difflib.SequenceMatcher(None, a, b).ratio() on characters.
    public static func similarity(_ a: String, _ b: String) -> Double {
        Matcher(a.map { String($0) }, b.map { String($0) }).ratio
    }
}

/// Python's difflib.SequenceMatcher (no junk, no autojunk), so the rule here is the rule that was tested.
struct Matcher {
    enum Tag { case equal, replace, delete, insert }
    struct Op { var tag: Tag; var a: Range<Int>; var b: Range<Int> }

    let a: [String], b: [String]
    private var b2j: [String: [Int]] = [:]

    init(_ a: [String], _ b: [String]) {
        self.a = a; self.b = b
        for (j, x) in b.enumerated() { b2j[x, default: []].append(j) }
    }

    func longest(_ alo: Int, _ ahi: Int, _ blo: Int, _ bhi: Int) -> (Int, Int, Int) {
        var besti = alo, bestj = blo, bestsize = 0
        var j2len: [Int: Int] = [:]
        for i in alo..<ahi {
            var next: [Int: Int] = [:]
            for j in b2j[a[i]] ?? [] {
                if j < blo { continue }
                if j >= bhi { break }
                let k = (j2len[j - 1] ?? 0) + 1
                next[j] = k
                if k > bestsize { besti = i - k + 1; bestj = j - k + 1; bestsize = k }
            }
            j2len = next
        }
        return (besti, bestj, bestsize)
    }

    func matchingBlocks() -> [(Int, Int, Int)] {
        var queue = [(0, a.count, 0, b.count)]
        var blocks: [(Int, Int, Int)] = []
        while let (alo, ahi, blo, bhi) = queue.popLast() {
            guard alo < ahi, blo < bhi else { continue }
            let (i, j, k) = longest(alo, ahi, blo, bhi)
            if k > 0 {
                blocks.append((i, j, k))
                if alo < i && blo < j { queue.append((alo, i, blo, j)) }
                if i + k < ahi && j + k < bhi { queue.append((i + k, ahi, j + k, bhi)) }
            }
        }
        blocks.sort { $0.0 != $1.0 ? $0.0 < $1.0 : $0.1 < $1.1 }
        var out: [(Int, Int, Int)] = []
        var (i1, j1, k1) = (0, 0, 0)
        for (i2, j2, k2) in blocks {
            if i1 + k1 == i2 && j1 + k1 == j2 { k1 += k2 } else {
                if k1 > 0 { out.append((i1, j1, k1)) }
                (i1, j1, k1) = (i2, j2, k2)
            }
        }
        if k1 > 0 { out.append((i1, j1, k1)) }
        out.append((a.count, b.count, 0))
        return out
    }

    var ratio: Double {
        let t = a.count + b.count
        guard t > 0 else { return 1 }
        return 2 * Double(matchingBlocks().reduce(0) { $0 + $1.2 }) / Double(t)
    }

    func opcodes() -> [Op] {
        var i = 0, j = 0
        var out: [Op] = []
        for (ai, bj, size) in matchingBlocks() {
            var tag: Tag? = nil
            if i < ai && j < bj { tag = .replace } else if i < ai { tag = .delete } else if j < bj { tag = .insert }
            if let tag { out.append(Op(tag: tag, a: i..<ai, b: j..<bj)) }
            i = ai + size; j = bj + size
            if size > 0 { out.append(Op(tag: .equal, a: ai..<i, b: bj..<j)) }
        }
        return out
    }
}
