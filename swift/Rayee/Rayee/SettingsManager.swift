//
//  SettingsManager.swift
//  Rayee
//
//  Manages user preferences using UserDefaults.
//  Settings are automatically saved and persist between app launches.
//

import Foundation
import SwiftUI
import Carbon.HIToolbox

// MARK: - Settings Keys
// These are the "addresses" where each setting is stored in UserDefaults
enum SettingsKey {
    static let hotkeyModifiers = "hotkeyModifiers"
    static let hotkeyKeyCode = "hotkeyKeyCode"
    static let selectedModel = "selectedModel"
    static let autoPasteEnabled = "autoPasteEnabled"
    static let vocabularyList = "vocabularyList"
    static let corrections = "corrections"
    static let soundsEnabled = "soundsEnabled"
    static let silenceDuration = "silenceDuration"
    // Removed settings; only migrateRemovedSettings reads them
    static let timeoutEnabled = "timeoutEnabled"
    static let transformationsEnabled = "transformationsEnabled"
    static let enabledTransformations = "enabledTransformations"
    static let smartDictationEnabled = "smartDictationEnabled"
    static let transformModel = "transformModel"
    static let hasCompletedSetup = "hasCompletedSetup"
    static let adaptiveVADEnabled = "adaptiveVADEnabled"
    // The saved name is from when all models were WhisperKit's. Changing it would lose the user's choice.
    static let selectedSpeechModel = "selectedWhisperKitModel"
    static let recorderStyle = "recorderStyle"
    static let livePreviewEnabled = "livePreviewEnabled"
    static let livePreviewLanguage = "livePreviewLanguage"
}

// MARK: - Hotkey Configuration
struct HotkeyConfig: Equatable, Codable {
    var modifiers: UInt32
    var keyCode: UInt32

    // Default: Option + Space
    static let `default` = HotkeyConfig(
        modifiers: UInt32(optionKey),  // Option key
        keyCode: UInt32(kVK_Space)     // Space bar
    )

    // Human-readable description of the hotkey
    var displayString: String {
        var parts: [String] = []

        // Check which modifier keys are included
        if modifiers & UInt32(controlKey) != 0 { parts.append("⌃") }
        if modifiers & UInt32(optionKey) != 0 { parts.append("⌥") }
        if modifiers & UInt32(shiftKey) != 0 { parts.append("⇧") }
        if modifiers & UInt32(cmdKey) != 0 { parts.append("⌘") }

        // Add the main key name
        parts.append(keyCodeToString(keyCode))

        return parts.joined()
    }

    // Convert a key code number to a readable name
    private func keyCodeToString(_ keyCode: UInt32) -> String {
        switch Int(keyCode) {
        case kVK_Space: return "Space"
        case kVK_Return: return "Return"
        case kVK_Tab: return "Tab"
        case kVK_Delete: return "Delete"
        case kVK_Escape: return "Esc"
        case kVK_F1: return "F1"
        case kVK_F2: return "F2"
        case kVK_F3: return "F3"
        case kVK_F4: return "F4"
        case kVK_F5: return "F5"
        case kVK_F6: return "F6"
        case kVK_F7: return "F7"
        case kVK_F8: return "F8"
        case kVK_F9: return "F9"
        case kVK_F10: return "F10"
        case kVK_F11: return "F11"
        case kVK_F12: return "F12"
        case kVK_ANSI_A: return "A"
        case kVK_ANSI_B: return "B"
        case kVK_ANSI_C: return "C"
        case kVK_ANSI_D: return "D"
        case kVK_ANSI_E: return "E"
        case kVK_ANSI_F: return "F"
        case kVK_ANSI_G: return "G"
        case kVK_ANSI_H: return "H"
        case kVK_ANSI_I: return "I"
        case kVK_ANSI_J: return "J"
        case kVK_ANSI_K: return "K"
        case kVK_ANSI_L: return "L"
        case kVK_ANSI_M: return "M"
        case kVK_ANSI_N: return "N"
        case kVK_ANSI_O: return "O"
        case kVK_ANSI_P: return "P"
        case kVK_ANSI_Q: return "Q"
        case kVK_ANSI_R: return "R"
        case kVK_ANSI_S: return "S"
        case kVK_ANSI_T: return "T"
        case kVK_ANSI_U: return "U"
        case kVK_ANSI_V: return "V"
        case kVK_ANSI_W: return "W"
        case kVK_ANSI_X: return "X"
        case kVK_ANSI_Y: return "Y"
        case kVK_ANSI_Z: return "Z"
        case kVK_ANSI_0: return "0"
        case kVK_ANSI_1: return "1"
        case kVK_ANSI_2: return "2"
        case kVK_ANSI_3: return "3"
        case kVK_ANSI_4: return "4"
        case kVK_ANSI_5: return "5"
        case kVK_ANSI_6: return "6"
        case kVK_ANSI_7: return "7"
        case kVK_ANSI_8: return "8"
        case kVK_ANSI_9: return "9"
        default: return "Key \(keyCode)"
        }
    }
}

