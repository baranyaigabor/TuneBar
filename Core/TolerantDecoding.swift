import Foundation

// Swift's generated decoders reject a whole file when one field is missing, even if it has a default.
// Saved data must survive a new version adding a field, so the stored types decode with these instead.

extension KeyedDecodingContainer {
    /// The stored value, or `fallback` if it is missing or unusable.
    func value<Value: Decodable>(_ key: Key, or fallback: Value) -> Value {
        (try? decodeIfPresent(Value.self, forKey: key)) ?? fallback
    }

    func value<Value: Decodable>(_ key: Key) -> Value? {
        (try? decodeIfPresent(Value.self, forKey: key)) ?? nil
    }

    /// Leaves out the elements that cannot be read.
    func elements<Element: Decodable>(_ key: Key) -> [Element] {
        value(key, or: [Readable<Element>]()).compactMap(\.value)
    }

    func elements<Element: Decodable>(_ key: Key) -> [String: Element] {
        value(key, or: [String: Readable<Element>]()).compactMapValues(\.value)
    }
}

private struct Readable<Value: Decodable>: Decodable {
    var value: Value?
    init(from decoder: any Decoder) { value = try? Value(from: decoder) }
}
