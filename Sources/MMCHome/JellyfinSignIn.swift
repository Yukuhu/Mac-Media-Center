import Foundation
import MMCProtocol
import Synchronization

// Signing jellyfin-web in through Home Control (docs/superpowers/specs/2026-12-10-jellyfin-sign-in-design.md).

/// Why a sign-in needs a person, or failed.
public enum JellyfinSignInReason: String, Sendable, Equatable, CaseIterable {
    /// Home Control has no Jellyfin credential.
    case notSignedIn
    /// Jellyfin refused Home Control's credential for approving codes.
    case approvalUnsupported
    /// The Jellyfin server did not answer, Home Control or the MMC.
    case unreachable
    /// The code expired before anyone approved it.
    case expired
    /// Jellyfin signed in another user than Home Control's.
    case otherUser
    /// Home Control did not answer in time, or is not connected.
    case noAnswer
    /// Quick Connect is turned off on the Jellyfin server.
    case quickConnectOff
    /// Anything else.
    case failed

    init(_ failure: QuickConnectFailure) {
        self =
            switch failure {
            case .notSignedIn: .notSignedIn
            case .unreachable: .unreachable
            case .expired: .expired
            case .approvalUnsupported: .approvalUnsupported
            case .failed: .failed
            }
    }

    init(_ error: JellyfinAPIError) {
        self =
            switch error {
            case .unreachable: .unreachable
            case .expired: .expired
            case .refused(let status) where status == 401 || status == 403: .quickConnectOff
            case .refused, .unreadable: .failed
            }
    }
}

/// The card the overlay shows above the Jellyfin surface while a sign-in runs.
public struct JellyfinSignInCard: Sendable, Equatable, CustomStringConvertible {
    public enum Step: String, Sendable, Equatable, CaseIterable {
        /// Asking Jellyfin for a code, or once more to sign in with one that is approved.
        case starting
        /// Home Control is approving the code.
        case waiting
        /// Home Control could not: a person approves the code in another Jellyfin app.
        case approveElsewhere
        /// The sign-in ended without signing in; OK tries again.
        case failed
    }

    public var step: Step
    /// The code, shown on the TV while it can still be approved.
    public var code: String?
    public var reason: JellyfinSignInReason?

    public init(step: Step, code: String? = nil, reason: JellyfinSignInReason? = nil) {
        self.step = step
        self.code = code
        self.reason = reason
    }

    /// Without the code, which is a secret while it lives: for logs.
    public var description: String {
        "JellyfinSignInCard(step: \(step.rawValue)\(reason.map { ", reason: \($0.rawValue)" } ?? ""))"
    }
}

/// The server and user the MMC is signed in as, as Jellyfin writes their ids; never the token.
public struct JellyfinSignedIn: Sendable, Equatable {
    public var serverId: String
    public var userId: String

    public init(serverId: String, userId: String) {
        self.serverId = serverId
        self.userId = userId
    }

    /// Whether this is the server and user `server` names.
    public func matches(_ server: JellyfinServer) -> Bool {
        JellyfinV1.sameID(serverId, server.serverId) && JellyfinV1.sameID(userId, server.userId)
    }
}

/// The sign-in the host keeps, shared with the sign-in's hooks.
final class JellyfinSignInRecord: Sendable {
    private let state: Mutex<JellyfinSignedIn?>

    init(_ value: JellyfinSignedIn?) {
        state = Mutex(value)
    }

    var value: JellyfinSignedIn? {
        get { state.withLock { $0 } }
        set { state.withLock { $0 = newValue } }
    }

    /// Forgets the sign-in; whether there was one.
    func forget() -> Bool {
        state.withLock { value in
            defer { value = nil }
            return value != nil
        }
    }
}

/// How often and how long a sign-in asks.
public struct JellyfinSignInTiming: Sendable, Equatable {
    /// Between two questions to Jellyfin whether the code is approved, and before a request that failed is sent again.
    public var poll: Duration
    /// How long a code may wait for its approval.
    public var limit: Duration
    /// How long Home Control may take to answer before the card says to approve elsewhere.
    public var homeControlAnswer: Duration
    /// How long requests may go on failing, from the first that did, before the sign-in fails. The request for a code
    /// is not one of them: when it fails, nothing is lost yet, and the sign-in fails at once.
    public var outage: Duration

    public init(poll: Duration, limit: Duration, homeControlAnswer: Duration, outage: Duration = .seconds(30)) {
        self.poll = poll
        self.limit = limit
        self.homeControlAnswer = homeControlAnswer
        self.outage = outage
    }

    /// Within an `outage` of 30 s, Wi-Fi has connected again and a reverse proxy has restarted. On a server that is
    /// gone for longer no one can approve the code either, so the TV stops showing it then, not after its 5 minutes.
    public static let standard = JellyfinSignInTiming(
        poll: .seconds(2), limit: .seconds(300), homeControlAnswer: .seconds(15))
}

