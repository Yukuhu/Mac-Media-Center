import Foundation
import Testing

@testable import MMCProtocol

private let secretKey = "9f2c4e6a8b0d1f3e5a7c9b1d3f5e7a9c0b2d4f6e8a1c3e5b7d9f0a2c4e6b8d0f"
private let secretLink = "https://x/?ApiKey=s3cret"

/// `String(describing:)`, `String(reflecting:)` and `dump`: the three ways a value reaches a log or a failure message.
private func renderings(of value: Any) -> [String] {
    var dumped = ""
    dump(value, to: &dumped)
    return [String(describing: value), String(reflecting: value), dumped]
}

@Suite struct RedactionTests {
    @Test func pairedNeverPrintsItsKey() {
        for text in renderings(of: Outbound.paired(clientKey: secretKey, name: "M")) {
            #expect(!text.contains(secretKey))
            #expect(text.contains("<redacted>"))
        }
    }

    /// `Inbound` has its own description and mirror, which show a hello's payload: never its key.
    @Test func aHelloMessageNeverPrintsItsKey() {
        let hello = Hello(protocolVersion: 1, features: ["control.v1"], deviceName: "Living Room", clientKey: secretKey)
        for text in renderings(of: Inbound.hello(hello)) {
            #expect(!text.contains(secretKey))
            #expect(text.contains("<redacted>"))
            #expect(text.contains("Living Room"))
        }
    }

    @Test(arguments: [
        ("https://user:s3cret@jf.local/Videos/1", "https://…@jf.local/Videos/1"),
        ("https://s3cret@jf.local/", "https://…@jf.local/"),
        ("https://jf.local/watch#t=s3cret", "https://jf.local/watch#…"),
        ("https://user:s3cret@jf.local/a?ApiKey=s3cret#s3cret", "https://…@jf.local/a?…"),
        ("https://jf.local/a#s3cret?x=s3cret", "https://jf.local/a#…"),
        ("https://user@jf.local?s3cret", "https://…@jf.local?…"),
        ("https://user:p@ss@jf.local/", "https://…@jf.local/"),
        // An `@` after the host is path, not credentials; links with nothing to hide stay as they are.
        ("https://jf.local/people/@me", "https://jf.local/people/@me"),
        ("https://www.youtube.com/", "https://www.youtube.com/"),
        ("steam://open/bigpicture", "steam://open/bigpicture"),
        ("mmc:settings", "mmc:settings"),
    ])
    func linksPrintWithoutCredentials(link: String, printed: String) {
        #expect(LinkRedaction.redacted(link) == printed)
    }

    @Test func aLinksUserinfoAndFragmentNeverPrint() {
        let link = "https://user:s3cret@x/a#s3cret"
        for value in [Inbound.openLink(link), ControlEvent.openLink(link)] as [Any] {
            for text in renderings(of: value) {
                #expect(!text.contains("s3cret"))
                #expect(text.contains("https://…@x/a#…"))
            }
        }
    }

    @Test func linksPrintWithoutTheirQuery() {
        for value in [Inbound.openLink(secretLink), ControlEvent.openLink(secretLink)] as [Any] {
            for text in renderings(of: value) {
                #expect(!text.contains("s3cret"))
                #expect(text.contains("https://x/?…"))
            }
        }
    }

    @Test func otherMessagesStillDescribeThemselves() {
        #expect(String(describing: Outbound.pong(7)).contains("7"))
        #expect(String(describing: Outbound.pairPrompt(name: "Mac")).contains("Mac"))
        #expect(String(describing: Inbound.key(KeyCommand(key: "BACK", press: .short))).contains("BACK"))
        #expect(String(describing: ControlEvent.promptShown(host: "tv")).contains("tv"))
        #expect(String(describing: ControlEvent.pairingFailed(host: "tv")) == #"pairingFailed(host: "tv")"#)
        #expect(String(describing: ControlEvent.storeFailed(host: "tv")) == #"storeFailed(host: "tv")"#)
    }

    @Test func anIgnoredPayloadIsShort() {
        let long = String(repeating: "a", count: 1_000)
        guard case .ignored(let payload) = Codec.decode(#"{"type":"\#(long)"}"#) else {
            Issue.record("expected .ignored")
            return
        }
        #expect(payload.count <= 64)
    }
}
