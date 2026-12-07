import Foundation

enum Fixtures {
    /// Reads `docs/protocol/v1/fixtures/<name>`, resolved from this file's location.
    static func text(_ name: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let url = root.appendingPathComponent("docs/protocol/v1/fixtures/\(name)")
        return try String(contentsOf: url, encoding: .utf8)
    }
}

indirect enum JSONTree: Equatable {
    case object([String: JSONTree])
    case array([JSONTree])
    case string(String)
    case number(Double)
    case bool(Bool)
    case null

    struct ParseError: Error {}

    static func parse(_ text: String) throws -> JSONTree {
        let value = try JSONSerialization.jsonObject(
            with: Data(text.utf8), options: [.fragmentsAllowed])
        return try tree(from: value)
    }

    private static func tree(from value: Any) throws -> JSONTree {
        if value is NSNull { return .null }
        if let number = value as? NSNumber {
            // NSNumber bridges both booleans and numbers: check the boolean type first.
            if JSONNumberKind.isBool(number) { return .bool(number.boolValue) }
            return .number(number.doubleValue)
        }
        if let string = value as? String { return .string(string) }
        if let array = value as? [Any] { return .array(try array.map(tree(from:))) }
        if let object = value as? [String: Any] {
            return .object(try object.mapValues(tree(from:)))
        }
        throw ParseError()
    }
}

private enum JSONNumberKind {
    static func isBool(_ number: NSNumber) -> Bool {
        // On Linux and macOS a JSON boolean is an NSNumber whose objCType is "c" (or "B").
        let type = String(cString: number.objCType)
        return type == "c" || type == "B"
    }
}
