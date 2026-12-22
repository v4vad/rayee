import XCTest
@testable import Rayee

final class TranscriptTidyTests: XCTestCase {

    func testAddsCapitalAndFullStop() {
        XCTAssertEqual(TranscriptTidy.tidy("we do not want this"), "We do not want this.")
    }

    func testLeavesFinishedTextAlone() {
        for text in ["Is this done?", "Stop!", "Wait...", "He said \"no.\""] {
            XCTAssertEqual(TranscriptTidy.tidy(text), text)
        }
    }

    func testNumbersAndPercentagesGetAFullStop() {
        XCTAssertEqual(TranscriptTidy.tidy("It grew 20%"), "It grew 20%.")
    }

    func testKeepsNamesThatStartWithASmallLetter() {
        XCTAssertEqual(TranscriptTidy.tidy("iPhone sales are up"), "iPhone sales are up.")
    }

    func testTeluguGetsAFullStop() {
        XCTAssertEqual(TranscriptTidy.tidy("ఇది పని చేస్తుంది"), "ఇది పని చేస్తుంది.")
    }

    func testRemovesSoundTags() {
        XCTAssertEqual(TranscriptTidy.tidy("Fix the spec. [silence]"), "Fix the spec.")
        XCTAssertEqual(TranscriptTidy.tidy("One [no audio] two. [BLANK_AUDIO]"), "One two.")
    }

    func testOnlyATagMeansNothingWasSaid() {
        XCTAssertEqual(TranscriptTidy.tidy(" [BLANK_AUDIO] "), "")
        XCTAssertEqual(TranscriptTidy.tidy("[silence]."), "")
        XCTAssertEqual(TranscriptTidy.tidy("(silence) [MUSIC PLAYING]"), "")
        XCTAssertEqual(TranscriptTidy.tidy(""), "")
    }

    func testKeepsBracketsTheUserMeant() {
        XCTAssertEqual(TranscriptTidy.tidy("Use the music (loud) version."), "Use the music (loud) version.")
        XCTAssertEqual(TranscriptTidy.tidy("Rename the folder (music) today."), "Rename the folder (music) today.")
    }
}