/// Runs one sign-in at a time: asks Jellyfin for a code, Home Control to approve it, and Jellyfin whether it was,
/// then signs in, checks the user, and hands the credentials on.
actor JellyfinSignInRunner {
    struct Hooks: Sendable {
        /// The card to show, or none.
        var card: @Sendable (JellyfinSignInCard?) -> Void
        /// Sends `jellyfinQuickConnect`; false if Home Control cannot be asked.
        var requestApproval: @Sendable (_ id: Int, _ code: String) async -> Bool
        /// The sign-in succeeded as Home Control's user.
        var signedIn: @Sendable (JellyfinServer, JellyfinCredentials) async -> Void
    }

    private let api: any JellyfinAPI
    private let device: JellyfinDevice
    private let timing: JellyfinSignInTiming
    private let sleep: @Sendable (Duration) async throws -> Void
    private let now: @Sendable () -> Duration
    private let hooks: Hooks
    /// Internal so that a test can wait for the end of a sign-in that was stopped.
    private(set) var task: Task<Void, Never>?
    /// The request Home Control was asked about, and its code, while the sign-in waits for an approval.
    private var asked: (id: Int, code: String)?
    private var homeControlAnswered = false
    private var nextRequest = 1
    private var card: JellyfinSignInCard?

    /// `now` is a monotonic clock, as time since some start; tests pass their own.
    init(
        api: any JellyfinAPI, device: JellyfinDevice, timing: JellyfinSignInTiming,
        sleep: @escaping @Sendable (Duration) async throws -> Void, now: (@Sendable () -> Duration)? = nil, hooks: Hooks
    ) {
        self.api = api
        self.device = device
        self.timing = timing
        self.sleep = sleep
        if let now {
            self.now = now
        } else {
            let clock = ContinuousClock()
            let start = clock.now
            self.now = { clock.now - start }
        }
        self.hooks = hooks
    }

    /// Starts signing in to `server` unless a sign-in runs, and says whether it started one. One step on the actor:
    /// two callers that asked whether one runs and then started one, as when the Jellyfin surface opens just as Home
    /// Control names its server, could both start, and the second ended the first after it had taken a code that Home
    /// Control never saw.
    @discardableResult
    func startUnlessRunning(_ server: JellyfinServer) -> Bool {
        guard task == nil else { return false }
        start(server)
        return true
    }

    /// Starts signing in to `server`, ending any sign-in that runs.
    func start(_ server: JellyfinServer) {
        stop()
        task = Task { await self.run(server) }
    }

    /// Ends the sign-in, if one runs, and closes the card.
    func stop() {
        task?.cancel()
        task = nil
        asked = nil
        show(nil)
    }

    /// Home Control's answer to `jellyfinQuickConnect`. An approval needs nothing: Jellyfin says so too. A failure
    /// leaves the code to be approved elsewhere.
    func received(_ result: QuickConnectResult) {
        guard let asked, asked.id == result.id else { return }
        homeControlAnswered = true
        guard let failure = result.failure else { return }
        show(JellyfinSignInCard(step: .approveElsewhere, code: asked.code, reason: JellyfinSignInReason(failure)))
    }

    private func show(_ card: JellyfinSignInCard?) {
        guard card != self.card else { return }
        self.card = card
        hooks.card(card)
    }

    private func run(_ server: JellyfinServer) async {
        defer { if !Task.isCancelled { task = nil } }
        show(JellyfinSignInCard(step: .starting))
        do throws(JellyfinAPIError) {
            let start = try await api.initiateQuickConnect(on: server, as: device)
            guard !Task.isCancelled else { return }
            let id = nextRequest
            nextRequest += 1
            asked = (id, start.code)
            homeControlAnswered = false
            show(JellyfinSignInCard(step: .waiting, code: start.code))
            if await !hooks.requestApproval(id, start.code), !Task.isCancelled {
                show(JellyfinSignInCard(step: .approveElsewhere, code: start.code, reason: .noAnswer))
            }
            let signedIn = try await credentials(for: start, on: server)
            guard let credentials = signedIn, !Task.isCancelled else { return }
            // Only Home Control's user: another user's token is dropped here, never handed on.
            guard JellyfinV1.sameID(credentials.userId, server.userId) else {
                return show(JellyfinSignInCard(step: .failed, reason: .otherUser))
            }
            await hooks.signedIn(server, credentials)
            guard !Task.isCancelled else { return }
            show(nil)
        } catch {
            guard !Task.isCancelled else { return }
            asked = nil
            show(JellyfinSignInCard(step: .failed, reason: JellyfinSignInReason(error)))
        }
    }

    /// Asks Jellyfin until the code is approved, then signs in with it. Nil when the sign-in is stopped; throws
    /// `expired` when the limit passes without an approval.
    ///
    /// A request that fails in a way that may pass is sent again: the code is still good, and may be approved
    /// meanwhile; once it is, Jellyfin gives the same sign-in however often it is asked for it. Such a failure is
    /// thrown once the requests have done nothing but fail for the `outage` time.
    private func credentials(for start: QuickConnectStart, on server: JellyfinServer) async throws(JellyfinAPIError)
        -> JellyfinCredentials?
    {
        let began = now()
        var approved = false
        /// When the first of the failures since Jellyfin's last answer came.
        var failingSince: Duration?
        while true {
            do {
                if !approved {
                    approved = try await api.isQuickConnectApproved(secret: start.secret, on: server, as: device)
                    failingSince = nil
                    if Task.isCancelled { return nil }
                }
                if approved {
                    // What Home Control still says of the code no longer matters.
                    asked = nil
                    return try await api.signIn(secret: start.secret, on: server, as: device)
                }
            } catch {
                let time = now()
                let since = failingSince ?? time
                guard error.mayPass, time - since < timing.outage else { throw error }
                failingSince = since
            }
            if Task.isCancelled { return nil }
            if approved {
                // Until the request to sign in is answered, no card asks for the approval that was given.
                show(JellyfinSignInCard(step: .starting))
            } else {
                let waited = now() - began
                if waited >= timing.limit { throw .expired }
                if !homeControlAnswered, waited >= timing.homeControlAnswer, card?.step == .waiting {
                    show(JellyfinSignInCard(step: .approveElsewhere, code: start.code, reason: .noAnswer))
                }
            }
            do {
                try await sleep(timing.poll)
            } catch {
                return nil
            }
            if Task.isCancelled { return nil }
        }
    }
}
