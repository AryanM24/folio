import FolioKit
import Foundation

/// Typed, validating access to one JSON object from an agent (an op, a render request).
/// Wrong types are errors that name the key, never guesses. Times are seconds.
nonisolated struct AgentArgs {
    let values: [String: Any]
    /// Prefix for error messages, e.g. "op 3 (trim)".
    let context: String

    init(_ values: [String: Any], context: String = "") {
        self.values = values
        self.context = context
    }

    static func parse(_ data: Data, context: String = "") throws -> AgentArgs {
        guard !data.isEmpty else { return AgentArgs([:], context: context) }
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw FolioError("\(context.isEmpty ? "The request" : context) must be a JSON object.")
        }
        return AgentArgs(object, context: context)
    }

    func fail(_ message: String) -> FolioError { FolioError(context.isEmpty ? message : "\(context): \(message)") }

    func has(_ key: String) -> Bool { values[key].map { !($0 is NSNull) } ?? false }

    func string(_ key: String) throws -> String? {
        guard has(key) else { return nil }
        guard let s = values[key] as? String else { throw fail("“\(key)” must be a string.") }
        return s
    }

    func requiredString(_ key: String) throws -> String {
        guard let s = try string(key), !s.isEmpty else { throw fail("“\(key)” is required.") }
        return s
    }

    func double(_ key: String) throws -> Double? {
        guard has(key) else { return nil }
        guard let n = values[key] as? NSNumber, !isBool(values[key]), n.doubleValue.isFinite else {
            throw fail("“\(key)” must be a number.")
        }
        return n.doubleValue
    }

    func double(_ key: String, in range: ClosedRange<Double>) throws -> Double? {
        guard let d = try double(key) else { return nil }
        guard range.contains(d) else { throw fail("“\(key)” must be between \(range.lowerBound) and \(range.upperBound).") }
        return d
    }

    func requiredDouble(_ key: String) throws -> Double {
        guard let d = try double(key) else { throw fail("“\(key)” is required.") }
        return d
    }

    func int(_ key: String) throws -> Int? { try double(key).map { Int($0.rounded()) } }

    func bool(_ key: String) throws -> Bool? {
        guard has(key) else { return nil }
        guard let b = values[key] as? Bool else { throw fail("“\(key)” must be true or false.") }
        return b
    }

    func choice<T: RawRepresentable & CaseIterable>(_ key: String, _ type: T.Type = T.self) throws -> T? where T.RawValue == String {
        guard let s = try string(key) else { return nil }
        let wanted = s.replacingOccurrences(of: "_", with: "").lowercased()
        guard let value = T.allCases.first(where: { $0.rawValue.lowercased() == wanted || $0.rawValue == s }) else {
            throw fail("“\(key)” must be one of: \(T.allCases.map { snake($0.rawValue) }.joined(separator: ", ")).")
        }
        return value
    }

    func object(_ key: String) throws -> AgentArgs? {
        guard has(key) else { return nil }
        guard let o = values[key] as? [String: Any] else { throw fail("“\(key)” must be an object.") }
        return AgentArgs(o, context: context.isEmpty ? key : "\(context) › \(key)")
    }

    func array(_ key: String) throws -> [Any]? {
        guard has(key) else { return nil }
        guard let a = values[key] as? [Any] else { throw fail("“\(key)” must be a list.") }
        return a
    }

    func numbers(_ key: String) throws -> [Double]? {
        guard let a = try array(key) else { return nil }
        return try a.map {
            guard let n = $0 as? NSNumber, !isBool($0) else { throw fail("“\(key)” must be a list of numbers.") }
            return n.doubleValue
        }
    }

    /// `[[a, b], …]`: ranges, curve points, keyframes.
    func pairs(_ key: String) throws -> [(Double, Double)]? {
        guard let a = try array(key) else { return nil }
        return try a.map {
            guard let p = $0 as? [Any], p.count >= 2, let x = p[0] as? NSNumber, let y = p[1] as? NSNumber else {
                throw fail("“\(key)” must be a list of [a, b] pairs of numbers.")
            }
            return (x.doubleValue, y.doubleValue)
        }
    }

    /// A number for all three channels, or `[r, g, b]`.
    func triple(_ key: String) throws -> ColorTriple? {
        guard has(key) else { return nil }
        if let n = values[key] as? NSNumber, !isBool(values[key]) { return ColorTriple(n.doubleValue) }
        guard let a = try numbers(key), a.count == 3 else { throw fail("“\(key)” must be a number or [r, g, b].") }
        return ColorTriple(a[0], a[1], a[2])
    }

    /// `"#RRGGBB"`, `"#RRGGBBAA"` or `[r, g, b(, a)]` in 0…1.
    func color(_ key: String) throws -> RGBA? {
        guard has(key) else { return nil }
        if let s = values[key] as? String {
            let hex = s.hasPrefix("#") ? String(s.dropFirst()) : s
            guard hex.count == 6 || hex.count == 8, let v = UInt64(hex, radix: 16) else {
                throw fail("“\(key)” must be a colour like \"#FFCC00\".")
            }
            let n = hex.count == 8 ? v : v << 8 | 0xFF
            return RGBA(
                red: Double(n >> 24 & 0xFF) / 255, green: Double(n >> 16 & 0xFF) / 255, blue: Double(n >> 8 & 0xFF) / 255,
                alpha: Double(n & 0xFF) / 255)
        }
        guard let a = try numbers(key), a.count == 3 || a.count == 4 else { throw fail("“\(key)” must be \"#RRGGBB\" or [r, g, b].") }
        return RGBA(red: a[0], green: a[1], blue: a[2], alpha: a.count == 4 ? a[3] : 1)
    }

    func time(_ key: String) throws -> Time? {
        try double(key).map {
            guard $0 >= 0 else { throw fail("“\(key)” can't be negative.") }
            return Time(seconds: $0)
        }
    }

    func requiredTime(_ key: String) throws -> Time {
        guard let t = try time(key) else { throw fail("“\(key)” is required (seconds).") }
        return t
    }

    /// Fails on keys the op doesn't know, so a typo isn't silently ignored.
    func only(_ keys: Set<String>) throws {
        let unknown = Set(values.keys).subtracting(keys)
        guard unknown.isEmpty else {
            throw fail(
                "Unknown \(unknown.count == 1 ? "key" : "keys") \(unknown.sorted().joined(separator: ", ")). Known: \(keys.sorted().joined(separator: ", "))."
            )
        }
    }
}

