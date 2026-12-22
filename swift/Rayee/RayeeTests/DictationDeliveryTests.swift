import XCTest
@testable import Rayee

@MainActor
final class DictationDeliveryTests: XCTestCase {

    // MARK: - Delivery line

    private func makeLine() -> (DeliveryLine, () -> [String]) {
        var pasted: [String] = []
        let line = DeliveryLine(paste: { text in
            pasted.append(text)
            await Task.yield()
        })
        return (line, { pasted })
    }

    func testAPasteWaitsForThePreviousPasteToFinish() async {
        var log: [String] = []
        let line = DeliveryLine(paste: { text in
            log.append("start \(text)")
            for _ in 0..<5 { await Task.yield() }
            log.append("end \(text)")
        })
        line.add("a")
        line.add("b")
        await line.idle()
        XCTAssertEqual(log, ["start a", "end a", "start b", "end b"])
    }

    func testTextAddedWhilePastingStillGoesInOrder() async {
        let (line, pasted) = makeLine()
        line.add("one")
        await Task.yield()
        line.add("two")
        await line.idle()
        XCTAssertEqual(pasted(), ["one", "two"])
    }

    // MARK: - Waiting for modifier keys

    func testPasteWaitsUntilModifiersAreReleased() async {
        var checks = 0
        var sleeps = 0
        await ModifierWait.untilReleased(
            isHeld: { checks += 1; return checks <= 3 },
            sleep: { _ in sleeps += 1 })
        XCTAssertEqual(checks, 4)
        XCTAssertEqual(sleeps, 3)
    }

    func testNoWaitWhenNothingIsHeld() async {
        var sleeps = 0
        await ModifierWait.untilReleased(isHeld: { false }, sleep: { _ in sleeps += 1 })
        XCTAssertEqual(sleeps, 0)
    }

    func testPasteGoesAheadAfterOneSecondIfModifierNeverReleases() async {
        var waited: Duration = .zero
        await ModifierWait.untilReleased(isHeld: { true }, sleep: { waited += $0 })
        XCTAssertEqual(waited, .milliseconds(1000))
    }
}
