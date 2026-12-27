import AppKit
import Foundation
import MMCHome
import MMCProtocol
import MMCServer
import MMCUpdate
import SystemConfiguration

/// The Mac app (`docs/superpowers/specs/2026-12-09-mac-app-shell-design.md`): the wss server and hub, the home screen
/// in its window, and the Mac's own keys, around one `HomeHost`.
@MainActor
public final class MacApp: NSObject, NSApplicationDelegate {
    /// The app's version, as its bundle says (`scripts/build-app.sh` writes the release's there, and the updater reads
    /// it too); `0.0.0` outside the app, as in the tests.
    public static let version: String =
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
        .flatMap { AppVersion($0) }?.description ?? "0.0.0"

    private var server: ControlServer?
    private var running: Task<Void, Never>?
    /// Reads the surface in front once a second, for now playing.
    private var reading: Task<Void, Never>?
    /// Nil in a build without update settings, such as every development build.
    private var updater: Updater?
    private var host: HomeHost?
    /// Home Control's Jellyfin server and the sign-in, as the host last reported them, for checking that jellyfin-web
    /// still holds the sign-in (docs/superpowers/specs/2026-12-10-jellyfin-sign-in-design.md).
    private var jellyfinServer: JellyfinServer?
    private var jellyfinSignedIn: JellyfinSignedIn?
    /// The registry's Jellyfin tile's id, which is the Jellyfin surface's.
    private var jellyfinSurfaceID: String?
    /// Another app is in front by handoff (docs/superpowers/specs/2026-12-09-steam-handoff-design.md).
    private var handingOver = false
    private lazy var handoff = Handoff { [weak self] in self?.host?.handoffEnded() }
    private lazy var homeHotKey = HomeHotKey { [weak self] in self?.goHome(from: .keyboard) }
    private var window: HomeWindow?
    /// A surface to keep alive that the host named before the window was made
    /// (docs/superpowers/specs/2026-12-10-jellyfin-playback-design.md).
    private var pendingKeepAlive: (id: String, link: String, load: Bool)?
    private let keys = LocalKeyMonitor()
    private let power = DisplayPower()
    private let controllers = GameControllers()
    private let mediaKeys = MediaKeys()

    public override init() {
        super.init()
    }

