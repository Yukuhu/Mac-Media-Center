import Foundation
import Testing

@testable import MMCHome

/// The pointer's motion (docs/superpowers/specs/2026-12-09-pointer-mode-design.md).
@Suite struct PointerTests {
    @Test func aPressMovesItAStepAndAHeldArrowFaster() {
        let center = HomePointer.center
        #expect(PointerMotion.move(center, .right, isRepeat: false) == .init(pointer: .init(x: 0.52, y: 0.5)))
        #expect(PointerMotion.move(center, .left, isRepeat: true) == .init(pointer: .init(x: 0.465, y: 0.5)))
        // Up and down go as far as left and right on a 16:9 screen.
        #expect(PointerMotion.move(center, .down, isRepeat: false) == .init(pointer: .init(x: 0.5, y: 0.5356)))
        #expect(PointerMotion.move(center, .up, isRepeat: true) == .init(pointer: .init(x: 0.5, y: 0.4378)))
        // Anything else does not move it.
        for command: RemoteCommand in [.ok, .back, .playPause, .pointerToggle] {
            #expect(PointerMotion.move(center, command, isRepeat: false) == nil, "\(command)")
        }
    }

    @Test func itStopsAtTheEdgesAndPushingAgainstOneScrolls() {
        // Near the edge: it stops at it.
        #expect(
            PointerMotion.move(.init(x: 0.99, y: 0.5), .right, isRepeat: false) == .init(pointer: .init(x: 1, y: 0.5)))
        #expect(
            PointerMotion.move(.init(x: 0.5, y: 0.01), .up, isRepeat: false) == .init(pointer: .init(x: 0.5, y: 0)))
        // At the edge: it stays, and the page scrolls that way.
        #expect(
            PointerMotion.move(.init(x: 1, y: 0.5), .right, isRepeat: true)
                == .init(pointer: .init(x: 1, y: 0.5), scroll: .init(dx: 1, dy: 0)))
        #expect(
            PointerMotion.move(.init(x: 0.3, y: 1), .down, isRepeat: false)
                == .init(pointer: .init(x: 0.3, y: 1), scroll: .init(dx: 0, dy: 1)))
        #expect(
            PointerMotion.move(.init(x: 0, y: 0), .up, isRepeat: false)
                == .init(pointer: .init(x: 0, y: 0), scroll: .init(dx: 0, dy: -1)))
        // At one edge, moving along it does not scroll.
        #expect(
            PointerMotion.move(.init(x: 0, y: 0.5), .down, isRepeat: false) == .init(pointer: .init(x: 0, y: 0.5356)))
    }

    @Test func aPointerActionDescribesItselfWithoutMore() {
        #expect(PointerAction.show(.center).description == "pointer show")
        #expect(PointerAction.scroll(dx: 0, dy: 1, at: .center).description == "pointer scroll")
    }
}
