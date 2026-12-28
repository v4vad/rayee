import XCTest
import AVFoundation
@testable import Rayee

/// Runs AudioRecorder with a made-up microphone and clock. Never touches the real one.
final class AudioRecorderTests: XCTestCase {

    private final class FakeMicrophones: MicrophoneSource, OpenMicrophone {
        let queue = DispatchQueue(label: "test.microphone")
        var isPrepared = false
        var name: String? = "Desk Mic"
        var error: Error?
        private(set) var opened: [String] = []
        private(set) var stops = 0
        private(set) var endings = 0
        private var onBuffer: ((AVAudioPCMBuffer) -> Void)?

        private var onStopped: (() -> Void)?

        func open(fresh: Bool, onStopped: @escaping () -> Void, onBuffer: @escaping (AVAudioPCMBuffer) -> Void) throws
            -> (microphone: OpenMicrophone, wasPrepared: Bool) {
            opened.append(fresh ? "fresh" : "any")
            if let error { throw error }
            self.onBuffer = onBuffer
            self.onStopped = onStopped
            return (self, isPrepared && !fresh)
        }
        func stop() { stops += 1 }
        func recordingEnded() { endings += 1 }

        /// macOS turns the microphone off, as when a headset switches to call mode
        func stopByItself() { queue.sync { onStopped?() } }

