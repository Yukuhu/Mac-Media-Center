import Foundation
import MMCProtocol
import Testing

@testable import MMCHome

/// The Mac app's local keys and what it starts with (docs/superpowers/specs/2026-12-09-mac-app-shell-design.md).
@Suite struct LocalKeyTests {
    @Test(arguments: [
        (UInt16(126), "DPAD_UP"), (125, "DPAD_DOWN"), (123, "DPAD_LEFT"), (124, "DPAD_RIGHT"), (53, "BACK"),
        (115, "HOME"),
    ])
    func aKeyIsHeldFromItsFirstDownToItsUp(keyCode: UInt16, remoteKey: String) {
        #expect(
            LocalKeys.outcome(keyCode: keyCode, phase: .down, hasCommandControlOrOption: false)
                == .take(KeyCommand(key: remoteKey, press: .startLong)))
        // The router repeats a held key itself; macOS's own repeats are taken and dropped.
        #expect(
            LocalKeys.outcome(keyCode: keyCode, phase: .systemRepeat, hasCommandControlOrOption: false) == .take(nil))
        #expect(
            LocalKeys.outcome(keyCode: keyCode, phase: .up, hasCommandControlOrOption: false)
                == .take(KeyCommand(key: remoteKey, press: .endLong)))
    }

    @Test(arguments: [(UInt16(36), "DPAD_CENTER"), (76, "DPAD_CENTER"), (110, "MENU")])
    func returnAndMenuAreShortPressesThatNeverTogglePointerModeOrOpenTheKeyboard(keyCode: UInt16, remoteKey: String) {
        // The contextual Menu key is what many media remotes send for Menu
        // (docs/superpowers/specs/2026-12-09-local-remote-design.md).
        #expect(
            LocalKeys.outcome(keyCode: keyCode, phase: .down, hasCommandControlOrOption: false)
                == .take(KeyCommand(key: remoteKey, press: .short)))
        let systemRepeat = LocalKeys.outcome(keyCode: keyCode, phase: .systemRepeat, hasCommandControlOrOption: false)
        #expect(systemRepeat == .take(nil))
        #expect(LocalKeys.outcome(keyCode: keyCode, phase: .up, hasCommandControlOrOption: false) == .take(nil))
    }

    @Test func otherKeysAndShortcutsAreLeftToTheWindow() {
        // A, Space, Tab, Delete.
        for keyCode: UInt16 in [0, 49, 48, 51] {
            #expect(LocalKeys.outcome(keyCode: keyCode, phase: .down, hasCommandControlOrOption: false) == .leave)
        }
        #expect(LocalKeys.outcome(keyCode: 126, phase: .down, hasCommandControlOrOption: true) == .leave)
        #expect(LocalKeys.outcome(keyCode: 126, phase: .systemRepeat, hasCommandControlOrOption: true) == .leave)
        // A key let go while ⌘ is down still ends its hold.
        #expect(
            LocalKeys.outcome(keyCode: 126, phase: .up, hasCommandControlOrOption: true)
                == .take(KeyCommand(key: "DPAD_UP", press: .endLong)))
    }
}

@Suite struct AddressTests {
    private func interface(_ name: String, _ ipv4: String, loopback: Bool = false, running: Bool = true)
        -> NetworkInterface
    {
        NetworkInterface(name: name, ipv4: ipv4, isLoopback: loopback, isRunning: running)
    }

    @Test func theAddressShownIsTheOneHomeControlCanReach() {
        #expect(
            HomeState.address(
                choosingFrom: [
                    interface("lo0", "127.0.0.1", loopback: true), interface("bridge0", "192.168.64.1"),
                    interface("en1", "10.0.0.9", running: false), interface("en0", "192.168.1.20"),
                ]) == "192.168.1.20")
        // A self-assigned address is no use to Home Control.
        #expect(
            HomeState.address(choosingFrom: [interface("en0", "169.254.3.4"), interface("utun3", "10.8.0.2")])
                == "10.8.0.2")
        #expect(HomeState.address(choosingFrom: [interface("lo0", "127.0.0.1", loopback: true)]) == nil)
        #expect(HomeState.address(choosingFrom: []) == nil)
    }

    @Test func thisMachinesInterfacesAreRead() {
        let interfaces = NetworkInterface.current()
        #expect(interfaces.contains { $0.isLoopback && $0.ipv4 == "127.0.0.1" })
        #expect(interfaces.allSatisfy { $0.ipv4.split(separator: ".").count == 4 })
    }
}

@Suite struct StartSettingsTests {
    @Test func theFirstLanguageFollowsTheMacs() {
        #expect(HomeLanguage.preferred(from: ["de-DE", "en-US"]) == .de)
        #expect(HomeLanguage.preferred(from: ["de"]) == .de)
        #expect(HomeLanguage.preferred(from: ["de-AT"]) == .de)
        #expect(HomeLanguage.preferred(from: ["en-GB", "de-DE"]) == .en)
        #expect(HomeLanguage.preferred(from: ["fr-FR", "de-DE"]) == .en)
        #expect(HomeLanguage.preferred(from: []) == .en)
    }

    @Test func theClockFollowsTheRegion() {
        #expect(HomeClock(hourCycle: .zeroToTwentyThree) == .twentyFourHour)
        #expect(HomeClock(hourCycle: .oneToTwentyFour) == .twentyFourHour)
        #expect(HomeClock(hourCycle: .oneToTwelve) == .twelveHour)
        #expect(HomeClock(hourCycle: .zeroToEleven) == .twelveHour)
    }

    @Test func settingsAreKeptAndOnlyValidOnesReadBack() throws {
        let suite = "mmc-home-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(HomeSettings(defaults: defaults) == HomeSettings(language: nil, idleOff: nil))
        HomeSettings.save(.language(.de), to: defaults)
        HomeSettings.save(.idleOff(minutes: 30), to: defaults)
        #expect(HomeSettings(defaults: defaults) == HomeSettings(language: .de, idleOff: 30))
        // Values another version or a hand-edit left are not taken.
        defaults.set("fr", forKey: HomeSettings.languageKey)
        defaults.set(31, forKey: HomeSettings.idleOffKey)
        #expect(HomeSettings(defaults: defaults) == HomeSettings(language: nil, idleOff: nil))
        // Never is a choice too.
        HomeSettings.save(.idleOff(minutes: 0), to: defaults)
        #expect(HomeSettings(defaults: defaults).idleOff == 0)
    }

    /// Until the setup is finished once, the app starts in it; finishing it again changes nothing.
    @Test func aFinishedSetupIsKept() throws {
        let suite = "mmc-home-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(!HomeSettings(defaults: defaults).setupFinished)
        HomeSettings.save(.setup(.done), to: defaults)
        #expect(!HomeSettings(defaults: defaults).setupFinished)
        HomeSettings.save(.setupFinished(startAtLogin: false), to: defaults)
        #expect(HomeSettings(defaults: defaults).setupFinished)
        HomeSettings.save(.setupFinished(startAtLogin: true), to: defaults)
        #expect(HomeSettings(defaults: defaults) == HomeSettings(language: nil, idleOff: nil, setupFinished: true))
        // Not a Bool: not finished.
        defaults.set("yes", forKey: HomeSettings.setupFinishedKey)
        #expect(!HomeSettings(defaults: defaults).setupFinished)
    }
}
