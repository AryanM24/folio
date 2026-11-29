import Foundation

/// Turns the TypeScript agents write into JavaScript that JavaScriptCore runs, by deleting
/// type syntax and changing nothing else (like `tsc --isolatedModules` without the checker):
/// annotations on variables, parameters and return types, `as` / `satisfies` casts, `!`
/// non-null assertions, generic parameters, `interface` and `type` declarations.
///
/// shortcut: a token scanner with a small type parser, not a TypeScript compiler. Enums,
/// namespaces, decorators and parameter properties aren't supported; a script that uses them
/// fails to parse and the error says to use plain JavaScript. Upgrade to a real transpiler only
/// if agents hit that in practice.
nonisolated enum TypeStripper {
    static func strip(_ source: String) -> String {
        var scanner = Scanner(tokens: Lexer.tokens(source))
        return scanner.run()
    }

    // MARK: Tokens

    struct Token {
        enum Kind { case word, number, string, punct, space, comment }
        let kind: Kind
        let text: String
    }

    enum Lexer {
        static let punctuators = [
            "...", "===", "!==", "**=", "??=", "||=", "&&=", ">>>", "=>", "==", "!=", "<=", ">=", "&&", "||", "??", "?.", "++", "--",
            "+=", "-=", "*=", "/=", "%=", "**",
        ]

        static func tokens(_ source: String) -> [Token] {
            let s = Array(source)
            var out: [Token] = []
            var i = 0
            func lastSignificant() -> Token? { out.last { $0.kind != .space && $0.kind != .comment } }
            while i < s.count {
                let c = s[i]
                let start = i
                if c.isWhitespace {
                    while i < s.count, s[i].isWhitespace { i += 1 }
                    out.append(Token(kind: .space, text: String(s[start..<i])))
                } else if c == "/", i + 1 < s.count, s[i + 1] == "/" {
                    while i < s.count, s[i] != "\n" { i += 1 }
                    out.append(Token(kind: .comment, text: String(s[start..<i])))
                } else if c == "/", i + 1 < s.count, s[i + 1] == "*" {
                    i += 2
                    while i + 1 < s.count, !(s[i] == "*" && s[i + 1] == "/") { i += 1 }
                    i = min(i + 2, s.count)
                    out.append(Token(kind: .comment, text: String(s[start..<i])))
                } else if c == "\"" || c == "'" || c == "`" {
                    i = skipString(s, from: i)
                    out.append(Token(kind: .string, text: String(s[start..<i])))
                } else if c == "/", isRegexStart(after: lastSignificant()) {
                    i += 1
                    var inClass = false
                    while i < s.count, s[i] != "\n" {
                        if s[i] == "\\" {
                            i += 2
                            continue
                        }
                        if s[i] == "[" { inClass = true } else if s[i] == "]" { inClass = false } else if s[i] == "/", !inClass { break }
                        i += 1
                    }
                    i = min(i + 1, s.count)
                    while i < s.count, s[i].isLetter { i += 1 }
                    out.append(Token(kind: .string, text: String(s[start..<i])))
                } else if c.isLetter || c == "_" || c == "$" {
                    while i < s.count, s[i].isLetter || s[i].isNumber || s[i] == "_" || s[i] == "$" { i += 1 }
                    out.append(Token(kind: .word, text: String(s[start..<i])))
                } else if c.isNumber {
                    while i < s.count, s[i].isLetter || s[i].isNumber || s[i] == "." || s[i] == "_" { i += 1 }
                    out.append(Token(kind: .number, text: String(s[start..<i])))
                } else {
                    let rest = String(s[i..<min(i + 4, s.count)])
                    let p = punctuators.first { rest.hasPrefix($0) } ?? String(c)
                    i += p.count
                    out.append(Token(kind: .punct, text: p))
                }
            }
            return out
        }

        /// Past the closing quote; template literals skip `${…}` with nesting.
        private static func skipString(_ s: [Character], from start: Int) -> Int {
            let quote = s[start]
            var i = start + 1
            var depth = 0
            while i < s.count {
                let c = s[i]
                if c == "\\" {
                    i += 2
                    continue
                }
                if quote == "`" {
                    if c == "$", i + 1 < s.count, s[i + 1] == "{" {
                        depth += 1
                        i += 2
                        continue
                    }
                    if c == "}", depth > 0 { depth -= 1 } else if c == "`", depth == 0 { return i + 1 }
                } else if c == quote || c == "\n" {
                    return i + 1
                }
                i += 1
            }
            return i
        }

        private static func isRegexStart(after token: Token?) -> Bool {
            guard let token else { return true }
            switch token.kind {
            case .number, .string: return false
            case .word:
                return ["return", "typeof", "case", "in", "of", "new", "delete", "void", "throw", "else", "do"].contains(token.text)
            default: return ![")", "]", "}"].contains(token.text)
            }
        }
    }

    // MARK: Stripping

    struct Scanner {
        let tokens: [Token]
        var i = 0
        var out = ""
        /// One entry per open bracket: its text and, for `(` and `{`, whether `:` there starts a type.
        var stack: [(open: String, typed: Bool)] = []
        /// `?` of ternaries still waiting for their `:`, per bracket depth.
        var ternaries: [Int] = [0]
        /// Set after dropping `export`/`declare`, so the declaration that follows still counts as a statement start.
        var declarationNext = false

        init(tokens: [Token]) { self.tokens = tokens }

        mutating func run() -> String {
            while i < tokens.count { step() }
            return out
        }

        // Navigation over significant tokens.

        func next(from index: Int) -> Int? {
            var j = index
            while j < tokens.count, tokens[j].kind == .space || tokens[j].kind == .comment { j += 1 }
            return j < tokens.count ? j : nil
        }

        func previous(from index: Int) -> Token? {
            var j = index - 1
            while j >= 0, tokens[j].kind == .space || tokens[j].kind == .comment { j -= 1 }
            return j >= 0 ? tokens[j] : nil
        }

        func text(_ index: Int?) -> String? { index.map { tokens[$0].text } }

        /// The index just past the bracket that closes the one at `index`.
        /// In a type (`inType`), `<…>` may hold object types with `{`, `}` and `;`.
        func matching(_ index: Int, inType: Bool = false) -> Int? {
            let pairs: [String: String] = ["(": ")", "[": "]", "{": "}", "<": ">"]
            guard let close = pairs[tokens[index].text] else { return nil }
            let open = tokens[index].text
            var depth = 0
            var j = index
            while j < tokens.count {
                let t = tokens[j].text
                if tokens[j].kind == .punct {
                    if t == open {
                        depth += 1
                    } else if t == close {
                        depth -= 1
                        if depth == 0 { return j + 1 }
                    } else if open == "<", t == ">>" || t == ">>>" {
                        depth -= t.count
                        if depth <= 0 { return depth == 0 ? j + 1 : nil }
                    } else if open == "<", !inType, [";", "{", "}", "=>", "&&", "||"].contains(t) {
                        return nil  // a less-than, not generics
                    }
                }
                j += 1
            }
            return nil
        }

        static let valueWords: Set<String> = ["this", "true", "false", "null", "undefined", "super"]
        static let keywords: Set<String> = [
            "return", "typeof", "case", "in", "of", "new", "delete", "void", "throw", "else", "do", "if", "for", "while", "await",
            "yield", "instanceof", "const", "let", "var", "function", "async", "class", "export", "import", "default", "switch",
        ]

        func endsExpression(_ token: Token?) -> Bool {
            guard let token else { return false }
            switch token.kind {
            case .number, .string: return true
            case .word: return !Self.keywords.contains(token.text) || Self.valueWords.contains(token.text)
            case .punct: return [")", "]", "}"].contains(token.text)
            default: return false
            }
        }

        mutating func emit(_ index: Int) { out += tokens[index].text }

        mutating func step() {
            let token = tokens[i]
            guard token.kind == .word || token.kind == .punct else {
                emit(i)
                i += 1
                return
            }
            let prev = previous(from: i)
            let atStatementStart = declarationNext || prev == nil || [";", "{", "}"].contains(prev!.text)
            declarationNext = false

            if token.kind == .word {
                // `export`/`declare` before a type declaration go with it.
                if ["export", "declare"].contains(token.text), let n = next(from: i + 1),
                    ["interface", "type"].contains(tokens[n].text), atStatementStart
                {
                    i = n
                    declarationNext = true
                    return
                }
                if token.text == "interface", atStatementStart, let n = next(from: i + 1), tokens[n].kind == .word,
                    let brace = (n..<tokens.count).first(where: { tokens[$0].text == "{" }), let end = matching(brace)
                {
                    i = end
                    return
                }
                if token.text == "type", atStatementStart, let n = next(from: i + 1), tokens[n].kind == .word,
                    let after = next(from: n + 1), ["=", "<"].contains(tokens[after].text)
                {
                    i = skipTypeAlias(from: after)
                    return
                }
                if ["as", "satisfies"].contains(token.text), endsExpression(prev), let n = next(from: i + 1) {
                    if tokens[n].text == "const" {
                        i = n + 1
                    } else {
                        i = skipType(from: n)
                    }
                    return
                }
                if ["let", "const", "var"].contains(token.text) {
                    emit(i)
                    i += 1
                    // `const { a, b }: Type = …`
                    if let n = next(from: i), ["{", "["].contains(tokens[n].text), let end = matching(n) {
                        while i < end {
                            emit(i)
                            i += 1
                        }
                        if let colon = next(from: i), tokens[colon].text == ":" { i = skipType(from: colon + 1) }
                        return
                    }
                    // `let name: Type`, `let name!: Type`
                    if let n = next(from: i), tokens[n].kind == .word {
                        while i <= n {
                            emit(i)
                            i += 1
                        }
                        if let bang = next(from: i), tokens[bang].text == "!", text(next(from: bang + 1)) == ":" { i = bang + 1 }
                        if let colon = next(from: i), tokens[colon].text == ":" { i = skipType(from: colon + 1) }
                    }
                    return
                }
                // Generic parameters after a declared or called name: `function f<T>(`, `f<T>(`.
                if let n = next(from: i + 1), tokens[n].text == "<", let end = matching(n), text(next(from: end)) == "(",
                    prev?.text == "function" || prev?.text == "class" || looksLikeTypeArguments(n, end)
                {
                    emit(i)
                    i = end
                    return
                }
            }

            switch token.text {
            case "(", "{", "[":
                let typed = token.text == "(" || (token.text == "{" && !opensObjectLiteral(after: prev))
                stack.append((token.text, typed))
                ternaries.append(0)
                emit(i)
                i += 1
            case ")", "}", "]":
                if !stack.isEmpty {
                    stack.removeLast()
                    ternaries.removeLast()
                }
                emit(i)
                i += 1
                // `): ReturnType {` / `): ReturnType =>`
                if token.text == ")", let colon = next(from: i), tokens[colon].text == ":", ternaries.last == 0, stack.last?.typed ?? true {
                    let end = skipType(from: colon + 1)
                    if let after = next(from: end), ["{", "=>"].contains(tokens[after].text) { i = end }
                }
            case "?":
                // `name?:` in parameters and object types is optional-ness, not a ternary.
                if prev?.kind == .word, text(next(from: i + 1)) == ":", stack.last?.open == "(" {
                    i += 1
                } else {
                    ternaries[ternaries.count - 1] += 1
                    emit(i)
                    i += 1
                }
            case ":":
                if ternaries.last ?? 0 > 0 {
                    ternaries[ternaries.count - 1] -= 1
                    emit(i)
                    i += 1
                } else if stack.last?.open == "(", let prev, prev.kind == .word || ["]", "}", "?"].contains(prev.text) {
                    i = skipType(from: i + 1)  // parameter annotation
                } else {
                    emit(i)
                    i += 1
                }
            case "!":
                // Non-null assertion: `x!.y`, `f(x!)`.
                if endsExpression(prev),
                    next(from: i + 1).map({ [".", ")", "]", ",", ";", "?.", "[", "}"].contains(tokens[$0].text) }) ?? true
                {
                    i += 1
                } else {
                    emit(i)
                    i += 1
                }
            default:
                emit(i)
                i += 1
            }
        }

        func opensObjectLiteral(after prev: Token?) -> Bool {
            guard let prev else { return false }
            if prev.kind == .word { return ["return", "typeof", "in", "of", "case", "await", "yield"].contains(prev.text) }
            return ["=", "(", ",", ":", "[", "?", "||", "&&", "??", "...", "!", "+", "-"].contains(prev.text)
        }

        /// `<…>` between a name and `(` holds only type-ish tokens.
        func looksLikeTypeArguments(_ start: Int, _ end: Int) -> Bool {
            tokens[(start + 1)..<(end - 1)].allSatisfy { t in
                t.kind == .word || t.kind == .space || t.kind == .string
                    || [",", ".", "[", "]", "|", "&", "<", ">", "{", "}", ":", ";"].contains(t.text)
            }
        }

        /// Past `= Type;` of a type alias, including generic parameters before the `=`.
        func skipTypeAlias(from index: Int) -> Int {
            var j = index
            if tokens[j].text == "<", let end = matching(j, inType: true) { j = next(from: end) ?? end }
            guard tokens[j].text == "=" else { return j }
            j = skipType(from: j + 1)
            if let n = next(from: j), tokens[n].text == ";" { j = n + 1 }
            return j
        }

        /// Past one type expression starting at (or after whitespace from) `index`.
        func skipType(from index: Int) -> Int {
            guard var j = next(from: index) else { return tokens.count }
            if ["|", "&"].contains(tokens[j].text) { j = next(from: j + 1) ?? j }
            j = skipPrimaryType(j)
            while let n = next(from: j) {
                let t = tokens[n].text
                if t == "|" || t == "&" {
                    guard let m = next(from: n + 1) else { return n + 1 }
                    j = skipPrimaryType(m)
                } else if t == "[", text(next(from: n + 1)) == "]" {
                    j = next(from: n + 1)! + 1
                } else if t == "extends", let m = next(from: n + 1) {
                    j = skipPrimaryType(m)  // conditional types: keep it simple
                } else {
                    break
                }
            }
            return j
        }

        func skipPrimaryType(_ index: Int) -> Int {
            var j = index
            let t = tokens[j].text
            if ["typeof", "keyof", "readonly", "unique", "infer"].contains(t), let n = next(from: j + 1) { return skipPrimaryType(n) }
            if ["{", "[", "("].contains(t), let end = matching(j) {
                j = end
                // Function types: `(a: T) => R`
                if t == "(", let arrow = next(from: j), tokens[arrow].text == "=>" { return skipType(from: arrow + 1) }
                return j
            }
            if tokens[j].kind == .string || tokens[j].kind == .number || t == "-" {
                return t == "-" ? (next(from: j + 1).map { $0 + 1 } ?? j + 1) : j + 1
            }
            guard tokens[j].kind == .word else { return j }
            j += 1
            // Qualified names and type arguments: `A.B<C>`.
            while let n = next(from: j) {
                if tokens[n].text == ".", let m = next(from: n + 1), tokens[m].kind == .word {
                    j = m + 1
                } else if tokens[n].text == "<", let end = matching(n, inType: true) {
                    j = end
                } else {
                    break
                }
            }
            return j
        }
    }
}
