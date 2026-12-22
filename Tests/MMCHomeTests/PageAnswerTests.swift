import Testing

@testable import MMCHome

/// Asking about a page that may hang (docs/superpowers/specs/2026-12-09-power-display-volume-design.md, W14).
@Suite struct PageAnswerTests {
    @Test func anAnswerInTimeIsTheAnswer() async {
        let playback = await PageAnswer.within(.seconds(5)) { SurfacePlayback.playing }
        #expect(playback == .some(.playing))
        // What the page has not got is an answer too, and no late one.
        let nothing = await PageAnswer.within(.seconds(5)) { SurfacePlayback.none }
        #expect(nothing == .some(SurfacePlayback.none))
    }

    @Test func aPageThatHangsHoldsNobodyUpAndItsLateAnswerIsDropped() async throws {
        let page = ManualSleeper(cancellable: false)
        let heard = Watched(false)
        let playback = await PageAnswer.within(.milliseconds(20)) {
            try? await page.sleep(for: .zero)
            heard.update { $0 = true }
            return SurfacePlayback.playing
        }
        #expect(playback == nil)
        #expect(!heard.value)
        _ = try await page.advance()
        try await heard.wait(for: "the late answer") { $0 }
        let next = await PageAnswer.within(.seconds(5)) { SurfacePlayback.paused }
        #expect(next == .some(.paused))
    }
}
