//
//  HistoryList.swift
//  Rayee
//
//  How dictations are shown: grouped by day, long ones shortened, and the first few words for the menu.
//  Pure logic, so it can be tested.
//

import Foundation

/// The dictations of one day, newest first.
struct HistoryDay: Identifiable {
    /// The start of the day
    let id: Date
    var records: [TranscriptionRecord]

    /// Groups dictations that are already sorted, newest first.
    static func group(_ records: [TranscriptionRecord], calendar: Calendar = .current) -> [HistoryDay] {
        var days: [HistoryDay] = []
        for record in records {
            let day = calendar.startOfDay(for: record.timestamp)
            if days.last?.id == day {
                days[days.count - 1].records.append(record)
            } else {
                days.append(HistoryDay(id: day, records: [record]))
            }
        }
        return days
    }

    /// "Today", "Yesterday", or the date. The year shows only when it isn't this one.
    static func title(for day: Date, now: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        if calendar.isDate(day, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(day, inSameDayAs: yesterday) { return "Yesterday" }
        var style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
            .weekday(.wide).day().month(.wide)
        if !calendar.isDate(day, equalTo: now, toGranularity: .year) { style = style.year() }
        return day.formatted(style)
    }
}

enum DictationText {
    /// Longer dictations are shortened until opened
    static let longCharacters = 600
    static let longLines = 8
    private static let shortCharacters = 400

    /// The beginning of a very long dictation, or nil when it's short enough to show whole.
    static func shortened(_ text: String) -> String? {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard text.count > longCharacters || lines.count > longLines else { return nil }
        let start = lines.prefix(longLines).joined(separator: "\n")
        return cut(start, to: shortCharacters) + "…"
    }

    /// The first few words on one line, for the menu.
    static func firstWords(_ text: String, max: Int = 40) -> String {
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.count <= max ? line : cut(line, to: max) + "…"
    }

    /// At most `max` characters, ending after a whole word where there is one.
    private static func cut(_ text: String, to max: Int) -> String {
        guard text.count > max else { return text }
        let start = text.prefix(max + 1)
        let end = start.lastIndex(where: \.isWhitespace).flatMap { $0 > start.startIndex ? $0 : nil }
        return String(end.map { start[..<$0] } ?? text.prefix(max)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
