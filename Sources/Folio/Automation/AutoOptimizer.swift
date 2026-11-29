import AppKit
import FolioConvert
import FolioKit

/// Clop-style auto-optimize: shrinks images as they're copied, and new screenshots as they
/// land, with the engine's balanced compress. Both are off until switched on in the menu-bar
/// shelf or the workspace's Automations view, and both run only while Folio is open.
///
/// Every change can be undone. The clipboard's original contents are kept in memory until
/// the next optimization; a screenshot's original goes to the Trash (never deleted) and Undo
/// puts it back.
@Observable
final class AutoOptimizer {
    static let shared = AutoOptimizer()
    static let clipboardKey = "automation.clipboard"
    static let screenshotsKey = "automation.screenshots"
    static let hotkeyKey = "automation.hotkey"
    static let historyLimit = 5

    /// One optimized image, for the shelf's list and its Undo.
    struct Optimization: Identifiable {
        enum Source {
            case clipboard
            /// The file now in place, and its original in the Trash.
            case screenshot(file: URL, original: URL)
        }
        let id = UUID()
        let source: Source
        let name: String
        let bytesIn: Int64
        let bytesOut: Int64
        var undone = false
    }

    var clipboardEnabled: Bool {
        didSet {
            defaults.set(clipboardEnabled, forKey: Self.clipboardKey)
            update()
        }
    }
    var screenshotsEnabled: Bool {
        didSet {
            defaults.set(screenshotsEnabled, forKey: Self.screenshotsKey)
            update()
        }
    }
    /// ⌃⌥⌘O optimizes the image on the clipboard now, whether or not `clipboardEnabled` is on.
    var hotkeyEnabled: Bool {
        didSet {
            defaults.set(hotkeyEnabled, forKey: Self.hotkeyKey)
            update()
        }
    }
    private(set) var history: [Optimization] = []

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let log = Log.make("Automation")
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var lastChangeCount = NSPasteboard.general.changeCount
    /// Every pasteboard item's data before the last clipboard optimization.
    @ObservationIgnored private var clipboardOriginal: [[String: Data]]?
    @ObservationIgnored private var clipboardBusy = false
    @ObservationIgnored private var screenshotWatcher: FolderWatcher?
    @ObservationIgnored private var knownScreenshots: Set<String> = []
    @ObservationIgnored private var hotkey: GlobalHotKey?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        clipboardEnabled = defaults.bool(forKey: Self.clipboardKey)
        screenshotsEnabled = defaults.bool(forKey: Self.screenshotsKey)
        hotkeyEnabled = defaults.bool(forKey: Self.hotkeyKey)
    }

    /// Starts or stops the clipboard poll and the screenshot watcher to match the switches.
    func update() {
        if clipboardEnabled, timer == nil {
            lastChangeCount = NSPasteboard.general.changeCount  // only what's copied from now on
            // Polling changeCount is the only public way to notice copies; it's one integer read.
            timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.pollClipboard() }
            }
        } else if !clipboardEnabled {
            timer?.invalidate()
            timer = nil
        }
        if screenshotsEnabled, screenshotWatcher == nil {
            let folder = Self.screenshotsFolder
            Task {
                knownScreenshots = await Self.names(in: folder)
                guard screenshotsEnabled, screenshotWatcher == nil else { return }
                screenshotWatcher = FolderWatcher(folder) { [weak self] in self?.scanScreenshots(folder) }
            }
        } else if !screenshotsEnabled {
            screenshotWatcher?.cancel()
            screenshotWatcher = nil
        }
        if hotkeyEnabled, hotkey == nil {
            hotkey = GlobalHotKey { [weak self] in self?.optimizeClipboardNow() }
            if hotkey == nil { log.error("Couldn't register \(GlobalHotKey.display, privacy: .public); another app may use it") }
        } else if !hotkeyEnabled {
            hotkey?.cancel()
            hotkey = nil
        }
    }

    // MARK: Clipboard

    private func pollClipboard() {
        let pasteboard = NSPasteboard.general
        guard pasteboard.changeCount != lastChangeCount else { return }
        lastChangeCount = pasteboard.changeCount
        optimizeClipboard()
    }

    /// The hotkey's action. Beeps when there's no image to optimize, or one is already in progress.
    func optimizeClipboardNow() {
        if !optimizeClipboard() { NSSound.beep() }
    }

    /// Starts optimizing the clipboard's image; `false` when there's none to optimize.
    @discardableResult private func optimizeClipboard() -> Bool {
        let pasteboard = NSPasteboard.general
        let types = (pasteboard.types ?? []).map(\.rawValue)
        guard !clipboardBusy, let pick = ClipboardImage.pick(types: types),
            let data = pasteboard.data(forType: NSPasteboard.PasteboardType(pick.type)), data.count <= ClipboardImage.maxBytes
        else { return false }
        let original = pasteboard.pasteboardItems?.map { item in
            Dictionary(item.types.compactMap { type in item.data(forType: type).map { (type.rawValue, $0) } }) { a, _ in a }
        }
        let change = pasteboard.changeCount
        clipboardBusy = true
        Task {
            defer { clipboardBusy = false }
            guard let (optimized, type) = await Self.compress(data, ext: pick.ext, target: pick.target), optimized.count < data.count
            else { return }
            // Something new was copied meanwhile: leave it alone.
            guard pasteboard.changeCount == change else { return }
            pasteboard.clearContents()
            pasteboard.setData(optimized, forType: NSPasteboard.PasteboardType(type))
            lastChangeCount = pasteboard.changeCount
            clipboardOriginal = original
            for i in history.indices where history[i].isClipboard { history[i].undone = true }  // only the latest can be undone
            record(Optimization(source: .clipboard, name: "Clipboard image", bytesIn: Int64(data.count), bytesOut: Int64(optimized.count)))
        }
        return true
    }

    /// Runs the engine's balanced compress on `data` in a scratch folder and returns the new
    /// bytes and their pasteboard type. The scratch folder is removed afterwards.
    nonisolated static func compress(_ data: Data, ext: String, target: Format?) async -> (Data, String)? {
        let folder = FileManager.default.temporaryDirectory.appending(path: "Folio Clipboard/\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let input = folder.appending(path: "Clipboard.\(ext)")
        let output = folder.appending(path: "out")
        do {
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            try data.write(to: input)
        } catch { return nil }
        let report = await Engine.run(ConvertRequest(inputs: [input], target: target, quality: .balanced, outputDirectory: output))
        guard let result = report.results.first, result.status == .ok, let path = result.output,
            let type = ClipboardImage.pasteboardType(forExtension: URL(fileURLWithPath: path).pathExtension),
            let bytes = try? Data(contentsOf: URL(fileURLWithPath: path))
        else { return nil }
        return (bytes, type)
    }

    // MARK: Screenshots

    /// Where macOS saves screenshots: the Screenshot app's choice, else the Desktop.
    static var screenshotsFolder: URL {
        if let path = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location"), !path.isEmpty {
            return URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
        }
        return FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Desktop")
    }

    /// Listing a big Desktop is disk work, so it runs on a GCD thread, not the main thread.
    nonisolated private static func names(in folder: URL) async -> Set<String> {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []))
            }
        }
    }

    private func scanScreenshots(_ folder: URL) {
        Task {
            let names = await Self.names(in: folder)
            let new = names.subtracting(knownScreenshots)
            knownScreenshots = names
            for name in new.sorted() {
                let url = folder.appending(path: name)
                guard ScreenshotFile.isCandidate(url) else { continue }
                // screencapture writes, then sets metadata; give it a moment to finish.
                try? await Task.sleep(for: .seconds(1))
                await optimizeScreenshot(url)
            }
        }
    }

    private func optimizeScreenshot(_ url: URL) async {
        let scratch = FileManager.default.temporaryDirectory.appending(path: "Folio Screenshots/\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let report = await Engine.run(ConvertRequest(inputs: [url], target: nil, quality: .balanced, outputDirectory: scratch))
        guard let result = report.results.first, result.status == .ok, let path = result.output, let out = result.bytesOut,
            out < result.bytesIn
        else { return }
        do {
            let original = try await ScreenshotFile.swap(url, with: URL(fileURLWithPath: path))
            record(
                Optimization(
                    source: .screenshot(file: url, original: original), name: url.lastPathComponent, bytesIn: result.bytesIn, bytesOut: out)
            )
            knownScreenshots.insert(url.lastPathComponent)
        } catch {
            log.error("Couldn't optimize a screenshot: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: Undo

    func undo(_ id: Optimization.ID) {
        guard let index = history.firstIndex(where: { $0.id == id }), !history[index].undone else { return }
        switch history[index].source {
        case .clipboard:
            guard let original = clipboardOriginal else { return }
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.writeObjects(
                original.map { types in
                    let item = NSPasteboardItem()
                    for (type, data) in types { item.setData(data, forType: NSPasteboard.PasteboardType(type)) }
                    return item
                })
            lastChangeCount = pasteboard.changeCount
            clipboardOriginal = nil
            history[index].undone = true
        case .screenshot(let file, let original):
            Task {
                do {
                    try await ScreenshotFile.restore(original, to: file)
                    if let i = history.firstIndex(where: { $0.id == id }) { history[i].undone = true }
                } catch {
                    Alert.show(error, title: "Couldn't put the original screenshot back")
                }
            }
        }
    }

    private func record(_ optimization: Optimization) {
        history = Array(([optimization] + history).prefix(Self.historyLimit))
        log.info("Optimized \(optimization.name, privacy: .private): \(optimization.bytesIn) → \(optimization.bytesOut) bytes")
    }
}

extension AutoOptimizer.Optimization {
    var isClipboard: Bool { if case .clipboard = source { true } else { false } }
}

/// Which pasteboard contents count as "an image that was copied".
nonisolated enum ClipboardImage {
    /// Bigger copies are left alone: compressing them would stall the next paste.
    static let maxBytes = 64_000_000

    /// The type to read, the extension to give it, and the target (`nil` = same format).
    /// Copied files (Finder adds an icon image), and anything a password manager or other
    /// app marks concealed or transient, are skipped.
    static func pick(types: [String]) -> (type: String, ext: String, target: Format?)? {
        let skip: Set<String> = [
            "public.file-url", "org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType", "org.nspasteboard.AutoGeneratedType",
            "com.agilebits.onepassword",
        ]
        guard skip.isDisjoint(with: types) else { return nil }
        if types.contains("public.png") { return ("public.png", "png", nil) }
        if types.contains("public.jpeg") { return ("public.jpeg", "jpg", nil) }
        // TIFF is what most apps copy; PNG is lossless and far smaller.
        if types.contains("public.tiff") { return ("public.tiff", "tiff", .png) }
        return nil
    }

    static func pasteboardType(forExtension ext: String) -> String? {
        switch ext.lowercased() {
        case "png": "public.png"
        case "jpg", "jpeg": "public.jpeg"
        default: nil
        }
    }
}

/// Screenshot files: which ones to optimize, and the swap that keeps the original in the Trash.
nonisolated enum ScreenshotFile {
    /// A PNG, JPEG or HEIC that macOS marked as a screen capture (or, without the mark,
    /// named the way Screenshot names files).
    static func isCandidate(_ url: URL) -> Bool {
        guard ["png", "jpg", "jpeg", "heic"].contains(url.pathExtension.lowercased()), !url.lastPathComponent.hasPrefix(".") else {
            return false
        }
        if getxattr(url.path, "com.apple.metadata:kMDItemIsScreenCapture", nil, 0, 0, 0) >= 0 { return true }
        return isScreenshotName(url.lastPathComponent)
    }

    static func isScreenshotName(_ name: String) -> Bool {
        name.hasPrefix("Screenshot ") || name.hasPrefix("Screen Shot ") || name.hasPrefix("CleanShot ")
    }

    /// Moves `original` to the Trash and `optimized` into its place, so the name stays the same.
    /// If the move fails, the original comes back. Returns where the original is in the Trash.
    static func swap(
        _ original: URL, with optimized: URL, trash: @Sendable (URL) async throws -> URL = Self.recycle
    ) async throws -> URL {
        let trashed = try await trash(original)
        do {
            try FileManager.default.moveItem(at: optimized, to: original)
        } catch {
            try? FileManager.default.moveItem(at: trashed, to: original)
            throw error
        }
        return trashed
    }

    /// Undo of ``swap``: the optimized file goes to the Trash and the original comes back.
    static func restore(_ trashed: URL, to file: URL, trash: @Sendable (URL) async throws -> URL = Self.recycle) async throws {
        if FileManager.default.fileExists(atPath: file.path) { _ = try await trash(file) }
        try FileManager.default.moveItem(at: trashed, to: file)
    }

    @MainActor static func recycle(_ url: URL) async throws -> URL {
        let moved = try await NSWorkspace.shared.recycle([url])
        guard let trashed = moved[url] else { throw FolioError("Couldn't move “\(url.lastPathComponent)” to the Trash.") }
        return trashed
    }
}
