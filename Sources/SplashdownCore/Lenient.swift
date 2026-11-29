import Foundation

// Decoding that survives files written by other versions of Splashdown.
//
// Synthesized `Decodable` requires every key, even for properties that have a default, and
// fails a whole document on one enum value it does not know. Workspaces, the prompt library
// and the hand-over between background-service versions are read by newer *and* older
// releases than the one that wrote them, so their types decode with these helpers instead:
// a missing key takes the property's default, an unknown enum value takes a fallback (or
// drops just that element), and one bad element of a list drops only itself.

/// Decodes a value, or nil when it cannot be decoded. Used to drop single bad elements.
struct Lossy<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}

extension KeyedDecodingContainer {
    /// A key that other versions may leave out.
    func value<T: Decodable>(_ key: Key, default fallback: @autoclosure () -> T) throws -> T {
        try decodeIfPresent(T.self, forKey: key) ?? fallback()
    }

    /// An optional value that may also be one this version does not understand (an enum case
    /// added later, say): nil instead of failing the document.
    func lenient<T: Decodable>(_ type: T.Type, forKey key: Key) -> T? {
        (try? decodeIfPresent(T.self, forKey: key)) ?? nil
    }

    /// A list in which elements that cannot be read are left out.
    func lossyArray<T: Decodable>(_ type: T.Type, forKey key: Key) throws -> [T] {
        (try decodeIfPresent([Lossy<T>].self, forKey: key) ?? []).compactMap(\.value)
    }

    /// A string-keyed dictionary in which values that cannot be read are left out.
    func lossyDictionary<T: Decodable>(_ type: T.Type, forKey key: Key) throws -> [String: T] {
        (try decodeIfPresent([String: Lossy<T>].self, forKey: key) ?? [:]).compactMapValues(\.value)
    }
}

/// Decodes a raw-value enum, taking `fallback` for a value this version does not know.
func decodeEnum<E: RawRepresentable>(_ decoder: Decoder, fallback: E) throws -> E where E.RawValue: Decodable {
    let raw = try decoder.singleValueContainer().decode(E.RawValue.self)
    return E(rawValue: raw) ?? fallback
}
