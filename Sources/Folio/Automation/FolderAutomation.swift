import AppKit
import FolioAgent
import FolioKit

/// Runs watched-folder rules while Folio is open (the menu-bar shelf keeps it open with no
/// windows). One FSEvents stream covers every enabled rule's folder.
///
/// Safety: actions are limited to a catalog tool (which writes new files), a move under a
/// free name, a Finder tag, or the Trash. Nothing is deleted or overwritten. Every run is
/// recorded with the steps that undo it, newest first, in ``activity``. Folders come from an
/// open panel, and are checked against the same deny list agents get (no ~/Library, no system
/// folders), in case Rules.json was edited by hand.
@Observable
final class FolderAutomation {
    static let shared = FolderAutomation()
    static let activityLimit = 50

    /// One rule applied to one file.
    struct Run: Identifiable {
        let id = UUID()
        let rule: String
        let file: String
        let date = Date()
        var steps: [String]
        var error: String?
        fileprivate var undo: [UndoStep]
        var undone = false
        var canUndo: Bool { !undone && !undo.isEmpty }
    }

    fileprivate enum UndoStep {
        case move(from: URL, to: URL)
        case untag(URL, String)
        /// A tool's output: to the Trash, never deleted.
        case trash(URL)
    }

    private(set) var rules: [FolderRule] = []
    private(set) var activity: [Run] = []
    private(set) var lastError: String?

    @ObservationIgnored private let store: RuleStore
    @ObservationIgnored private let log = Log.make("Automation")
    @ObservationIgnored private var watcher: FSEventsWatcher?
    /// Space drives may not send FSEvents: their folders are polled for new files too.
    @ObservationIgnored private var pollers: [SpacePoller] = []
    @ObservationIgnored private var started = false
    /// "rule id|file number": each rule handles a file once per session, which also stops
    /// two rules from moving a file back and forth forever.
    @ObservationIgnored private var handled: Set<String> = []
    /// File numbers of tool outputs, which rules never pick up (no compress-the-compressed loops).
    @ObservationIgnored private var produced: Set<UInt64> = []
    @ObservationIgnored private var inFlight: Set<String> = []
    /// Moves a file to the Trash and returns where it went (injected in tests, so they leave
    /// the real Trash alone).
    @ObservationIgnored private let trash: @Sendable (URL) async throws -> URL

    init(store: RuleStore = .standard, trash: @escaping @Sendable (URL) async throws -> URL = ScreenshotFile.recycle) {
        self.store = store
        self.trash = trash
    }

    /// Loads the rules and starts watching. Safe to call more than once.
    func start() {
        guard !started else { return }
        started = true
        rules = store.load()
        rewatch()
    }

    // MARK: Editing

    // Each edit takes the window's undo manager, when there is one, and registers its inverse there.

    /// Adds the rule (at `index`, else last) or replaces the one with its id.
    func save(_ rule: FolderRule, at index: Int? = nil, undoManager: UndoManager? = nil, actionName: String = "Save Rule") {
        let old = rules.firstIndex(where: { $0.id == rule.id }).map { rules[$0] }
        if let i = rules.firstIndex(where: { $0.id == rule.id }) {
            rules[i] = rule
        } else {
            rules.insert(rule, at: min(index ?? rules.count, rules.count))
        }
        persist()
        undoManager?.registerUndo(withTarget: self) { automation in
            if let old {
                automation.save(old, undoManager: undoManager, actionName: actionName)
            } else {
                automation.remove(rule.id, undoManager: undoManager, actionName: actionName)
            }
        }
        undoManager?.setActionName(actionName)
    }

    /// Removes the rule only; files are never touched.
    func remove(_ id: FolderRule.ID, undoManager: UndoManager? = nil, actionName: String = "Remove Rule") {
        guard let i = rules.firstIndex(where: { $0.id == id }) else { return }
        let rule = rules.remove(at: i)
        persist()
        undoManager?.registerUndo(withTarget: self) { automation in
            automation.save(rule, at: i, undoManager: undoManager, actionName: actionName)
        }
        undoManager?.setActionName(actionName)
    }

    func setEnabled(_ enabled: Bool, _ id: FolderRule.ID, undoManager: UndoManager? = nil) {
        guard var rule = rules.first(where: { $0.id == id }), rule.enabled != enabled else { return }
        rule.enabled = enabled
        save(rule, undoManager: undoManager, actionName: enabled ? "Turn On Rule" : "Turn Off Rule")
    }

