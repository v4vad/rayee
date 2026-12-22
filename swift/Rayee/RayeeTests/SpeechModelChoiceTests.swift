import XCTest
@testable import Rayee

final class SpeechModelChoiceTests: XCTestCase {
    private let whisper = SpeechModelChoice.whisper("openai_whisper-small")

    // MARK: - The choice

    func testTheSavedNameDecidesTheModel() {
        XCTAssertEqual(SpeechModelChoice(id: "apple"), .apple)
        XCTAssertEqual(SpeechModelChoice(id: "openai_whisper-small"), whisper)
    }

    func testHistoryNamesAppleInPlainWords() {
        XCTAssertEqual(SpeechModelChoice.historyName("apple"), "Apple")
        XCTAssertEqual(SpeechModelChoice.historyName("openai_whisper-small"), "openai_whisper-small")
    }

    // MARK: - Is it ready?

    private func readiness(_ choice: SpeechModelChoice, loaded: Bool = false, loading: Bool = false,
                           apple: AppleLanguageState = .needsDownload) -> SpeechModelReadiness {
        SpeechModelReadiness(choice: choice, whisperLoaded: loaded, whisperLoading: loading, apple: apple)
    }

    func testWhisperIsReadyOnlyWhenLoaded() {
        XCTAssertEqual(readiness(whisper, loaded: true), .init(isReady: true, isLoading: false))
        XCTAssertEqual(readiness(whisper, loading: true, apple: .ready), .init(isReady: false, isLoading: true))
        XCTAssertEqual(readiness(whisper, apple: .ready), .init(isReady: false, isLoading: false))
    }

    func testAppleIsReadyWhenItsLanguageIsOnThisMac() {
        XCTAssertEqual(readiness(.apple, apple: .ready), .init(isReady: true, isLoading: false))
        XCTAssertEqual(readiness(.apple, apple: .downloading(0.4)), .init(isReady: false, isLoading: true))
        XCTAssertEqual(readiness(.apple, apple: .checking), .init(isReady: false, isLoading: true))
        for state in [AppleLanguageState.needsDownload, .unsupported, .failed("x")] {
            XCTAssertEqual(readiness(.apple, apple: state), .init(isReady: false, isLoading: false))
        }
    }

    // MARK: - What Apple does while recording

    func testAppleListensWhenItWritesTheTextEvenWithLiveWordsOff() {
        XCTAssertEqual(AppleSpeechUse.whileRecording(.apple, showsWords: false), .dictation(showsWords: false))
        XCTAssertEqual(AppleSpeechUse.whileRecording(.apple, showsWords: true), .dictation(showsWords: true))
        XCTAssertEqual(AppleSpeechUse.whileRecording(whisper, showsWords: true), .preview)
        XCTAssertNil(AppleSpeechUse.whileRecording(whisper, showsWords: false))
    }

    func testOnlyUsesThatShowWordsAskForThem() {
        XCTAssertTrue(AppleSpeechUse.preview.showsWords)
        XCTAssertTrue(AppleSpeechUse.dictation(showsWords: true).showsWords)
        XCTAssertFalse(AppleSpeechUse.dictation(showsWords: false).showsWords)
        XCTAssertFalse(AppleSpeechUse.recordedAudio.showsWords)
    }

    // MARK: - Which text wins

    private struct Broken: Error {}
    private enum Recorded { case text(String), fails }

    /// Runs one dictation with made-up models. Returns the text and the models that were asked, in order.
    private func dictate(_ choice: SpeechModelChoice, whisper: String? = nil, live: AppleSpeechResult? = nil,
                         recorded: Recorded = .fails) async -> (heard: SpeechText?, asked: [String]) {
        var asked: [String] = []
        let transcription = DictationTranscription(
            choice: choice,
            whisper: {
                asked.append("whisper")
                guard let whisper else { throw Broken() }
                return SpeechText(text: whisper, model: "openai_whisper-small")
            },
            appleLive: live.map { result in { asked.append("live"); return result } },
            appleRecorded: {
                asked.append("recorded")
                guard case .text(let text) = recorded else { throw Broken() }
                return text
            })
        let heard = try? await transcription.run()
        return (heard, asked)
    }

    func testWithAppleChosenItsLiveTextWinsAndWhisperIsNeverAsked() async {
        let result = await dictate(.apple, whisper: "wrong", live: .complete("hello"))
        XCTAssertEqual(result.heard, SpeechText(text: "hello", model: "apple"))
        XCTAssertEqual(result.asked, ["live"])
    }

    func testAppleHearingNothingIsNotAFailure() async {
        let result = await dictate(.apple, live: .complete(""), recorded: .text("ghost"))
        XCTAssertEqual(result.heard, SpeechText(text: "", model: "apple"))
        XCTAssertEqual(result.asked, ["live"])
    }

    func testIfAppleStoppedEarlyTheRecordingIsUsed() async {
        let result = await dictate(.apple, live: .partial("hel"), recorded: .text("hello there"))
        XCTAssertEqual(result.heard?.text, "hello there")
        XCTAssertEqual(result.asked, ["live", "recorded"])
    }

    func testTheWordsAppleGotAreBetterThanNone() async {
        let result = await dictate(.apple, live: .partial("hel"), recorded: .fails)
        XCTAssertEqual(result.heard, SpeechText(text: "hel", model: "apple"))
    }

    func testAppleWithoutItsLanguageIsAnError() async {
        let result = await dictate(.apple, live: .partial(""), recorded: .fails)
        XCTAssertNil(result.heard)
    }

    func testWhisperTextWinsOverThePreview() async {
        let result = await dictate(whisper, whisper: "better", live: .complete("draft"))
        XCTAssertEqual(result.heard, SpeechText(text: "better", model: "openai_whisper-small"))
        XCTAssertEqual(result.asked, ["whisper"])
    }
}
