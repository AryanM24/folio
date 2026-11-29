import FolioKit
import SwiftUI

/// One saved version of a file on a Space drive, from `space history`.
nonisolated struct SpaceVersion: Identifiable, Hashable, Sendable {
    /// The timestamp as `space` printed it (or an ISO 8601 form of it), passed back to `--at`.
    let at: String
    let date: Date?
    let size: Int64?
    let who: String?
    var id: String { at }
}

/// Parsing and naming for the `space` CLI's output. Pure, so it's tested on sample text.
///
/// shortcut: the CLI's output format isn't documented. `history` is read as JSON when it
/// looks like JSON (an array, or an object holding one, with time/size/user keys under a
/// few likely names) and otherwise as one version per line: an ISO 8601 or
/// "yyyy-MM-dd HH:mm:ss" time, an optional size ("12 KB", "1048576"), and the rest as who.
/// Fix these against real output once Space is installed.
nonisolated enum SpaceHistory {
    static func parseVersions(_ output: String) -> [SpaceVersion] {
        let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
        let versions = text.hasPrefix("[") || text.hasPrefix("{") ? fromJSON(text) : fromLines(text)
        return versions.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    }

    private static func fromJSON(_ text: String) -> [SpaceVersion] {
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) else { return [] }
        var rows = object as? [[String: Any]]
        if rows == nil, let dict = object as? [String: Any] {
            rows = (dict["versions"] ?? dict["history"] ?? dict["items"]) as? [[String: Any]]
        }
        return (rows ?? []).compactMap { row in
            guard let time = first(row, ["at", "time", "timestamp", "created_at", "createdAt", "modified", "date"]) else { return nil }
            var date: Date?
            var at = ""
            if let string = time as? String {
                date = parseDate(string)
                at = string
            } else if let number = time as? Double {
                date = Date(timeIntervalSince1970: number > 1e11 ? number / 1000 : number)
                at = iso(date!)
            }
            guard !at.isEmpty else { return nil }
            let size = first(row, ["size", "bytes", "length"]).flatMap { ($0 as? NSNumber)?.int64Value ?? Int64("\($0)") }
            let who = first(row, ["user", "author", "by", "who", "email", "modified_by"]).map { "\($0)" }
            return SpaceVersion(at: at, date: date, size: size, who: who)
        }
    }

    private static func first(_ row: [String: Any], _ keys: [String]) -> Any? {
        keys.lazy.compactMap { row[$0] }.first { !($0 is NSNull) }
    }

    private static func fromLines(_ text: String) -> [SpaceVersion] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let tokens = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            var date: Date?
            var at = ""
            var consumed = Set<Int>()
            for (i, token) in tokens.enumerated() where date == nil {
                if let d = parseDate(token) {
                    (date, at) = (d, token)
                    consumed = [i]
                } else if i + 1 < tokens.count, let d = parseDate(token + " " + tokens[i + 1]) {
                    (date, at) = (d, iso(d))
                    consumed = [i, i + 1]
                }
            }
            guard let date else { return nil }
            var size: Int64?
            var who: [String] = []
            for (i, token) in tokens.enumerated() where !consumed.contains(i) {
                if size == nil, let bytes = parseSize(token, next: i + 1 < tokens.count ? tokens[i + 1] : nil) {
                    size = bytes.value
                    if bytes.usedNext { consumed.insert(i + 1) }
                } else if !consumed.contains(i), token.lowercased() != "by" {
                    who.append(token)
                }
            }
            return SpaceVersion(at: at, date: date, size: size, who: who.isEmpty ? nil : who.joined(separator: " "))
        }
    }

    /// "1048576", "12KB", or "12" followed by "KB".
    private static func parseSize(_ token: String, next: String?) -> (value: Int64, usedNext: Bool)? {
        let units: [String: Int64] = [
            "b": 1, "kb": 1000, "kib": 1024, "mb": 1_000_000, "mib": 1 << 20, "gb": 1_000_000_000, "gib": 1 << 30,
        ]
        let digits = token.prefix { $0.isNumber || $0 == "." }
        guard !digits.isEmpty, let number = Double(digits) else { return nil }
        let suffix = String(token.dropFirst(digits.count)).lowercased()
        if suffix.isEmpty {
            if let next, let unit = units[next.lowercased()] { return (Int64(number * Double(unit)), true) }
            return digits.contains(".") ? nil : (Int64(number), false)
        }
        return units[suffix].map { (Int64(number * Double($0)), false) }
    }

    static func parseDate(_ string: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: string) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        if let date = formatter.date(from: string) { return date }
        let plain = DateFormatter()
        plain.locale = Locale(identifier: "en_US_POSIX")
        plain.timeZone = TimeZone(identifier: "UTC")
        plain.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return plain.date(from: string)
    }

    static func iso(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    /// `space drives --json`: drive ids by lowercased name. shortcut: an array (or an object
    /// holding one) of objects with `id` (or `driveId`, `bucket`) and `name`.
    static func parseDriveIDs(_ json: String) -> [String: String] {
        guard let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) else { return [:] }
        let rows = (object as? [[String: Any]]) ?? ((object as? [String: Any])?["drives"] as? [[String: Any]]) ?? []
        var out: [String: String] = [:]
        for row in rows {
            guard let id = (row["id"] ?? row["driveId"] ?? row["bucket"]) as? String, let name = row["name"] as? String else { continue }
            out[name.lowercased()] = id
        }
        return out
    }

    /// The id `--bucket` takes for a mounted drive: its id from `space drives`, else its name.
    static func bucket(for drive: SpaceDrive, ids: [String: String]) -> String { ids[drive.name.lowercased()] ?? drive.name }

    /// The file's path inside the drive, without a leading slash. shortcut: assumes the CLI
    /// takes drive-relative paths this way.
    static func relativePath(of url: URL, in drive: SpaceDrive) -> String {
        let root = drive.url.standardizedFileURL.path(percentEncoded: false)
        let path = url.standardizedFileURL.path(percentEncoded: false)
        guard path.hasPrefix(root) else { return url.lastPathComponent }
        return String(path.dropFirst(root.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    /// A positional value for the `space` CLI must never start with "-", so a file named like a
    /// flag can't be read as an option.
    static func isSafeArgument(_ value: String) -> Bool { !value.isEmpty && !value.hasPrefix("-") }

    /// `--at` takes only timestamp characters: digits, `-:T.Z+` and spaces, starting with a digit.
    static func isTimestamp(_ value: String) -> Bool {
        value.first?.isNumber == true && value.allSatisfy { $0.isASCII && ($0.isNumber || "-:T.Z+ ".contains($0)) }
    }

    /// `space whoami`: the first line, minus a "Logged in as"-style lead-in. shortcut: format assumed.
    static func parseWhoami(_ output: String) -> String? {
        guard var line = output.split(whereSeparator: \.isNewline).first.map({ $0.trimmingCharacters(in: .whitespaces) }), !line.isEmpty
        else { return nil }
        for prefix in ["logged in as", "signed in as", "you are", "user:", "email:"] where line.lowercased().hasPrefix(prefix) {
            line = String(line.dropFirst(prefix.count)).trimmingCharacters(in: CharacterSet(charactersIn: ": ").union(.whitespaces))
        }
        return line.isEmpty ? nil : line
    }

    /// "Report (Space 2026-11-29 14.30).docx", next to the original, never overwriting.
    static func copyURL(of url: URL, at version: SpaceVersion) -> URL {
        let stamp = DateFormatter()
        stamp.dateFormat = "yyyy-MM-dd HH.mm"
        let label = version.date.map { stamp.string(from: $0) } ?? "older"
        return FolioTool.unique(
            in: url.deletingLastPathComponent(), name: url.deletingPathExtension().lastPathComponent + " (Space \(label))",
            ext: url.pathExtension)
    }
}

/// A file whose versions the sheet shows, for `.sheet(item:)`.
struct SpaceVersionsTarget: Identifiable {
    let url: URL
    var id: URL { url }
}

/// Loads and acts on one file's versions. Every CLI call runs off the main thread.
@Observable
final class SpaceVersionsModel {
    enum Phase: Equatable { case loading, ready, failed(String) }

    let url: URL
    private(set) var versions: [SpaceVersion] = []
    private(set) var phase = Phase.loading
    private(set) var busy = false
    private var bucket = ""
    private var path = ""

    init(url: URL) { self.url = url }

    func load() async {
        guard let drive = SpaceDrives.drive(containing: url) else { return phase = .failed("This file isn't on a Space drive.") }
        let target = url
        guard SpaceHistory.isSafeArgument(SpaceHistory.relativePath(of: target, in: drive)) else {
            return phase = .failed("Space versions aren't available for a file whose name starts with “-”.")
        }
        let (ids, history) = await Task.detached { () -> ([String: String], SpaceCLI.Output) in
            let ids = SpaceHistory.parseDriveIDs(SpaceCLI.run(["drives", "--json"], timeout: 10).out)
            let bucket = SpaceHistory.bucket(for: drive, ids: ids)
            guard SpaceHistory.isSafeArgument(bucket) else {
                return (ids, SpaceCLI.Output(status: 1, out: "", err: "Unexpected Space drive id."))
            }
            return (ids, SpaceCLI.run(["history", "--bucket", bucket, SpaceHistory.relativePath(of: target, in: drive)]))
        }.value
        bucket = SpaceHistory.bucket(for: drive, ids: ids)
        path = SpaceHistory.relativePath(of: url, in: drive)
        guard history.succeeded else {
            return phase = .failed(history.err.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty ?? "space history failed.")
        }
        versions = SpaceHistory.parseVersions(history.out)
        phase = .ready
    }

    /// Fetches the version into a temporary file with the original name, and opens Quick Look on it.
    func preview(_ version: SpaceVersion) async -> String? {
        let folder = FileManager.default.temporaryDirectory.appending(path: "Folio Space Versions/\(UUID().uuidString)")
        let file = folder.appending(path: url.lastPathComponent)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let error = await fetch(version, to: file) { return error }
        QuickLook.shared.show([file])
        return nil
    }

    func saveCopy(_ version: SpaceVersion) async -> (URL?, String?) {
        let copy = SpaceHistory.copyURL(of: url, at: version)
        if let error = await fetch(version, to: copy) {
            try? FileManager.default.removeItem(at: copy)
            return (nil, error)
        }
        return (copy, nil)
    }

    /// `space restore` makes the old content the newest version; nothing is deleted.
    func restore(_ version: SpaceVersion) async -> String? {
        let (bucket, path) = (bucket, path)
        guard Self.argumentsAreSafe(bucket, path, version) else { return "That version can't be restored safely." }
        busy = true
        defer { busy = false }
        let output = await Task.detached { SpaceCLI.run(["restore", "--bucket", bucket, path, "--at", version.at], timeout: 60) }.value
        return output.succeeded ? nil : (output.err.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty ?? "space restore failed.")
    }

    private func fetch(_ version: SpaceVersion, to file: URL) async -> String? {
        let (bucket, path) = (bucket, path)
        guard Self.argumentsAreSafe(bucket, path, version) else { return "That version can't be fetched safely." }
        busy = true
        defer { busy = false }
        let output = await Task.detached {
            SpaceCLI.run(["show", "--bucket", bucket, path, "--at", version.at], outputFile: file, timeout: 120)
        }.value
        return output.succeeded ? nil : (output.err.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty ?? "space show failed.")
    }
}

extension SpaceVersionsModel {
    fileprivate static func argumentsAreSafe(_ bucket: String, _ path: String, _ version: SpaceVersion) -> Bool {
        SpaceHistory.isSafeArgument(bucket) && SpaceHistory.isSafeArgument(path) && SpaceHistory.isTimestamp(version.at)
    }
}

extension String {
    fileprivate nonisolated var nonEmpty: String? { isEmpty ? nil : self }
}

/// The versions of a file on Space: pick one to preview, save a copy, or restore.
struct SpaceVersionsSheet: View {
    let model: WorkspaceModel
    @State private var versions: SpaceVersionsModel
    @State private var selected: SpaceVersion.ID?
    @State private var confirmRestore = false
    @State private var problem: String?
    @Environment(\.dismiss) private var dismiss

    init(url: URL, model: WorkspaceModel) {
        self.model = model
        _versions = State(initialValue: SpaceVersionsModel(url: url))
    }

    private var chosen: SpaceVersion? { versions.versions.first { $0.id == selected } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Space Versions").font(.system(size: 15, weight: .semibold)).foregroundStyle(Hero.foreground)
                Text(versions.url.lastPathComponent).font(.system(size: 12)).foregroundStyle(Hero.muted).lineLimit(1)
            }
            Group {
                switch versions.phase {
                case .loading:
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
                case .failed(let reason):
                    Text(reason).font(.system(size: 13)).foregroundStyle(Hero.muted).frame(maxWidth: .infinity, maxHeight: .infinity)
                case .ready where versions.versions.isEmpty:
                    Text("Space has no earlier versions of this file.").font(.system(size: 13)).foregroundStyle(Hero.muted)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .ready:
                    List(versions.versions, selection: $selected) { version in
                        HStack {
                            Text(version.date.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? version.at)
                            Spacer()
                            if let who = version.who { Text(who).foregroundStyle(Hero.muted).lineLimit(1) }
                            if let size = version.size {
                                Text(formattedSize(size)).foregroundStyle(Hero.muted).monospacedDigit().frame(
                                    width: 70, alignment: .trailing)
                            }
                        }
                        .font(.system(size: 13))
                        .tag(version.id)
                    }
                }
            }
            .frame(height: 240)
            if let problem { Text(problem).font(.system(size: 12)).foregroundStyle(Hero.danger) }
            Text("Space keeps every version. Restoring makes the old one the newest and deletes nothing.")
                .font(.system(size: 12)).foregroundStyle(Hero.muted)
            HStack {
                Button("Preview") { run { await versions.preview($0) } }
                    .buttonStyle(.hero(.secondary, size: .sm))
                Button("Save a Copy") { saveCopy() }
                    .buttonStyle(.hero(.secondary, size: .sm))
                Button("Restore This Version") { confirmRestore = true }
                    .buttonStyle(.hero(.secondary, size: .sm))
                Spacer()
                if versions.busy { ProgressView().controlSize(.small) }
                Button("Done") { dismiss() }
                    .buttonStyle(.hero(.primary, size: .sm))
                    .keyboardShortcut(.cancelAction)
            }
            .disabled(chosen == nil || versions.busy)
        }
        .padding(20)
        .frame(width: 520)
        .background(Hero.background)
        .task { await versions.load() }
        .confirmationDialog("Restore this version?", isPresented: $confirmRestore) {
            Button("Restore") {
                run {
                    await versions.restore($0)
                } done: {
                    model.show(Toast(message: "Restored the version from Space"))
                }
            }
        } message: {
            Text("The file goes back to how it was then, as a new version. Nothing is deleted.")
        }
    }

    private func saveCopy() {
        guard let version = chosen else { return }
        problem = nil
        Task {
            let (copy, error) = await versions.saveCopy(version)
            problem = error
            if let copy { model.show(Toast(message: "Saved \(copy.lastPathComponent)")) }
        }
    }

    private func run(_ action: @escaping (SpaceVersion) async -> String?, done: (() -> Void)? = nil) {
        guard let version = chosen else { return }
        problem = nil
        Task {
            problem = await action(version)
            if problem == nil { done?() }
        }
    }
}
