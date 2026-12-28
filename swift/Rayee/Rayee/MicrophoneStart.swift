//
//  MicrophoneStart.swift
//  Rayee
//
//  The rules for starting the microphone: when to tell the user to talk, when to give up, and
//  whether a microphone that was made ready in advance can still be used. Pure, so they can be tested.
//

import Foundation

/// The microphone macOS would use now.
struct MicrophoneInput: Equatable {
    /// How the microphone is connected, as far as getting it ready in advance is concerned
    enum Connection: Equatable {
        /// Built into the Mac or connected with a cable
        case wired
        /// Bluetooth, an iPhone, software microphones and anything unknown. Only touched when recording:
        /// a Bluetooth headset could switch to call mode, and an iPhone could wake up.
        case other
    }

    let deviceID: UInt32
    let sampleRate: Double
    let channels: Int
    let connection: Connection

    /// Without a microphone macOS reports zeros, and listening with such a format crashes the app
    static func isUsable(sampleRate: Double, channels: Int) -> Bool {
        sampleRate > 0 && channels > 0
    }
}

/// When to get the microphone ready before the shortcut is pressed. It's never turned on for this.
enum MicrophonePreparation {
    static func shouldPrepare(_ input: MicrophoneInput?, hasPermission: Bool, isRecording: Bool) -> Bool {
        guard hasPermission, !isRecording, let input, input.connection == .wired else { return false }
        return MicrophoneInput.isUsable(sampleRate: input.sampleRate, channels: input.channels)
    }

    /// Whether what was made ready for `prepared` still fits the microphone in use now.
    static func isCurrent(_ prepared: MicrophoneInput, now: MicrophoneInput?) -> Bool {
        prepared == now
    }

    /// macOS said the sound hardware changed, so the preparation is dropped. It's made again, unless it
    /// was made only just now: then making it may be what caused the message, and it would never end.
    static func rebuildsAfterHardwareChange(age: TimeInterval) -> Bool {
        age >= 2
    }
}

/// Follows one recording from the shortcut to the first sound, and again whenever macOS stops the microphone. Times are seconds on any steady clock.
struct MicrophoneStart {
    enum Verdict: Equatable {
        case keepWaiting
        case hearing
        /// The microphone made ready in advance gives nothing: set up a new one
        case setUpFresh
        case giveUp
    }

    let requestedAt: TimeInterval
    private(set) var firstBufferAt: TimeInterval?
    /// True once the user has been told to talk
    private(set) var hasSignalled = false

    private var startedAt: TimeInterval?
    private var usesPreparation = false
    /// Since when audio is awaited, or nil while it's coming in
    private var awaitedSince: TimeInterval?
    /// When macOS stopped the microphone lately
    private var stops: [TimeInterval] = []

    init(requestedAt: TimeInterval) {
        self.requestedAt = requestedAt
        awaitedSince = requestedAt
    }

    var isAwaitingAudio: Bool { awaitedSince != nil }

    /// macOS stopped the microphone. Returns whether to open one again: not if it keeps happening.
    mutating func microphoneStopped(at time: TimeInterval) -> Bool {
        stops = stops.filter { time - $0 < Config.microphoneRestartWindow } + [time]
        startedAt = nil
        usesPreparation = false
        awaitedSince = time
        return stops.count <= Config.microphoneRestartLimit
    }

    /// Seconds from the shortcut to the first audio
    var delay: TimeInterval? { firstBufferAt.map { $0 - requestedAt } }

    /// macOS accepted the start. The wait for audio counts from the first time this happens, because
    /// a Bluetooth headset can need a while to get here.
    mutating func microphoneStarted(at time: TimeInterval, wasPrepared: Bool) {
        if startedAt == nil { startedAt = time }
        usesPreparation = wasPrepared
    }

    /// Audio arrived. Returns true exactly once: when it's time for the start sound and the red dot.
    /// - Parameters:
    ///   - isBlank: every sample is exactly zero, as while a headset is still switching over. That's not
    ///     real audio yet, but some microphones send it in a quiet room, so it only delays the signal.
    ///   - roomMeasured: false while Noisy room mode measures the room, which the start sound would disturb
    mutating func audioArrived(at time: TimeInterval, isBlank: Bool, roomMeasured: Bool) -> Bool {
        awaitedSince = nil
        let first = firstBufferAt ?? time
        firstBufferAt = first
        guard !hasSignalled, roomMeasured else { return false }
        guard !isBlank || time - first >= Config.blankAudioLimit else { return false }
        hasSignalled = true
        return true
    }

    /// Asked again and again until audio arrives or it's time to give up.
    mutating func check(at time: TimeInterval) -> Verdict {
        guard let awaitedSince else { return .hearing }
        guard let startedAt else {
            return time - awaitedSince >= Config.microphoneStartLimit ? .giveUp : .keepWaiting
        }
        if time - startedAt >= Config.firstAudioLimit { return .giveUp }
        if usesPreparation && time - startedAt >= Config.preparedMicrophoneLimit {
            usesPreparation = false
            return .setUpFresh
        }
        return .keepWaiting
    }
}
