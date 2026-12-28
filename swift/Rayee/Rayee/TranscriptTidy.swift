//
//  TranscriptTidy.swift
//  Rayee
//
//  Small fixed rules applied to the speech model's text before it is pasted. No AI: nothing
//  here can add, change or drop a spoken word. Pure, so it can be tested.
//

import Foundation

enum TranscriptTidy {
    /// Notes the speech model writes when it hears no speech, e.g. "[BLANK_AUDIO]" or "[silence]".
    private static let soundNames =
        "(blank[_ ]audio|no[_ ]audio|audio|silence|inaudible|(background )?(music|noise)( playing)?)"
    private static let soundTag = #"\[\s*"# + soundNames + #"\s*\]"#
    /// The same in round brackets, or with stray punctuation, counts only when it is the whole text:
    /// inside a sentence, "(music)" may be something the user said.
    private static let onlySoundTags = #"^(\s|[.,!?]|[\[(]\s*"# + soundNames + #"\s*[\])])*$"#

    /// Removes sound tags, capitalizes the first letter, and ends with a full stop if there's no
    /// punctuation. Text that was only a tag comes back empty, as if nothing was said.
    static func tidy(_ text: String) -> String {
        let matching: String.CompareOptions = [.regularExpression, .caseInsensitive]
        if text.contains(where: { $0 == "[" || $0 == "(" }), text.range(of: onlySoundTags, options: matching) != nil {
            return ""
        }
        var result = text
            .replacingOccurrences(of: soundTag, with: "", options: matching)
            .replacingOccurrences(of: " {2,}", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = result.first, let last = result.last else { return "" }
        // Leave names like "iPhone" and "macOS" as they are
        let firstWord = result.prefix { !$0.isWhitespace }
        if first.isLowercase && !firstWord.contains(where: \.isUppercase) {
            result.replaceSubrange(result.startIndex...result.startIndex, with: first.uppercased())
        }
        if last.isLetter || last.isNumber || last == "%" { result += "." }
        return result
    }
}
