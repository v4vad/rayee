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

    func testTryAgainFailsOnlyWhenNothingIsReadyOrOnItsWay() {
        let down = SpeechModelReadiness(isReady: false, isLoading: false)
        let loading = SpeechModelReadiness(isReady: false, isLoading: true)
        let ready = SpeechModelReadiness(isReady: true, isLoading: false)
        XCTAssertEqual(TryAgainResult(ready, apple: .needsDownload), .worked)
        XCTAssertEqual(TryAgainResult(down, apple: .ready), .worked)
        XCTAssertEqual(TryAgainResult(loading, apple: .failed("x")), .stillWorking)
        XCTAssertEqual(TryAgainResult(down, apple: .downloading(0.2)), .stillWorking)
        XCTAssertEqual(TryAgainResult(down, apple: .checking), .stillWorking)
        XCTAssertEqual(TryAgainResult(down, apple: .failed("x")), .failed)
        XCTAssertEqual(TryAgainResult(down, apple: .unsupported), .failed)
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
                         recorded: Recorded = .fails) async -> (heard: SpeechText?, asked: [String], error: SpeechUnavailableError?) {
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
        do {
            return (try await transcription.run(), asked, nil)
        } catch {
            return (nil, asked, error as? SpeechUnavailableError)
        }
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
        XCTAssertEqual(result.error, .apple)
    }

    // MARK: - Fallback when a Whisper model is chosen

    func testIfWhisperCannotWorkTheWordsAppleAlreadyHeardAreUsed() async {
        // Not loaded, still loading, failed to load and failed on this recording all end up here as an error
        let result = await dictate(whisper, whisper: nil, live: .complete("hello"), recorded: .text("again"))
        XCTAssertEqual(result.heard, SpeechText(text: "hello", model: "apple"))
        XCTAssertEqual(result.asked, ["whisper", "live"], "the recording must not be recognized a second time")
    }

    func testWithLiveWordsOffAppleReadsTheRecording() async {
        let result = await dictate(whisper, whisper: nil, live: nil, recorded: .text("hello"))
        XCTAssertEqual(result.heard, SpeechText(text: "hello", model: "apple"))
        XCTAssertEqual(result.asked, ["whisper", "recorded"])
    }

    func testAnEmptyWhisperResultMeansNothingWasSaid() async {
        let result = await dictate(whisper, whisper: "", live: .complete("noise"), recorded: .text("noise"))
        XCTAssertEqual(result.heard, SpeechText(text: "", model: "openai_whisper-small"))
        XCTAssertEqual(result.asked, ["whisper"])
    }

    func testIfNeitherCanWorkTheErrorSaysSo() async {
        let result = await dictate(whisper, whisper: nil, live: .partial(""), recorded: .fails)
        XCTAssertNil(result.heard)
        XCTAssertEqual(result.error, .whisperAndApple)
    }

    // MARK: - The shortcut

    func testTheShortcutIgnoresOnlyAKeyPressWhileTranscribing() {
        XCTAssertEqual(AppStatus.ready.hotkeyAction, .start)
        XCTAssertEqual(AppStatus.error.hotkeyAction, .start)
        XCTAssertEqual(AppStatus.recording.hotkeyAction, .stop)
        XCTAssertEqual(AppStatus.transcribing.hotkeyAction, .ignore)
    }

    func testALoadingModelShowsInTheMenuBarOnlyWhenIdle() {
        XCTAssertEqual(AppStatus.ready.menuBarIcon(isSpeechModelLoading: true), "arrow.down.circle")
        XCTAssertEqual(AppStatus.ready.menuBarIcon(isSpeechModelLoading: false), "waveform")
        XCTAssertEqual(AppStatus.recording.menuBarIcon(isSpeechModelLoading: true), "waveform.circle.fill")
    }

    func testWhisperTextWinsOverThePreview() async {
        let result = await dictate(whisper, whisper: "better", live: .complete("draft"))
        XCTAssertEqual(result.heard, SpeechText(text: "better", model: "openai_whisper-small"))
        XCTAssertEqual(result.asked, ["whisper"])
    }
}
