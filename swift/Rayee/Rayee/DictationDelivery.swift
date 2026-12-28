//
//  DictationDelivery.swift
//  Rayee
//
//  Rules for handing finished text to the user's app. Pure logic (no AppKit), so it can be tested.
//  - DeliveryLine: texts are pasted one at a time, in the order they were spoken.
//  - ModifierWait: a paste waits while a modifier key is held down.
//

import Foundation

/// Texts waiting to be pasted, in the order they were spoken. One paste finishes (including giving
/// the user's clipboard back) before the next starts. Use from the main thread.
final class DeliveryLine {
    private var waiting: [(text: String, done: (Bool) -> Void)] = []
    private var drainTask: Task<Void, Never>?
    private let paste: Paste

    /// Pastes one text. Calls `done` once, as soon as it's pasted (true) or there turned out to be nowhere
    /// to paste it (false), and returns when it is completely finished.
    typealias Paste = @MainActor (_ text: String, _ done: @escaping (Bool) -> Void) async -> Void

    init(paste: @escaping Paste) {
        self.paste = paste
    }

    /// Puts a text at the end of the line. `done` says whether it was pasted.
    func add(_ text: String, done: @escaping (Bool) -> Void = { _ in }) {
        waiting.append((text, done))
        guard drainTask == nil else { return }
        drainTask = Task { @MainActor in
            while !waiting.isEmpty {
                let next = waiting.removeFirst()
                await paste(next.text, next.done)
            }
            drainTask = nil
        }
    }

    /// Returns when everything in the line has been pasted.
    func idle() async {
        while let task = drainTask { await task.value }
    }
}

/// Waits for modifier keys to be let go before a paste, so ⌘V isn't turned into something else.
enum ModifierWait {
    static let pollInterval: Duration = .milliseconds(20)
    static let maxWait: Duration = .milliseconds(1000)

    /// Checks every 20 ms; gives up after 1 s and returns anyway.
    static func untilReleased(
        isHeld: () -> Bool,
        sleep: (Duration) async -> Void
    ) async {
        var waited: Duration = .zero
        while isHeld() && waited < maxWait {
            await sleep(pollInterval)
            waited += pollInterval
        }
    }
}
