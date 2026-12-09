/// Keeps credentials that ride in a link out of logs, descriptions and mirrors.
public enum LinkRedaction {
    /// `uri` with its scheme, host and path, and `…` for what can carry credentials: a query (a Jellyfin `ApiKey`, for
    /// example) becomes `?…`, a fragment `#…`, and userinfo before the host `…@`. Searches Unicode scalars, not
    /// Characters, which would miss a `?` that a combining mark joins to the next scalar.
    public static func redacted(_ uri: String) -> String {
        let scalars = Array(uri.unicodeScalars)
        // Everything from the first `?` or `#` on: the query, or a fragment, which may itself hold a `?`.
        let cut = scalars.firstIndex { $0 == "?" || $0 == "#" }
        var kept = Array(scalars[..<(cut ?? scalars.endIndex)])
        if let authorityStart = authorityStart(in: kept) {
            let authorityEnd = kept[authorityStart...].firstIndex(of: "/") ?? kept.endIndex
            // Userinfo ends at the authority's last `@`; a password may hold an `@` of its own.
            if let at = kept[authorityStart..<authorityEnd].lastIndex(of: "@") {
                kept.replaceSubrange(authorityStart..<at, with: ["…"])
            }
        }
        var text = String(String.UnicodeScalarView(kept))
        if let cut { text += String(scalars[cut]) + "…" }
        return text
    }

    /// Where the authority starts: after the first `://`, if the link has one.
    private static func authorityStart(in scalars: [Unicode.Scalar]) -> Int? {
        let separator: [Unicode.Scalar] = [":", "/", "/"]
        guard scalars.count >= separator.count else { return nil }
        for index in 0...(scalars.count - separator.count)
        where Array(scalars[index..<(index + separator.count)]) == separator {
            return index + separator.count
        }
        return nil
    }
}
