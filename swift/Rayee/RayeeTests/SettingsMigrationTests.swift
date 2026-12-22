import XCTest
@testable import Rayee

final class SettingsMigrationTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "RayeeTests.SettingsMigration"

    override func setUp() {
        super.setUp()
        UserDefaults().removePersistentDomain(forName: suite)
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        UserDefaults().removePersistentDomain(forName: suite)
        super.tearDown()
    }

    func testRemovedSettingsAreDeleted() {
        defaults.set(true, forKey: SettingsKey.transformationsEnabled)
        defaults.set(["grammar"], forKey: SettingsKey.enabledTransformations)
        defaults.set(false, forKey: SettingsKey.timeoutEnabled)
        defaults.set(true, forKey: SettingsKey.smartDictationEnabled)
        defaults.set("apple", forKey: SettingsKey.transformModel)
        SettingsManager.migrateRemovedSettings(in: defaults)
        XCTAssertNil(defaults.object(forKey: SettingsKey.transformationsEnabled))
        XCTAssertNil(defaults.object(forKey: SettingsKey.enabledTransformations))
        XCTAssertNil(defaults.object(forKey: SettingsKey.timeoutEnabled))
        XCTAssertNil(defaults.object(forKey: SettingsKey.smartDictationEnabled))
        XCTAssertNil(defaults.object(forKey: SettingsKey.transformModel))
    }
}
