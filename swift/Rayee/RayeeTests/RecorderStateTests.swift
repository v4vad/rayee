import XCTest
@testable import Rayee

final class RecorderStateTests: XCTestCase {

    // MARK: - Heights

    func testCompactStatesShareOneHeight() {
        for phase: RecorderPhase in [.listening, .transcribing, .pasted] {
            XCTAssertEqual(RecorderLayout.bodyHeight(for: phase), 44, "\(phase)")
        }
        XCTAssertEqual(RecorderLayout.bodyHeight(for: .hidden), 0)
    }

    func testShortResultsAreAllOneSmallPill() {
        XCTAssertEqual(RecorderLayout.bodyHeight(for: .result(text: "Hi")), 60)
        XCTAssertEqual(RecorderLayout.bodyHeight(for: .result(text: "This is a sentence that needs two lines.")), 60)
    }

    func testResultShowsItsWholeTextUpToFifteenLines() {
        func height(lines: Int) -> CGFloat {
            RecorderLayout.bodyHeight(for: .result(text: Array(repeating: "word", count: lines).joined(separator: "\n")))
        }
        XCTAssertEqual(height(lines: 6) - height(lines: 5), 18, accuracy: 1)
        XCTAssertGreaterThan(height(lines: 15), height(lines: 14))
        XCTAssertEqual(height(lines: 16), height(lines: 15), "Longer texts scroll")
    }

    func testLongWordsCountTheLinesTheyReallyNeed() {
        // 60 wide letters don't fit in the two lines that a count of characters would give
        XCTAssertGreaterThan(RecorderLayout.bodyHeight(for: .result(text: String(repeating: "W", count: 60))), 60)
    }

    func testErrorLeavesRoomForItsButtonOnlyWhenThereIsOne() {
        XCTAssertEqual(RecorderLayout.bodyHeight(for: .error(message: "Boom", action: nil)), 50)
        XCTAssertEqual(RecorderLayout.bodyHeight(for: .error(message: "Boom", action: .openMicrophoneSettings)), 86)
    }

    func testNoStateIsTallerThanTheWindowAllows() {
        let long = String(repeating: "word ", count: 1000)
        XCTAssertEqual(RecorderLayout.bodyHeight(for: .result(text: long)), RecorderLayout.maxBodyHeight)
        XCTAssertLessThanOrEqual(
            RecorderLayout.bodyHeight(for: .error(message: long, action: .openMicrophoneSettings)),
            RecorderLayout.maxBodyHeight)
    }

    func testLineEstimate() {
        XCTAssertEqual(RecorderLayout.estimatedLines("", max: 4), 1)
        XCTAssertEqual(RecorderLayout.estimatedLines(String(repeating: "a", count: 36), max: 4), 1)
        XCTAssertEqual(RecorderLayout.estimatedLines(String(repeating: "a", count: 37), max: 4), 2)
        XCTAssertEqual(RecorderLayout.estimatedLines("one\ntwo", max: 4), 2)
        XCTAssertEqual(RecorderLayout.estimatedLines(String(repeating: "a", count: 1000), max: 4), 4)
    }

    // MARK: - Timing and focus

    func testAutoDismissDelays() {
        XCTAssertEqual(RecorderPhase.pasted.autoDismissDelay, 0.8)
        XCTAssertEqual(RecorderPhase.result(text: "x").autoDismissDelay, 20)
        XCTAssertEqual(RecorderPhase.error(message: "x", action: nil).autoDismissDelay, 8)
        XCTAssertNil(RecorderPhase.listening.autoDismissDelay)
    }

    func testHoverPausesOnlyStatesWithSomethingToRead() {
        XCTAssertTrue(RecorderPhase.result(text: "x").hoverPausesDismiss)
        XCTAssertTrue(RecorderPhase.error(message: "x", action: nil).hoverPausesDismiss)
        XCTAssertFalse(RecorderPhase.pasted.hoverPausesDismiss)
    }

