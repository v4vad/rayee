import XCTest
@testable import Rayee

final class HistoryListTests: XCTestCase {
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Kolkata")!
        return calendar
    }()

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    private func record(_ text: String, _ date: Date) -> TranscriptionRecord {
        TranscriptionRecord(id: UUID(), text: text, timestamp: date, modelUsed: "small")
    }

    func testDictationsAreGroupedByTheUsersDay() {
        let days = HistoryDay.group([
            record("c", date(2026, 12, 23, 0, 5)), record("b", date(2026, 12, 22, 23, 55)), record("a", date(2026, 12, 22, 9)),
        ], calendar: calendar)
        XCTAssertEqual(days.map { $0.records.map(\.text) }, [["c"], ["b", "a"]])
        XCTAssertEqual(days.map(\.id), [date(2026, 12, 23, 0), date(2026, 12, 22, 0)])
    }

    func testDayTitles() {
        let now = date(2026, 1, 2, 10)
        func title(_ day: Date) -> String {
            HistoryDay.title(for: day, now: now, calendar: calendar, locale: Locale(identifier: "en_GB"))
        }
        XCTAssertEqual(title(date(2026, 1, 2, 0)), "Today")
        XCTAssertEqual(title(date(2026, 1, 1, 0)), "Yesterday")
        XCTAssertFalse(title(date(2025, 12, 31, 0)).isEmpty)
        XCTAssertTrue(title(date(2025, 12, 31, 0)).contains("2025"), "last year's dates say the year")
        let later = HistoryDay.title(for: date(2026, 1, 2, 0), now: date(2026, 3, 1, 9), calendar: calendar,
                                     locale: Locale(identifier: "en_GB"))
        XCTAssertTrue(later.contains("Friday") && later.contains("2 January"), later)
        XCTAssertFalse(later.contains("2026"))
    }

    func testOrdinaryDictationsAreShownWhole() {
        XCTAssertNil(DictationText.shortened(String(repeating: "word ", count: 100)))
    }

    func testVeryLongDictationsAreShortenedAfterAWholeWord() throws {
        let short = try XCTUnwrap(DictationText.shortened(String(repeating: "word ", count: 300)))
        XCTAssertLessThanOrEqual(short.count, 401)
        XCTAssertTrue(short.hasSuffix("word…"))
        let lines = try XCTUnwrap(DictationText.shortened(Array(repeating: "line", count: 30).joined(separator: "\n")))
        XCTAssertEqual(lines.components(separatedBy: "\n").count, 8)
        XCTAssertNotNil(DictationText.shortened(String(repeating: "a", count: 5000)), "no spaces to cut at")
    }

    func testFirstWordsForTheMenu() {
        XCTAssertEqual(DictationText.firstWords("Yes, that works."), "Yes, that works.")
        XCTAssertEqual(DictationText.firstWords("one\ntwo  three"), "one two three")
        XCTAssertEqual(DictationText.firstWords("Can you move the picnic to Saturday morning?", max: 20), "Can you move the…")
        XCTAssertEqual(DictationText.firstWords("abcdefghij", max: 5), "abcde…")
    }
}