    public func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = Self.mainMenu()
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        // While launchd's agent is enabled, only its instance runs, which launchd restarts after a crash.
        if StartAtLogin.handOverAtLaunch() { return NSApp.terminate(nil) }
        // While the app is active: no Dock, no menu bar, no switching to another app (§9.2).
        NSApp.presentationOptions = [.hideDock, .hideMenuBar, .disableProcessSwitching]
        NSCursor.setHiddenUntilMouseMoves(true)
        Task { await start() }
    }

    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        keys.stop()
        reading?.cancel()
        homeHotKey.unregister()
        handoff.finish()
        updater?.stop()
        controllers.stop()
        mediaKeys.stop()
        power.stop()
        running?.cancel()
        guard let server else { return .terminateNow }
        Task {
            // Home Control sees its connection close.
            try? await server.stop()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    /// Quits as Cmd-Q would, for the app itself, which asks from a job of the main queue: a block or a main-actor task.
    /// Until the reply above, `terminate` runs the run loop in place, and inside a job of the main queue a run loop
    /// starts none of that queue's others. The reply is one: it would never come, and the app would hang with its port
    /// still taken. So the run loop quits, once the job that asks is over. Before there is a server, the answer is
    /// `.terminateNow`, and `terminate` may be called directly. Tests pass their own `terminate`.
    static func quit(_ terminate: @escaping @MainActor () -> Void = { NSApp.terminate(nil) }) {
        RunLoop.main.perform(inModes: [.common]) {
            MainActor.assumeIsolated { terminate() }
        }
    }

    // MARK: Starting

    /// What could not start, in words for the alert: no paths, no keys.
    enum StartFailure: Error, Equatable {
        case dataDirectory, identity, pairings, bundle, port

        var reason: String {
            switch self {
            case .dataDirectory: "Its folder in Application Support could not be created."
            case .identity: "Its TLS identity could not be read or created. Home Control would not recognise this Mac."
            case .pairings: "Its pairings could not be read."
            case .bundle: "Its home screen is missing from the app."
            case .port:
                "Port \(ProtocolV1.port) could not be opened. Is another copy of Mac Media Center running?"
            }
        }
    }

    private func start() async {
        Self.raiseOpenFileLimit()
        let identity: TLSIdentity
        let store: FilePairingStore
        let registry: ServiceRegistry
        let directory: URL
        do {
            directory = try Self.attempt(.dataDirectory) { try Self.dataDirectory() }
            identity = try Self.attempt(.identity) { try TLSIdentity.loadOrCreate(in: directory) }
            store = try Self.attempt(.pairings) { try FilePairingStore(directory: directory) }
            registry = try Self.attempt(.bundle) { try ServiceRegistry.bundled() }
        } catch {
            return fail(error as? StartFailure ?? .dataDirectory)
        }
        let settings = HomeSettings(defaults: .standard)
        // The device it signs in to Jellyfin as, made once
        // (docs/superpowers/specs/2026-12-10-jellyfin-sign-in-design.md).
        let jellyfinDeviceID = HomeSettings.jellyfinDeviceID(in: .standard)
        let jellyfinDevice = JellyfinDevice(id: jellyfinDeviceID, name: Self.computerName(), appVersion: Self.version)
        // A pairings file that exists but cannot be read holds pairings: the hub then turns Home Control away, and the
        // home screen says the pairings cannot be read, and offers a restart, rather than offering to pair again.
        let paired = try? store.hasPairings()
        let feed = HomeStateFeed(
            HomeState(
                language: settings.language ?? .preferred(from: Locale.preferredLanguages),
                clock: HomeClock(hourCycle: Locale.current.hourCycle), paired: paired ?? true,
                homeControl: .disconnected, nowPlaying: nil,
                // The region of the Mac's settings, as the app starts: some services show in theirs only
                // (docs/superpowers/specs/2026-12-21-ard-zdf-and-regions-design.md).
                apps: registry.tiles(
                    installedApps: Self.installedApps(of: registry), region: Locale.current.region?.identifier),
                address: HomeState.address(choosingFrom: NetworkInterface.current()), version: Self.version,
                fingerprint: identity.fingerprint, idleOff: settings.idleOff ?? HomeState.defaultIdleOff,
                storeFailed: paired == nil,
                // Until it has been finished once (docs/superpowers/specs/2026-12-10-first-run-setup-design.md).
                setup: settings.setupFinished ? nil : .start,
                // Where each service with a choice plays, as kept, if the registry still offers it.
                services: registry.choices(chosen: settings.engines)))
        let prompter = TVPairingPrompter(feed: feed, timeout: .seconds(60))
        let hub = ControlHub(name: Self.computerName(), version: Self.version, store: store, prompter: prompter)
        let host = HomeHost(
            hub: hub, feed: feed, registry: registry, prompter: prompter, reported: ReportedState(hub: hub),
            platform: platform(jellyfinDeviceID: jellyfinDeviceID), jellyfin: settings.jellyfin,
            jellyfinSignedIn: settings.jellyfinSignedIn, jellyfinDevice: jellyfinDevice,
            // Home Control's last rows, beside the pairings, for a warm start
            // (docs/superpowers/specs/2026-12-10-home-feed-part-2-design.md).
            feedCache: HomeFeedCache(directory: directory))
        jellyfinServer = settings.jellyfin
        jellyfinSignedIn = settings.jellyfinSignedIn
        jellyfinSurfaceID = registry.entries.first { $0.opens == .jellyfin }?.id
        // Every IPv4 interface, on protocol v1's fixed port. An instance handing over to launchd's may still hold it.
        let server = ControlServer(identity: identity, hub: hub)
        do {
            _ = try await server.start(retryingFor: .seconds(10))
        } catch {
            return fail(.port)
        }
        self.server = server
        running = Task { await host.run() }
        let safari = ServiceSurface.safariApplicationName()
        // Jellyfin's surface lays jellyfin-web out for a TV and gives it the MMC's device
        // (docs/superpowers/specs/2026-12-10-jellyfin-design.md).
        let jellyfinScripts: [String]
        do {
            jellyfinScripts = [try JellyfinWeb.setupScript(deviceId: jellyfinDeviceID)]
        } catch {
            Log.app.error("Jellyfin's setup script is missing from the app: jellyfin-web keeps its own layout")
            jellyfinScripts = []
        }
        // It also tells the host when playback starts in it: Home Control's comes to the front
        // (docs/superpowers/specs/2026-12-10-jellyfin-playback-design.md).
        let playbackScript: String?
        do {
            playbackScript = try JellyfinWeb.playbackScript()
        } catch {
            Log.app.error("Jellyfin's playback script is missing from the app: its playback stays where it is")
            playbackScript = nil
        }
        // A website outside the catalogue gets the remote's arrows and OK in the `web` surface, and a service whose terms
        // allow it in its own. The surface loads the script into no page on another catalogue website's host, nor on one
        // of a fixed list, and the script stops on them too
        // (docs/superpowers/specs/2026-12-13-generic-spatial-navigation-design.md).
        let navigation: SpatialNavigation.Script?
        do {
            navigation = try SpatialNavigation.Script(skipping: SpatialNavigation.skippedHosts(in: registry))
        } catch {
            // Missing from the app, or without its one place for the hosts: `SpatialNavigation.script(skipping:)`.
            Log.app.error("the navigation script for websites could not be built: websites get the native keys only")
            navigation = nil
        }
        let artwork = host.artwork
        let window = HomeWindow(
            feed: feed, onMessage: { message in host.received(message) },
            artwork: { token in await artwork.image(for: token) },
            makeSurface: { [weak self] id in
                let isJellyfin = registry.entry(id: id)?.opens == .jellyfin
                let surface = ServiceSurface(
                    id: id, store: ServiceSurface.store(for: id), applicationName: safari,
                    userScripts: isJellyfin ? jellyfinScripts : [], keptAlive: isJellyfin,
                    playbackScript: isJellyfin ? playbackScript : nil,
                    // No catalogue service's surface before its terms were read and allow it (D18).
                    navigation: SpatialNavigation.runs(in: id, registry: registry) ? navigation : nil)
                if isJellyfin {
                    surface.onLoad = { [weak self, weak surface] in
                        guard let surface else { return }
                        Task { await self?.checkJellyfinPage(surface) }
                    }
                    surface.onPlaybackStart = {
                        Log.pages.info("playback started in \(id, privacy: .public)")
                        host.surfaceStartedPlaying(id)
                    }
                }
                return surface
            })
        // A TV switched off and on with its own remote shows the Mac nothing but this, where it drops its link while
        // off: a pairing prompt open meanwhile arms again.
        window.onScreensChanged = { host.screensChanged() }
        self.window = window
        if let kept = pendingKeepAlive {
            pendingKeepAlive = nil
            window.keepAlive(kept.id, link: kept.link, load: kept.load)
        }
        window.show()
        NSApp.activate()
        // The local remote (D16): the Mac's keys and a keyboard-class remote's, a game controller, the media keys.
        self.host = host
        keys.start { command in host.key(command, from: .keyboard) }
        controllers.start { command in host.key(command, from: .controller) }
        controllers.onHomeHeld { [weak self] in self?.goHome(from: .controller) }
        mediaKeys.start { command in host.key(command, from: .mediaKeys) }
        power.start { [weak self] asleep in
            Log.host.info("the display \(asleep ? "slept" : "woke", privacy: .public)")
            host.displayChanged(asleep: asleep)
            Task { await self?.screenChanged(off: asleep) }
        }
        // An update's new app starts while the display sleeps, as the old one left it.
        let displayAsleep = CGDisplayIsAsleep(CGMainDisplayID()) != 0
        if displayAsleep {
            host.displayChanged(asleep: true)
        }
        // The updater is told too, so that the next update installs at a check while the screen stays off.
        updater = Updater(screenOff: displayAsleep) { [weak self] in await self?.frontIsPlaying() ?? false }
        updater?.start()
        // Now playing: the page's title and WebKit's playback state, once a second; the host tells Home Control only
        // what changed (docs/superpowers/specs/2026-12-09-now-playing-design.md).
        reading = Task { [weak self] in
            while !Task.isCancelled {
                try? await cancellableSleep(for: .seconds(1))
                guard let app = self else { return }
                if let media = await app.window?.front?.media() {
                    host.surfaceMedia(media)
                }
            }
        }
        Log.app.info("listening on port \(ProtocolV1.port, privacy: .public)")
    }

    /// What this app does its own way: keys go to the page they are for, or to the surface in front as native keys;
    /// the surfaces come to the front; the display sleeps and wakes, and the volume keys set the output's volume;
    /// settings are kept; everything is logged without links. `jellyfinDeviceID`: the device the MMC signs in to
    /// Jellyfin as.
    private func platform(jellyfinDeviceID: String) -> HomeHost.Platform {
        HomeHost.Platform(
            deliverKey: { [weak self] target, message in
                // The main queue keeps a page's keys in order with its states.
                let app = self
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { app?.window?.view(for: target).deliver(message) }
                }
            },
            display: { [power, weak self] action in
                Log.host.info("display \(action.rawValue, privacy: .public)")
                await power.perform(action)
                await self?.screenChanged(off: action == .sleep)
            },
            isPlaying: { [weak self] in
                let app = self
                return await app?.frontIsPlaying() ?? false
            },
            outputVolume: { MacOutputVolume.current() },
            setOutputVolume: { volume in MacOutputVolume.set(volume) },
            serviceKey: { [weak self] command, isRepeat in
                // In order with what the surfaces are shown, which also goes through the main queue.
                let app = self
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { app?.window?.press(command, isRepeat: isRepeat) }
                }
            },
            back: { [weak self] in
                guard let app = self else { return false }
                return await app.backInFront()
            },
            pointer: { [weak self] action in
                Log.host.debug("\(action.description, privacy: .public)")
                // In order with the surfaces' keys and what is in front, which also go through the main queue.
                let app = self
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { app?.window?.pointer(action) }
                }
            },
            report: { [weak self] event in
                HomeSettings.save(event, to: .standard)
                Log.host.info("\(event.description, privacy: .public)")
                switch event {
                case .front(let front):
                    let app = self
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated { app?.show(front) }
                    }
                case .reload(let surface):
                    // Before it comes to the front, which also goes through the main queue.
                    let app = self
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated { app?.window?.discard(surface) }
                    }
                case .pause(let surface):
                    // In order with what is in front, which also goes through the main queue.
                    let app = self
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated { _ = app?.window?.pause(surface) }
                    }
                case .keyboard(let action, _):
                    // In the order typed: the main queue is serial.
                    let app = self
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated { app?.window?.type(action) }
                    }
                case .restart:
                    let app = self
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated { app?.restart() }
                    }
                case .hub(.jellyfin(let server)):
                    let app = self
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated { app?.jellyfinServer = server }
                    }
                case .jellyfinSignedIn(let record, _):
                    let app = self
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated { app?.jellyfinSignedIn = record }
                    }
                case .jellyfinSignedOut:
                    let app = self
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated { app?.jellyfinSignedIn = nil }
                    }
                case .keepAlive(let id, let link, let load):
                    let app = self
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated { app?.keepAlive(id, link: link, load: load) }
                    }
                case .setupFinished(let startAtLogin):
                    // Kept as finished above, before the app may quit to hand over to launchd.
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            if StartAtLogin.apply(startAtLogin) { MacApp.quit() }
                        }
                    }
                default:
                    break
                }
            },
            setupChecks: { await MacChecks.read() },
            address: { HomeState.address(choosingFrom: NetworkInterface.current()) },
            jellyfinSignIn: { [weak self] server, credentials in
                await self?.signInJellyfinPage(server, credentials)
            },
            jellyfinPageUsable: { [weak self] server, signedIn in
                let app = self
                return await app?.isJellyfinPageUsable(server, signedIn, deviceID: jellyfinDeviceID) ?? true
            },
            isFullScreen: { [weak self] in
                let app = self
                return await app?.isCoveredByFullScreen() ?? false
            },
            leaveFullScreen: { [weak self] in
                await self?.leaveFullScreen()
            })
    }

    /// Keeps the surface `id` alive, hidden unless it is in front; until the window is made, it waits for it.
    private func keepAlive(_ id: String, link: String, load: Bool) {
        let loading = load ? ", loading its start page" : ""
        Log.pages.info("keeping \(id, privacy: .public) alive\(loading, privacy: .public)")
        guard let window else {
            pendingKeepAlive = (id, link, load)
            return
        }
        window.keepAlive(id, link: link, load: load)
    }

    // MARK: Jellyfin's sign-in (docs/superpowers/specs/2026-12-10-jellyfin-sign-in-design.md)

    /// Writes the credentials into jellyfin-web's storage and loads it again, signed in. The page must be on the
    /// server: its storage is the server's. The token is never logged.
    private func signInJellyfinPage(_ server: JellyfinServer, _ credentials: JellyfinCredentials) async {
        guard let id = jellyfinSurfaceID, let surface = window?.surface(id: id) else {
            return Log.pages.error("no Jellyfin surface to sign in")
        }
        guard let url = surface.webView.url?.absoluteString, JellyfinWeb.isOn(url, server: server) else {
            return Log.pages.error("the Jellyfin surface is not on the server: not signed in")
        }
        do {
            let written = try await surface.callFunction(
                try JellyfinWeb.signInScript(),
                arguments: ["entry": JellyfinWeb.credentialsEntry(server: server, credentials: credentials)],
                call: "entry")
            guard written as? Bool == true else { return Log.pages.error("jellyfin-web's storage took no sign-in") }
        } catch {
            return Log.pages.error("jellyfin-web could not be signed in")
        }
        // Before the page loads again, so that its check finds this sign-in.
        jellyfinSignedIn = JellyfinSignedIn(serverId: credentials.serverId, userId: credentials.userId)
        surface.load(JellyfinWeb.start(on: server))
        Log.pages.info("jellyfin-web signed in")
    }

    /// After jellyfin-web loaded: if the page on the server no longer holds the sign-in, as when someone signed out in
    /// it, the host forgets it and signs in again.
    private func checkJellyfinPage(_ surface: ServiceSurface) async {
        guard let server = jellyfinServer, let record = jellyfinSignedIn, record.matches(server),
            let url = surface.webView.url?.absoluteString, JellyfinWeb.isOn(url, server: server)
        else { return }
        let holds = try? await surface.callFunction(
            try JellyfinWeb.signedInScript(), arguments: ["serverId": record.serverId, "userId": record.userId],
            call: "serverId, userId")
        guard holds as? Bool == false else { return }
        Log.pages.info("jellyfin-web holds no sign-in")
        await host?.jellyfinPageSignedOut()
    }

    /// Whether the Jellyfin page can be shown as it was left (`JellyfinPageCheck.check`); the host has one that cannot
    /// loaded afresh. Without a surface there is nothing to ask, and it is loaded as it comes to the front.
    private func isJellyfinPageUsable(
        _ server: JellyfinServer, _ signedIn: JellyfinSignedIn?, deviceID: String
    ) async -> Bool {
        guard let id = jellyfinSurfaceID, let surface = window?.surface(id: id) else { return true }
        let finding = await JellyfinPageCheck.check(
            surface.page, server: server, signedIn: signedIn, deviceID: deviceID
        ) { question in
            await surface.answer(to: question)
        }
        Log.pages.info("the Jellyfin page: \(finding.reason, privacy: .public)")
        return finding.isUsable
    }

    /// Shows what is in front: a surface or the home screen in the window, or another app by handoff, which opens it
    /// and makes the controllers' held Home button and the remote's Home key take the screen back.
    private func show(_ front: Front) {
        window?.show(front)
        switch front {
        case .handoff(_, let link, let app):
            handingOver = true
            handoff.begin(link: link, app: app)
            controllers.handoff = true
            if !homeHotKey.register() {
                Log.app.error("the Home key could not be registered: only Home Control and the controller come back")
            }
        case .home, .surface:
            if handingOver {
                handingOver = false
                handoff.takeBack()
                controllers.handoff = false
                homeHotKey.unregister()
            }
        }
        // The Now Playing app gets the media keys: `playing` over a service, `paused` elsewhere.
        if case .surface = front {
            mediaKeys.showAs(playing: true)
        } else {
            mediaKeys.showAs(playing: false)
        }
    }

    /// HOME, as the remote's Home key (`keyboard`) or the controller's held Home button sends it during a handoff.
    private func goHome(from source: KeySource) {
        host?.key(KeyCommand(key: "HOME", press: .short), from: source)
    }

    /// Tells the updater: an update installs while the screen is off.
    private func screenChanged(off: Bool) async {
        await updater?.screenChanged(off: off)
    }

    /// Whether media plays in the surface in front.
    private func frontIsPlaying() async -> Bool {
        await window?.frontIsPlaying() ?? false
    }

    /// Back in the surface in front: false if there is none, or it has nothing to go back to.
    private func backInFront() -> Bool {
        window?.front?.back() ?? false
    }

    /// Whether a surface's player in full screen covers the window, and a pairing prompt in the overlay with it.
    private func isCoveredByFullScreen() -> Bool {
        window?.isCoveredByFullScreen ?? false
    }

    /// Takes the surfaces' players out of full screen, so that a pairing prompt can be seen.
    private func leaveFullScreen() async {
        await window?.leaveFullScreen()
    }

    /// `body`'s value, or `failure` if it throws.
    private static func attempt<Value>(_ failure: StartFailure, _ body: () throws -> Value) throws -> Value {
        do {
            return try body()
        } catch {
            throw failure
        }
    }

    /// Raises the soft limit on open files before the server binds
    /// (docs/superpowers/specs/2026-12-09-mac-app-hardening-design.md): a GUI app's is often 256. The app runs either
    /// way. Returns the limits now, nil if they could not be raised.
    @discardableResult
    static func raiseOpenFileLimit() -> OpenFileLimit.Limits? {
        do {
            let limits = try OpenFileLimit.raise()
            Log.app.info("open files: up to \(limits.soft, privacy: .public)")
            return limits
        } catch {
            Log.app.error("the open-file limit could not be raised: errno \(error.errno, privacy: .public)")
            return nil
        }
    }

    // MARK: Restarting

    /// The restart Settings offers while the pairings cannot be read: a script opens the app again once it has quit,
    /// then the app quits as Cmd-Q would, so Home Control sees its connection close. Only an app bundle can be opened
    /// again; a development build run from its folder logs why it does not restart.
    private func restart() {
        guard
            let arguments = Self.relaunchArguments(
                app: Bundle.main.bundleURL, pid: ProcessInfo.processInfo.processIdentifier)
        else {
            return Log.app.error("cannot restart: not running from an app bundle")
        }
        let script = Process()
        script.executableURL = URL(fileURLWithPath: "/bin/sh")
        script.arguments = arguments
        do {
            try script.run()
        } catch {
            return Log.app.error("cannot restart: the relaunch script did not start")
        }
        Log.app.info("restarting: quitting")
        Self.quit()
    }

    /// The arguments for `/bin/sh` that open `app` again once the process `pid` has quit (`RelaunchScript`); nil unless
    /// `app` is an app bundle.
    static func relaunchArguments(app: URL, pid: Int32) -> [String]? {
        guard app.pathExtension == "app" else { return nil }
        return RelaunchScript.arguments(pid: pid, app: app.path, opener: "/usr/bin/open")
    }

    private func fail(_ failure: StartFailure) {
        Log.app.error("could not start: \(failure.reason, privacy: .public)")
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = "Mac Media Center could not start"
        alert.informativeText = failure.reason
        alert.addButton(withTitle: "Quit")
        alert.runModal()
        NSApp.terminate(nil)
    }

    // MARK: The Mac

    /// `~/Library/Application Support/Mac Media Center/`, readable by this user only.
    static func dataDirectory() throws -> URL {
        let support = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let directory = support.appendingPathComponent("Mac Media Center", isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return directory
    }

    /// The bundle identifiers of the registry's apps that are installed on this Mac.
    static func installedApps(of registry: ServiceRegistry) -> Set<String> {
        Set(
            registry.entries.compactMap(\.requiresApp).filter {
                NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil
            })
    }

    /// The Mac's computer name, which the owner knows it by, for Home Control to show.
    static func computerName() -> String {
        guard let name = SCDynamicStoreCopyComputerName(nil, nil) else { return "Mac Media Center" }
        return name as String
    }

    /// Only Quit (⌘Q): hidden with the menu bar, its key equivalent still works.
    static func mainMenu() -> NSMenu {
        let appMenu = NSMenu()
        appMenu.addItem(
            NSMenuItem(
                title: "Quit Mac Media Center", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        let appItem = NSMenuItem()
        appItem.submenu = appMenu
        let menu = NSMenu()
        menu.addItem(appItem)
        return menu
    }
}
