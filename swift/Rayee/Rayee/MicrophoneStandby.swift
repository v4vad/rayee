//
//  MicrophoneStandby.swift
//  Rayee
//
//  Opens the microphone for a recording. While Rayee is idle it keeps one made ready but switched
//  off, so the shortcut only has to start it. The rules are in MicrophoneStart.swift.
//

import AVFoundation
import AppKit
import CoreAudio

/// A microphone that is on.
protocol OpenMicrophone: AnyObject {
    /// What macOS calls it, such as "MacBook Pro Microphone"
    var name: String? { get }
    func stop()
}

/// Where a recording gets its microphone. Everything here is called on `queue`.
protocol MicrophoneSource: AnyObject {
    /// Starting can take a second with a Bluetooth headset, so it never happens on the main thread
    var queue: DispatchQueue { get }
    /// Turns the microphone on. `fresh` ignores whatever was made ready in advance.
    /// `onBuffer` gets 16 kHz mono audio on the audio thread, from the first buffer on.
    /// `onStopped` is called on `queue` when macOS turned this microphone off by itself.
    func open(fresh: Bool, onStopped: @escaping () -> Void, onBuffer: @escaping (AVAudioPCMBuffer) -> Void) throws
        -> (microphone: OpenMicrophone, wasPrepared: Bool)
    /// The microphone is off again
    func recordingEnded()
}

final class MicrophoneStandby: MicrophoneSource, @unchecked Sendable {
    static let shared = MicrophoneStandby()

    let queue = DispatchQueue(label: "rayee.microphone", qos: .userInteractive)

    // Used only on `queue`
    private var prepared: MicrophoneEngine?
    private var preparedAt: TimeInterval = 0
    private var isRecording = false
    /// The engine of the recording going on, and whom to tell when macOS stops it
    private weak var inUse: MicrophoneEngine?
    private var onStopped: (() -> Void)?
    private var refreshWork: DispatchWorkItem?
    private var isWatching = false
    private var watchedDevices: Set<AudioObjectID> = []

    /// Gets the microphone ready if it can be and isn't yet. Does nothing without permission; never asks for it.
    /// Waits a moment first, because hardware changes come in bursts.
    func refresh(after delay: TimeInterval = 0.5) {
        // A test run must never touch the user's microphone
        guard !Config.isRunningTests else { return }
        queue.async { [self] in
            refreshWork?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.prepareNow() }
            refreshWork = work
            queue.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    func open(fresh: Bool, onStopped: @escaping () -> Void, onBuffer: @escaping (AVAudioPCMBuffer) -> Void) throws
        -> (microphone: OpenMicrophone, wasPrepared: Bool) {
        isRecording = true
        inUse = nil
        self.onStopped = onStopped
        refreshWork?.cancel()
        let ready = prepared
        prepared = nil

        if !fresh, let ready, ready.isUnchanged {
            do {
                try ready.start(onBuffer)
                inUse = ready
                return (ready, true)
            } catch {
                ready.stop()
                AppLogger.log("The prepared microphone didn't start, setting up a new one: \(error)", category: "audio")
            }
        }
        let engine = try MicrophoneEngine()
        do {
            try engine.start(onBuffer)
        } catch {
            engine.stop()
            throw AudioRecorderError.engineStartFailed(error.localizedDescription)
        }
        inUse = engine
        return (engine, false)
    }

    func recordingEnded() {
        isRecording = false
        inUse = nil
        onStopped = nil
        refresh()
    }

    // MARK: - Getting ready

    private func prepareNow() {
        let hasPermission = AudioRecorder.hasMicrophonePermission()
        guard hasPermission else { prepared = nil; return }
        startWatching()
        let input = MicrophoneInput.current()
        if let input { watch(input.deviceID) }

        if let prepared {
            if prepared.isUnchanged { return }
            self.prepared = nil
        }
        guard MicrophonePreparation.shouldPrepare(input, hasPermission: hasPermission, isRecording: isRecording) else {
            return
        }
        do {
            let engine = try MicrophoneEngine()
            engine.prepare()
            prepared = engine
            preparedAt = ProcessInfo.processInfo.systemUptime
            AppLogger.log("Microphone ready (and off)", category: "audio")
        } catch {
            AppLogger.log("Couldn't get the microphone ready: \(error)", category: "audio")
        }
    }

    // MARK: - Noticing changes

    private func startWatching() {
        guard !isWatching else { return }
        isWatching = true

        listen(to: AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice)

        NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: nil, queue: nil
        ) { [weak self] note in
            // Only its identity: the engine may already be on its way out when this message arrives,
            // and holding on to it then crashes the app
            guard let self, let engine = note.object.map({ ObjectIdentifier($0 as AnyObject) }) else { return }
            // Later, on our queue: letting go of an engine inside its own message can lock up
            self.queue.async { self.hardwareChanged(for: engine) }
        }

        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: nil) { [weak self] _ in
            self?.queue.async { self?.prepared = nil }
        }
        workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: nil) { [weak self] _ in
            // Sound devices take a moment to come back
            self?.refresh(after: 2)
        }
    }

    private func hardwareChanged(for engine: ObjectIdentifier) {
        // A headset switching to call mode, or disappearing, makes macOS stop the engine. Often it carries on.
        if let inUse, inUse.uses(engine) {
            guard !inUse.isRunning else { return }
            self.inUse = nil
            onStopped?()
            return
        }
        guard let prepared, prepared.uses(engine) else { return }
        self.prepared = nil
        let age = ProcessInfo.processInfo.systemUptime - preparedAt
        if MicrophonePreparation.rebuildsAfterHardwareChange(age: age) { refresh() }
    }

    /// Notices when a microphone's format changes. Each one is watched once, for as long as Rayee runs.
    private func watch(_ device: AudioObjectID) {
        guard isWatching, watchedDevices.insert(device).inserted else { return }
        listen(to: device, kAudioDevicePropertyNominalSampleRate)
        listen(to: device, kAudioDevicePropertyStreamConfiguration, scope: kAudioObjectPropertyScopeInput)
    }

    private func listen(to object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) {
        var address = AudioObjectPropertyAddress(
            mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(object, &address, queue) { [weak self] _, _ in self?.refresh() }
    }
}

