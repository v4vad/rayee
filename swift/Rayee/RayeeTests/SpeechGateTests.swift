import XCTest
@testable import Rayee

final class SpeechGateTests: XCTestCase {

    func testKeepsShortPreRollBeforeSpeech() {
        var gate = SpeechGate(fixedThreshold: 0.01, adaptive: false, preRollSampleLimit: 3)
        XCTAssertFalse(gate.feed([0.1, 0.2], rms: 0.001))
        XCTAssertFalse(gate.feed([0.3, 0.4], rms: 0.001))
        XCTAssertTrue(gate.feed([0.9], rms: 0.5))
        XCTAssertEqual(gate.kept, [0.2, 0.3, 0.4, 0.9])
    }

    func testKeepsNothingWhenNoSpeech() {
        var gate = SpeechGate(fixedThreshold: 0.01, adaptive: false, preRollSampleLimit: 3)
        _ = gate.feed([0.1, 0.2, 0.3, 0.4], rms: 0.001)
        XCTAssertFalse(gate.speechDetected)
        XCTAssertTrue(gate.kept.isEmpty)
    }

    func testKeepsQuietGapsOnceSpeechHasStarted() {
        var gate = SpeechGate(fixedThreshold: 0.01, adaptive: false, preRollSampleLimit: 0)
        XCTAssertTrue(gate.feed([0.9], rms: 0.5))
        XCTAssertFalse(gate.feed([0.0], rms: 0.001))
        XCTAssertEqual(gate.kept, [0.9, 0.0])
    }

    func testQuietRoomUsesTheMinimumThreshold() {
        XCTAssertEqual(SpeechGate.adaptedThreshold(from: [0.001, 0.001]), Config.minSilenceThreshold)
    }

    func testThresholdIsCappedWhenUserTalksDuringCalibration() {
        XCTAssertEqual(SpeechGate.adaptedThreshold(from: [0.2, 0.25]), Config.maxAdaptiveSilenceThreshold)
    }

    func testSpeakingImmediatelyKeepsTheFirstWord() {
        // Review focus: the user talks the instant the hotkey is pressed, with adaptive mode on.
        var gate = SpeechGate(fixedThreshold: 0.01, adaptive: true, preRollSampleLimit: 4_800)
        XCTAssertFalse(gate.feed([0.5, 0.5], rms: 0.2))  // calibration chunk 1 (already speech)
        XCTAssertFalse(gate.feed([0.6, 0.6], rms: 0.2))  // calibration chunk 2
        XCTAssertTrue(gate.feed([0.7], rms: 0.2))        // still recognised as speech
        XCTAssertEqual(gate.kept, [0.5, 0.5, 0.6, 0.6, 0.7])
    }

    // MARK: - The two seconds before speech

    private let chunk = 1_600  // 0.1 s

    private func quiet(_ value: Float = 0.001) -> [Float] { Array(repeating: value, count: chunk) }

    func testKeepsTheLastTwoSecondsBeforeSpeech() {
        var gate = SpeechGate(adaptive: false)
        for number in 1...30 { _ = gate.feed(quiet(Float(number)), rms: 0.001) }
        XCTAssertTrue(gate.feed(quiet(99), rms: 0.5))
        XCTAssertEqual(gate.kept.count, 32_000 + chunk)
        XCTAssertEqual(gate.kept.first, 11)   // chunks 1–10 are older than 2 s
    }

    func testSoftFirstWordsWithinTwoSecondsAreAllKept() {
        var gate = SpeechGate(adaptive: false)
        for number in 1...15 { _ = gate.feed(quiet(Float(number)), rms: 0.009) }
        _ = gate.feed(quiet(99), rms: 0.5)
        XCTAssertEqual(gate.kept.count, 16 * chunk)
        XCTAssertEqual(gate.kept.first, 1)
    }

    func testNoisyRoomKeepsTheAudioItMeasuredWith() {
        var gate = SpeechGate(adaptive: true)
        XCTAssertFalse(gate.roomMeasured)
        _ = gate.feed(quiet(1), rms: 0.001)
        XCTAssertFalse(gate.roomMeasured)
        _ = gate.feed(quiet(2), rms: 0.001)
        XCTAssertTrue(gate.roomMeasured)
        XCTAssertTrue(gate.feed(quiet(3), rms: 0.5))
        XCTAssertEqual(gate.kept, quiet(1) + quiet(2) + quiet(3))
    }

    // MARK: - Rayee's own start sound

    func testTheStartSoundIsNotSpeech() {
        var gate = SpeechGate(adaptive: false)
        // The tick can fall across two chunks
        XCTAssertFalse(gate.feed(quiet(), rms: 0.05, startSoundMayBeHeard: true))
        XCTAssertFalse(gate.feed(quiet(), rms: 0.05, startSoundMayBeHeard: true))
        for _ in 0..<20 { XCTAssertFalse(gate.feed(quiet(), rms: 0.001)) }
        XCTAssertFalse(gate.speechDetected)
        XCTAssertTrue(gate.kept.isEmpty)
    }

    func testAShortWordOverTheStartSoundIsKeptWhole() {
        var gate = SpeechGate(adaptive: false)
        XCTAssertFalse(gate.feed(quiet(1), rms: 0.05, startSoundMayBeHeard: true))
        XCTAssertFalse(gate.feed(quiet(2), rms: 0.05, startSoundMayBeHeard: true))
        XCTAssertTrue(gate.feed(quiet(3), rms: 0.05, startSoundMayBeHeard: true))
        XCTAssertEqual(gate.kept, quiet(1) + quiet(2) + quiet(3))
    }

    func testSpeechBeforeTheStartSoundCountsAtOnce() {
        var gate = SpeechGate(adaptive: false)
        XCTAssertTrue(gate.feed(quiet(), rms: 0.05))
        XCTAssertTrue(gate.feed(quiet(), rms: 0.05, startSoundMayBeHeard: true))
    }
}
