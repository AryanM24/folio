public import Foundation

/// The entries of a `.bib` file: just enough for `\cite` autocomplete and hover.
public nonisolated enum BibTeX {
    public struct Entry: Sendable, Equatable, Identifiable {
        public var key: String
        /// `article`, `book`, `inproceedings`…, lowercased.
        public var type: String
        public var fields: [String: String]
        public var id: String { key }

        public var title: String { fields["title"].map(TeXStructure.clean) ?? "" }
        public var year: String { fields["year"] ?? fields["date"].map { String($0.prefix(4)) } ?? "" }
        /// "Knuth" or "Knuth and Lamport" or "Knuth et al."
        public var shortAuthors: String {
            guard let raw = fields["author"] ?? fields["editor"] else { return "" }
            let names = raw.components(separatedBy: " and ").map { name -> String in
                let trimmed = TeXStructure.clean(name)
                if let comma = trimmed.firstIndex(of: ",") { return String(trimmed[..<comma]) }
                return trimmed.split(separator: " ").last.map(String.init) ?? trimmed
            }
            switch names.count {
            case 0: return ""
            case 1: return names[0]
            case 2: return "\(names[0]) and \(names[1])"
            default: return "\(names[0]) et al."
            }
        }
    }

    public static func parse(_ text: String) -> [Entry] {
        var entries: [Entry] = []
        let chars = Array(text.unicodeScalars)
        let n = chars.count
        var i = 0
        func skipSpace() { while i < n, CharacterSet.whitespacesAndNewlines.contains(chars[i]) { i += 1 } }
        func read(until stop: (Unicode.Scalar) -> Bool) -> String {
            var out = String.UnicodeScalarView()
            while i < n, !stop(chars[i]) {
                out.append(chars[i])
                i += 1
            }
            return String(out)
        }
        /// A braced or quoted value, or a bare word/number; `#` concatenation is joined.
        func value() -> String {
            var parts: [String] = []
            while i < n {
                skipSpace()
                guard i < n else { break }
                if chars[i] == "{" {
                    var depth = 0
                    var out = String.UnicodeScalarView()
                    while i < n {
                        let c = chars[i]
                        if c == "{" {
                            depth += 1
                            if depth > 1 { out.append(c) }
                        } else if c == "}" {
                            depth -= 1
                            if depth == 0 {
                                i += 1
                                break
                            }
                            out.append(c)
                        } else {
                            out.append(c)
                        }
                        i += 1
                    }
                    parts.append(String(out))
                } else if chars[i] == "\"" {
                    i += 1
                    var depth = 0
                    var out = String.UnicodeScalarView()
                    while i < n, !(chars[i] == "\"" && depth == 0) {
                        if chars[i] == "{" { depth += 1 }
                        if chars[i] == "}" { depth -= 1 }
                        out.append(chars[i])
                        i += 1
                    }
                    i += 1
                    parts.append(String(out))
                } else {
                    parts.append(
                        read { $0 == "," || $0 == "}" || $0 == ")" || $0 == "#" || CharacterSet.whitespacesAndNewlines.contains($0) })
                }
                skipSpace()
                if i < n, chars[i] == "#" {
                    i += 1
                    continue
                }
                break
            }
            return parts.joined().split(whereSeparator: \.isNewline).joined(separator: " ")
        }

        while i < n {
            guard chars[i] == "@" else {
                i += 1
                continue
            }
            i += 1
            let type = read { $0 == "{" || $0 == "(" || CharacterSet.whitespacesAndNewlines.contains($0) }.lowercased()
            skipSpace()
            guard i < n, chars[i] == "{" || chars[i] == "(" else { continue }
            i += 1
            if type == "comment" || type == "preamble" || type == "string" { continue }
            skipSpace()
            let key = read { $0 == "," || $0 == "}" || CharacterSet.whitespacesAndNewlines.contains($0) }
            var fields: [String: String] = [:]
            while i < n {
                skipSpace()
                if i < n, chars[i] == "," {
                    i += 1
                    continue
                }
                if i >= n || chars[i] == "}" || chars[i] == ")" {
                    i += 1
                    break
                }
                if chars[i] == "@" { break }  // a missing closing brace: start over at the next entry
                let name = read { $0 == "=" || $0 == "," || $0 == "}" || CharacterSet.whitespacesAndNewlines.contains($0) }.lowercased()
                skipSpace()
                guard i < n, chars[i] == "=" else {
                    if name.isEmpty { i += 1 }
                    continue
                }
                i += 1
                fields[name] = value()
            }
            if !key.isEmpty { entries.append(Entry(key: key, type: type, fields: fields)) }
        }
        return entries
    }
}
