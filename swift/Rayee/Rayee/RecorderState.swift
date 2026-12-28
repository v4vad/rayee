//
//  RecorderState.swift
//  Rayee
//
//  What the recorder shows, how tall each state is, and what Esc, clicks and a finished
//  transcript do. Pure values and functions, so they can be tested.
//

import AppKit

/// The one button an error can offer.
enum RecorderErrorAction: Equatable {
    case openMicrophoneSettings
    /// Get the speech model ready again
    case reloadSpeechModel

    var label: String {
        switch self {
        case .openMicrophoneSettings: return "Open Settings"
        case .reloadSpeechModel: return "Try Again"
        }
    }
}

/// What the recorder is showing right now.
enum RecorderPhase: Equatable {
    case hidden
    case listening
    case transcribing
    case pasted
    /// The recording ended without any words
    case nothingHeard(microphone: String?)
    /// Nowhere to paste: show the text with a Copy button
    case result(text: String)
    case error(message: String, action: RecorderErrorAction?)

    /// Seconds until the recorder closes by itself, or nil to stay open.
    var autoDismissDelay: TimeInterval? {
        switch self {
        case .pasted: return 0.8
        case .nothingHeard: return 3
        case .result: return 20
        case .error: return 8
        case .hidden, .listening, .transcribing: return nil
        }
    }

    /// Hovering keeps states with something to read open. "Pasted" always closes on time.
    var hoverPausesDismiss: Bool {
        switch self {
        case .result, .error: return true
        default: return false
        }
    }

    /// Only the Result takes the keyboard (Return copies). Otherwise focus stays with the user's app.
    var takesKeyboardFocus: Bool {
        if case .result = self { return true }
        return false
    }
}

/// What a key press or click asks for.
enum RecorderCommand: Equatable {
    case none
    case stopRecording
    case cancelRecording
    case dismiss
}

enum RecorderLayout {
    static let compactHeight: CGFloat = 44
    static let lineHeight: CGFloat = 18
    static let charsPerLine = 36
    static let maxErrorLines = 4
    static let maxLiveLines = 3
    /// Gap below the live words, above the bottom edge
    private static let liveTextPadding: CGFloat = 12
    /// Padding above and below the text plus the button row (16 + 8 + 32 + 12)
    private static let textWithButtons: CGFloat = 68
    /// Padding above and below the text alone (16 + 16)
    private static let textOnly: CGFloat = 32
    /// The tallest any state gets; the window is sized for this.
    static let maxBodyHeight: CGFloat = maxResultTextHeight + 2 * resultTextPadding

    // The Result card: the whole text beside a round Copy button
    static let resultFontSize: CGFloat = 13
    static let resultLineSpacing: CGFloat = 2
    /// Longer texts scroll
    static let maxResultLines = 15
    static let resultLeading: CGFloat = 20
    static let copyButtonSize: CGFloat = 36
    static let copyButtonMargin: CGFloat = 12
    static let copyButtonGap: CGFloat = 14
    static let resultTextPadding: CGFloat = 13
    static let resultTextWidth = NotchGeometry.bodyWidth - resultLeading - copyButtonGap - copyButtonSize - copyButtonMargin
    static let maxResultTextHeight = measuredHeight(Array(repeating: "x", count: maxResultLines).joined(separator: "\n"))

    /// How tall the text is in the Result card, at most `maxResultLines` lines.
    static func resultTextHeight(_ text: String) -> CGFloat {
        // More than fits, so a very long dictation isn't measured to its end
        min(measuredHeight(String(text.prefix(2000))), maxResultTextHeight)
    }

    private static func measuredHeight(_ text: String) -> CGFloat {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = resultLineSpacing
        let size = (text as NSString).boundingRect(
            with: CGSize(width: resultTextWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: NSFont.systemFont(ofSize: resultFontSize, weight: .medium), .paragraphStyle: paragraph])
        return size.height.rounded(.up)
    }

    /// A rough line count for a 300 pt wide body, without measuring text.
    static func estimatedLines(_ text: String, max: Int) -> Int {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).reduce(0) { total, line in
            total + Swift.max(1, Int((Double(line.count) / Double(charsPerLine)).rounded(.up)))
        }
        return Swift.min(Swift.max(lines, 1), max)
    }

    /// Never fewer lines than `previous`, so the recorder grows while recording and doesn't shrink.
    static func liveLines(previous: Int, transcript: LiveTranscript) -> Int {
        if transcript.isEmpty { return previous }
        return Swift.max(previous, estimatedLines(transcript.text, max: maxLiveLines))
    }

    /// Height of the body below the menu bar for a state.
    static func bodyHeight(for phase: RecorderPhase, liveLines: Int = 0) -> CGFloat {
        switch phase {
        case .hidden:
            return 0
        case .listening where liveLines > 0:
            return compactHeight + lineHeight * CGFloat(Swift.min(liveLines, maxLiveLines)) + liveTextPadding
        case .listening, .transcribing, .pasted:
            return compactHeight
        case .nothingHeard(let microphone):
            return compactHeight + (microphone == nil ? 0 : lineHeight)
        case .result(let text):
            return max(copyButtonSize + 2 * copyButtonMargin, resultTextHeight(text) + 2 * resultTextPadding)
        case .error(let message, let action):
            let padding = action == nil ? textOnly : textWithButtons
            return padding + lineHeight * CGFloat(estimatedLines(message, max: maxErrorLines))
        }
    }
}

enum RecorderRules {
    /// Live words show only while the microphone is open.
    static func acceptsLiveTranscript(in phase: RecorderPhase) -> Bool {
        if case .listening = phase { return true }
        return false
    }

    static func escape(in phase: RecorderPhase) -> RecorderCommand {
        switch phase {
        case .listening: return .cancelRecording
        case .nothingHeard, .result, .error: return .dismiss
        case .hidden, .transcribing, .pasted: return .none
        }
    }

    static func click(in phase: RecorderPhase) -> RecorderCommand {
        switch phase {
        case .listening: return .stopRecording
        default: return .none
        }
    }

    /// What to show once a dictation has been pasted, or couldn't be.
    static func afterDelivery(text: String, didPaste: Bool) -> RecorderPhase {
        didPaste ? .pasted : .result(text: text)
    }

    /// What to show when a recording ended without any words.
    static func afterNothingHeard(microphone: String?) -> RecorderPhase {
        let name = microphone?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return .nothingHeard(microphone: name.isEmpty ? nil : name)
    }

    /// Try to paste only when the user asked (hotkey or menu), the setting is on, there's text,
    /// and permission to send ⌘V. Whether an app can take it is checked just before pasting.
    static func canPaste(requested: Bool, enabled: Bool, text: String, hasAccessibility: Bool) -> Bool {
        requested && enabled && !text.isEmpty && hasAccessibility
    }
}
