import XCTest
@testable import Rayee

@MainActor
final class SpeechModelSwitchTests: XCTestCase {
    private let small = SpeechModelChoice.downloaded("openai_whisper-small")

    // MARK: - Switching after a download

    func testSwitchesOnceTheDownloadIsHereButNotDuringADictation() {
        var pending = PendingModelSwitch()
        pending.wait(for: small)
        XCTAssertFalse(pending.isReadyToSwitch(to: small, during: .recording))
        XCTAssertFalse(pending.isReadyToSwitch(to: small, during: .transcribing))
        XCTAssertTrue(pending.isReadyToSwitch(to: small, during: .ready))
        XCTAssertTrue(pending.isReadyToSwitch(to: small, during: .error))
    }

    func testAFailedCancelledOrReplacedPickNeverSwitches() {
        var pending = PendingModelSwitch()
        pending.wait(for: small)
        pending.giveUp(on: small)
        XCTAssertFalse(pending.isReadyToSwitch(to: small, during: .ready))
        pending.wait(for: small)
        pending.clear()
        XCTAssertFalse(pending.isReadyToSwitch(to: small, during: .ready))
    }

    func testAnOlderDownloadEndingLeavesTheNewerPickAlone() {
        var pending = PendingModelSwitch()
        let first = pending.wait(for: small)
        pending.wait(for: .apple)
        pending.giveUp(on: small, pick: first)
        XCTAssertEqual(pending.choice, .apple)
        // Cancelled, then picked again before the first download had stopped
        pending.wait(for: small)
        pending.giveUp(on: small, pick: first)
        XCTAssertEqual(pending.choice, small)
    }

    // MARK: - Downloads

    private func makeStore(_ fetch: @escaping SpeechModelStore.Fetch) -> SpeechModelStore {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("SwitchTests-\(UUID().uuidString)")
        let store = SpeechModelStore(files: SpeechModelFiles(root: root), fetch: fetch)
        store.models = [SpeechModelInfo(id: "openai_whisper-small", status: .notDownloaded, sizeMB: 486)]
        return store
    }

    func testACancelledDownloadGoesBackToNotDownloadedAndCanStartAgain() async {
        var starts = 0
        let store = makeStore { _, _, _, _ in
            starts += 1
            if starts == 1 { try await Task.sleep(for: .seconds(30)) }
            throw SpeechModelError.downloadIncomplete
        }
        let selected = store.selectedModelName
        let first = Task { try await store.download("openai_whisper-small", repairing: false) }
        while starts == 0 { await Task.yield() }
        XCTAssertEqual(store.models[0].status, .downloading(fractionCompleted: 0))

        store.cancelDownload("openai_whisper-small")
        XCTAssertEqual(store.models[0].status, .notDownloaded)
        // Straight away, while the first one may still be stopping
        try? await store.download("openai_whisper-small", repairing: false)
        _ = await first.result
        XCTAssertEqual(starts, 2)
        guard case .error = store.models[0].status else { return XCTFail("a failed download says so") }
        XCTAssertEqual(store.selectedModelName, selected)
    }
}
