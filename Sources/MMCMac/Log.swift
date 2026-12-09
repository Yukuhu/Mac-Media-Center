import os

/// The app's logs. Nothing logged holds a client key, a link's user info, query or fragment, or what the on-screen
/// keyboard typed: the hub's events and the host's are logged by their redacted descriptions.
enum Log {
    static let app = Logger(subsystem: "MacMediaCenter", category: "app")
    static let pages = Logger(subsystem: "MacMediaCenter", category: "pages")
    static let host = Logger(subsystem: "MacMediaCenter", category: "host")
}
