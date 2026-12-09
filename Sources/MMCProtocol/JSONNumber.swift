import Foundation

/// The one rule for telling a JSON boolean from a JSON number once `JSONSerialization` has read them: both arrive as
/// `NSNumber`. The protocol's codec uses it, and so do the tests that compare messages as JSON.
public enum JSONNumber {
    /// Whether `number` is a JSON `true` or `false`. A boolean's `objCType` is "c" on macOS and Linux, or "B" (C's
    /// `_Bool`) where a boolean is bridged that way.
    public static func isBoolean(_ number: NSNumber) -> Bool {
        let type = String(cString: number.objCType)
        return type == "c" || type == "B"
    }
}
