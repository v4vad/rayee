import XCTest
@testable import Rayee

final class SpeechModelCatalogTests: XCTestCase {

    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUp() {
        super.setUp()
        // A private settings store, so tests never touch the real app settings.
        // One fixed name, emptied before each test: macOS leaves an empty file behind for
        // every name used, so a new name per run piled up files in ~/Library/Preferences.
        suiteName = "RayeeTests.SpeechModelCatalog"
        UserDefaults().removePersistentDomain(forName: suiteName)
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        super.tearDown()
    }

    func testTheBestWhisperIsTurbo() {
        XCTAssertEqual(WhisperModelCatalog.preferred, "openai_whisper-large-v3-v20240930_turbo_632MB")
    }

    func testM1FallsBackToTheDeviceDefault() {
        let m1Default = "openai_whisper-large-v3-v20240930_626MB"
        XCTAssertEqual(
            WhisperModelCatalog.bestModel(
                supported: ["openai_whisper-small", m1Default], deviceDefault: m1Default),
            m1Default)
    }

    func testSupportedMacGetsTurbo() {
        XCTAssertEqual(
            WhisperModelCatalog.bestModel(
                supported: ["openai_whisper-small", WhisperModelCatalog.preferred],
                deviceDefault: "openai_whisper-large-v3-v20240930_626MB"),
            WhisperModelCatalog.preferred)
    }

    func testNewInstallGetsParakeet() {
        SpeechModelCatalog.pinDefaultIfNeeded(in: defaults, isExistingInstall: false)
        XCTAssertEqual(defaults.string(forKey: SettingsKey.selectedSpeechModel), "parakeet-ultra")
    }

    func testExistingInstallKeepsSmall() {
        // Review focus: an existing user who never picked a model must not be moved to a big download.
        SpeechModelCatalog.pinDefaultIfNeeded(in: defaults, isExistingInstall: true)
        XCTAssertEqual(defaults.string(forKey: SettingsKey.selectedSpeechModel), "openai_whisper-small")
    }

    func testAChosenModelIsNeverChanged() {
        defaults.set("openai_whisper-base", forKey: SettingsKey.selectedSpeechModel)
        SpeechModelCatalog.pinDefaultIfNeeded(in: defaults, isExistingInstall: false)
        XCTAssertEqual(defaults.string(forKey: SettingsKey.selectedSpeechModel), "openai_whisper-base")
    }

    func testOldEngineChoiceIsLeftForTheMigration() {
        // Users of the old Python engine have "selectedModel" saved; SettingsManager migrates that name.
        defaults.set("medium", forKey: SettingsKey.selectedModel)
        SpeechModelCatalog.pinDefaultIfNeeded(in: defaults, isExistingInstall: true)
        XCTAssertNil(defaults.string(forKey: SettingsKey.selectedSpeechModel))
    }

    func testSizeIsReadFromTheModelName() {
        XCTAssertEqual(WhisperModelCatalog.estimatedSizeMB(for: "openai_whisper-large-v3-v20240930_turbo_632MB"), 632)
        XCTAssertEqual(WhisperModelCatalog.estimatedSizeMB(for: "distil-whisper_distil-large-v3_594MB"), 594)
    }

    func testUncompressedTurboIsNotMistakenForSmall() {
        XCTAssertEqual(WhisperModelCatalog.estimatedSizeMB(for: "openai_whisper-large-v3_turbo"), 3100)
        XCTAssertEqual(WhisperModelCatalog.estimatedSizeMB(for: "openai_whisper-small"), 486)
    }

    func testModelsHavePlainNames() {
        let names = [
            "parakeet-ultra": "Parakeet",
            "openai_whisper-small": "Whisper Small",
            "openai_whisper-large-v3-v20240930_turbo_632MB": "Whisper Large (turbo)",
            "openai_whisper-large-v3-v20240930_626MB": "Whisper Large (turbo)",
            "openai_whisper-large-v3_turbo_954MB": "Whisper Large v3 (turbo)",
            "openai_whisper-large-v2_949MB": "Whisper Large v2",
            "openai_whisper-tiny.en": "Whisper Tiny (English)",
            "distil-whisper_distil-large-v3_594MB": "Distil-Whisper Large v3",
            "small": "Whisper Small",
            "something-new": "something-new",
        ]
        for (id, name) in names { XCTAssertEqual(SpeechModelCatalog.name(for: id), name) }
    }

    func testTheShortListIsTheSameFourWhateverIsInUse() {
        XCTAssertEqual(SpeechModelCatalog.shortList(bestWhisper: "big_turbo").map(\.id),
                       ["parakeet-ultra", "apple", "openai_whisper-small", "big_turbo"])
    }

    func testOnlyWhisperUsesTheDictionary() {
        XCTAssertTrue(SpeechModelCatalog.usesDictionary(.downloaded("openai_whisper-small")))
        XCTAssertTrue(SpeechModelCatalog.usesDictionary(.downloaded(WhisperModelCatalog.preferred)))
        XCTAssertFalse(SpeechModelCatalog.usesDictionary(.downloaded("parakeet-ultra")))
        XCTAssertFalse(SpeechModelCatalog.usesDictionary(.apple))
    }

    func testDownloadProgressIsPublishedOncePerPercent() {
        XCTAssertTrue(SpeechModelStore.progressChanged(from: nil, to: 0.001))
        XCTAssertFalse(SpeechModelStore.progressChanged(from: 0.451, to: 0.459))
        XCTAssertTrue(SpeechModelStore.progressChanged(from: 0.459, to: 0.46))
        XCTAssertTrue(SpeechModelStore.progressChanged(from: 0.995, to: 1.0))
        XCTAssertFalse(SpeechModelStore.progressChanged(from: 1.0, to: 1.0))
    }
}
