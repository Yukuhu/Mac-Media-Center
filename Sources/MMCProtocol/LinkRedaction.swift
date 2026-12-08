/// Keeps credentials that ride in a link's query out of logs, descriptions and mirrors.
public enum LinkRedaction {
    /// `uri` up to its first `?`, then `…`: a link's query can carry credentials (a Jellyfin `ApiKey`, for example).
    /// Searches Unicode scalars, not Characters, which would miss a `?` that a combining mark joins to the next scalar.
    public static func redacted(_ uri: String) -> String {
        guard let query = uri.unicodeScalars.firstIndex(of: "?") else { return uri }
        return String(uri.unicodeScalars[...query]) + "…"
    }
}
