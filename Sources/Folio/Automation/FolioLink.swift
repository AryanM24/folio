import AppKit
import FolioConvert
import FolioKit
import Foundation

/// A `folio://` link, parsed. Any web page can open one, so parsing is strict and a link only
/// ever opens something for the user to confirm: no route runs, overwrites or deletes by itself.
///
///     folio://convert?path=/a.png&path=/b.png&to=jpeg   Convert panel, prefilled
///     folio://open?path=/a.md                            the editor
///     folio://tool?id=pdf.merge&path=/a.pdf              a tool (it asks for its options)
///     folio://search?q=invoice                           the workspace with ⌘K filled in
nonisolated enum FolioLink {
    static let maxPaths = 100
    static let maxQuery = 200

    enum Route: Equatable {
        case convert([URL], format: String?)
        case open(URL)
        case tool(id: String, [URL])
        case search(String)
    }

    /// `nil` for another scheme, an unknown route, or a route missing what it needs.
    /// `exists` is injectable so tests don't need files.
    static func parse(_ link: URL, exists: (String) -> Bool = existsLocally) -> Route? {
        guard link.scheme?.lowercased() == "folio", let host = link.host(percentEncoded: false)?.lowercased() else { return nil }
        let items = URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        // Look at the first `maxPaths` only, then drop what's invalid or missing.
        let paths = items.filter { $0.name == "path" }.prefix(maxPaths).compactMap { $0.value.flatMap(resolve) }
            .filter { exists($0.path) }

        switch host {
        case "convert":
            return paths.isEmpty ? nil : .convert(unique(paths), format: value("to")?.lowercased())
        case "open":
            return paths.first.map(Route.open)
        case "tool":
            guard let id = value("id"), !id.isEmpty else { return nil }
            return .tool(id: id, unique(paths))
        case "search":
            let q = (value("q") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return q.isEmpty ? nil : .search(String(q.prefix(maxQuery)))
        default:
            return nil
        }
    }

    /// An absolute path, a `~` path or a `file:` URL; anything else (relative, `~user`) is refused.
    static func resolve(_ text: String) -> URL? {
        guard !text.isEmpty, !text.contains("\0") else { return nil }
        let path: String
        if text.hasPrefix("file:") {
            guard let url = URL(string: text), url.isFileURL else { return nil }
            path = url.path
        } else if text == "~" || text.hasPrefix("~/") {
            path = (text as NSString).expandingTildeInPath
        } else if text.hasPrefix("/") {
            path = text
        } else {
            return nil
        }
        let url = URL(fileURLWithPath: path).standardizedFileURL
        // A link must never make Folio reach out to the network: refuse the automount roots
        // here, before anything touches the path. Mounted network volumes are refused in `existsLocally`.
        // The default volume is case-insensitive, so compare lowercased.
        let lower = url.path.lowercased()
        let networkRoots = ["/net", "/network", "/automount", "/private/var/automount", "/system/volumes/data/network"]
        if networkRoots.contains(where: { lower == $0 || lower.hasPrefix($0 + "/") }) { return nil }
        return url
    }

    /// True when `path` exists on a local disk (internal or external), not a network share.
    static func existsLocally(_ path: String) -> Bool {
        guard FileManager.default.fileExists(atPath: path) else { return false }
        let local = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal
        return local ?? false
    }

    private static func unique(_ urls: [URL]) -> [URL] {
        var seen = Set<URL>()
        return urls.filter { seen.insert($0).inserted }
    }
}

/// Acts on a parsed link by opening Folio's own UI. Paths are never logged.
enum FolioLinkHandler {
    private static let log = Log.make("Links")

    static func handle(_ link: URL) {
        guard let route = FolioLink.parse(link) else {
            return log.info("Ignored a folio:// link (\(link.host() ?? "no route", privacy: .public))")
        }
        switch route {
        case .convert(let urls, let format):
            ConvertFlow.present(urls, preferring: format.flatMap(Format.init(rawValue:)))
        case .open(let url):
            WorkspaceModel.shared.openFile(url)
        case .tool(let id, let urls):
            guard let tool = ToolCatalog.tool(id: id) else {
                return log.info("Ignored a folio:// link for unknown tool \(id, privacy: .public)")
            }
            // Any web page can open a folio:// link, so a tool never starts from one without a yes.
            let alert = NSAlert()
            alert.messageText = "Run “\(tool.title)”?"
            alert.informativeText =
                (urls.isEmpty
                    ? "Another app asked Folio to run this tool. You'll choose the files next."
                    : "Another app asked Folio to run this tool on:\n" + urls.prefix(8).map(\.lastPathComponent).joined(separator: "\n")
                        + (urls.count > 8 ? "\n…and \(urls.count - 8) more" : ""))
                + "\n\nFolio only ever writes new files next to them."
            alert.addButton(withTitle: "Run")
            alert.addButton(withTitle: "Cancel")
            NSApp.activate()
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            ToolRunner.shared.start(tool, inputs: urls)
        case .search(let query):
            WorkspaceModel.shared.paletteQuery = query
            WorkspaceModel.shared.showsPalette = true
            ConvertFlow.showWorkspace()
        }
    }
}