/// `toneMapped` → `tone_mapped`, for the names agents see.
nonisolated func snake(_ name: String) -> String {
    var out = ""
    for c in name {
        if c.isUppercase {
            out += "_" + c.lowercased()
        } else {
            out.append(c)
        }
    }
    return out
}

nonisolated extension Time {
    /// Seconds, rounded to the millisecond for JSON.
    var json: Double { (seconds * 1000).rounded() / 1000 }
}

/// dB ↔ linear gain.
nonisolated func decibels(_ gain: Double) -> Double { gain > 0 ? ((20 * log10(gain)) * 10).rounded() / 10 : -.infinity }

nonisolated extension PlacementMode: CaseIterable {
    static var allCases: [PlacementMode] { [.insert, .overwrite] }
}

nonisolated extension TrimEdge: CaseIterable {
    static var allCases: [TrimEdge] { [.start, .end] }
}

nonisolated extension CaptionStyle.Placement: CaseIterable {
    static var allCases: [CaptionStyle.Placement] { [.bottom, .top] }
}

nonisolated extension TextStyle.Alignment: CaseIterable {
    static var allCases: [TextStyle.Alignment] { [.leading, .center, .trailing] }
}

/// JSON true/false. `NSNumber` 0 and 1 also pass `is Bool`, so check the CF type.
nonisolated func isBool(_ value: Any?) -> Bool {
    guard let n = value as? NSNumber else { return false }
    return CFGetTypeID(n) == CFBooleanGetTypeID()
}
