//
//  AudioRecorder.swift
//  Rayee
//
//  Records 16kHz mono Float32 audio and stops automatically after the user has been
//  silent for the configured time. MicrophoneStandby opens the microphone.
//

import Foundation
import AVFoundation

// Errors that can occur during recording
enum AudioRecorderError: LocalizedError {
    case noMicrophonePermission
    case engineStartFailed(String)
    case noAudioRecorded

    var errorDescription: String? {
        switch self {
        case .noMicrophonePermission:
            return "Microphone permission not granted. Please allow in System Settings."
        case .engineStartFailed(let message):
            return "Failed to start audio recording: \(message)"
        case .noAudioRecorded:
            return "No audio was recorded."
        }
    }
}

// Result of a recording session
struct RecordingResult {
    let duration: TimeInterval  // How long the recording was
    let audioData: [Float]      // 16kHz mono samples, passed straight to the speech model
}

/// Records one dictation. Its methods and callbacks are used on the main thread, except `onRawBuffer`.
final class AudioRecorder: @unchecked Sendable {
    private let silenceDuration: TimeInterval   // How long silence triggers stop
    private let microphones: MicrophoneSource
    private let clock: () -> TimeInterval

    /// Used only on `microphones.queue`
    private var microphone: OpenMicrophone?

    // Guarded by `lock`: the main thread and the audio thread both use these
    private let lock = NSLock()
    private var isRecording = false
    private var gate: SpeechGate
    private var start: MicrophoneStart
    private var lastSpeechTime: TimeInterval?
    /// Until when the microphone may pick up Rayee's own start sound
    private var startSoundEnds: TimeInterval = 0
    private var usedMicrophone: String?

    /// The microphone this recording uses, or nil if it isn't open yet or has no name
    var microphoneName: String? { lock.withLock { usedMicrophone } }

    // Callbacks
    /// The recording is over: with audio, without any, or because the microphone couldn't be started
    var onRecordingComplete: ((Result<RecordingResult, AudioRecorderError>) -> Void)?
    /// The microphone really hears now: time for the start sound and the red dot. Called once at most.
    var onListening: (() -> Void)?
    var onAudioLevel: ((Float) -> Void)?  // For UI feedback
    /// Every converted 16kHz mono buffer, silence included, before the speech gate. Called on the audio thread.
    var onRawBuffer: ((AVAudioPCMBuffer) -> Void)?

    init(silenceDuration: TimeInterval = Config.defaultSilenceDuration,
         adaptiveVADEnabled: Bool = false,
         microphones: MicrophoneSource = MicrophoneStandby.shared,
         clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.silenceDuration = silenceDuration
        self.microphones = microphones
        self.clock = clock
        self.gate = SpeechGate(adaptive: adaptiveVADEnabled)
        self.start = MicrophoneStart(requestedAt: clock())
    }

    // MARK: - Public Methods

    /// Request microphone permission
    /// Returns true if permission granted, false otherwise
    static func requestMicrophonePermission() async -> Bool {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        print("[AudioRecorder] Microphone permission status: \(status.rawValue)")
        // Status values: 0=notDetermined, 1=restricted, 2=denied, 3=authorized

        switch status {
        case .authorized:
            print("[AudioRecorder] Permission already authorized")
            return true
        case .notDetermined:
            // Request permission
            print("[AudioRecorder] Permission not determined, requesting...")
            let granted = await AVCaptureDevice.requestAccess(for: .audio)
            print("[AudioRecorder] Permission request result: \(granted)")
            if granted { MicrophoneStandby.shared.refresh() }
            return granted
        case .denied:
            print("[AudioRecorder] Permission denied by user")
            return false
        case .restricted:
            print("[AudioRecorder] Permission restricted by system policy")
            return false
        @unknown default:
            print("[AudioRecorder] Unknown permission status")
            return false
        }
    }

    /// Check if microphone permission is granted
    static func hasMicrophonePermission() -> Bool {
        return AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }

    /// Start recording. Returns at once; the microphone is opened in the background. If that fails,
    /// `onRecordingComplete` says so. It stops by itself after silence or at the longest duration.
    func startRecording() {
        let isNew = lock.withLock {
            defer { isRecording = true }
            return !isRecording
        }
        guard isNew else { return }
        openMicrophone(fresh: false)
        checkForAudio()
    }

    /// Stop recording and hand over the audio
    func stopRecording() {
        guard let kept = end() else { return }
        print("[AudioRecorder] Recording stopped")
        finish(with: kept, orElse: .noAudioRecorded)
    }

    /// Cancel recording without saving
    func cancelRecording() {
        guard end() != nil else { return }
        print("[AudioRecorder] Recording cancelled")
    }

    /// Call when the start sound plays, so it isn't taken for speech
    func startSoundPlayed() {
        lock.withLock { startSoundEnds = clock() + Config.startSoundWindow }
    }

