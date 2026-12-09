import Foundation
import GameController
import MMCHome
import MMCProtocol

/// Game controllers as the local remote (D16; docs/superpowers/specs/2026-12-09-local-remote-design.md): each
/// extended gamepad's buttons, D-pad and left stick become remote keys (`ControllerKeys`), while the MMC is the active
/// app. While another app is in front by handoff (docs/superpowers/specs/2026-12-09-steam-handoff-design.md), they are
/// read in the background, every control is that app's, and holding the Home button for a second takes the screen
/// back.
@MainActor
public final class GameControllers {
    /// How long the Home button is held, during a handoff, to take the screen back.
    static let homeHold: Duration = .seconds(1)

    private var keys: [ObjectIdentifier: ControllerKeys] = [:]
    private var observers: [any NSObjectProtocol] = []
    private var handle: (@MainActor @Sendable (KeyCommand) -> Void)?
    private var homeHeld: (@MainActor () -> Void)?
    private var holding: Task<Void, Never>?

    /// While another app is in front: the controllers are read in the background, and only a held Home button counts.
    public var handoff = false {
        didSet {
            GCController.shouldMonitorBackgroundEvents = handoff
            holding?.cancel()
            holding = nil
            // What was held before belongs to no one now.
            keys = keys.mapValues { _ in ControllerKeys() }
        }
    }

    /// Whether a Home button is being held during a handoff, for tests.
    var isTimingHomeHold: Bool { holding != nil }

    public init() {}

    /// During a handoff, `action` runs when a Home button has been held for `homeHold`.
    public func onHomeHeld(_ action: @escaping @MainActor () -> Void) {
        homeHeld = action
    }

    /// Reads every controller connected now or later; `handle` gets each key for the router.
    public func start(handle: @escaping @MainActor @Sendable (KeyCommand) -> Void) {
        stop()
        self.handle = handle
        GCController.shouldMonitorBackgroundEvents = false
        let center = NotificationCenter.default
        let connected = center.addObserver(forName: .GCControllerDidConnect, object: nil, queue: .main) {
            [weak self] _ in
            MainActor.assumeIsolated { self?.attachNew() }
        }
        let disconnected = center.addObserver(forName: .GCControllerDidDisconnect, object: nil, queue: .main) {
            [weak self] _ in
            MainActor.assumeIsolated { self?.forgetGone() }
        }
        observers = [connected, disconnected]
        attachNew()
    }

    public func stop() {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        observers = []
        keys = [:]
        handle = nil
    }

    /// Reads each connected controller that is not read yet.
    private func attachNew() {
        for controller in GCController.controllers() where keys[ObjectIdentifier(controller)] == nil {
            attach(controller)
        }
    }

    /// Forgets what the controllers that went away held.
    private func forgetGone() {
        let connected = Set(GCController.controllers().map { ObjectIdentifier($0) })
        keys = keys.filter { connected.contains($0.key) }
    }

    /// Reads `controller`, if it has the extended gamepad profile. Its handlers run on its handler queue, the main
    /// queue unless it is changed.
    func attach(_ controller: GCController) {
        guard let gamepad = controller.extendedGamepad else { return }
        let id = ObjectIdentifier(controller)
        keys[id] = ControllerKeys()
        // The Home button is the MMC's, not the system's game overlay's.
        gamepad.buttonHome?.preferredSystemGestureState = .disabled
        let buttons: [(GCControllerButtonInput?, ControllerKeys.Button)] = [
            (gamepad.buttonA, .a), (gamepad.buttonB, .b), (gamepad.buttonX, .x), (gamepad.buttonY, .y),
            (gamepad.buttonMenu, .menu), (gamepad.buttonOptions, .view), (gamepad.buttonHome, .home),
            (gamepad.leftShoulder, .leftShoulder), (gamepad.rightShoulder, .rightShoulder),
            (gamepad.leftTrigger, .leftTrigger), (gamepad.rightTrigger, .rightTrigger),
            (gamepad.dpad.up, .up), (gamepad.dpad.down, .down), (gamepad.dpad.left, .left),
            (gamepad.dpad.right, .right),
        ]
        for (input, button) in buttons {
            input?.pressedChangedHandler = { [weak self] _, _, pressed in
                MainActor.assumeIsolated { self?.press(button, pressed: pressed, on: id) }
            }
        }
        gamepad.leftThumbstick.valueChangedHandler = { [weak self] _, x, y in
            MainActor.assumeIsolated { self?.stick(x: Double(x), y: Double(y), on: id) }
        }
    }

    /// A button of the controller `id` went down or up: what its handler calls.
    func press(_ button: ControllerKeys.Button, pressed: Bool, on id: ObjectIdentifier) {
        guard handoff else { return send(keys[id]?.button(button, pressed: pressed) ?? []) }
        // A short press of Home is the other app's (Steam opens its menu with it); only a held one takes the screen
        // back.
        guard button == .home else { return }
        holding?.cancel()
        holding = nil
        guard pressed else { return }
        holding = Task { [weak self] in
            guard (try? await cancellableSleep(for: Self.homeHold)) != nil, let controllers = self else { return }
            controllers.holding = nil
            controllers.homeHeld?()
        }
    }

    private func stick(x: Double, y: Double, on id: ObjectIdentifier) {
        guard !handoff else { return }
        send(keys[id]?.stick(x: x, y: y) ?? [])
    }

    private func send(_ commands: [KeyCommand]) {
        for command in commands {
            handle?(command)
        }
    }
}
