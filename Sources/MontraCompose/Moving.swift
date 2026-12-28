import Foundation

/// How a number gets to its next value.
enum Easing: String, Codable {
    case linear, easeIn, easeOut, easeInOut
    func callAsFunction(_ share: Double) -> Double {
        switch self {
        case .linear: share
        case .easeIn: share * share * share
        case .easeOut: 1 - pow(1 - share, 3)
        case .easeInOut: share < 0.5 ? 4 * share * share * share : 1 - pow(2 - 2 * share, 3) / 2
        }
    }
}

/// `[1.2, 18, "easeOut"]`: seconds into the slide, the value there, and how it gets there from the key before.
struct Keyframe: Codable {
    var at, value: Double
    var easing: Easing?

    init(from decoder: any Decoder) throws {
        var list = try decoder.unkeyedContainer()
        guard let count = list.count, 2...3 ~= count else { throw DecodingError.dataCorruptedError(in: list, debugDescription: "not a keyframe: write [seconds, value] or [seconds, value, \"easeOut\"]") }
        (at, value) = (try list.decode(Double.self), try list.decode(Double.self))
        if count == 3 {
            let name = try list.decode(String.self)
            guard let easing = Easing(rawValue: name) else { throw DecodingError.dataCorruptedError(in: list, debugDescription: "no easing \"\(name)\": use linear, easeIn, easeOut or easeInOut") }
            self.easing = easing
        }
    }
    func encode(to encoder: any Encoder) throws {
        var list = encoder.unkeyedContainer()
        try list.encode(at)
        try list.encode(value)
        if let easing { try list.encode(easing) }
    }
}

/// A number, or a number that may be missing.
protocol Movable {
    init?(number: Double?)
    var number: Double? { get }
}
extension Double: Movable {
    init?(number: Double?) { guard let number else { return nil }; self = number }
    var number: Double? { self }
}
extension Optional: Movable where Wrapped == Double {
    init?(number: Double?) { self = number }
    var number: Double? { self }
}

/// A layer's number that can change while a video plays: `18`, or `[[0, -70], [1.2, 18, "easeOut"]]`.
@propertyWrapper struct Moving<Value: Movable>: Codable {
    var wrappedValue: Value
    /// Nil for one that stays.
    private(set) var projectedValue: [Keyframe]?

    init(wrappedValue: Value) { self.wrappedValue = wrappedValue }

    init(from decoder: any Decoder) throws {
        if (try? decoder.unkeyedContainer()) != nil {
            let keys = try [Keyframe](from: decoder)
            guard let first = keys.first, zip(keys, keys.dropFirst()).allSatisfy({ $0.at < $1.at }), first.at >= 0 else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "keyframes need times from 0 on, each later than the one before"))
            }
            (wrappedValue, projectedValue) = (Value(number: first.value)!, keys)
        } else {
            wrappedValue = Value(number: try decoder.singleValueContainer().decode(Double.self))!
        }
    }
    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        if let projectedValue { try container.encode(projectedValue) } else { try container.encode(wrappedValue.number) }
    }

    /// Every value it is given.
    var values: [Double] { projectedValue?.map(\.value) ?? [wrappedValue.number].compactMap { $0 } }

    /// Becomes the plain number it is at a moment.
    mutating func settle(at time: Double) {
        guard let keys = projectedValue else { return }
        (wrappedValue, projectedValue) = (Value(number: keys.value(at: time))!, nil)
    }
}

extension [Keyframe] {
    /// Before the first and after the last it stays. There has to be one.
    func value(at time: Double) -> Double {
        let next = firstIndex { $0.at > time } ?? count
        if next == 0 { return self[0].value }
        if next == count { return self[next - 1].value }
        let (from, to) = (self[next - 1], self[next])
        return from.value + (to.value - from.value) * (to.easing ?? .linear)((time - from.at) / (to.at - from.at))
    }
}

extension KeyedDecodingContainer {
    func decode<Value>(_ type: Moving<Value>.Type, forKey key: Key) throws -> Moving<Value> {
        if let found = try decodeIfPresent(type, forKey: key) { return found }
        if let missing = Value(number: nil) { return Moving(wrappedValue: missing) }
        throw DecodingError.keyNotFound(key, .init(codingPath: codingPath, debugDescription: "missing"))
    }
}
extension KeyedEncodingContainer {
    mutating func encode<Value>(_ value: Moving<Value>, forKey key: Key) throws {
        try encodeIfPresent(value.wrappedValue.number == nil ? nil : value, forKey: key)
    }
}
