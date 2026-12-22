//
//  PasteTargetDetector.swift
//  Rayee
//
//  Asks macOS, just before pasting, whether the user is somewhere that takes text.
//  Many apps report this poorly, so Rayee holds back a paste only when the answer is clearly no.
//  It looks at what kind of thing is selected, never at what's in it.
//

import AppKit
import ApplicationServices

enum PasteTargetAnswer: Equatable {
    case yes
    /// The dictation is shown with a Copy button instead
    case clearlyNo
    /// Pasted, as if the answer were yes
    case cannotTell
}

/// What macOS says about the thing that has the keyboard. Kinds are Accessibility "roles", such as "AXTextField".
struct FocusedItem: Equatable {
    var role: String
    /// It has a text cursor or selected text, whatever its role
    var hasTextCursor = false
    /// It belongs to the app in front. False for a panel over it, such as Spotlight's
    var isInFrontApp = true
    /// The roles of everything around it, up to the window; nil if that couldn't be read to the end
    var containers: [String]?
}

/// What is known about the app in front.
enum FrontApp: Equatable {
    case none
    /// Rayee, the Dock, the login window, Notification Center
    case neverTakesText
    case finder(hasWindow: Bool)
    /// Browsers, Electron and other apps that draw their own controls. What they report isn't evidence
    case drawsItself
    case other
}

/// The rules. Pure, so they can be tested.
enum PasteTargetRules {
    private static let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]
    /// Ordinary controls that do nothing with ⌘V. Lists and tables aren't here: in some apps, such as
    /// spreadsheets and to-do lists, pasting into them works.
    private static let controls: Set<String> = [
        "AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton", "AXSlider", "AXDisclosureTriangle",
    ]
    /// Finder's files and folders. They ignore pasted text; renaming one is an AXTextField.
    private static let finderFiles: Set<String> = [
        "AXList", "AXOutline", "AXTable", "AXBrowser", "AXRow", "AXCell", "AXImage", "AXScrollArea",
    ]

    static func answer(app: FrontApp, focus: FocusedItem?) -> PasteTargetAnswer {
        if app == .none || app == .neverTakesText { return .clearlyNo }
        if let focus {
            if textRoles.contains(focus.role) || focus.hasTextCursor { return .yes }
            if isClearlyNotText(focus, in: app) { return .clearlyNo }
        }
        // The desktop, with no window that could have a text field
        if case .finder(hasWindow: false) = app, focus?.isInFrontApp != false { return .clearlyNo }
        return .cannotTell
    }

    private static func isClearlyNotText(_ focus: FocusedItem, in app: FrontApp) -> Bool {
        // A web page can take text anywhere, and may hang on to it in ways macOS doesn't see
        guard focus.isInFrontApp, let containers = focus.containers,
              !containers.contains("AXWebArea") else { return false }
        switch app {
        case .finder: return finderFiles.contains(focus.role) || controls.contains(focus.role)
        case .other: return controls.contains(focus.role)
        case .none, .neverTakesText, .drawsItself: return false
        }
    }
}

enum PasteTargetDetector {
    /// Looks at what has the keyboard right now. Always answers within `Config.pasteTargetTimeout`:
    /// an app that doesn't reply in time is one Rayee can't tell about.
    @MainActor
    static func check() async -> PasteTargetAnswer {
        let front = NSWorkspace.shared.frontmostApplication
        let app = frontApp(front)
        if app == .none || app == .neverTakesText { return .clearlyNo }
        guard app != .drawsItself, let pid = front?.processIdentifier else { return .cannotTell }
        let focus = await withDeadline(Config.pasteTargetTimeout) { deadline in
            focusedItem(frontApp: pid, until: deadline)
        }
        return PasteTargetRules.answer(app: app, focus: focus)
    }

    /// Runs slow work in the background, and stops waiting for it when the time is up.
    static func withDeadline<Value: Sendable>(
        _ seconds: TimeInterval, _ work: @escaping @Sendable (_ deadline: Date) -> Value?
    ) async -> Value? {
        let deadline = Date().addingTimeInterval(seconds)
        let task = Task.detached(priority: .userInitiated) { work(deadline) }
        let answer = AnswerBox<Value>()
        await Task { answer.value = await task.value }.wait(atMost: seconds)
        return answer.value
    }

