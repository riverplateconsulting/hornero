import Foundation

/// Rule-based, local clean-up of a transcript. It never rewords: it only removes
/// filler sounds and stutter repeats, turns spoken "new line" / "new paragraph"
/// into line breaks, fixes capitals and tidies spacing around punctuation.
public enum TextCleanup {
    public struct Options: Sendable {
        public var cleanup: Bool
        /// "en", "es" or "auto"
        public var language: String
        public init(cleanup: Bool = true, language: String = "en") {
            self.cleanup = cleanup
            self.language = language
        }
    }

    /// Full pipeline: clean-up (if on), then the word list (always), then capitals and spacing (if on).
    public static func process(_ raw: String, vocabulary: Vocabulary, options: Options) -> String {
        var s = normalizeSpaces(raw)
        if options.cleanup {
            s = applySpokenCommands(s)
            s = removeFillers(s, language: options.language)
            s = removeImmediateRepeats(s)
        }
        s = vocabulary.apply(to: s)
        if options.cleanup {
            s = tidyPunctuation(s)
            s = fixCapitals(s, language: options.language)
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Steps

    static func normalizeSpaces(_ s: String) -> String {
        var out = s.replacingOccurrences(of: "\r\n", with: "\n")
        out = out.replacingOccurrences(of: "[\\t\\u{00A0} ]+", with: " ", options: .regularExpression)
        return out.trimmingCharacters(in: .whitespaces)
    }

    /// "new paragraph" -> blank line, "new line" -> line break (English and Spanish).
    public static func applySpokenCommands(_ s: String) -> String {
        var out = s
        let para = "[ ]*[,;:]?[ ]*(?<![\\p{L}\\p{N}])(?:new paragraph|nuevo p[aá]rrafo)(?![\\p{L}\\p{N}])[.,;:!?]?[ ]*"
        let line = "[ ]*[,;:]?[ ]*(?<![\\p{L}\\p{N}])(?:new ?line|nueva l[ií]nea)(?![\\p{L}\\p{N}])[.,;:!?]?[ ]*"
        out = out.replacingOccurrences(of: para, with: "\n\n", options: [.regularExpression, .caseInsensitive])
        out = out.replacingOccurrences(of: line, with: "\n", options: [.regularExpression, .caseInsensitive])
        return out
    }

    static let englishFillers: Set<String> = ["um", "umm", "ummm", "uh", "uhh", "uhhh", "uhm", "uhmm", "erm", "er", "hmm", "hmmm", "mm", "mmm"]
    static let spanishFillers: Set<String> = ["eh", "ehh", "em", "emm", "mmm", "mm", "este…"]

    static func isFiller(_ word: String, language: String) -> Bool {
        let w = word.lowercased()
        switch language {
        case "es": return spanishFillers.contains(w) || ["um", "umm", "uh", "uhh", "uhm"].contains(w)
        case "auto": return englishFillers.contains(w) || spanishFillers.contains(w)
        default: return englishFillers.contains(w)
        }
    }

    /// Removes filler sounds and the comma that hangs on them.
    public static func removeFillers(_ s: String, language: String = "en") -> String {
        var toks = Tokenizer.tokenize(s)
        var i = 0
        while i < toks.count {
            guard case .word(let w) = toks[i], isFiller(w, language: language) else { i += 1; continue }
            let prev = toks.prevNonSpace(before: i)
            toks.remove(at: i)
            var removedFollowingComma = false
            if let n = toks.nextNonSpace(from: i), case .punct(",") = toks[n] {
                toks.removeSubrange(i...n)
                removedFollowingComma = true
            }
            if let p = prev, case .punct(",") = toks[p] {
                let next = toks.nextNonSpace(from: p + 1)
                var nextIsWord = false
                if let n = next, case .word = toks[n] { nextIsWord = true }
                if !nextIsWord || removedFollowingComma {
                    toks.remove(at: p)
                    i = p
                    continue
                }
            }
        }
        return Tokenizer.join(toks)
    }

    /// Words that people repeat on purpose ("very very", "no no", "had had").
    static let keepRepeats: Set<String> = [
        "had", "that", "very", "really", "so", "no", "yes", "yeah", "ha", "haha", "bye", "go", "more", "much",
        "many", "far", "long", "again", "over", "ok", "okay", "now", "knock", "tick", "tock", "please", "come", "on",
        "sí", "si", "muy", "ya", "que", "chau", "bien", "poco", "dale", "vamos", "jaja",
    ]

    /// Removes stutter repeats: "the the" -> "the", "I, I think" -> "I think", "I want I want" -> "I want".
    public static func removeImmediateRepeats(_ s: String) -> String {
        var toks = Tokenizer.tokenize(s)
        var changed = true
        while changed {
            changed = false
            let words = toks.indices.filter { if case .word = toks[$0] { return true } else { return false } }
            // single word repeats
            for k in 0..<max(0, words.count - 1) {
                let a = words[k], b = words[k + 1]
                guard case .word(let wa) = toks[a], case .word(let wb) = toks[b] else { continue }
                let la = wa.lowercased(), lb = wb.lowercased()
                guard la == lb, !keepRepeats.contains(la), la.rangeOfCharacter(from: .decimalDigits) == nil else { continue }
                guard Tokenizer.isSoftSeparator(toks[(a + 1)..<b]) else { continue }
                toks.removeSubrange((a + 1)...b)
                changed = true
                break
            }
            if changed { continue }
            // two-word phrase repeats
            if words.count >= 4 {
                for k in 0..<(words.count - 3) {
                    let i0 = words[k], i1 = words[k + 1], i2 = words[k + 2], i3 = words[k + 3]
                    guard case .word(let a0) = toks[i0], case .word(let a1) = toks[i1],
                          case .word(let b0) = toks[i2], case .word(let b1) = toks[i3] else { continue }
                    let p = [a0.lowercased(), a1.lowercased()], q = [b0.lowercased(), b1.lowercased()]
                    guard p == q else { continue }
                    if p.allSatisfy({ keepRepeats.contains($0) }) { continue }
                    if p.joined().rangeOfCharacter(from: .decimalDigits) != nil { continue }
                    guard Tokenizer.isPlainSpace(toks[(i0 + 1)..<i1]), Tokenizer.isPlainSpace(toks[(i2 + 1)..<i3]),
                          Tokenizer.isSoftSeparator(toks[(i1 + 1)..<i2]) else { continue }
                    toks.removeSubrange((i1 + 1)...i3)
                    changed = true
                    break
                }
            }
        }
        return Tokenizer.join(toks)
    }

    /// Spacing and stray punctuation. Never inserts a space, so "3.5" and "example.com" stay intact.
    public static func tidyPunctuation(_ s: String) -> String {
        var out = s
        out = out.replacingOccurrences(of: "[ ]+([,.;:!?])", with: "$1", options: .regularExpression)
        out = out.replacingOccurrences(of: ",[ ]*,+", with: ",", options: .regularExpression)
        out = out.replacingOccurrences(of: ",[ ]*([.!?;:])", with: "$1", options: .regularExpression)
        out = out.replacingOccurrences(of: "([.!?])[ ]*,", with: "$1", options: .regularExpression)
        out = out.replacingOccurrences(of: "[ ]{2,}", with: " ", options: .regularExpression)
        // per line: trim, drop a leading comma/semicolon
        out = out.components(separatedBy: "\n").map { line -> String in
            var l = line.trimmingCharacters(in: .whitespaces)
            while let f = l.first, ",;:".contains(f) { l.removeFirst(); l = l.trimmingCharacters(in: .whitespaces) }
            return l
        }.joined(separator: "\n")
        out = out.replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
        return out
    }

    /// Capital at the start, after a sentence end followed by a space or line break, and the pronoun "I".
    public static func fixCapitals(_ s: String, language: String = "en") -> String {
        var toks = Tokenizer.tokenize(s)
        var capNext = true
        for i in toks.indices {
            switch toks[i] {
            case .word(let w):
                var nw = w
                if capNext, let f = nw.first, f.isLowercase {
                    nw = f.uppercased() + nw.dropFirst()
                }
                if language != "es" {
                    let l = nw.lowercased()
                    if l == "i" || l.hasPrefix("i'") || l.hasPrefix("i’") {
                        nw = "I" + nw.dropFirst()
                    }
                }
                toks[i] = .word(nw)
                capNext = false
            case .punct(let c):
                if ".!?".contains(c) {
                    // only a sentence end when followed by a space, a line break or the end
                    let next = i + 1 < toks.count ? toks[i + 1] : nil
                    switch next {
                    case nil, .space?, .newline?: capNext = true
                    default: break
                    }
                } else if c == "¿" || c == "¡" {
                    // keep capNext as is, Spanish opening marks
                } else if c == "\"" || c == "“" || c == "(" {
                    // opening marks keep the pending capital
                } else {
                    capNext = false
                }
            case .newline:
                capNext = true
            case .space:
                break
            }
        }
        return Tokenizer.join(toks)
    }

    /// Number of words (tokens holding a letter or digit).
    public static func wordCount(_ s: String) -> Int {
        Tokenizer.tokenize(s).reduce(0) { n, t in
            if case .word = t { return n + 1 } else { return n }
        }
    }
}

// MARK: - Tokenizer

enum Token: Equatable {
    case word(String)
    case space(String)
    case newline(String)
    case punct(Character)
}

enum Tokenizer {
    static func isWordChar(_ c: Character) -> Bool {
        c.isLetter || c.isNumber || c == "'" || c == "’" || c == "-"
    }

    static func tokenize(_ s: String) -> [Token] {
        var toks: [Token] = []
        var cur = ""
        var kind = 0 // 1 word, 2 space, 3 newline
        func flush() {
            guard !cur.isEmpty else { return }
            switch kind {
            case 1: toks.append(.word(cur))
            case 2: toks.append(.space(cur))
            case 3: toks.append(.newline(cur))
            default: break
            }
            cur = ""
            kind = 0
        }
        for c in s {
            let k: Int
            if c == "\n" { k = 3 }
            else if c == " " || c == "\t" { k = 2 }
            else if isWordChar(c) { k = 1 }
            else { k = 0 }
            if k == 0 {
                flush()
                toks.append(.punct(c))
                continue
            }
            // a hyphen or apostrophe only belongs to a word when inside it
            if k != kind { flush(); kind = k }
            cur.append(c)
        }
        flush()
        // split leading/trailing hyphens and apostrophes off words ("-", "'quoted'")
        var out: [Token] = []
        for t in toks {
            if case .word(let w) = t {
                var core = Substring(w)
                var lead: [Character] = [], trail: [Character] = []
                while let f = core.first, f == "-" || f == "'" || f == "’" { lead.append(f); core = core.dropFirst() }
                while let l = core.last, l == "-" || l == "'" || l == "’" { trail.insert(l, at: 0); core = core.dropLast() }
                lead.forEach { out.append(.punct($0)) }
                if !core.isEmpty { out.append(.word(String(core))) }
                trail.forEach { out.append(.punct($0)) }
            } else {
                out.append(t)
            }
        }
        return out
    }

    static func join(_ toks: [Token]) -> String {
        var s = ""
        for t in toks {
            switch t {
            case .word(let w), .space(let w), .newline(let w): s += w
            case .punct(let c): s.append(c)
            }
        }
        return s
    }

    /// Only spaces, or spaces with one comma: counts as an "immediate" repeat.
    static func isSoftSeparator(_ toks: ArraySlice<Token>) -> Bool {
        var commas = 0
        for t in toks {
            switch t {
            case .space: continue
            case .punct(","): commas += 1
            default: return false
            }
        }
        return commas <= 1 && !toks.isEmpty
    }

    static func isPlainSpace(_ toks: ArraySlice<Token>) -> Bool {
        !toks.isEmpty && toks.allSatisfy { if case .space = $0 { return true } else { return false } }
    }
}

extension Array where Element == Token {
    func prevNonSpace(before i: Int) -> Int? {
        var j = i - 1
        while j >= 0 { if case .space = self[j] { j -= 1; continue }; return j }
        return nil
    }

    func nextNonSpace(from i: Int) -> Int? {
        var j = i
        while j < count { if case .space = self[j] { j += 1; continue }; return j }
        return nil
    }
}
