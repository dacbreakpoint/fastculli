import SwiftUI
import XCTest
@testable import FastCulli

/// The appearance row in Settings: follows the system until pinned, and a pin survives a launch.
@MainActor
final class AppearanceSettingTests: XCTestCase {

    func testAppearanceFollowsTheSystemUntilPinnedAndThePinIsKept() {
        let defaults = UserDefaults(suiteName: "FastCulliAppearance-\(UUID().uuidString)")!
        let keychain = Keychain(service: "com.dacbreakpoint.fastculli.tests.\(UUID().uuidString)")

        let fresh = SettingsStore(defaults: defaults, keychain: keychain)
        XCTAssertEqual(fresh.appearance, .system)
        XCTAssertNil(fresh.appearance.colorScheme, "nil hands the choice to the system")

        fresh.appearance = .dark
        let relaunched = SettingsStore(defaults: defaults, keychain: keychain)
        XCTAssertEqual(relaunched.appearance, .dark)
        XCTAssertEqual(relaunched.appearance.colorScheme, .dark)
    }
}