    // MARK: - The microphone

    /// Keeps `self` until the work is done, so a recorder nobody uses any more still turns its microphone off.
    private func openMicrophone(fresh: Bool, isRestart: Bool = false) {
        microphones.queue.async { [self] in
            // Stopped or cancelled before it was this recording's turn
            guard lock.withLock({ isRecording }) else { return }
            microphone?.stop()
            microphone = nil
            do {
                let opened = try microphones.open(fresh: fresh, onStopped: { [weak self] in self?.microphoneStopped() }) { [weak self] in self?.process($0) }
                microphone = opened.microphone
                lock.withLock { start.microphoneStarted(at: clock(), wasPrepared: opened.wasPrepared) }
                let name = opened.microphone.name
                lock.withLock { usedMicrophone = name }
            } catch {
                let reason = error as? AudioRecorderError ?? .engineStartFailed(error.localizedDescription)
                if isRestart {
                    // After a headset disappears, the next microphone can take a moment
                    AppLogger.log("Couldn't open a microphone again: \(reason.localizedDescription)", category: "audio")
                    microphones.queue.asyncAfter(deadline: .now() + Config.microphoneRetryDelay) { [weak self] in
                        self?.microphoneStopped()
                    }
                } else {
                    DispatchQueue.main.async { self.fail(reason) }
                }
            }
        }
    }

    /// macOS turned the microphone off in the middle of this recording: go on with a new one, which may be
    /// another microphone or have another format. Called on `microphones.queue`.
    private func microphoneStopped() {
        let (goesOn, wasHearing): (Bool, Bool) = lock.withLock {
            guard isRecording else { return (false, false) }
            let wasHearing = !start.isAwaitingAudio
            return (start.microphoneStopped(at: clock()), wasHearing)
        }
        guard goesOn else {
            DispatchQueue.main.async { self.fail(.engineStartFailed("The microphone keeps stopping")) }
            return
        }
        AppLogger.log("macOS stopped the microphone, opening it again", category: "audio")
        openMicrophone(fresh: true, isRestart: true)
        // The regular look for audio ended when the first audio came
        if wasHearing { DispatchQueue.main.async { self.checkForAudio() } }
    }

    /// Looks regularly whether audio is coming in, until it is or the recording is over
    private func checkForAudio() {
        let verdict: MicrophoneStart.Verdict? = lock.withLock { isRecording ? start.check(at: clock()) : nil }
        switch verdict {
        case nil, .hearing:
            return
        case .giveUp:
            fail(.engineStartFailed("No audio arrived"))
            return
        case .setUpFresh:
            AppLogger.log("The prepared microphone gave no audio, setting up a new one", category: "audio")
            openMicrophone(fresh: true)
        case .keepWaiting:
            break
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.checkForAudio() }
    }

    /// The microphone can't be used (any more). Words already spoken are handed over all the same.
    private func fail(_ error: AudioRecorderError) {
        guard let kept = end() else { return }
        AppLogger.log("Microphone failed: \(error.localizedDescription) Audio kept: \(!kept.isEmpty)", category: "audio")
        finish(with: kept, orElse: error)
    }

    private func finish(with kept: [Float], orElse error: AudioRecorderError) {
        if kept.isEmpty {
            onRecordingComplete?(.failure(error))
        } else {
            let duration = Double(kept.count) / Config.audioSampleRate
            onRecordingComplete?(.success(RecordingResult(duration: duration, audioData: kept)))
        }
    }

    /// Ends the recording and turns the microphone off. Returns the audio kept, or nil if it had already ended.
    private func end() -> [Float]? {
        let kept: [Float]? = lock.withLock {
            guard isRecording else { return nil }
            isRecording = false
            return gate.kept
        }
        guard kept != nil else { return nil }
        microphones.queue.async { [self] in
            microphone?.stop()
            microphone = nil
            microphones.recordingEnded()
        }
        return kept
    }

    // MARK: - Audio

    /// Converts one microphone buffer to 16kHz mono.
    /// The input block hands the buffer over exactly once, then reports "no data for now".
    /// Returning the same buffer on every call makes the converter read the same audio twice
    /// whenever it asks for more input to fill its output.
    static func convert(
        _ buffer: AVAudioPCMBuffer,
        using converter: AVAudioConverter,
        to targetFormat: AVAudioFormat
    ) -> AVAudioPCMBuffer? {
        let ratio = targetFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 1
        guard let output = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else {
            return nil
        }

        var delivered = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, inputStatus in
            if delivered {
                inputStatus.pointee = .noDataNow
                return nil
            }
            delivered = true
            inputStatus.pointee = .haveData
            return buffer
        }

