import XCTest
import Carbon.HIToolbox
@testable import Rayee

/// The event tap must hand back the user's key presses without keeping them.
/// These events are only made here, never posted, so no app sees them.
final class HotkeyManagerTests: XCTestCase {
    private let manager = HotkeyManager.shared
    private var savedHotkey: (() -> Void)?
    private var savedEscape: (() -> Bool)?

    override func setUp() {
        super.setUp()
        savedHotkey = manager.onHotkeyPressed
        savedEscape = manager.onEscapePressed
        // Never let a made-up key press start a real recording
        manager.onHotkeyPressed = nil
        manager.onEscapePressed = nil
    }

    override func tearDown() {
        manager.onHotkeyPressed = savedHotkey
        manager.onEscapePressed = savedEscape
        super.tearDown()
    }

    private func keyDown(_ keyCode: Int, flags: CGEventFlags = []) -> CGEvent {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(keyCode), keyDown: true)!
        event.flags = flags
        return event
    }

    func testPassingAKeyThroughDoesNotKeepIt() {
        // macOS releases only its own reference to the event it passed in, so returning
        // it with an extra one would leak an event for every key the user presses.
        let event = keyDown(kVK_F13)
        let same = Unmanaged.passUnretained(event).toOpaque()
        let before = CFGetRetainCount(event)
        for type in [CGEventType.keyDown, .keyUp, .tapDisabledByUserInput] {
            for _ in 0..<50 {
                autoreleasepool {
                    XCTAssertTrue(manager.handleEvent(type: type, event: event)?.toOpaque() == same)
                }
            }
        }
        // A leak would add 150; Swift may hold one or two of its own for a moment
        XCTAssertLessThan(CFGetRetainCount(event) - before, 5)
    }

    func testTheShortcutIsConsumedAndReported() {
        let config = SettingsManager.shared.hotkeyConfig
        var flags: CGEventFlags = []
        if config.modifiers & UInt32(controlKey) != 0 { flags.insert(.maskControl) }
        if config.modifiers & UInt32(optionKey) != 0 { flags.insert(.maskAlternate) }
        if config.modifiers & UInt32(shiftKey) != 0 { flags.insert(.maskShift) }
        if config.modifiers & UInt32(cmdKey) != 0 { flags.insert(.maskCommand) }
        let pressed = expectation(description: "shortcut reported")
        manager.onHotkeyPressed = { pressed.fulfill() }

        XCTAssertNil(manager.handleEvent(type: .keyDown, event: keyDown(Int(config.keyCode), flags: flags)))
        wait(for: [pressed], timeout: 1)
    }

    func testEscapeIsConsumedOnlyWhenRayeeUsesIt() {
        manager.onEscapePressed = { true }
        XCTAssertNil(manager.handleEvent(type: .keyDown, event: keyDown(kVK_Escape)))
        manager.onEscapePressed = { false }
        // The event must stay alive while the returned, unretained reference is looked at
        let event = keyDown(kVK_Escape)
        withExtendedLifetime(event) {
            XCTAssertTrue(manager.handleEvent(type: .keyDown, event: event) != nil)
        }
    }
}
