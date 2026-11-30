public import Foundation

/// Data and config formats as one ordered tree, so they convert to each other: JSON (and JSON5/JSONC), TOML,
/// XML and property lists.
///
/// The tree keeps key order and number text exactly as written (`1.50` stays `1.50`), which `JSONSerialization`
/// doesn't. Dates in TOML and plists become ISO 8601 strings; plist data becomes base64.
public nonisolated enum DataTools {
    public indirect enum Value: Sendable {
        case string(String), number(String), bool(Bool), null, array([Value]), object([(String, Value)])
    }

    public struct Failure: Error, LocalizedError, Sendable {
        public let message: String
        public init(_ message: String) { self.message = message }
        public var errorDescription: String? { message }
    }

    // MARK: JSON and JSON5

    /// Deepest nesting the JSON and TOML parsers accept. They recurse, and agent tools run on
    /// worker threads with 512 KB stacks, where 512 levels of a debug build already overflow.
    static let maxDepth = 128

    /// Parses JSON. With `json5`, also comments, trailing commas, single quotes, unquoted keys, hex numbers,
    /// leading `+` and bare decimal points (JSON5 and JSONC).
    public static func parseJSON(_ data: Data, json5: Bool = false) throws(Failure) -> Value {
        var parser = JSONParser(bytes: Array(data), json5: json5)
        return try parser.document()
    }

    /// JSON text: pretty (two-space indent, a trailing newline) or minified.
    public static func json(_ value: Value, pretty: Bool = true) -> String {
        var out = ""
        write(value, into: &out, indent: pretty ? 0 : nil)
        return pretty ? out + "\n" : out
    }

    static func write(_ value: Value, into out: inout String, indent: Int?) {
        let pad = indent.map { String(repeating: "  ", count: $0 + 1) }
        let close = indent.map { "\n" + String(repeating: "  ", count: $0) } ?? ""
        switch value {
        case .string(let s): out += quote(s)
        case .number(let n): out += n
        case .bool(let b): out += b ? "true" : "false"
        case .null: out += "null"
        case .array(let items):
            guard !items.isEmpty else { out += "[]"; return }
            out += "["
            for (i, item) in items.enumerated() {
                if i > 0 { out += "," }
                if let pad { out += "\n" + pad }
                write(item, into: &out, indent: indent.map { $0 + 1 })
            }
            out += close + "]"
        case .object(let pairs):
            guard !pairs.isEmpty else { out += "{}"; return }
            out += "{"
            for (i, (key, item)) in pairs.enumerated() {
                if i > 0 { out += "," }
                if let pad { out += "\n" + pad }
                out += quote(key) + (indent == nil ? ":" : ": ")
                write(item, into: &out, indent: indent.map { $0 + 1 })
            }
            out += close + "}"
        }
    }

    public static func quote(_ s: String) -> String {
        var out = "\""
        for scalar in s.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case _ where scalar.value < 0x20: out += String(format: "\\u%04x", scalar.value)
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out + "\""
    }

    struct JSONParser {
        let bytes: [UInt8]
        let json5: Bool
        var i = 0
        /// Open `{`/`[` count; bounded so a pathological file can't overflow the stack.
        var depth = 0

        init(bytes: [UInt8], json5: Bool) {
            self.bytes = bytes
            self.json5 = json5
            if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { i = 3 }
        }

        func fail(_ message: String) -> Failure {
            let line = bytes[..<min(i, bytes.count)].count { $0 == 0x0A } + 1
            return Failure("The JSON can't be read at line \(line): \(message).")
        }

        mutating func document() throws(Failure) -> Value {
            let value = try parse()
            skip()
            guard i >= bytes.count else { throw fail("unexpected text after the value") }
            return value
        }

        mutating func skip() {
            while i < bytes.count {
                let b = bytes[i]
                if b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D || (json5 && (b == 0x0B || b == 0x0C || b == 0xA0)) {
                    i += 1
                } else if json5, b == UInt8(ascii: "/"), i + 1 < bytes.count, bytes[i + 1] == UInt8(ascii: "/") {
                    while i < bytes.count, bytes[i] != 0x0A { i += 1 }
                } else if json5, b == UInt8(ascii: "/"), i + 1 < bytes.count, bytes[i + 1] == UInt8(ascii: "*") {
                    i += 2
                    while i + 1 < bytes.count, !(bytes[i] == UInt8(ascii: "*") && bytes[i + 1] == UInt8(ascii: "/")) { i += 1 }
                    i += 2
                } else {
                    return
                }
            }
        }

        mutating func parse() throws(Failure) -> Value {
            skip()
            guard i < bytes.count else { throw fail("it ends too early") }
            let opens = bytes[i] == UInt8(ascii: "{") || bytes[i] == UInt8(ascii: "[")
            if opens {
                depth += 1
                guard depth <= DataTools.maxDepth else { throw fail("nested too deeply") }
            }
            defer { if opens { depth -= 1 } }
            switch bytes[i] {
            case UInt8(ascii: "{"):
                i += 1
                var pairs: [(String, Value)] = []
                while true {
                    skip()
                    guard i < bytes.count else { throw fail("an object isn't closed") }
                    if bytes[i] == UInt8(ascii: "}") { i += 1; return .object(pairs) }
                    let key: String
                    if bytes[i] == UInt8(ascii: "\"") || (json5 && bytes[i] == UInt8(ascii: "'")) {
                        key = try string()
                    } else if json5 {
                        let start = i
                        while i < bytes.count, isIdentifier(bytes[i]) { i += 1 }
                        guard i > start else { throw fail("expected a key") }
                        key = String(decoding: bytes[start..<i], as: UTF8.self)
                    } else {
                        throw fail("expected a key")
                    }
                    skip()
                    guard i < bytes.count, bytes[i] == UInt8(ascii: ":") else { throw fail("expected ':'") }
                    i += 1
                    pairs.append((key, try parse()))
                    skip()
                    guard i < bytes.count else { throw fail("an object isn't closed") }
                    if bytes[i] == UInt8(ascii: ",") {
                        i += 1
                        skip()
                        if !json5, i < bytes.count, bytes[i] == UInt8(ascii: "}") { throw fail("a trailing comma") }
                        continue
                    }
                    guard bytes[i] == UInt8(ascii: "}") else { throw fail("expected ',' or '}'") }
                }
            case UInt8(ascii: "["):
                i += 1
                var items: [Value] = []
                while true {
                    skip()
                    guard i < bytes.count else { throw fail("an array isn't closed") }
                    if bytes[i] == UInt8(ascii: "]") { i += 1; return .array(items) }
                    items.append(try parse())
                    skip()
                    guard i < bytes.count else { throw fail("an array isn't closed") }
                    if bytes[i] == UInt8(ascii: ",") {
                        i += 1
                        skip()
                        if !json5, i < bytes.count, bytes[i] == UInt8(ascii: "]") { throw fail("a trailing comma") }
                        continue
                    }
                    guard bytes[i] == UInt8(ascii: "]") else { throw fail("expected ',' or ']'") }
                }
            case UInt8(ascii: "\""): return .string(try string())
            case UInt8(ascii: "'") where json5: return .string(try string())
            case UInt8(ascii: "t"): try word("true"); return .bool(true)
            case UInt8(ascii: "f"): try word("false"); return .bool(false)
            case UInt8(ascii: "n"): try word("null"); return .null
            default: return .number(try number())
            }
        }

        func isIdentifier(_ b: UInt8) -> Bool {
            (b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) || b == 0x5F || b == 0x24 || b >= 0x80
        }

        mutating func number() throws(Failure) -> String {
            let start = i
            while i < bytes.count, "+-.0123456789eExXabcdefABCDEFInfityNa".utf8.contains(bytes[i]) { i += 1 }
            var raw = String(decoding: bytes[start..<i], as: UTF8.self)
            if json5 {
                if raw.hasPrefix("+") { raw.removeFirst() }
                let negative = raw.hasPrefix("-")
                let body = negative ? String(raw.dropFirst()) : raw
                if body.lowercased().hasPrefix("0x"), let n = UInt64(body.dropFirst(2), radix: 16) {
                    return (negative ? "-" : "") + String(n)
                }
                if ["Infinity", "NaN"].contains(body) { throw fail("JSON can't hold \(raw)") }
                var fixed = body
                if fixed.hasPrefix(".") { fixed = "0" + fixed }
                if fixed.hasSuffix(".") { fixed += "0" }
                fixed = fixed.replacingOccurrences(of: ".e", with: ".0e").replacingOccurrences(of: ".E", with: ".0E")
                raw = (negative ? "-" : "") + fixed
            }
            guard !raw.isEmpty, Double(raw) != nil, raw.first != "+", !raw.lowercased().contains("x") else {
                throw fail("unexpected character")
            }
            return raw
        }

        mutating func word(_ w: String) throws(Failure) {
            let u = Array(w.utf8)
            guard bytes.count - i >= u.count, Array(bytes[i..<i + u.count]) == u else { throw fail("unexpected character") }
            i += u.count
        }

        mutating func string() throws(Failure) -> String {
            let quote = bytes[i]
            i += 1
            var out: [UInt8] = []
            while i < bytes.count {
                let b = bytes[i]
                i += 1
                if b == quote { return String(decoding: out, as: UTF8.self) }
                guard b == UInt8(ascii: "\\") else { out.append(b); continue }
                guard i < bytes.count else { break }
                let e = bytes[i]
                i += 1
                switch e {
                case UInt8(ascii: "n"): out.append(0x0A)
                case UInt8(ascii: "t"): out.append(0x09)
                case UInt8(ascii: "r"): out.append(0x0D)
                case UInt8(ascii: "b"): out.append(0x08)
                case UInt8(ascii: "f"): out.append(0x0C)
                case UInt8(ascii: "0") where json5: out.append(0)
                case 0x0A where json5: break  // a line continuation
                case UInt8(ascii: "u"):
                    var code = try hex(4)
                    if (0xD800..<0xDC00).contains(code), bytes.count - i >= 6, bytes[i] == UInt8(ascii: "\\"),
                        bytes[i + 1] == UInt8(ascii: "u")
                    {
                        i += 2
                        let low = try hex(4)
                        code = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00)
                    }
                    out += Array(String(Unicode.Scalar(code).map(Character.init) ?? "\u{FFFD}").utf8)
                default: out.append(e)  // \" \\ \/ and, in JSON5, any other escaped character
                }
            }
            throw fail("a string isn't closed")
        }

        mutating func hex(_ n: Int) throws(Failure) -> UInt32 {
            guard bytes.count - i >= n, let v = UInt32(String(decoding: bytes[i..<i + n], as: UTF8.self), radix: 16) else {
                throw fail("a bad \\u escape")
            }
            i += n
            return v
        }
    }

    // MARK: Property lists

    /// Any plist (XML or binary) as a tree. Dictionaries come out with their keys sorted, as plists store them.
    public static func parsePlist(_ data: Data) throws(Failure) -> Value {
        do { return value(fromPlist: try PropertyListSerialization.propertyList(from: data, format: nil)) } catch {
            throw Failure("This isn't a readable property list: \(error.localizedDescription)")
        }
    }

    static func value(fromPlist any: Any) -> Value {
        switch any {
        case let s as String: return .string(s)
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return .bool(n.boolValue) }
            return .number(CFNumberIsFloatType(n) ? plainNumber(n.doubleValue) : n.stringValue)
        case let d as Date: return .string(ISO8601DateFormatter().string(from: d))
        case let d as Data: return .string(d.base64EncodedString())
        case let a as [Any]: return .array(a.map(value(fromPlist:)))
        case let d as [String: Any]: return .object(d.keys.sorted().map { ($0, value(fromPlist: d[$0]!)) })
        default: return .null
        }
    }

    static func plainNumber(_ d: Double) -> String {
        d == d.rounded() && abs(d) < 1e15 ? String(format: "%.1f", d) : "\(d)"
    }

    /// A plist from a tree. Nulls have no plist form, so they're left out; `dropped` counts them.
    public static func plist(_ value: Value, binary: Bool) throws(Failure) -> (data: Data, droppedNulls: Int) {
        var nulls = 0
        func convert(_ v: Value) -> Any? {
            switch v {
            case .string(let s): return s
            case .bool(let b): return b
            case .number(let n):
                if let i = Int64(n) { return NSNumber(value: i) }
                return NSNumber(value: Double(n) ?? 0)
            case .null: nulls += 1; return nil
            case .array(let items): return items.compactMap(convert)
            case .object(let pairs):
                var d: [String: Any] = [:]
                for (k, item) in pairs { if let c = convert(item) { d[k] = c } }
                return d
            }
        }
        guard let root = convert(value) else { throw Failure("A property list can't be just null.") }
        do {
            let data = try PropertyListSerialization.data(fromPropertyList: root, format: binary ? .binary : .xml, options: 0)
            return (data, nulls)
        } catch {
            throw Failure("This can't be written as a property list: \(error.localizedDescription)")
        }
    }

    // MARK: XML

    /// XML as a tree: `{root: {"@attr": "…", "child": …, "#text": "…"}}`. Repeated children become arrays; an
    /// element with only text becomes a string.
    public static func parseXML(_ data: Data) throws(Failure) -> Value {
        guard let doc = try? XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever]), let root = doc.rootElement() else {
            throw Failure("This isn't well-formed XML.")
        }
        return .object([(root.name ?? "root", value(fromXML: root))])
    }

    static func value(fromXML e: XMLElement) -> Value {
        var pairs: [(String, Value)] = (e.attributes ?? []).map { ("@" + ($0.name ?? ""), .string($0.stringValue ?? "")) }
        var text = ""
        for node in e.children ?? [] {
            if let child = node as? XMLElement {
                let name = child.name ?? ""
                let v = value(fromXML: child)
                if let at = pairs.firstIndex(where: { $0.0 == name }) {
                    if case .array(let items) = pairs[at].1 {
                        pairs[at].1 = .array(items + [v])
                    } else {
                        pairs[at].1 = .array([pairs[at].1, v])
                    }
                } else {
                    pairs.append((name, v))
                }
            } else if node.kind == .text {
                text += node.stringValue ?? ""
            }
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if pairs.isEmpty { return .string(trimmed) }
        if !trimmed.isEmpty { pairs.append(("#text", .string(trimmed))) }
        return .object(pairs)
    }

    /// XML from a tree, the inverse of ``parseXML(_:)``. A single-key object names the root; anything else is
    /// wrapped in `<root>`.
    public static func xml(_ value: Value) -> String {
        var out = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
        if case .object(let pairs) = value, pairs.count == 1, !pairs[0].0.hasPrefix("@"), !pairs[0].0.hasPrefix("#") {
            if case .array = pairs[0].1 {
                element("root", .object(pairs), into: &out, depth: 0)
            } else {
                element(pairs[0].0, pairs[0].1, into: &out, depth: 0)
            }
        } else {
            element("root", value, into: &out, depth: 0)
        }
        return out
    }

    static func element(_ rawName: String, _ value: Value, into out: inout String, depth: Int) {
        let name = xmlName(rawName)
        let pad = String(repeating: "  ", count: depth)
        switch value {
        case .array(let items):
            for item in items { element(rawName, item, into: &out, depth: depth) }
        case .object(let pairs):
            let attributes = pairs.filter { $0.0.hasPrefix("@") }
            let children = pairs.filter { !$0.0.hasPrefix("@") && $0.0 != "#text" }
            let text = pairs.first { $0.0 == "#text" }.map { scalarText($0.1) }
            out += pad + "<" + name
            for (k, v) in attributes { out += " \(xmlName(String(k.dropFirst())))=\"\(escape(scalarText(v)))\"" }
            if children.isEmpty, text == nil { out += "/>\n"; return }
            out += ">"
            if let text { out += escape(text) }
            if !children.isEmpty {
                out += "\n"
                for (k, v) in children { element(k, v, into: &out, depth: depth + 1) }
                out += pad
            }
            out += "</\(name)>\n"
        default:
            let text = scalarText(value)
            out += text.isEmpty && value.isNull ? pad + "<\(name)/>\n" : pad + "<\(name)>\(escape(text))</\(name)>\n"
        }
    }

    static func scalarText(_ v: Value) -> String {
        switch v {
        case .string(let s): s
        case .number(let n): n
        case .bool(let b): b ? "true" : "false"
        case .null: ""
        default: json(v, pretty: false)
        }
    }

    /// A valid XML name: letters, digits, `-`, `_` and `.`; anything else becomes `_`, and a leading digit gets one.
    static func xmlName(_ s: String) -> String {
        var name = String(s.map { $0.isLetter || $0.isNumber || "-_.:".contains($0) ? $0 : "_" })
        if name.isEmpty || !(name.first!.isLetter || name.first == "_") { name = "_" + name }
        return name
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(
            of: ">", with: "&gt;"
        )
        .replacingOccurrences(of: "\"", with: "&quot;")
    }
}