        /// Sends 0.1 s of audio at one level
        func send(_ level: Float) {
            let format = AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1_600)!
            buffer.frameLength = 1_600
            for i in 0..<1_600 { buffer.floatChannelData![0][i] = level }
            onBuffer?(buffer)
        }
    }

    private let microphones = FakeMicrophones()
    private var now: TimeInterval = 100
    private var recorder: AudioRecorder!
    private var results: [Result<RecordingResult, AudioRecorderError>] = []
    private var signals = 0

    private func makeRecorder(adaptive: Bool = false) {
        recorder = AudioRecorder(adaptiveVADEnabled: adaptive, microphones: microphones, clock: { [unowned self] in now })
        recorder.onRecordingComplete = { [unowned self] in results.append($0) }
        recorder.onListening = { [unowned self] in signals += 1 }
    }

    /// Lets everything already under way finish
    private func settle(_ seconds: TimeInterval = 0) {
        microphones.queue.sync {}
        RunLoop.main.run(until: Date().addingTimeInterval(max(seconds, 0.02)))
    }

    private func start() {
        recorder.startRecording()
        settle()
    }

    private var failedToStart: Bool {
        if results.count == 1, case .failure(.engineStartFailed) = results[0] { return true }
        return false
    }

    func testTheSignalWaitsForTheFirstAudio() {
        makeRecorder()
        start()
        XCTAssertEqual(microphones.opened, ["any"])
        XCTAssertEqual(signals, 0)
        microphones.send(0.001)
        microphones.send(0.001)
        settle()
        XCTAssertEqual(signals, 1)
        recorder.cancelRecording()
    }

    func testTheMicrophoneInUseIsKnownOnceItIsOpen() {
        makeRecorder()
        XCTAssertNil(recorder.microphoneName)
        start()
        XCTAssertEqual(recorder.microphoneName, "Desk Mic")
        recorder.stopRecording()
        XCTAssertEqual(recorder.microphoneName, "Desk Mic", "still known when the recording is over")
    }

    func testWithNoisyRoomTheSignalWaitsForTheMeasurement() {
        makeRecorder(adaptive: true)
        start()
        microphones.send(0.001)
        settle()
        XCTAssertEqual(signals, 0)
        microphones.send(0.001)
        settle()
        XCTAssertEqual(signals, 1)
        recorder.cancelRecording()
    }

    func testAppleGetsEverythingFromTheFirstBufferOn() {
        makeRecorder()
        var heard: [Float] = []
        recorder.onRawBuffer = { heard.append($0.floatChannelData![0][0]) }
        start()
        for level: Float in [0.001, 0.002, 0.3, 0.004] { microphones.send(level) }
        XCTAssertEqual(heard, [0.001, 0.002, 0.3, 0.004])
        recorder.cancelRecording()
    }

    func testStoppingBeforeAnyAudioEndsQuietlyWithNothing() {
        makeRecorder()
        start()
        recorder.stopRecording()
        microphones.send(0.5)   // still on its way when the user stopped
        settle(0.2)
        guard results.count == 1, case .failure(.noAudioRecorded) = results[0] else { return XCTFail("\(results)") }
        XCTAssertEqual(signals, 0)
        XCTAssertEqual(microphones.stops, 1)
        XCTAssertEqual(microphones.endings, 1)
    }

    func testCancellingBeforeAnyAudioTurnsTheMicrophoneOffAndSaysNothing() {
        makeRecorder()
        start()
        recorder.cancelRecording()
        now += 10
        settle(0.2)
        XCTAssertTrue(results.isEmpty)
        XCTAssertEqual(microphones.stops, 1)
        XCTAssertEqual(microphones.endings, 1)
    }

    func testCancellingBeforeTheMicrophoneOpensNeverOpensIt() {
        makeRecorder()
        microphones.queue.suspend()
        recorder.startRecording()
        recorder.cancelRecording()
        microphones.queue.resume()
        settle()
        XCTAssertEqual(microphones.opened, [])
        XCTAssertEqual(microphones.endings, 1)
    }

    func testNoAudioForTwoSecondsIsAnError() {
        makeRecorder()
        start()
        now += 1.9
        settle(0.2)
        XCTAssertTrue(results.isEmpty)
        now += 0.1
        settle(0.2)
        XCTAssertTrue(failedToStart, "\(results)")
        XCTAssertEqual(signals, 0)
        XCTAssertEqual(microphones.stops, 1)
    }

    func testAPreparedMicrophoneThatGivesNothingIsReplaced() {
        microphones.isPrepared = true
        makeRecorder()
        start()
        now += 0.7
        settle(0.2)
        XCTAssertEqual(microphones.opened, ["any", "fresh"])
        XCTAssertEqual(microphones.stops, 1)
        microphones.send(0.5)
        settle()
        XCTAssertEqual(signals, 1)
        recorder.stopRecording()
        guard results.count == 1, case .success(let recording) = results[0] else { return XCTFail("\(results)") }
        XCTAssertEqual(recording.audioData.count, 1_600)
    }

    func testAMicrophoneThatCannotStartIsAnError() {
        microphones.error = AudioRecorderError.engineStartFailed("No microphone")
        makeRecorder()
        start()
        settle()
        XCTAssertTrue(failedToStart, "\(results)")
        XCTAssertEqual(microphones.endings, 1)
    }

    // MARK: - macOS stops the microphone

    func testAMicrophoneStoppedRightAfterItsStartIsOpenedAgain() {
        makeRecorder()
        start()
        now += 0.3
        microphones.stopByItself()
        settle()
        XCTAssertEqual(microphones.opened, ["any", "fresh"])
        now += 1.8   // over 2 s since the first start, but not since the second
        settle(0.2)
        XCTAssertTrue(results.isEmpty, "\(results)")
        microphones.send(0.5)
        settle()
        XCTAssertEqual(signals, 1)
        recorder.stopRecording()
        guard results.count == 1, case .success = results[0] else { return XCTFail("\(results)") }
    }

    func testADictationGoesOnWithTheNextMicrophoneAndKeepsItsWords() {
        makeRecorder()
        start()
        microphones.send(0.5)
        settle()
        microphones.stopByItself()
        settle()
        microphones.send(0.5)
        settle()
        XCTAssertEqual(microphones.opened, ["any", "fresh"])
        XCTAssertEqual(signals, 1, "no second start sound")
        recorder.stopRecording()
        guard results.count == 1, case .success(let recording) = results[0] else { return XCTFail("\(results)") }
        XCTAssertEqual(recording.audioData.count, 3_200)
    }

    func testWordsAlreadySpokenSurviveWhenNoMicrophoneIsLeft() {
        makeRecorder()
        start()
        microphones.send(0.5)
        settle()
        microphones.error = AudioRecorderError.engineStartFailed("No microphone")
        microphones.stopByItself()
        settle(1.5)
        guard results.count == 1, case .success(let recording) = results[0] else { return XCTFail("\(results)") }
        XCTAssertEqual(recording.audioData.count, 1_600)
    }

    func testANextMicrophoneThatStaysSilentEndsTheDictationWithItsWords() {
        makeRecorder()
        start()
        microphones.send(0.5)
        settle()
        microphones.stopByItself()
        settle()
        now += 2
        settle(0.2)
        guard results.count == 1, case .success(let recording) = results[0] else { return XCTFail("\(results)") }
        XCTAssertEqual(recording.audioData.count, 1_600)
    }

    func testAMicrophoneThatKeepsStoppingIsAnErrorAndNotAnEndlessLoop() {
        makeRecorder()
        start()
        for _ in 0..<6 {
            now += 0.2
            microphones.stopByItself()
            settle()
        }
        XCTAssertEqual(microphones.opened, ["any", "fresh", "fresh", "fresh"])
        XCTAssertTrue(failedToStart, "\(results)")
    }

    func testAMicrophoneStoppingAfterTheRecordingOpensNothing() {
        makeRecorder()
        start()
        recorder.cancelRecording()
        settle()
        microphones.stopByItself()
        settle()
        XCTAssertEqual(microphones.opened, ["any"])
    }

    // MARK: - The start sound

    func testTheStartSoundAloneIsNotADictation() {
        makeRecorder()
        recorder.onListening = { [unowned self] in recorder.startSoundPlayed() }
        start()
        microphones.send(0.001)
        settle()
        now += 0.1
        microphones.send(0.05)   // the tick, picked up from the speakers
        for _ in 0..<10 { now += 0.1; microphones.send(0.001) }
        recorder.stopRecording()
        guard results.count == 1, case .failure(.noAudioRecorded) = results[0] else { return XCTFail("\(results)") }
    }

    func testAWordAfterTheStartSoundWindowCountsAtOnce() {
        makeRecorder()
        recorder.onListening = { [unowned self] in recorder.startSoundPlayed() }
        start()
        microphones.send(0.001)
        settle()
        now += 0.7
        microphones.send(0.05)
        recorder.stopRecording()
        guard results.count == 1, case .success(let recording) = results[0] else { return XCTFail("\(results)") }
        XCTAssertEqual(recording.audioData.count, 3_200)
    }
}
