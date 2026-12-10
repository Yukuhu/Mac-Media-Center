import AppKit
import CoreGraphics
import Foundation
import MMCHome
import MMCProtocol

/// The first-run setup's checks on this Mac (docs/superpowers/specs/2026-12-10-first-run-setup-design.md): macOS's own
/// tools are run, read by `SetupReadings`, and anything they do not say is nil, which the setup shows as "could not be
/// checked". Nothing here needs a permission or an administrator.
enum MacChecks {
    static let socketfilterfw = "/usr/libexec/ApplicationFirewall/socketfilterfw"

    /// Reads every check, the tools side by side.
    static func read() async -> SetupChecks {
        let app = Bundle.main.bundlePath
        async let pmset = output(of: "/usr/bin/pmset", ["-g"])
        async let firewallState = output(of: socketfilterfw, ["--getglobalstate"])
        async let appState = output(of: socketfilterfw, ["--getappblocked", app])
        async let fileVault = output(of: "/usr/bin/fdesetup", ["isactive"])
        let loginWindow = NSDictionary(contentsOfFile: "/Library/Preferences/com.apple.loginwindow.plist")
        let display = await MainActor.run { Self.display() }
        let power = await pmset ?? ""
        let globalState = await firewallState
        let appEntry = await appState
        let fileVaultState = await fileVault
        return SetupChecks(
            // The app's own entry counts only while the firewall is on.
            firewall: globalState.flatMap { SetupReadings.firewall(globalState: $0, appState: appEntry) },
            autoLogin: SetupReadings.autoLogin(loginWindow: loginWindow as? [String: Any]),
            fileVault: fileVaultState.flatMap(SetupReadings.fileVault(isactive:)),
            sleepPrevented: SetupReadings.sleepPrevented(pmset: power),
            restartsAfterPowerFailure: SetupReadings.restartsAfterPowerFailure(pmset: power),
            display: display)
    }

    /// The main display: how many there are, its resolution in pixels and refresh rate, and whether HDR is on (its
    /// screen can show more than standard white).
    @MainActor
    static func display() -> DisplayCheck? {
        let main = CGMainDisplayID()
        guard let mode = CGDisplayCopyDisplayMode(main) else { return nil }
        let screen = NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == main
        }
        return DisplayCheck(
            count: NSScreen.screens.count, width: mode.pixelWidth, height: mode.pixelHeight,
            refreshRate: mode.refreshRate > 0 ? mode.refreshRate : nil,
            hdr: screen.map { $0.maximumPotentialExtendedDynamicRangeColorComponentValue > 1 })
    }

    /// What `tool` prints on standard output, whatever its exit status (`fdesetup isactive` exits 1 for "false"); nil
    /// when it could not run, or did not end within 5 s.
    static func output(of tool: String, _ arguments: [String]) async -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        let ended = AsyncStream<Void>.makeStream()
        process.terminationHandler = { _ in ended.continuation.finish() }
        do {
            try process.run()
        } catch {
            return nil
        }
        // The tools print a few lines: the pipe's buffer holds them until the process ends.
        let finished = await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                for await _ in ended.stream {}
                return true
            }
            group.addTask {
                try? await cancellableSleep(for: .seconds(5))
                return false
            }
            defer { group.cancelAll() }
            return await group.next() ?? false
        }
        guard finished else {
            process.terminate()
            return nil
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        return String(decoding: data, as: UTF8.self)
    }
}