// MARK: - Settings Manager
class SettingsManager: ObservableObject {
    static let shared = SettingsManager()

    private let defaults: UserDefaults

    // The hotkey combination for starting transcription
    @Published var hotkeyConfig: HotkeyConfig {
        didSet { saveHotkeyConfig() }
    }

    // Whether to automatically paste text after transcription
    @Published var autoPasteEnabled: Bool {
        didSet { defaults.set(autoPasteEnabled, forKey: SettingsKey.autoPasteEnabled) }
    }

    // Custom vocabulary words to improve transcription accuracy
    @Published var vocabularyList: [String] {
        didSet { defaults.set(vocabularyList, forKey: SettingsKey.vocabularyList) }
    }

    // Names and words to put right in every dictation: a plain dictionary of wrong spelling → right spelling
    @Published var corrections: WordCorrections {
        didSet { defaults.set(corrections.entries, forKey: SettingsKey.corrections) }
    }

    // Whether to play audio feedback sounds
    @Published var soundsEnabled: Bool {
        didSet { defaults.set(soundsEnabled, forKey: SettingsKey.soundsEnabled) }
    }

    // How long to wait after speech stops before ending recording (in seconds)
    @Published var silenceDuration: Double {
        didSet { defaults.set(silenceDuration, forKey: SettingsKey.silenceDuration) }
    }

    // Whether the user has completed the first-launch setup
    @Published var hasCompletedSetup: Bool {
        didSet { defaults.set(hasCompletedSetup, forKey: SettingsKey.hasCompletedSetup) }
    }

    // Whether adaptive VAD is enabled (auto-calibrates silence threshold for 200ms at recording start)
    @Published var adaptiveVADEnabled: Bool {
        didSet { defaults.set(adaptiveVADEnabled, forKey: SettingsKey.adaptiveVADEnabled) }
    }

    // Where the recorder appears: out of the notch when there is one, or always floating under the menu bar
    @Published var recorderStyle: RecorderStyle {
        didSet { defaults.set(recorderStyle.rawValue, forKey: SettingsKey.recorderStyle) }
    }

    // Show draft words in the recorder while speaking
    @Published var livePreviewEnabled: Bool {
        didSet { defaults.set(livePreviewEnabled, forKey: SettingsKey.livePreviewEnabled) }
    }

    // Language for the live preview (BCP-47)
    @Published var livePreviewLanguage: String {
        didSet { defaults.set(livePreviewLanguage, forKey: SettingsKey.livePreviewLanguage) }
    }

    private static let fwToWhisperKitNames: [String: String] = [
        "tiny": "openai_whisper-tiny",
        "base": "openai_whisper-base",
        "small": "openai_whisper-small",
        "medium": "openai_whisper-medium",
        "large-v3": "openai_whisper-large-v3",
        "large-v3-turbo": "openai_whisper-large-v3_turbo",
        "distil-small.en": "distil-whisper_distil-small.en",
        "distil-medium.en": "distil-whisper_distil-medium.en",
        "distil-large-v3": "distil-whisper_distil-large-v3"
    ]

    var selectedSpeechModel: String {
        get {
            if let saved = defaults.string(forKey: SettingsKey.selectedSpeechModel) {
                return saved
            }
            // Migrate from old FasterWhisper name; unmapped old names fall back to the old default
            if let oldName = defaults.string(forKey: SettingsKey.selectedModel) {
                let migrated = Self.fwToWhisperKitNames[oldName] ?? WhisperModelCatalog.legacyDefault
                defaults.set(migrated, forKey: SettingsKey.selectedSpeechModel)
                return migrated
            }
            return SpeechModelCatalog.recommended
        }
        set { defaults.set(newValue, forKey: SettingsKey.selectedSpeechModel) }
    }

    /// Everything uses `shared`; tests pass their own defaults, to stay away from the user's settings.
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults

        // Unit tests share the installed app's saved settings, so they must not delete any
        if !Config.isRunningTests {
            Self.migrateRemovedSettings(in: defaults)
        }

        // Load saved settings or use defaults

        // Load hotkey configuration
        let savedModifiers = defaults.object(forKey: SettingsKey.hotkeyModifiers) as? UInt32
        let savedKeyCode = defaults.object(forKey: SettingsKey.hotkeyKeyCode) as? UInt32

        if let modifiers = savedModifiers, let keyCode = savedKeyCode {
            self.hotkeyConfig = HotkeyConfig(modifiers: modifiers, keyCode: keyCode)
        } else {
            self.hotkeyConfig = .default
        }

