//
//  WordCorrections.swift
//  Rayee
//
//  "When Rayee writes X, write Y instead": plain swaps the user enters, for every speech model.
//  Only whole words change, capitals don't matter, and nothing is corrected twice.
//  Pure, so it can be tested.
//

import Foundation

struct WordCorrections: Equatable {
    /// Wrong spelling → right spelling. This is also how it is saved.
    private(set) var entries: [String: String] = [:]

    /// Entries that can't be used are skipped.
    init(_ entries: [String: String] = [:]) {
        for (wrong, right) in entries.sorted(by: { $0.key < $1.key }) { set(wrong: wrong, right: right) }
    }

    // MARK: - The list

    /// Both filled in, and not the same.
    static func isUsable(wrong: String, right: String) -> Bool {
        let wrong = cleaned(wrong), right = trimmed(right)
        return !wrong.isEmpty && !right.isEmpty && wrong != right
    }

    /// Adds a correction. An older one for the same wrong spelling is replaced.
    mutating func set(wrong: String, right: String) {
        guard Self.isUsable(wrong: wrong, right: right) else { return }
        remove(wrong: wrong)
        entries[Self.cleaned(wrong)] = Self.trimmed(right)
    }

    mutating func remove(wrong: String) {
        let folded = Self.folded(Self.cleaned(wrong))
        entries = entries.filter { Self.folded($0.key) != folded }
    }

    /// One right spelling and everything Rayee writes instead of it.
    struct Group: Identifiable, Equatable {
        let right: String
        let wrongs: [String]
        var id: String { right }
    }

    /// In alphabetical order.
    var groups: [Group] {
        func inOrder(_ a: String, _ b: String) -> Bool {
            let order = a.localizedStandardCompare(b)
            return order == .orderedSame ? a < b : order == .orderedAscending
        }
        return Dictionary(grouping: entries.keys) { entries[$0]! }
            .map { Group(right: $0.key, wrongs: $0.value.sorted(by: inOrder)) }
            .sorted { inOrder($0.right, $1.right) }
    }

    // MARK: - Correcting

    /// Puts the right spelling, exactly as entered, in place of every wrong one.
    func apply(to text: String) -> String {
        guard !entries.isEmpty else { return text }
        let characters = Array(text)
        let letters = characters.map { Self.folded(String($0)) }
        var taken = [Bool](repeating: false, count: characters.count)
        var found: [(range: Range<Int>, right: String)] = []

        // The longest wrong spelling goes first. All of them look at the text as it was heard,
        // so the result of one correction is never corrected again.
        let longestFirst = entries.sorted { ($1.key.count, $0.key) < ($0.key.count, $1.key) }
        for (wrong, right) in longestFirst {
            let wanted = wrong.map { Self.folded(String($0)) }
            var start = 0
            while start < characters.count {
                if let end = Self.match(wanted, in: letters, at: start),
                   start == 0 || !Self.isPartOfWord(characters[start - 1]),
                   end == characters.count || !Self.isPartOfWord(characters[end]),
                   !taken[start..<end].contains(true) {
                    for index in start..<end { taken[index] = true }
                    found.append((start..<end, right))
                    start = end
                } else {
                    start += 1
                }
            }
        }

        var result = ""
        var next = 0
        for (range, right) in found.sorted(by: { $0.range.lowerBound < $1.range.lowerBound }) {
            result += String(characters[next..<range.lowerBound]) + right
            next = range.upperBound
        }
        return result + String(characters[next...])
    }

    /// Where `wanted` ends if it is at `start`. A space in it stands for any run of spaces.
    private static func match(_ wanted: [String], in text: [String], at start: Int) -> Int? {
        var index = start
        for character in wanted {
            guard index < text.count else { return nil }
            if character == " " {
                let spaces = text[index...].prefix { $0.allSatisfy(\.isWhitespace) }
                guard !spaces.isEmpty else { return nil }
                index = spaces.endIndex
            } else {
                guard text[index] == character else { return nil }
                index += 1
            }
        }
        return index
    }

    private static func isPartOfWord(_ character: Character) -> Bool {
        character.isLetter || character.isNumber
    }

    /// The same for capital and small letters
    private static func folded(_ text: String) -> String { text.uppercased() }

    private static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Without spaces around it, and with single spaces inside
    private static func cleaned(_ wrong: String) -> String {
        wrong.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
