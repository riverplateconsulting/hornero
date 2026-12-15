import Foundation

/// Whisper sometimes gets stuck and writes the same phrase over and over. These find that and trim it to one.
public enum Loops {
    private static func key(_ w: Substring) -> String { w.lowercased().filter { $0.isLetter || $0.isNumber } }

    /// The first run of a phrase of 3 to 25 words said at least 3 times in a row: (start, phrase length, times).
    static func find(_ words: [String]) -> (start: Int, length: Int, times: Int)? {
        let n = words.count
        guard n >= 9 else { return nil }
        for start in 0...(n - 9) {
            for len in 3...25 where start + len * 3 <= n {
                var times = 1
                while start + len * (times + 1) <= n, (0..<len).allSatisfy({ words[start + $0] == words[start + len * times + $0] }) { times += 1 }
                if times >= 3 { return (start, len, times) }
            }
        }
        return nil
    }

    public static func isStuck(_ text: String) -> Bool {
        let w = text.split(whereSeparator: \.isWhitespace).map(key)
        if find(w) != nil { return true }
        // one or two words over and over ("GA-1 GA-1 GA-1 GA-1 GA-1 GA-1")
        for len in 1...2 where w.count >= len * 6 {
            var run = 0
            for i in len..<w.count { run = w[i] == w[i - len] ? run + 1 : 0; if run >= len * 5 { return true } }
        }
        return false
    }

    /// Whether the careful reading can replace the quick one: not stuck, and about as many words.
    public static func prefer(_ careful: String, over quick: String) -> Bool {
        if isStuck(careful) { return false }
        if isStuck(quick) { return !careful.isEmpty }
        let c = Double(careful.split(whereSeparator: \.isWhitespace).count), q = Double(quick.split(whereSeparator: \.isWhitespace).count)
        return c >= q * 0.85 - 1 && c <= q * 1.2 + 2
    }

    /// Keeps the first time the phrase was said and drops the repeats.
    public static func collapse(_ text: String) -> String {
        var t = text
        while true {
            let parts = t.split(whereSeparator: \.isWhitespace)
            guard let r = find(parts.map(key)) else { return t }
            let keepEnd = r.start + r.length, resume = r.start + r.length * r.times
            t = String(t[..<parts[keepEnd - 1].endIndex]) + (resume < parts.count ? " " + String(t[parts[resume].startIndex...]) : "")
        }
    }
}
