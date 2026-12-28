import XCTest
@testable import Rayee

final class PasteTargetTests: XCTestCase {
    private let window = ["AXGroup", "AXWindow"]

    private func answer(_ app: FrontApp, _ focus: FocusedItem?) -> PasteTargetAnswer {
        PasteTargetRules.answer(app: app, focus: focus)
    }

    func testTextFieldsTakeText() {
        for role in ["AXTextField", "AXTextArea", "AXComboBox"] {
            XCTAssertEqual(answer(.other, FocusedItem(role: role, containers: window)), .yes, role)
        }
        // A text view of the app's own making
        XCTAssertEqual(answer(.other, FocusedItem(role: "AXGroup", hasTextCursor: true)), .yes)
    }

    func testRenamingInFinderTakesTextEvenOnTheDesktop() {
        for hasWindow in [true, false] {
            XCTAssertEqual(answer(.finder(hasWindow: hasWindow), FocusedItem(role: "AXTextField", containers: nil)), .yes)
        }
    }

    func testFilesInFinderDoNot() {
        for role in ["AXList", "AXOutline", "AXImage"] {
            XCTAssertEqual(answer(.finder(hasWindow: true), FocusedItem(role: role, containers: window)), .clearlyNo, role)
        }
        XCTAssertEqual(answer(.finder(hasWindow: false), nil), .clearlyNo)
    }

    func testAPanelOverFinderIsNotFinder() {
        // Spotlight and launchers open over the app in front, which stays Finder
        let panel = FocusedItem(role: "AXTextField", isInFrontApp: false, containers: window)
        XCTAssertEqual(answer(.finder(hasWindow: false), panel), .yes)
        let unclear = FocusedItem(role: "AXList", isInFrontApp: false, containers: window)
        XCTAssertEqual(answer(.finder(hasWindow: true), unclear), .cannotTell)
        XCTAssertEqual(answer(.finder(hasWindow: false), unclear), .cannotTell)
    }

    func testAnOrdinaryButtonDoesNot() {
        XCTAssertEqual(answer(.other, FocusedItem(role: "AXButton", containers: window)), .clearlyNo)
    }

    func testDoubtMeansPaste() {
        let button = FocusedItem(role: "AXButton", containers: window)
        XCTAssertEqual(answer(.other, nil), .cannotTell, "error, no reply, or nothing focused")
        XCTAssertEqual(answer(.finder(hasWindow: true), nil), .cannotTell)
        XCTAssertEqual(answer(.drawsItself, button), .cannotTell, "browsers and Electron")
        for role in ["AXWebArea", "AXWindow", "AXGroup", "AXUnknown", "AXSomethingNew", "AXCell", "AXTable", "AXList"] {
            XCTAssertEqual(answer(.other, FocusedItem(role: role, containers: window)), .cannotTell, role)
        }
        XCTAssertEqual(answer(.other, FocusedItem(role: "AXButton", containers: ["AXWebArea", "AXWindow"])), .cannotTell)
        XCTAssertEqual(answer(.other, FocusedItem(role: "AXButton", containers: nil)), .cannotTell, "couldn't look around it")
    }

    func testRayeeAndTheDockNeverTakeText() {
        XCTAssertEqual(answer(.neverTakesText, FocusedItem(role: "AXTextField")), .clearlyNo)
        XCTAssertEqual(answer(.none, nil), .clearlyNo)
    }

    func testAppsThatBringTheirOwnToolkit() {
        for name in ["Electron Framework.framework", "Chromium Embedded Framework.framework", "QtGui.framework"] {
            XCTAssertTrue(PasteTargetDetector.isOwnToolkit(name), name)
        }
        XCTAssertFalse(PasteTargetDetector.isOwnToolkit("Sparkle.framework"))
    }

    func testAnAppThatDoesNotReplyIsNotWaitedFor() async {
        let started = Date()
        let answer: String? = await PasteTargetDetector.withDeadline(0.1) { _ in
            Thread.sleep(forTimeInterval: 1.5)
            return "late"
        }
        XCTAssertNil(answer)
        XCTAssertLessThan(Date().timeIntervalSince(started), 1)
        let quick: String? = await PasteTargetDetector.withDeadline(5) { _ in "quick" }
        XCTAssertEqual(quick, "quick")
    }
}