    func testOnlyTheResultTakesKeyboardFocus() {
        XCTAssertTrue(RecorderPhase.result(text: "x").takesKeyboardFocus)
        for phase: RecorderPhase in [.hidden, .listening, .transcribing, .pasted,
                                     .error(message: "x", action: nil)] {
            XCTAssertFalse(phase.takesKeyboardFocus, "\(phase)")
        }
    }

    // MARK: - Esc and clicks

    func testEscape() {
        XCTAssertEqual(RecorderRules.escape(in: .listening), .cancelRecording)
        XCTAssertEqual(RecorderRules.escape(in: .result(text: "x")), .dismiss)
        XCTAssertEqual(RecorderRules.escape(in: .error(message: "x", action: nil)), .dismiss)
        // Esc right after a paste belongs to the user's app
        XCTAssertEqual(RecorderRules.escape(in: .pasted), RecorderCommand.none)
        XCTAssertEqual(RecorderRules.escape(in: .transcribing), RecorderCommand.none)
        XCTAssertEqual(RecorderRules.escape(in: .hidden), RecorderCommand.none)
    }

    func testClick() {
        XCTAssertEqual(RecorderRules.click(in: .listening), .stopRecording)
        XCTAssertEqual(RecorderRules.click(in: .result(text: "x")), RecorderCommand.none)
        XCTAssertEqual(RecorderRules.click(in: .pasted), RecorderCommand.none)
    }

    // MARK: - After transcription

    func testAfterDelivery() {
        XCTAssertEqual(RecorderRules.afterDelivery(text: "hi", didPaste: true), .pasted)
        XCTAssertEqual(RecorderRules.afterDelivery(text: "hi", didPaste: false), .result(text: "hi"))
    }

    // MARK: - Nothing heard

    func testNothingHeardNamesTheMicrophoneOnlyWhenItsKnown() {
        XCTAssertEqual(RecorderRules.afterNothingHeard(microphone: "Desk Mic "), .nothingHeard(microphone: "Desk Mic"))
        XCTAssertEqual(RecorderRules.afterNothingHeard(microphone: nil), .nothingHeard(microphone: nil))
        XCTAssertEqual(RecorderRules.afterNothingHeard(microphone: "  "), .nothingHeard(microphone: nil))
    }

    func testNothingHeardClosesByItselfOrWithEscAndLeavesTheKeyboardAlone() {
        let phase = RecorderPhase.nothingHeard(microphone: "Desk Mic")
        XCTAssertEqual(phase.autoDismissDelay, 3)
        XCTAssertFalse(phase.hoverPausesDismiss)
        XCTAssertFalse(phase.takesKeyboardFocus)
        XCTAssertEqual(RecorderRules.escape(in: phase), .dismiss)
        XCTAssertEqual(RecorderRules.click(in: phase), RecorderCommand.none)
    }

    func testNothingHeardHasRoomForTheMicrophone() {
        XCTAssertEqual(RecorderLayout.bodyHeight(for: .nothingHeard(microphone: "Desk Mic")), 62)
        XCTAssertEqual(RecorderLayout.bodyHeight(for: .nothingHeard(microphone: nil)), 44)
    }

    // MARK: - Paste decision

    func testPastesWhenEverythingAllowsIt() {
        XCTAssertTrue(RecorderRules.canPaste(requested: true, enabled: true, text: "hi", hasAccessibility: true))
    }

    func testNoAccessibilityMeansNoPaste() {
        // Review focus 3: without Accessibility the ⌘V never arrives, so "Pasted" would be a lie.
        XCTAssertFalse(RecorderRules.canPaste(requested: true, enabled: true, text: "hi", hasAccessibility: false))
    }

    func testOtherReasonsNotToPaste() {
        XCTAssertFalse(RecorderRules.canPaste(requested: false, enabled: true, text: "hi", hasAccessibility: true))
        XCTAssertFalse(RecorderRules.canPaste(requested: true, enabled: false, text: "hi", hasAccessibility: true))
        XCTAssertFalse(RecorderRules.canPaste(requested: true, enabled: true, text: "", hasAccessibility: true))
    }
}
