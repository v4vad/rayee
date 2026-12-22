import XCTest
import CoreAudio
@testable import Rayee

final class MicrophoneStartTests: XCTestCase {

    // MARK: - Telling the user to talk

    func testSignalsOnceWhenTheFirstAudioArrives() {
        var start = MicrophoneStart(requestedAt: 10)
        start.microphoneStarted(at: 10.1, wasPrepared: true)
        XCTAssertFalse(start.hasSignalled)
        XCTAssertNil(start.delay)
        XCTAssertTrue(start.audioArrived(at: 10.25, isBlank: false, roomMeasured: true))
        XCTAssertFalse(start.audioArrived(at: 10.35, isBlank: false, roomMeasured: true))
        XCTAssertEqual(start.delay!, 0.25, accuracy: 0.0001)
    }

    func testTheStartSoundWaitsUntilNoisyRoomHasMeasured() {
        var start = MicrophoneStart(requestedAt: 0)
        XCTAssertFalse(start.audioArrived(at: 0.1, isBlank: false, roomMeasured: false))
        XCTAssertTrue(start.audioArrived(at: 0.2, isBlank: false, roomMeasured: true))
        XCTAssertEqual(start.delay, 0.1)
    }

    func testBlankAudioFromAHeadsetThatIsStillSwitchingDoesNotSignal() {
        var start = MicrophoneStart(requestedAt: 0)
        XCTAssertFalse(start.audioArrived(at: 0.5, isBlank: true, roomMeasured: true))
        XCTAssertFalse(start.audioArrived(at: 0.6, isBlank: true, roomMeasured: true))
        XCTAssertTrue(start.audioArrived(at: 0.7, isBlank: false, roomMeasured: true))
    }

    func testAMicrophoneThatSendsOnlyBlankAudioStillSignalsAfterASecond() {
        var start = MicrophoneStart(requestedAt: 0)
        start.microphoneStarted(at: 0.4, wasPrepared: false)
        XCTAssertFalse(start.audioArrived(at: 0.5, isBlank: true, roomMeasured: true))
        XCTAssertEqual(start.check(at: 5), .hearing)
        XCTAssertTrue(start.audioArrived(at: 1.5, isBlank: true, roomMeasured: true))
    }

    // MARK: - Giving up

    func testGivesUpTwoSecondsAfterTheMicrophoneStarted() {
        var start = MicrophoneStart(requestedAt: 0)
        start.microphoneStarted(at: 1.5, wasPrepared: false)
        XCTAssertEqual(start.check(at: 3.4), .keepWaiting)
        XCTAssertEqual(start.check(at: 3.5), .giveUp)
    }

    func testNeverGivesUpOnceAudioArrived() {
        var start = MicrophoneStart(requestedAt: 0)
        start.microphoneStarted(at: 0.1, wasPrepared: true)
        _ = start.audioArrived(at: 0.2, isBlank: false, roomMeasured: true)
        XCTAssertEqual(start.check(at: 100), .hearing)
    }

    func testAHeadsetThatTakesLongToStartIsWaitedForButNotForever() {
        var start = MicrophoneStart(requestedAt: 0)
        XCTAssertEqual(start.check(at: 4), .keepWaiting)
        XCTAssertEqual(start.check(at: 8), .giveUp)
    }

    func testASilentPreparationIsReplacedOnceThenGivenUp() {
        var start = MicrophoneStart(requestedAt: 0)
        start.microphoneStarted(at: 0, wasPrepared: true)
        XCTAssertEqual(start.check(at: 0.6), .keepWaiting)
        XCTAssertEqual(start.check(at: 0.7), .setUpFresh)
        XCTAssertEqual(start.check(at: 0.8), .keepWaiting)
        start.microphoneStarted(at: 0.9, wasPrepared: false)
        XCTAssertEqual(start.check(at: 1.9), .keepWaiting)
        XCTAssertEqual(start.check(at: 2), .giveUp)
    }

    // MARK: - Getting the microphone ready in advance

    private func input(id: UInt32 = 1, rate: Double = 48_000, channels: Int = 1,
                       _ connection: MicrophoneInput.Connection = .wired) -> MicrophoneInput {
        MicrophoneInput(deviceID: id, sampleRate: rate, channels: channels, connection: connection)
    }

    func testPreparesOnlyAWiredMicrophoneWithPermissionWhileIdle() {
        func prepares(_ input: MicrophoneInput?, permission: Bool = true, recording: Bool = false) -> Bool {
            MicrophonePreparation.shouldPrepare(input, hasPermission: permission, isRecording: recording)
        }
        XCTAssertTrue(prepares(input()))
        XCTAssertFalse(prepares(input(), permission: false))
        XCTAssertFalse(prepares(input(), recording: true))
        XCTAssertFalse(prepares(input(.other)))
        XCTAssertFalse(prepares(nil))
        XCTAssertFalse(prepares(input(rate: 0)))
        XCTAssertFalse(prepares(input(channels: 0)))
    }

    func testAPreparationIsStaleWhenTheMicrophoneOrItsFormatChanged() {
        XCTAssertTrue(MicrophonePreparation.isCurrent(input(), now: input()))
        XCTAssertFalse(MicrophonePreparation.isCurrent(input(), now: input(id: 2)))
        XCTAssertFalse(MicrophonePreparation.isCurrent(input(), now: input(rate: 16_000)))
        XCTAssertFalse(MicrophonePreparation.isCurrent(input(), now: input(channels: 2)))
        XCTAssertFalse(MicrophonePreparation.isCurrent(input(), now: nil))
    }

    func testAChangeCausedByPreparingItselfDoesNotRepeatForever() {
        XCTAssertFalse(MicrophonePreparation.rebuildsAfterHardwareChange(age: 0.1))
        XCTAssertTrue(MicrophonePreparation.rebuildsAfterHardwareChange(age: 60))
    }

    func testBluetoothIPhoneAndSoftwareMicrophonesAreLeftAlone() {
        for transport in [kAudioDeviceTransportTypeBuiltIn, kAudioDeviceTransportTypeUSB] {
            XCTAssertEqual(MicrophoneInput.connection(transport), .wired)
        }
        for transport in [kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE,
                          kAudioDeviceTransportTypeContinuityCaptureWireless, kAudioDeviceTransportTypeAggregate,
                          kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeUnknown] {
            XCTAssertEqual(MicrophoneInput.connection(transport), .other)
        }
    }

    func testAZeroFormatIsNeverUsed() {
        XCTAssertFalse(MicrophoneInput.isUsable(sampleRate: 0, channels: 0))
        XCTAssertFalse(MicrophoneInput.isUsable(sampleRate: 48_000, channels: 0))
        XCTAssertFalse(MicrophoneInput.isUsable(sampleRate: 0, channels: 1))
        XCTAssertTrue(MicrophoneInput.isUsable(sampleRate: 16_000, channels: 1))
    }
}