        // Load auto-paste setting (default: enabled)
        if defaults.object(forKey: SettingsKey.autoPasteEnabled) != nil {
            self.autoPasteEnabled = defaults.bool(forKey: SettingsKey.autoPasteEnabled)
        } else {
            self.autoPasteEnabled = true
        }

        // Load vocabulary list (default: empty)
        self.vocabularyList = defaults.stringArray(forKey: SettingsKey.vocabularyList) ?? []

        // Load corrections (default: none). They can be set by hand, so skip whatever isn't text
        self.corrections = WordCorrections(
            (defaults.dictionary(forKey: SettingsKey.corrections) ?? [:]).compactMapValues { $0 as? String })

        // Load sounds setting (default: enabled)
        if defaults.object(forKey: SettingsKey.soundsEnabled) != nil {
            self.soundsEnabled = defaults.bool(forKey: SettingsKey.soundsEnabled)
        } else {
            self.soundsEnabled = true
        }

        // Load silence duration setting (default: 30 seconds)
        if let savedDuration = defaults.object(forKey: SettingsKey.silenceDuration) as? Double {
            self.silenceDuration = savedDuration
        } else {
            self.silenceDuration = 30.0
        }

        // Load setup completion flag (default: false)
        let completedSetup = defaults.bool(forKey: SettingsKey.hasCompletedSetup)
        self.hasCompletedSetup = completedSetup

        // Save a speech model choice once. Existing installs keep the old default
        // (small); new installs get the recommended model.
        // (Uses the local `completedSetup`: `self` can't be read until init has set every property.)
        let legacyModelFolder = SpeechModelFiles(root: Config.modelsRoot).modelFolder(WhisperModelCatalog.legacyDefault)
        let home = FileManager.default.homeDirectoryForCurrentUser
        // Only created once the user has transcribed something.
        let historyDB = home.appendingPathComponent(".rayee/history.db")
        // Models lived in Documents before v0.7.1.
        let preV071Models = home.appendingPathComponent("Documents/huggingface/models/argmaxinc/whisperkit-coreml")
        let fm = FileManager.default
        SpeechModelCatalog.pinDefaultIfNeeded(
            in: defaults,
            isExistingInstall: completedSetup
                || fm.fileExists(atPath: legacyModelFolder.path)
                || fm.fileExists(atPath: historyDB.path)
                || fm.fileExists(atPath: preV071Models.path)
        )

        // Load adaptive VAD setting (default: false)
        self.adaptiveVADEnabled = defaults.bool(forKey: SettingsKey.adaptiveVADEnabled)

        // Load recorder style (default: automatic)
        self.recorderStyle = RecorderStyle(
            rawValue: defaults.string(forKey: SettingsKey.recorderStyle) ?? "") ?? .automatic

        // Load live preview (on unless turned off)
        if defaults.object(forKey: SettingsKey.livePreviewEnabled) != nil {
            self.livePreviewEnabled = defaults.bool(forKey: SettingsKey.livePreviewEnabled)
        } else {
            self.livePreviewEnabled = true
        }
        self.livePreviewLanguage = defaults.string(forKey: SettingsKey.livePreviewLanguage)
            ?? LivePreviewLanguages.defaultIdentifier
    }

    // Save hotkey configuration to UserDefaults
    private func saveHotkeyConfig() {
        defaults.set(hotkeyConfig.modifiers, forKey: SettingsKey.hotkeyModifiers)
        defaults.set(hotkeyConfig.keyCode, forKey: SettingsKey.hotkeyKeyCode)
    }

    // Add a word to the vocabulary list
    func addVocabularyWord(_ word: String) {
        let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !vocabularyList.contains(trimmed) else { return }
        vocabularyList.append(trimmed)
    }

    // Remove a word from the vocabulary list
    func removeVocabularyWord(_ word: String) {
        vocabularyList.removeAll { $0 == word }
    }

    // Reset all settings to defaults
    func resetToDefaults() {
        hotkeyConfig = .default
        autoPasteEnabled = true
        vocabularyList = []
        corrections = WordCorrections()
        soundsEnabled = true
        silenceDuration = 30.0
        adaptiveVADEnabled = false
        recorderStyle = .automatic
        livePreviewEnabled = true
        livePreviewLanguage = LivePreviewLanguages.defaultIdentifier
    }

    /// Deletes the saved values of settings Rayee no longer has.
    static func migrateRemovedSettings(in defaults: UserDefaults) {
        defaults.removeObject(forKey: SettingsKey.transformationsEnabled)
        defaults.removeObject(forKey: SettingsKey.enabledTransformations)
        defaults.removeObject(forKey: SettingsKey.timeoutEnabled)
        defaults.removeObject(forKey: SettingsKey.smartDictationEnabled)
        defaults.removeObject(forKey: SettingsKey.transformModel)
    }
}