        guard status != .error, error == nil else {
            print("[AudioRecorder] Conversion error: \(error?.localizedDescription ?? "unknown")")
            return nil
        }
        return output
    }

    /// Handles one 16kHz mono buffer, on the audio thread
    private func process(_ buffer: AVAudioPCMBuffer) {
        guard let channel = buffer.floatChannelData?[0], buffer.frameLength > 0,
              lock.withLock({ isRecording }) else { return }
        onRawBuffer?(buffer)
        let samples = Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
        let rms = sqrt(samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count))

        lock.lock()
        guard isRecording else { lock.unlock(); return }
        let now = clock()
        if gate.feed(samples, rms: rms, startSoundMayBeHeard: now < startSoundEnds) {
            lastSpeechTime = now
        }
        let isFirst = start.firstBufferAt == nil
        let isTimeToTalk = start.audioArrived(at: now, isBlank: rms == 0, roomMeasured: gate.roomMeasured)
        let delay = start.delay ?? 0
        let isTooLong = now - start.requestedAt >= Config.maxRecordingDuration
        let isSilent = gate.speechDetected && now - (lastSpeechTime ?? now) >= silenceDuration
        lock.unlock()

        if isFirst {
            AppLogger.log(String(format: "First audio %.3f s after the shortcut", delay), category: "audio")
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.lock.withLock({ self.isRecording }) else { return }
            if isTimeToTalk { self.onListening?() }
            self.onAudioLevel?(rms)
            if isTooLong || isSilent {
                print("[AudioRecorder] \(isTooLong ? "Max duration reached" : "Silence detected"), stopping")
                self.stopRecording()
            }
        }
    }
}

/// Decides which samples to keep and whether each chunk is speech.
/// Pure logic with no audio hardware, so it can be unit-tested with made-up chunks.
struct SpeechGate {
    private let adaptive: Bool
    private let preRollSampleLimit: Int
    private let calibrationChunkTarget = 2  // 2 chunks × 100ms = 200ms

    private(set) var threshold: Float
    private(set) var speechDetected = false
    private(set) var kept: [Float] = []

    private var preRoll: [Float] = []
    private var calibrationRMS: [Float] = []
    /// Samples of possible start sound so far
    private var startSoundSamples = 0

    /// False while adaptive mode still measures the room
    var roomMeasured: Bool { !adaptive || calibrationRMS.count >= calibrationChunkTarget }

    init(
        fixedThreshold: Float = Config.silenceThreshold,
        adaptive: Bool,
        preRollSampleLimit: Int = Int(Config.audioSampleRate * Config.preRollDuration)
    ) {
        self.threshold = fixedThreshold
        self.adaptive = adaptive
        self.preRollSampleLimit = preRollSampleLimit
    }

    /// Feeds one chunk of 16kHz samples with its RMS level. Returns true if the chunk is speech.
    /// - Parameter startSoundMayBeHeard: Rayee's start sound may be in this chunk. It lasts under 0.05 s,
    ///   so it's in two chunks at most. Those don't count as speech but stay in the pre-roll; anything that
    ///   goes on for longer is the user.
    mutating func feed(_ samples: [Float], rms: Float, startSoundMayBeHeard: Bool = false) -> Bool {
        // Adaptive mode: the first chunks measure the room. Keep their audio in the
        // pre-roll anyway, because the user may already be talking.
        if adaptive && calibrationRMS.count < calibrationChunkTarget {
            calibrationRMS.append(rms)
            if calibrationRMS.count == calibrationChunkTarget {
                threshold = Self.adaptedThreshold(from: calibrationRMS)
                print("[SpeechGate] Adaptive VAD calibrated: threshold=\(threshold)")
            }
            appendToPreRoll(samples)
            return false
        }

        var isSpeech = rms > threshold
        if isSpeech && !speechDetected && startSoundMayBeHeard {
            startSoundSamples += samples.count
            isSpeech = Double(startSoundSamples) > Config.startSoundAllowance * Config.audioSampleRate
        }
        if isSpeech && !speechDetected {
            speechDetected = true
            kept.append(contentsOf: preRoll)
            preRoll.removeAll()
            print("[SpeechGate] Speech detected")
        }

        if speechDetected {
            kept.append(contentsOf: samples)
        } else {
            appendToPreRoll(samples)
        }
        return isSpeech
    }

    /// 1.5× the room's average level, kept between the minimum and maximum allowed thresholds.
    static func adaptedThreshold(from rmsValues: [Float]) -> Float {
        let average = rmsValues.reduce(0, +) / Float(max(rmsValues.count, 1))
        return min(max(average * 1.5, Config.minSilenceThreshold), Config.maxAdaptiveSilenceThreshold)
    }

    private mutating func appendToPreRoll(_ samples: [Float]) {
        preRoll.append(contentsOf: samples)
        if preRoll.count > preRollSampleLimit {
            preRoll.removeFirst(preRoll.count - preRollSampleLimit)
        }
    }
}
