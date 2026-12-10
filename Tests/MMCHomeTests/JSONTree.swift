import Foundation
import MMCProtocol

/// A parsed JSON value that tells booleans from numbers, for comparing messages as JSON rather than as text. Literals
/// build expected values: `["paired": true, "bridge": 1, "nowPlaying": nil]`.
indirect enum JSONTree: Equatable, Sendable {
    case object([String: JSONTree])
    case array([JSONTree])
    case string(String)
    case number(Double)
    case bool(Bool)
    case null

    struct ParseError: Error {}

    static func parse(_ text: String) throws -> JSONTree {
        try tree(from: JSONSerialization.jsonObject(with: Data(text.utf8), options: [.fragmentsAllowed]))
    }

    subscript(index: Int) -> JSONTree? {
        if case .array(let items) = self, items.indices.contains(index) { items[index] } else { nil }
    }

    subscript(key: String) -> JSONTree? {
        if case .object(let fields) = self { fields[key] } else { nil }
    }

    private static func tree(from value: Any) throws -> JSONTree {
        if value is NSNull { return .null }
        if let number = value as? NSNumber {
            // NSNumber bridges both booleans and numbers: the protocol's own rule tells them apart.
            if JSONNumber.isBoolean(number) { return .bool(number.boolValue) }
            return .number(number.doubleValue)
        }
        if let string = value as? String { return .string(string) }
        if let array = value as? [Any] { return .array(try array.map(tree(from:))) }
        if let object = value as? [String: Any] { return .object(try object.mapValues(tree(from:))) }
        throw ParseError()
    }
}

extension JSONTree: ExpressibleByDictionaryLiteral, ExpressibleByArrayLiteral, ExpressibleByStringLiteral,
    ExpressibleByIntegerLiteral, ExpressibleByBooleanLiteral, ExpressibleByNilLiteral
{
    init(dictionaryLiteral elements: (String, JSONTree)...) {
        self = .object(Dictionary(uniqueKeysWithValues: elements))
    }

    init(arrayLiteral elements: JSONTree...) { self = .array(elements) }
    init(stringLiteral value: String) { self = .string(value) }
    init(integerLiteral value: Int) { self = .number(Double(value)) }
    init(booleanLiteral value: Bool) { self = .bool(value) }
    init(nilLiteral: ()) { self = .null }
}
