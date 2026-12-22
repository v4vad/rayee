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
        XCTAssertEqual(WhisperModelCatalog.estimatedSizeMB(for: "openai_whisper-large-v3_turbo"), 1600)
        XCTAssertEqual(WhisperModelCatalog.estimatedSizeMB(for: "openai_whisper-small"), 244)
    }

    func testOnlyParakeetIsRecommended() {
        XCTAssertTrue(SpeechModelCatalog.description(for: "parakeet-ultra").hasPrefix("Recommended — fast"))
        for whisper in ["openai_whisper-small", WhisperModelCatalog.preferred] {
            XCTAssertFalse(SpeechModelCatalog.description(for: whisper).contains("Recommended"))
        }
    }

    func testModelsHavePlainNames() {
        XCTAssertEqual(SpeechModelCatalog.name(for: "parakeet-ultra"), "Parakeet")
        XCTAssertEqual(SpeechModelCatalog.name(for: "openai_whisper-small"), "Whisper small")
        XCTAssertEqual(SpeechModelCatalog.sizeMB(for: "parakeet-ultra"), 632)
        XCTAssertEqual(SpeechModelCatalog.sizeMB(for: "openai_whisper-small"), 244)
    }

    func testTurboModelsGetTheTurboDescription() {
        XCTAssertEqual(WhisperModelCatalog.description(for: "openai_whisper-large-v3_turbo"), "Fast large model, great accuracy")
    }

    func testParakeetIsShownFirstThenAFewWhisperModelsAndTheOneInUse() {
        let available = ["openai_whisper-base", "openai_whisper-small", "big_turbo", "openai_whisper-tiny", "parakeet-ultra"]
        let usual = ["parakeet-ultra", "big_turbo", "openai_whisper-small", "openai_whisper-base"]
        for selected in usual + ["apple"] {
            XCTAssertEqual(SpeechModelCatalog.featured(bestWhisper: "big_turbo", selected: selected, available: available), usual)
        }
        XCTAssertEqual(
            SpeechModelCatalog.featured(bestWhisper: "big_turbo", selected: "openai_whisper-tiny", available: available),
            usual + ["openai_whisper-tiny"])
    }

    func testDownloadProgressIsPublishedOncePerPercent() {
        XCTAssertTrue(SpeechModelStore.progressChanged(from: nil, to: 0.001))
        XCTAssertFalse(SpeechModelStore.progressChanged(from: 0.451, to: 0.459))
        XCTAssertTrue(SpeechModelStore.progressChanged(from: 0.459, to: 0.46))
        XCTAssertTrue(SpeechModelStore.progressChanged(from: 0.995, to: 1.0))
        XCTAssertFalse(SpeechModelStore.progressChanged(from: 1.0, to: 1.0))
    }
}
