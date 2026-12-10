import Foundation
import MMCProtocol
import Testing

@testable import MMCHome

/// The Mac app's side of the bridge (docs/superpowers/specs/2026-12-09-mac-app-shell-design.md).
@Suite struct PageBodyTests {
    @Test func aBodyIsReadLikeTheSameMessageAsText() {
        #expect(HomeBridge.pageMessage(body: ["type": "ready", "bridge": 1]) == .ready)
        #expect(HomeBridge.pageMessage(body: ["type": "open", "id": "youtube"]) == .open(appID: "youtube"))
        #expect(
            HomeBridge.pageMessage(body: ["type": "prompt", "id": 3, "answer": "accept"])
                == .answerPrompt(id: 3, accept: true))
        #expect(
            HomeBridge.pageMessage(body: ["type": "keyboard", "action": "insert", "text": "a"])
                == .keyboard(.insert("a")))
        #expect(HomeBridge.pageMessage(body: ["type": "setIdleOff", "minutes": 30]) == .setIdleOff(minutes: 30))
    }

    @Test func anythingButAnObjectOfAMessageIsIgnored() {
        #expect(HomeBridge.pageMessage(body: "ready") == nil)
        #expect(HomeBridge.pageMessage(body: 7) == nil)
        #expect(HomeBridge.pageMessage(body: [["type": "ready"]]) == nil)
        #expect(HomeBridge.pageMessage(body: ["type": "reboot"]) == nil)
        #expect(HomeBridge.pageMessage(body: NSNull()) == nil)
        // A JavaScript `true` arrives as a boolean, which is no minute count.
        #expect(HomeBridge.pageMessage(body: ["type": "setIdleOff", "minutes": true]) == nil)
    }

    @Test func aBodyOverTheLimitIsIgnored() {
        let padding = String(repeating: "x", count: HomeBridge.maxPageMessageBytes)
        #expect(HomeBridge.pageMessage(body: ["type": "ready", "padding": padding]) == nil)
    }

    @Test func aMessageForAPageBecomesTheObjectItReceives() throws {
        let message = HomeBridge.keyMessage(to: .home, key: "ArrowDown", isRepeat: false)
        let object = try #require(HomeBridge.object(for: message) as? [String: Any])
        #expect(object["type"] as? String == "key")
        #expect(object["key"] as? String == "ArrowDown")
        #expect(HomeBridge.object(for: "not json") == nil)
        #expect(HomeBridge.object(for: "[1]") == nil)
    }
}

@Suite struct PagePermissionTests {
    @Test(arguments: [
        HomeBridge.PageMessage.ready, .open(appID: "youtube"), .screen(.settings), .setLanguage(.de),
        .setIdleOff(minutes: 15), .unpair, .restart, .setup(.next), .setEngine(id: "netflix", engine: .safari),
        .keyboard(.delete),
        .answerPrompt(id: 1, accept: true),
        .jellyfinSignIn(.cancel),
        .play(tile: "t1"), .preview(tile: "t1"),
    ])
    func eachPageMaySendOnlyItsOwnMessages(message: HomeBridge.PageMessage) {
        let fromOverlay: Bool
        let fromHome: Bool
        switch message {
        case .ready: (fromHome, fromOverlay) = (true, true)
        case .keyboard, .answerPrompt, .jellyfinSignIn: (fromHome, fromOverlay) = (false, true)
        case .open, .screen, .setLanguage, .setIdleOff, .unpair, .restart, .setup, .setEngine, .play, .preview:
            (fromHome, fromOverlay) = (true, false)
        }
        #expect(HomeBridge.accepts(message, from: .home) == fromHome)
        #expect(HomeBridge.accepts(message, from: .overlay) == fromOverlay)
    }

    @Test func theTileMenusAndThePreviewsMessagesAreRead() {
        #expect(HomeBridge.pageMessage(#"{"type":"open","id":"netflix","engine":"safari"}"#) == .open(appID: "netflix", engine: .safari))
        #expect(HomeBridge.pageMessage(#"{"type":"open","id":"netflix"}"#) == .open(appID: "netflix"))
        #expect(HomeBridge.pageMessage(#"{"type":"play","id":"t3","from":"start"}"#) == .play(tile: "t3", from: .start))
        #expect(HomeBridge.pageMessage(#"{"type":"play","id":"t3"}"#) == .play(tile: "t3", from: .resume))
        #expect(HomeBridge.pageMessage(#"{"type":"preview","id":"t3"}"#) == .preview(tile: "t3"))
        // An engine or a starting point the MMC does not have refuses the message.
        for refused in [
            #"{"type":"open","id":"netflix","engine":"chrome"}"#, #"{"type":"play","id":"t3","from":"middle"}"#,
            #"{"type":"preview","id":"app:youtube"}"#, #"{"type":"preview"}"#,
        ] {
            #expect(HomeBridge.pageMessage(refused) == nil, "\(refused)")
        }
    }

    @Test func eachPageHasItsOwnHandler() {
        #expect(HomeBridge.handlerName(for: .home) == "mmcHome")
        #expect(HomeBridge.handlerName(for: .overlay) == "mmcOverlay")
    }
}
