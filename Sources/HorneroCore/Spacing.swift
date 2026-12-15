import Foundation

/// Decides whether a dictation needs a space in front of it, so two in a row don't run together ("working.Looks").
public enum Spacing {
    /// `before`: the character left of the cursor. nil = the start of the box.
    public static func needsSpace(before: Character?, text: String) -> Bool {
        guard let before, let first = text.first else { return false }
        if before.isWhitespace || before.isNewline || first.isWhitespace || first.isNewline { return false }
        if "([{\u{201C}\u{2018}\u{00BF}\u{00A1}/@#$_-".contains(before) { return false }     // right after an opening mark or a joiner
        if ",.;:!?)]}%\u{201D}\u{2019}".contains(first) { return false }
        return true
    }

    /// The character left of `location` (UTF-16, as Accessibility counts) in `value`. nil at the start or out of range.
    public static func character(before location: Int, in value: String) -> Character? {
        guard location > 0, location <= value.utf16.count else { return nil }
        let i = String.Index(utf16Offset: location, in: value)
        return value[..<i].last
    }
}
