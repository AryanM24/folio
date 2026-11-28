import FolioCode
public import Foundation

/// Data and config conversions through one ordered tree (`DataTools`): plist (XML or binary), XML, TOML and
/// JSON5/JSONC to JSON, JSON to plist, TOML and XML, and plist ↔ XML plist. YAML is detected only: macOS has no
/// parser and Folio doesn't ship one.
public nonisolated enum DataConverter: FamilyConverter {
    public static let family: Format.Family = .data

    /// JSON is a spreadsheet source, so `SheetConverter` lists these targets for it and hands the job over.
    static let fromJSON: [Format] = [.plist, .toml, .xml]

    public static func targets(from source: Format) -> [Target] {
        switch source {
        case .plist:
            [
                Target(to: .json, fidelity: .lossless, losslessAvailable: true, drops: ["dates and data become text"]),
                Target(to: .xml, fidelity: .lossless, losslessAvailable: true, notes: "An XML property list."),
                Target(to: .plist, fidelity: .lossless, losslessAvailable: true, notes: "Rewritten as a binary property list."),
            ]
        case .xml:
            [
                Target(
                    to: .json, fidelity: .lossless, losslessAvailable: true, drops: ["comments", "processing instructions"],
                    notes: "Attributes become “@name” keys and mixed text “#text”."),
                Target(
                    to: .plist, fidelity: .lossless, losslessAvailable: true,
                    notes: "An XML property list becomes binary; other XML goes through JSON."),
                Target(to: .xml, fidelity: .lossless, losslessAvailable: true, drops: ["insignificant whitespace"], notes: "Minified."),
            ]
        case .json5:
            [Target(to: .json, fidelity: .lossless, losslessAvailable: true, drops: ["comments"])]
        case .toml:
            [Target(to: .json, fidelity: .lossless, losslessAvailable: true, drops: ["comments", "dates become text"])]
        case .json:
            [
                Target(to: .plist, fidelity: .lossless, losslessAvailable: false, drops: ["null values"]),
                Target(
                    to: .toml, fidelity: .lossless, losslessAvailable: false, drops: ["null values"],
                    notes: "The top level must be an object."),
                Target(to: .xml, fidelity: .contentOnly, losslessAvailable: false, notes: "Keys become elements, “@name” keys attributes."),
            ]
        default: []
        }
    }

    public static func convert(_ job: Job) async throws -> Outcome {
        try await offPool { try convertNow(job) }
    }

    static func convertNow(_ job: Job) throws -> Outcome {
        let data = try read(job.input)
        var dropped: [String] = []
        var method = "convert"
        let output: Data
        do {
            // plist ↔ XML plist and XML minifying keep the file's own model, not the tree.
            if job.source == .plist || (job.source == .xml && job.target == .plist && isPlist(data)) {
                let any = try PropertyListSerialization.propertyList(from: data, format: nil)
                if job.target != .json {
                    output = try PropertyListSerialization.data(
                        fromPropertyList: any, format: job.target == .xml ? .xml : .binary, options: 0)
                    return try finish(job, output, method: "rewrite", dropped: [])
                }
            }
            if job.source == .xml, job.target == .xml {
                guard let doc = try? XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever]) else {
                    throw ConvertError(.corruptInput, "This isn't well-formed XML.")
                }
                output = doc.xmlData(options: [])
                method = "minify"
                return try finish(job, output, method: method, dropped: [])
            }
            let tree = try parse(data, as: job.source)
            switch job.target {
            case .json: output = Data(DataTools.json(tree).utf8)
            case .plist:
                let (plist, nulls) = try DataTools.plist(tree, binary: true)
                if nulls > 0 { dropped.append("\(nulls) null values") }
                output = plist
            case .xml: output = Data(DataTools.xml(tree).utf8)
            case .toml:
                output = Data(try DataTools.toml(tree).utf8)
                if nulls(tree) > 0 { dropped.append("\(nulls(tree)) null values") }
            default: throw ConvertError(.unsupportedPair, "Folio can't write \(job.target.title) from \(job.source.title).")
            }
        } catch let error as ConvertError {
            throw error
        } catch let error as DataTools.Failure {
            throw ConvertError(.corruptInput, error.message)
        } catch {
            throw ConvertError(.corruptInput, "This isn't a readable \(job.source.title) file: \(error.localizedDescription)")
        }
        return try finish(job, output, method: method, dropped: dropped)
    }

    static func finish(_ job: Job, _ output: Data, method: String, dropped: [String]) throws -> Outcome {
        try output.write(to: job.output)
        var outcome = Outcome(fidelity: .lossless, method: method, details: ["bytes": .int(Int64(output.count))], dropped: dropped)
        if job.verify {
            // Same tree back (plists compared with sorted keys, as plists store them).
            let before = try? canonical(read(job.input), as: job.source, sorted: job.target == .plist || job.source == .plist)
            let after = try? canonical(output, as: job.target, sorted: job.target == .plist || job.source == .plist)
            // JSON → XML turns numbers into text, so only that the result parses is checked.
            let strict = dropped.isEmpty && !(job.source == .json && job.target == .xml)
            let passed = before != nil && (strict ? before == after : after != nil)
            outcome.verification = Verification(passed: passed, checks: ["opens", strict ? "same content" : "parses"])
        }
        return outcome
    }

    /// A comparable form of the content: its tree as minified JSON.
    static func canonical(_ data: Data, as format: Format, sorted: Bool) throws -> String {
        var tree = try parse(data, as: format)
        if format == .xml, isPlist(data) { tree = try DataTools.parsePlist(data) }
        if sorted { tree = sortKeys(tree) }
        return json(tree)
    }

    static func sortKeys(_ v: DataTools.Value) -> DataTools.Value {
        switch v {
        case .array(let items): .array(items.map(sortKeys))
        case .object(let pairs): .object(pairs.sorted { $0.0 < $1.0 }.map { ($0.0, sortKeys($0.1)) })
        case .number(let n): .number(Double(n).map { $0 == $0.rounded() && abs($0) < 1e15 ? String(Int64($0)) : "\($0)" } ?? n)
        default: v
        }
    }

    static func json(_ v: DataTools.Value) -> String { DataTools.json(v, pretty: false) }

    static func nulls(_ v: DataTools.Value) -> Int {
        switch v {
        case .null: 1
        case .array(let items): items.reduce(0) { $0 + nulls($1) }
        case .object(let pairs): pairs.reduce(0) { $0 + nulls($1.1) }
        default: 0
        }
    }

    static func parse(_ data: Data, as format: Format) throws -> DataTools.Value {
        switch format {
        case .json: try DataTools.parseJSON(data)
        case .json5: try DataTools.parseJSON(data, json5: true)
        case .plist: try DataTools.parsePlist(data)
        case .xml: try DataTools.parseXML(data)
        case .toml: try DataTools.parseTOML(data)
        case .yaml: throw ConvertError(.unsupportedInput, "Folio can't read YAML yet: macOS has no YAML parser.")
        default: throw ConvertError(.unsupportedInput, "\(format.title) isn't a data format.")
        }
    }

    static func isPlist(_ data: Data) -> Bool {
        data.starts(with: Array("bplist".utf8)) || String(decoding: data.prefix(512), as: UTF8.self).contains("<!DOCTYPE plist")
            || String(decoding: data.prefix(512), as: UTF8.self).contains("<plist")
    }

    static func read(_ url: URL) throws -> Data {
        do { return try Data(contentsOf: url, options: .mappedIfSafe) } catch {
            throw ConvertError(.notFound, "Couldn't read \(url.lastPathComponent).")
        }
    }

    public static func inspect(_ url: URL, format: Format) async throws -> [String: JSONValue] {
        try await offPool {
            let data = try read(url)
            var meta: [String: JSONValue] = [:]
            if format == .plist { meta["plist_format"] = .string(data.starts(with: Array("bplist".utf8)) ? "binary" : "xml") }
            guard format != .yaml, let tree = try? parse(data, as: format) else { return meta }
            switch tree {
            case .object(let pairs): meta["top_level"] = .string("object"); meta["keys"] = .int(Int64(pairs.count))
            case .array(let items): meta["top_level"] = .string("array"); meta["items"] = .int(Int64(items.count))
            default: meta["top_level"] = .string("value")
            }
            return meta
        }
    }

    /// The content as JSON, which every agent reads (fenced in Markdown).
    public static func extract(_ url: URL, format: Format, as kind: ExtractKind, options: ExtractOptions) async throws -> String {
        try await offPool {
            let data = try read(url)
            let text: String
            if format == .yaml {
                text = String(decoding: data, as: UTF8.self)
            } else {
                do { text = DataTools.json(try parse(data, as: format)) } catch let error as DataTools.Failure {
                    throw ConvertError(.corruptInput, error.message)
                }
            }
            return kind == .markdown ? "```\(format == .yaml ? "yaml" : "json")\n\(text)```\n" : text
        }
    }
}