    private func persist() {
        do {
            try store.save(rules)
            lastError = nil
        } catch {
            lastError = "Couldn't save the rules: \(error.localizedDescription)"
        }
        rewatch()
    }

    private func rewatch() {
        watcher?.cancel()
        let folders = Set(rules.filter(\.enabled).compactMap { Self.allowed($0.folder)?.path }).map { URL(fileURLWithPath: $0) }
        watcher = FSEventsWatcher(folders) { [weak self] urls in self?.changed(urls) }
        pollers.forEach { $0.cancel() }
        pollers = folders.filter(SpaceDrives.isOnSpace).map { folder in
            SpacePoller(folder) { [weak self] changed, _ in self?.changed(changed) }
        }
    }

    /// The deny list agents get: home, external volumes and this user's temporary folder,
    /// never Library or system folders.
    nonisolated static func allowed(_ path: String) -> URL? {
        let fm = FileManager.default
        let policy = PathPolicy(roots: [fm.homeDirectoryForCurrentUser, URL(fileURLWithPath: "/Volumes"), fm.temporaryDirectory])
        return try? policy.check(path, .write)
    }

    // MARK: Matching

    /// Which enabled rules cover `url`: a direct child of the folder, or anywhere under it
    /// when the rule includes subfolders.
    func rules(covering url: URL) -> [FolderRule] {
        rules.filter { rule in
            guard rule.enabled, let folder = Self.allowed(rule.folder) else { return false }
            let parent = url.deletingLastPathComponent().standardizedFileURL.path
            let base = folder.standardizedFileURL.path
            return parent == base || (rule.includeSubfolders && parent.hasPrefix(base + "/"))
        }
    }

    private func changed(_ urls: [URL]) {
        for url in Set(urls) where !inFlight.contains(url.path) {
            let covering = rules(covering: url)
            guard !covering.isEmpty else { continue }
            inFlight.insert(url.path)
            Task {
                defer { inFlight.remove(url.path) }
                // A file that's still growing (a download, a copy) waits until its size settles.
                guard let file = await Self.settled(url) else { return }
                for rule in covering where RuleMatcher.matches(rule, file) {
                    guard FileManager.default.fileExists(atPath: url.path) else { break }
                    await run(rule, on: url)
                }
            }
        }
    }

    /// Reads the file twice a second apart, off the main thread; `nil` while it's still changing.
    nonisolated private static func settled(_ url: URL) async -> RuleFile? {
        guard let first = await read(url) else { return nil }
        try? await Task.sleep(for: .seconds(1))
        guard let second = await read(url), second.size == first.size, second.modified == first.modified else { return nil }
        return second
    }

