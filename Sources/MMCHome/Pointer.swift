import Foundation

/// Where the pointer is (`docs/superpowers/specs/2026-12-09-pointer-mode-design.md`): shares of the screen from its
/// top left, each from 0 to 1.
public struct HomePointer: Sendable, Equatable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    /// Where pointer mode starts.
    public static let center = HomePointer(x: 0.5, y: 0.5)
}

/// What the host does with the pointer in the surface in front.
public enum PointerAction: Sendable, Equatable {
    /// Pointer mode is on, the pointer here.
    case show(HomePointer)
    /// The pointer moved here: the page sees the mouse move.
    case move(HomePointer)
    /// OK: a click here.
    case click(HomePointer)
    /// An arrow pushed against an edge: the page scrolls one step that way, each of `dx` and `dy` -1, 0 or 1.
    case scroll(dx: Int, dy: Int, at: HomePointer)
    /// Pointer mode is off.
    case hide
}

extension PointerAction: CustomStringConvertible {
    /// For logs: the action only.
    public var description: String {
        switch self {
        case .show: "pointer show"
        case .move: "pointer move"
        case .click: "pointer click"
        case .scroll: "pointer scroll"
        case .hide: "pointer hide"
        }
    }
}

/// How the arrows move the pointer.
public enum PointerMotion {
    /// One press moves the pointer this share of the screen's width.
    public static let step = 0.02
    /// Each repeat of a held arrow moves it this far: about a third of the screen per second.
    public static let repeatStep = 0.035
    /// Up and down go as far as left and right on a 16:9 screen.
    static let aspect = 16.0 / 9.0

    public struct Move: Sendable, Equatable {
        public var pointer: HomePointer
        /// Set when the arrow pushed against an edge the pointer was already at.
        public var scroll: Scroll?

        public init(pointer: HomePointer, scroll: Scroll? = nil) {
            self.pointer = pointer
            self.scroll = scroll
        }
    }

    public struct Scroll: Sendable, Equatable {
        public var dx: Int
        public var dy: Int

        public init(dx: Int, dy: Int) {
            self.dx = dx
            self.dy = dy
        }
    }

    /// Where an arrow takes the pointer: a step that way, stopping at the edges; at an edge already, the pointer stays
    /// and the page scrolls. Nil for a command that is no arrow.
    public static func move(_ pointer: HomePointer, _ command: RemoteCommand, isRepeat: Bool) -> Move? {
        let direction: (x: Int, y: Int)
        switch command {
        case .left: direction = (-1, 0)
        case .right: direction = (1, 0)
        case .up: direction = (0, -1)
        case .down: direction = (0, 1)
        default: return nil
        }
        let atEdge =
            (direction.x == -1 && pointer.x <= 0) || (direction.x == 1 && pointer.x >= 1)
            || (direction.y == -1 && pointer.y <= 0) || (direction.y == 1 && pointer.y >= 1)
        if atEdge { return Move(pointer: pointer, scroll: Scroll(dx: direction.x, dy: direction.y)) }
        let distance = isRepeat ? repeatStep : step
        return Move(
            pointer: HomePointer(
                x: place(pointer.x + Double(direction.x) * distance),
                y: place(pointer.y + Double(direction.y) * distance * aspect)))
    }

    /// A share of the screen, kept within it, to four places.
    private static func place(_ share: Double) -> Double {
        (min(max(share, 0), 1) * 10_000).rounded() / 10_000
    }
}