/// One audio engine listening to the default microphone. Creating and preparing it doesn't turn the microphone on.
private final class MicrophoneEngine: OpenMicrophone {
    private let input = MicrophoneInput.current()
    private let engine = AVAudioEngine()
    private let format: AVAudioFormat
    private let destination = Destination()
    private var hasTap = false

    /// Where the audio goes: nowhere until the engine is started for a recording
    private final class Destination: @unchecked Sendable {
        private let lock = NSLock()
        private var onBuffer: ((AVAudioPCMBuffer) -> Void)?

        func set(_ handler: ((AVAudioPCMBuffer) -> Void)?) { lock.withLock { onBuffer = handler } }
        func send(_ buffer: AVAudioPCMBuffer) { lock.withLock { onBuffer }?(buffer) }
    }

    init() throws {
        format = engine.inputNode.outputFormat(forBus: 0)
        guard MicrophoneInput.isUsable(sampleRate: format.sampleRate, channels: Int(format.channelCount)) else {
            throw AudioRecorderError.engineStartFailed("No microphone")
        }
        // Whisper's format: 16 kHz, mono, Float32
        guard let target = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: Config.audioSampleRate, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: format, to: target) else {
            throw AudioRecorderError.engineStartFailed("Failed to create audio converter")
        }
        // 100 ms at a time, for responsive speech detection
        let destination = destination
        engine.inputNode.installTap(
            onBus: 0, bufferSize: AVAudioFrameCount(format.sampleRate * 0.1), format: format
        ) { buffer, _ in
            guard let converted = AudioRecorder.convert(buffer, using: converter, to: target),
                  converted.frameLength > 0 else { return }
            destination.send(converted)
        }
        hasTap = true
    }

    var name: String? { input.flatMap { MicrophoneInput.name(of: $0.deviceID) } }

    func uses(_ other: ObjectIdentifier) -> Bool { ObjectIdentifier(engine) == other }

    var isRunning: Bool { engine.isRunning }

    /// macOS can still be sending a message about the engine from another thread, so it goes a little later
    deinit {
        stop()
        let engine = engine
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { withExtendedLifetime(engine) {} }
    }

    /// Still the microphone and format this was made for
    var isUnchanged: Bool {
        guard let input else { return false }
        return MicrophonePreparation.isCurrent(input, now: .current())
            && engine.inputNode.outputFormat(forBus: 0) == format
    }

    func prepare() { engine.prepare() }

    func start(_ onBuffer: @escaping (AVAudioPCMBuffer) -> Void) throws {
        destination.set(onBuffer)
        try engine.start()
    }

    func stop() {
        destination.set(nil)
        if hasTap { engine.inputNode.removeTap(onBus: 0) }
        hasTap = false
        engine.stop()
    }
}

extension MicrophoneInput {
    /// Asks macOS which microphone is the default. Only looks; doesn't open anything.
    static func current() -> MicrophoneInput? {
        guard let device: AudioObjectID = read(
                AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice, 0),
              device != kAudioObjectUnknown,
              let rate: Double = read(device, kAudioDevicePropertyNominalSampleRate, 0) else { return nil }
        let transport: UInt32 = read(device, kAudioDevicePropertyTransportType, 0) ?? 0
        return MicrophoneInput(
            deviceID: device, sampleRate: rate, channels: inputChannels(of: device), connection: connection(transport))
    }

    static func name(of device: AudioObjectID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &name) == noErr else { return nil }
        return name?.takeRetainedValue() as String?
    }

    static func connection(_ transport: UInt32) -> Connection {
        switch transport {
        case kAudioDeviceTransportTypeBuiltIn, kAudioDeviceTransportTypeUSB, kAudioDeviceTransportTypeThunderbolt,
             kAudioDeviceTransportTypePCI, kAudioDeviceTransportTypeFireWire,
             kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort:
            return .wired
        default:
            return .other
        }
    }

    private static func read<Value: BitwiseCopyable>(
        _ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ empty: Value
    ) -> Value? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value = empty
        var size = UInt32(MemoryLayout<Value>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr ? value : nil
    }

    private static func inputChannels(of device: AudioObjectID) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration, mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let memory = UnsafeMutableRawPointer.allocate(
            byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { memory.deallocate() }
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, memory) == noErr else { return 0 }
        let buffers = UnsafeMutableAudioBufferListPointer(memory.assumingMemoryBound(to: AudioBufferList.self))
        return buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
    }
}