public nonisolated extension DataTools.Value {
    var isNull: Bool { if case .null = self { true } else { false } }
}

// MARK: TOML

public nonisolated extension DataTools {
    /// TOML 1.0 as a tree: tables, arrays of tables, dotted and quoted keys, inline tables, every string form,
    /// hex/octal/binary integers, floats (inf and nan are refused, JSON can't hold them) and dates, which
    /// become strings.
    static func parseTOML(_ data: Data) throws(Failure) -> Value {
        var parser = TOMLParser(bytes: Array(data))
        try parser.document()
        return parser.root.value
    }

    /// TOML from a tree whose root is an object. Nulls have no TOML form and are left out.
    static func toml(_ value: Value) throws(Failure) -> String {
        guard case .object(let pairs) = value else { throw Failure("TOML needs an object (a table) at the top.") }
        var out = ""
        writeTable(pairs, path: [], into: &out)
        return out
    }

    private static func tomlKey(_ k: String) -> String {
        let bare =
            !k.isEmpty
            && k.unicodeScalars.allSatisfy {
                $0.isASCII && ($0.properties.isAlphabetic || ("0"..."9").contains($0) || $0 == "_" || $0 == "-")
            }
        return bare ? k : quote(k)
    }

    private static func isTable(_ v: Value) -> Bool { if case .object = v { true } else { false } }

    private static func isTableArray(_ v: Value) -> Bool {
        if case .array(let items) = v, !items.isEmpty, items.allSatisfy(isTable) { true } else { false }
    }

    private static func writeTable(_ pairs: [(String, Value)], path: [String], into out: inout String) {
        for (k, v) in pairs where !isTable(v) && !isTableArray(v) && !v.isNull {
            out += "\(tomlKey(k)) = \(inline(v))\n"
        }
        for (k, v) in pairs {
            let sub = path + [k]
            let header = sub.map(tomlKey).joined(separator: ".")
            if case .object(let inner) = v {
                out += (out.isEmpty ? "" : "\n") + "[\(header)]\n"
                writeTable(inner, path: sub, into: &out)
            } else if isTableArray(v), case .array(let items) = v {
                for case .object(let inner) in items {
                    out += (out.isEmpty ? "" : "\n") + "[[\(header)]]\n"
                    writeTable(inner, path: sub, into: &out)
                }
            }
        }
    }

    private static func inline(_ v: Value) -> String {
        switch v {
        case .string(let s): quote(s)
        case .number(let n): n
        case .bool(let b): b ? "true" : "false"
        case .null: "\"\""
        case .array(let items): "[" + items.filter { !$0.isNull }.map(inline).joined(separator: ", ") + "]"
        case .object(let pairs):
            "{" + pairs.filter { !$0.1.isNull }.map { "\(tomlKey($0.0)) = \(inline($0.1))" }.joined(separator: ", ") + "}"
        }
    }
}