    nonisolated private static func read(_ url: URL) async -> RuleFile? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async { continuation.resume(returning: RuleFile.read(url)) }
        }
    }

    /// The files in `rule`'s folder that match right now, for the editor's live preview.
    /// Lists on a GCD thread and stops after `limit` files looked at.
    nonisolated static func preview(_ rule: FolderRule, limit: Int = 5000) async -> [URL] {
        guard let folder = allowed(rule.folder) else { return [] }
        // On Space every file looked at is a network round trip, so look at fewer.
        let limit = SpaceDrives.isOnSpace(folder) ? min(limit, 500) : limit
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let fm = FileManager.default
                var urls: [URL] = []
                if rule.includeSubfolders {
                    let items = fm.enumerator(
                        at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants])
                    while let url = items?.nextObject() as? URL, urls.count < limit { urls.append(url) }
                } else {
                    urls = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
                }
                let now = Date()
                let matching = urls.prefix(limit).filter { url in
                    RuleFile.read(url).map { RuleMatcher.matches(rule, $0, now: now) } ?? false
                }
                continuation.resume(
                    returning: matching.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending })
            }
        }
    }

    /// Runs `rule` on files that already match (the editor's "Save and run").
    func runNow(_ rule: FolderRule, on urls: [URL]) {
        Task {
            for url in urls { await run(rule, on: url) }
        }
    }

    // MARK: Running

    private func run(_ rule: FolderRule, on url: URL) async {
        guard let number = Self.fileNumber(url), !produced.contains(number), handled.insert("\(rule.id)|\(number)").inserted else { return }
        var record = Run(rule: rule.name, file: url.lastPathComponent, steps: [], undo: [])
        var current = url
        actions: for action in rule.actions {
            do {
                switch action.kind {
                case .tool:
                    guard let tool = AgentCatalog.tool(id: action.value) else { throw FolioError("There's no tool “\(action.value)”.") }
                    guard tool.accepts(current), tool.minimumInputs <= 1 else {
                        record.steps.append("\(tool.title): skipped, it doesn't take this file")
                        continue
                    }
                    var options = Dictionary(uniqueKeysWithValues: tool.options.map { ($0.id, $0.defaultValue) })
                    options.merge(action.options) { _, new in new }
                    let outputs = try await tool.run([current], options)
                    for output in outputs {
                        if let n = Self.fileNumber(output) { produced.insert(n) }
                        record.undo.append(.trash(output))
                    }
                    record.steps.append("\(tool.title): made \(outputs.map(\.lastPathComponent).joined(separator: ", "))")
                case .move:
                    guard let folder = Self.allowed(action.value) else { throw FolioError("Folio can't move files to “\(action.value)”.") }
                    guard current.deletingLastPathComponent().standardizedFileURL != folder.standardizedFileURL else { continue }
                    let target = FolioTool.unique(
                        in: folder, name: current.deletingPathExtension().lastPathComponent, ext: current.pathExtension)
                    try FileManager.default.moveItem(at: current, to: target)
                    record.undo.append(.move(from: target, to: current))
                    record.steps.append("Moved to \(folder.lastPathComponent)")
                    current = target
                case .tag:
                    let tag = action.value.trimmingCharacters(in: .whitespaces)
                    guard !tag.isEmpty else { continue }
                    var tags = (try? current.resourceValues(forKeys: [.tagNamesKey]))?.tagNames ?? []
                    guard !tags.contains(tag) else { continue }
                    tags.append(tag)
                    try (current as NSURL).setResourceValue(tags, forKey: .tagNamesKey)
                    record.undo.append(.untag(current, tag))
                    record.steps.append("Tagged “\(tag)”")
                case .trash:
                    record.undo.append(.move(from: try await trash(current), to: current))
                    record.steps.append("Moved to the Trash")
                    break actions  // nothing left to act on
                }
            } catch {
                record.error = error.localizedDescription
                log.error("Rule “\(rule.name, privacy: .private)” stopped: \(error.localizedDescription, privacy: .public)")
                break actions
            }
        }
        guard !record.steps.isEmpty || record.error != nil else { return }
        activity = Array(([record] + activity).prefix(Self.activityLimit))
    }

    /// Reverses a run's steps, last first. A move back never overwrites: if the old name was
    /// taken since, the file stays where it is and the run reports it.
    func undo(_ id: Run.ID) {
        guard let index = activity.firstIndex(where: { $0.id == id }), activity[index].canUndo else { return }
        let steps = activity[index].undo
        activity[index].undone = true
        Task {
            var problems: [String] = []
            for step in steps.reversed() {
                do {
                    switch step {
                    case .move(let from, let to):
                        guard !FileManager.default.fileExists(atPath: to.path) else {
                            problems.append("“\(to.lastPathComponent)” exists again, so the file stayed put.")
                            continue
                        }
                        try FileManager.default.moveItem(at: from, to: to)
                        if let n = Self.fileNumber(to) { handled.formUnion(rules.map { "\($0.id)|\(n)" }) }  // don't re-run on it
                    case .untag(let url, let tag):
                        var tags = (try? url.resourceValues(forKeys: [.tagNamesKey]))?.tagNames ?? []
                        tags.removeAll { $0 == tag }
                        try (url as NSURL).setResourceValue(tags, forKey: .tagNamesKey)
                    case .trash(let url):
                        guard FileManager.default.fileExists(atPath: url.path) else { continue }
                        _ = try await trash(url)
                    }
                } catch {
                    problems.append(error.localizedDescription)
                }
            }
            if !problems.isEmpty, let i = activity.firstIndex(where: { $0.id == id }) {
                activity[i].error = problems.joined(separator: " ")
            }
        }
    }

    nonisolated static func fileNumber(_ url: URL) -> UInt64? {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.systemFileNumber] as? NSNumber)?.uint64Value
    }
}