    private final class AnswerBox<Value: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Value?
        var value: Value? {
            get { lock.withLock { stored } }
            set { lock.withLock { stored = newValue } }
        }
    }

    // MARK: - The app in front

    private static func frontApp(_ app: NSRunningApplication?) -> FrontApp {
        guard let app else { return .none }
        switch app.bundleIdentifier {
        case Bundle.main.bundleIdentifier, "com.apple.dock", "com.apple.loginwindow", "com.apple.notificationcenterui":
            return .neverTakesText
        case "com.apple.finder":
            return .finder(hasWindow: hasWindow(app.processIdentifier))
        default:
            return drawsItself(app) ? .drawsItself : .other
        }
    }

    /// Whether the app is a browser, or brings its own user interface toolkit along.
    private static func drawsItself(_ app: NSRunningApplication) -> Bool {
        // No bundle: a Java or command-line program
        guard let bundle = app.bundleURL, let page = URL(string: "https://example.com") else { return true }
        let browsers = NSWorkspace.shared.urlsForApplications(toOpen: page).map(\.standardizedFileURL)
        if browsers.contains(bundle.standardizedFileURL) { return true }
        let frameworks = (try? FileManager.default.contentsOfDirectory(
            atPath: bundle.appendingPathComponent("Contents/Frameworks").path)) ?? []
        return frameworks.contains(where: isOwnToolkit)
    }

    static func isOwnToolkit(_ framework: String) -> Bool {
        ["Electron", "Chrom", "Qt", "libQt", "Flutter", "nwjs"].contains { framework.hasPrefix($0) }
    }

    private static func hasWindow(_ pid: pid_t) -> Bool {
        let windows = CGWindowListCopyWindowInfo([.excludeDesktopElements, .optionOnScreenOnly], kCGNullWindowID)
            as? [[String: Any]] ?? []
        return windows.contains { $0[kCGWindowOwnerPID as String] as? pid_t == pid }
    }

    // MARK: - Asking macOS

    /// Reads only roles and the names of attributes, never a value.
    private static func focusedItem(frontApp pid: pid_t, until deadline: Date) -> FocusedItem? {
        // The whole system first: it also knows about panels over the front app, such as Spotlight
        guard let element = element(AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute, until: deadline),
              let role = role(element, until: deadline) else { return nil }
        var owner: pid_t = 0
        guard AXUIElementGetPid(element, &owner) == .success else { return nil }
        return FocusedItem(
            role: role,
            hasTextCursor: hasTextCursor(element, until: deadline),
            isInFrontApp: owner == pid,
            containers: containers(of: element, until: deadline))
    }

    private static func containers(of element: AXUIElement, until deadline: Date) -> [String]? {
        var roles: [String] = []
        var current = element
        for _ in 0..<40 {
            guard let parent = self.element(current, kAXParentAttribute, until: deadline),
                  let role = role(parent, until: deadline) else { return nil }
            roles.append(role)
            if [kAXWindowRole, kAXApplicationRole].contains(role) { return roles }
            current = parent
        }
        return nil
    }

    private static func hasTextCursor(_ element: AXUIElement, until deadline: Date) -> Bool {
        var names: CFArray?
        guard allowTime(element, until: deadline),
              AXUIElementCopyAttributeNames(element, &names) == .success else { return false }
        return (names as? [String])?.contains(kAXSelectedTextRangeAttribute) == true
    }

    private static func role(_ element: AXUIElement, until deadline: Date) -> String? {
        copy(element, kAXRoleAttribute, until: deadline) as? String
    }

    private static func element(_ owner: AXUIElement, _ attribute: String, until deadline: Date) -> AXUIElement? {
        guard let found = copy(owner, attribute, until: deadline),
              CFGetTypeID(found) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(found, to: AXUIElement.self)
    }

    private static func copy(_ element: AXUIElement, _ attribute: String, until deadline: Date) -> CFTypeRef? {
        var value: CFTypeRef?
        guard allowTime(element, until: deadline),
              AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value
    }

    /// Gives an app only the time that is left to reply. False when there is none.
    private static func allowTime(_ element: AXUIElement, until deadline: Date) -> Bool {
        let left = deadline.timeIntervalSinceNow
        return left > 0 && AXUIElementSetMessagingTimeout(element, Float(left)) == .success
    }
}