/// A TOML table while it's being built, with what TOML needs to refuse redefinitions.
nonisolated final class TOMLTable {
    enum Item {
        case value(DataTools.Value)
        case table(TOMLTable)
        case tables([TOMLTable])
    }

    var keys: [String] = []
    var items: [String: Item] = [:]
    /// Defined by a [header] (so a second [header] is an error) or closed (an inline table).
    var explicit = false
    var sealed = false

    var value: DataTools.Value {
        .object(
            keys.map { key in
                switch items[key]! {
                case .value(let v): (key, v)
                case .table(let t): (key, t.value)
                case .tables(let ts): (key, .array(ts.map(\.value)))
                }
            })
    }

    func set(_ key: String, _ item: Item) {
        if items[key] == nil { keys.append(key) }
        items[key] = item
    }
}

nonisolated struct TOMLParser {
    typealias Failure = DataTools.Failure
    let bytes: [UInt8]
    var i = 0
    var line = 1
    /// Open `[`/`{` count; bounded so a pathological file can't overflow the stack.
    var depth = 0
    let root = TOMLTable()
    var current: TOMLTable

    init(bytes: [UInt8]) {
        self.bytes = bytes
        current = root
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { i = 3 }
    }

    func fail(_ message: String) -> Failure { Failure("The TOML can't be read at line \(line): \(message).") }

    var peek: UInt8? { i < bytes.count ? bytes[i] : nil }
    func at(_ s: String) -> Bool { bytes.count - i >= s.utf8.count && bytes[i..<i + s.utf8.count].elementsEqual(s.utf8) }

    mutating func spaces() { while let b = peek, b == 0x20 || b == 0x09 { i += 1 } }

    /// Whitespace, newlines and comments (inside arrays).
    mutating func blank() {
        while let b = peek {
            if b == 0x20 || b == 0x09 || b == 0x0D {
                i += 1
            } else if b == 0x0A {
                i += 1
                line += 1
            } else if b == UInt8(ascii: "#") {
                while let c = peek, c != 0x0A { i += 1 }
            } else {
                return
            }
        }
    }

    /// The end of a line: optional spaces and comment, then a newline or the end.
    mutating func endOfLine() throws(Failure) {
        spaces()
        if peek == UInt8(ascii: "#") { while let c = peek, c != 0x0A { i += 1 } }
        if peek == 0x0D { i += 1 }
        guard peek == nil || peek == 0x0A else { throw fail("expected the end of the line") }
        if peek == 0x0A { i += 1; line += 1 }
    }

    mutating func document() throws(Failure) {
        while true {
            blank()
            guard let b = peek else { return }
            if b == UInt8(ascii: "[") {
                let array = at("[[")
                i += array ? 2 : 1
                spaces()
                let path = try key()
                spaces()
                guard at(array ? "]]" : "]") else { throw fail("a table header isn't closed") }
                i += array ? 2 : 1
                try endOfLine()
                current = try header(path, array: array)
            } else {
                try keyValue(into: current)
                try endOfLine()
            }
        }
    }

    /// Finds or makes the table a [header] or [[header]] names.
    mutating func header(_ path: [String], array: Bool) throws(Failure) -> TOMLTable {
        var table = root
        for (n, k) in path.enumerated() {
            let last = n == path.count - 1
            switch table.items[k] {
            case nil:
                let t = TOMLTable()
                if last, array { table.set(k, .tables([t])) } else { table.set(k, .table(t)) }
                if last { t.explicit = true }
                table = t
            case .table(let t):
                guard !t.sealed, !(last && (array || t.explicit)) else { throw fail("“\(path.joined(separator: "."))” is defined twice") }
                if last { t.explicit = true }
                table = t
            case .tables(let ts):
                if last {
                    guard array else { throw fail("“\(k)” is an array of tables") }
                    let t = TOMLTable()
                    t.explicit = true
                    table.set(k, .tables(ts + [t]))
                    table = t
                } else {
                    table = ts.last!
                }
            case .value:
                throw fail("“\(k)” already holds a value")
            }
        }
        return table
    }

    mutating func keyValue(into table: TOMLTable) throws(Failure) {
        let path = try key()
        spaces()
        guard peek == UInt8(ascii: "=") else { throw fail("expected '=' after a key") }
        i += 1
        spaces()
        let v = try value()
        var t = table
        for k in path.dropLast() {
            switch t.items[k] {
            case nil:
                let sub = TOMLTable()
                t.set(k, .table(sub))
                t = sub
            case .table(let sub) where !sub.sealed && !sub.explicit: t = sub
            default: throw fail("“\(k)” is already defined")
            }
        }
        guard t.items[path.last!] == nil else { throw fail("“\(path.joined(separator: "."))” is defined twice") }
        t.set(path.last!, v)
    }

    mutating func key() throws(Failure) -> [String] {
        var parts: [String] = []
        while true {
            spaces()
            if peek == UInt8(ascii: "\"") || peek == UInt8(ascii: "'") {
                parts.append(try string())
            } else {
                let start = i
                while let b = peek,
                    (b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) || b == 0x5F || b == 0x2D
                {
                    i += 1
                }
                guard i > start else { throw fail("expected a key") }
                parts.append(String(decoding: bytes[start..<i], as: UTF8.self))
            }
            spaces()
            guard peek == UInt8(ascii: ".") else { return parts }
            i += 1
        }
    }

    mutating func value() throws(Failure) -> TOMLTable.Item {
        guard let b = peek else { throw fail("a value is missing") }
        let opens = b == UInt8(ascii: "[") || b == UInt8(ascii: "{")
        if opens {
            depth += 1
            guard depth <= DataTools.maxDepth else { throw fail("nested too deeply") }
        }
        defer { if opens { depth -= 1 } }
        switch b {
        case UInt8(ascii: "\""), UInt8(ascii: "'"): return .value(.string(try string()))
        case UInt8(ascii: "["):
            i += 1
            var items: [DataTools.Value] = []
            while true {
                blank()
                guard let c = peek else { throw fail("an array isn't closed") }
                if c == UInt8(ascii: "]") { i += 1; return .value(.array(items)) }
                switch try value() {
                case .value(let v): items.append(v)
                case .table(let t): items.append(t.value)
                case .tables: break
                }
                blank()
                if peek == UInt8(ascii: ",") { i += 1; continue }
                blank()
                guard peek == UInt8(ascii: "]") else { throw fail("expected ',' or ']' in an array") }
            }
        case UInt8(ascii: "{"):
            i += 1
            let table = TOMLTable()
            spaces()
            if peek == UInt8(ascii: "}") {
                i += 1
            } else {
                while true {
                    try keyValue(into: table)
                    spaces()
                    if peek == UInt8(ascii: ",") { i += 1; continue }
                    guard peek == UInt8(ascii: "}") else { throw fail("an inline table isn't closed on its line") }
                    i += 1
                    break
                }
            }
            table.sealed = true
            return .table(table)
        default:
            if at("true") { i += 4; return .value(.bool(true)) }
            if at("false") { i += 5; return .value(.bool(false)) }
            return .value(try scalar())
        }
    }

    /// Numbers and dates: read up to a delimiter, then classified.
    mutating func scalar() throws(Failure) -> DataTools.Value {
        let start = i
        while let b = peek, b != 0x0A, b != 0x0D, b != UInt8(ascii: ","), b != UInt8(ascii: "]"), b != UInt8(ascii: "}"),
            b != UInt8(ascii: "#")
        {
            // A space only belongs to a date-time ("1979-05-27 07:32:00").
            if b == 0x20 {
                let before = String(decoding: bytes[start..<i], as: UTF8.self)
                guard before.count == 10, before.dropFirst(4).first == "-", i + 1 < bytes.count, (0x30...0x39).contains(bytes[i + 1]) else {
                    break
                }
            }
            i += 1
        }
        let raw = String(decoding: bytes[start..<i], as: UTF8.self)
        guard !raw.isEmpty else { throw fail("a value is missing") }
        if raw.contains(":") || (raw.count >= 10 && raw.dropFirst(4).first == "-" && raw.first?.isNumber == true) {
            guard raw.allSatisfy({ $0.isNumber || "-:.TtZz+ ".contains($0) }) else { throw fail("“\(raw)” isn't a date") }
            return .string(raw.replacingOccurrences(of: " ", with: "T"))
        }
        let clean = raw.replacingOccurrences(of: "_", with: "")
        guard !raw.hasPrefix("_"), !raw.hasSuffix("_"), !raw.contains("__") else { throw fail("misplaced '_' in “\(raw)”") }
        for (prefix, radix) in [("0x", 16), ("0o", 8), ("0b", 2)] where clean.hasPrefix(prefix) {
            guard let n = Int64(clean.dropFirst(2), radix: radix) else { throw fail("“\(raw)” isn't a number") }
            return .number(String(n))
        }
        if ["inf", "+inf", "-inf", "nan", "+nan", "-nan"].contains(clean) { throw fail("JSON can't hold \(raw)") }
        let unsigned = clean.hasPrefix("+") || clean.hasPrefix("-") ? String(clean.dropFirst()) : clean
        guard Double(clean) != nil, !(unsigned.count > 1 && unsigned.hasPrefix("0") && unsigned.dropFirst().first?.isNumber == true) else {
            throw fail("“\(raw)” isn't a number")
        }
        return .number(clean.hasPrefix("+") ? String(clean.dropFirst()) : clean)
    }

    mutating func string() throws(Failure) -> String {
        let literal = peek == UInt8(ascii: "'")
        let delimiter = literal ? "'''" : "\"\"\""
        let multiline = at(delimiter)
        i += multiline ? 3 : 1
        if multiline, peek == 0x0D { i += 1 }
        if multiline, peek == 0x0A { i += 1; line += 1 }  // a newline right after the opening quotes is trimmed
        let quote: UInt8 = literal ? UInt8(ascii: "'") : UInt8(ascii: "\"")
        var out: [UInt8] = []
        while let b = peek {
            if multiline {
                if at(delimiter) {
                    // Up to two quotes may sit right before the closing three.
                    var extra = 0
                    while extra < 2, i + 3 + extra < bytes.count, bytes[i + 3 + extra] == quote { extra += 1 }
                    out += Array(repeating: quote, count: extra)
                    i += 3 + extra
                    return String(decoding: out, as: UTF8.self)
                }
            } else if b == quote {
                i += 1
                return String(decoding: out, as: UTF8.self)
            } else if b == 0x0A {
                throw fail("a string runs past the end of its line")
            }
            i += 1
            if b == 0x0A { line += 1 }
            guard !literal, b == UInt8(ascii: "\\") else { out.append(b); continue }
            guard let e = peek else { break }
            i += 1
            switch e {
            case UInt8(ascii: "n"): out.append(0x0A)
            case UInt8(ascii: "t"): out.append(0x09)
            case UInt8(ascii: "r"): out.append(0x0D)
            case UInt8(ascii: "b"): out.append(0x08)
            case UInt8(ascii: "f"): out.append(0x0C)
            case UInt8(ascii: "e"): out.append(0x1B)
            case UInt8(ascii: "\""): out.append(e)
            case UInt8(ascii: "\\"): out.append(e)
            case UInt8(ascii: "u"), UInt8(ascii: "U"), UInt8(ascii: "x"):
                let n = e == UInt8(ascii: "u") ? 4 : e == UInt8(ascii: "U") ? 8 : 2
                guard bytes.count - i >= n, let code = UInt32(String(decoding: bytes[i..<i + n], as: UTF8.self), radix: 16),
                    let scalar = Unicode.Scalar(code)
                else { throw fail("a bad \\\(Character(Unicode.Scalar(e))) escape") }
                i += n
                out += Array(String(Character(scalar)).utf8)
            case 0x20, 0x09, 0x0D, 0x0A:
                guard multiline else { throw fail("an unknown escape") }
                // A line-ending backslash trims the newline and the whitespace after it.
                i -= 1
                while let c = peek, c == 0x20 || c == 0x09 || c == 0x0D || c == 0x0A {
                    if c == 0x0A { line += 1 }
                    i += 1
                }
            default: throw fail("an unknown escape")
            }
        }
        throw fail("a string isn't closed")
    }
}
