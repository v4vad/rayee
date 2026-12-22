import XCTest
@testable import Rayee

final class UserFacingErrorTests: XCTestCase {

    func testMicrophonePermissionMessageExplainsWhereToFixIt() {
        let message = UserFacingError.message(for: AudioRecorderError.noMicrophonePermission)
        XCTAssertTrue(message.contains("System Settings"))
        XCTAssertTrue(message.contains("Microphone"))
    }

    func testMicrophoneStartFailureMessage() {
        let message = UserFacingError.message(for: AudioRecorderError.engineStartFailed("-10868"))
        XCTAssertTrue(message.contains("microphone"))
    }

    func testWhenNoSpeechModelCanWorkTheMessageFitsAndOffersToTryAgain() {
        for error in [SpeechUnavailableError.apple, .whisperAndApple] {
            let message = UserFacingError.message(for: error)
            XCTAssertTrue(message.contains("Apple"), message)
            XCTAssertLessThanOrEqual(message.count, RecorderLayout.charsPerLine * RecorderLayout.maxErrorLines)
            XCTAssertEqual(UserFacingError.action(for: error)?.label, "Try Again")
        }
    }

    func testUnknownErrorFallsBackToItsDescription() {
        let error = NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "Boom"])
        XCTAssertEqual(UserFacingError.message(for: error), "Transcription failed: Boom")
    }

    func testMicrophonePermissionOffersToOpenSettings() {
        XCTAssertEqual(UserFacingError.action(for: AudioRecorderError.noMicrophonePermission), .openMicrophoneSettings)
    }

    func testOtherErrorsHaveNoButton() {
        XCTAssertNil(UserFacingError.action(for: AudioRecorderError.engineStartFailed("-10868")))
        XCTAssertNil(UserFacingError.action(for: NSError(domain: "test", code: 1)))
    }
}
