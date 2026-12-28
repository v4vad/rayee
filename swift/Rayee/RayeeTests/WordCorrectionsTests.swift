import XCTest
@testable import Rayee

final class WordCorrectionsTests: XCTestCase {

    private func apply(_ entries: [String: String], to text: String) -> String {
        WordCorrections(entries).apply(to: text)
    }

    // MARK: - Finding the words

    func testOnlyWholeWordsChange() {
        let text = "Raise the rain, Rai2 and Raié: no trai."
        XCTAssertEqual(apply(["Rai": "Rayee"], to: text), text)
        XCTAssertEqual(apply(["Rai": "Rayee"], to: "Raise it, Rai."), "Raise it, Rayee.")
    }

    func testCapitalsDontMatter() {
        XCTAssertEqual(apply(["clot code": "Claude Code"], to: "CLOT Code and clot code"), "Claude Code and Claude Code")
    }

    func testPunctuationNextToTheWordsStays() {
        XCTAssertEqual(apply(["Clot Code": "Claude Code"], to: "Use clot code."), "Use Claude Code.")
        XCTAssertEqual(apply(["rai": "Rayee"], to: "Rai's (rai) “Rai”, Rai-like"), "Rayee's (Rayee) “Rayee”, Rayee-like")
    }

    func testLettersOfAnyLanguageCountAsLetters() {
        let text = "పనిచేస్తుంది"
        XCTAssertEqual(apply(["పని": "work"], to: text), text)
        XCTAssertEqual(apply(["పని": "work", "éric": "Erik"], to: "పని ÉRIC"), "work Erik")
        // The second half of an accented letter belongs to it
        XCTAssertEqual(apply(["cafe": "Coffee"], to: "cafe\u{301}"), "cafe\u{301}")
    }

    func testAnyRunOfSpacesMatchesButAHyphenDoesNot() {
        XCTAssertEqual(apply(["clot code": "Claude Code"], to: "a clot  \n code b"), "a Claude Code b")
        XCTAssertEqual(apply(["clot   code": "Claude Code"], to: "a clot code b"), "a Claude Code b")
        XCTAssertEqual(apply(["clot code": "Claude Code"], to: "a clot-code clotcode b"), "a clot-code clotcode b")
        XCTAssertEqual(apply(["clot-code": "Claude Code"], to: "a clot code b clot-code"), "a clot code b Claude Code")
    }

    func testTheLongestWrongSpellingWins() {
        XCTAssertEqual(apply(["clot": "Claude", "clot code": "Claude Code!"], to: "clot code, clot"), "Claude Code!, Claude")
        XCTAssertEqual(apply(["one two": "X", "two three four": "Y"], to: "one two three four"), "one Y")
    }

    func testACorrectionIsNeverCorrectedAgain() {
        XCTAssertEqual(apply(["cat": "dog", "dog": "cat"], to: "cat dog"), "dog cat")
        XCTAssertEqual(apply(["code": "clot code", "clot": "Claude"], to: "code"), "clot code")
    }

    func testSymbolsAreOrdinaryCharacters() {
        XCTAssertEqual(apply(["a.c": "A"], to: "abc a.c"), "abc A")
        XCTAssertEqual(apply(["cash (us)": #"$1 \0 $0"#], to: "my cash (us) now"), #"my $1 \0 $0 now"#)
        XCTAssertEqual(apply(["c++": "C++"], to: "use c++."), "use C++.")
        XCTAssertEqual(apply([#"\w+"#: "x"], to: "leave this"), "leave this")
    }

    func testNoCorrectionsLeaveTheTextAlone() {
        let text = "  Two  spaces,\nand a line. "
        XCTAssertEqual(apply([:], to: text), text)
        XCTAssertEqual(apply(["rai": "Rayee"], to: ""), "")
    }

    // MARK: - After tidying

    func testTheRightSpellingIsWrittenExactlyAsEntered() {
        func final(_ heard: String, _ entries: [String: String]) -> String {
            TranscriptionCoordinator.finalText(heard, corrections: WordCorrections(entries))
        }
        XCTAssertEqual(final("eye phone sales are up", ["eye phone": "iPhone"]), "iPhone sales are up.")
        XCTAssertEqual(final("num pie is fast", ["num pie": "numpy"]), "numpy is fast.")
        XCTAssertEqual(final("open clot code", ["clot code": "Claude Code"]), "Open Claude Code.")
        XCTAssertEqual(final("[BLANK_AUDIO]", ["blank_audio": "x"]), "")
    }

    // MARK: - The list

    func testEmptyAndIdenticalEntriesAreIgnored() {
        var corrections = WordCorrections(["": "a", "b": " ", "same": "same"])
        corrections.set(wrong: " ", right: "x")
        corrections.set(wrong: " Rayee ", right: "Rayee")
        XCTAssertEqual(corrections, WordCorrections())
        XCTAssertFalse(WordCorrections.isUsable(wrong: "Rayee", right: "Rayee "))
        // Only the capitals differ: that's a real correction
        XCTAssertTrue(WordCorrections.isUsable(wrong: "rayee", right: "Rayee"))
    }

    func testTheNewestReplacesTheOlder() {
        var corrections = WordCorrections()
        corrections.set(wrong: "clot code", right: "Clot")
        corrections.set(wrong: " Clot  Code ", right: " Claude Code ")
        XCTAssertEqual(corrections.entries, ["Clot Code": "Claude Code"])
    }

    func testGroupedByTheRightSpelling() {
        let corrections = WordCorrections(["rex trux": "Rextux", "cloud code": "Claude Code", "clot code": "Claude Code"])
        XCTAssertEqual(corrections.groups, [
            .init(right: "Claude Code", wrongs: ["clot code", "cloud code"]),
            .init(right: "Rextux", wrongs: ["rex trux"]),
        ])
    }

    func testRemovingOneWrongSpellingKeepsTheOthers() {
        var corrections = WordCorrections(["cloud code": "Claude Code", "clot code": "Claude Code"])
        corrections.remove(wrong: "Cloud Code")
        XCTAssertEqual(corrections.entries, ["clot code": "Claude Code"])
    }

    // MARK: - Saving

    func testSavedAsAPlainDictionaryNextToTheWordList() throws {
        let suite = "RayeeTests.WordCorrections"
        UserDefaults().removePersistentDomain(forName: suite)
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.set(["Hyderabad"], forKey: "vocabularyList")

        let settings = SettingsManager(defaults: defaults)
        XCTAssertEqual(settings.corrections, WordCorrections())
        settings.corrections.set(wrong: "clot code", right: "Claude Code")
        XCTAssertEqual(defaults.dictionary(forKey: "corrections") as? [String: String], ["clot code": "Claude Code"])
        XCTAssertEqual(defaults.stringArray(forKey: "vocabularyList"), ["Hyderabad"])

        // Set by hand: whatever isn't text is skipped
        defaults.set(["rai": "Rayee", "odd": 3, "": "x"], forKey: "corrections")
        let reopened = SettingsManager(defaults: defaults)
        XCTAssertEqual(reopened.corrections.entries, ["rai": "Rayee"])
        XCTAssertEqual(reopened.vocabularyList, ["Hyderabad"])
    }
}
