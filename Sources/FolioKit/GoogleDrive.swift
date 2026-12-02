public import Foundation

/// Google Drive, as Google Drive for desktop puts it on this Mac: each signed-in account is a
/// folder under ~/Library/CloudStorage, synced by Google. Folio reads and writes those folders
/// like any other, so a file saved there is in Drive, and Google Docs, Sheets and Slides
/// shortcuts (.gdoc, .gsheet, .gslides) open in the browser. Folio makes no request itself.
public nonisolated enum GoogleDrive {
    public struct Folder: Hashable, Identifiable, Sendable {
        /// "My Drive" or "Shared drives", with the account when there's more than one.
        public let name: String
        public let url: URL
        public var id: URL { url }
    }

    public static var cloudStorage: URL {
        FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/CloudStorage", directoryHint: .isDirectory)
    }

    /// My Drive and Shared drives for every account, in account order.
    public static func folders(in cloudStorage: URL = cloudStorage) -> [Folder] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: cloudStorage.path(percentEncoded: false))) ?? []
        let accounts = names.filter { $0.hasPrefix("GoogleDrive-") }.sorted()
        return accounts.flatMap { account -> [Folder] in
            let root = cloudStorage.appending(path: account, directoryHint: .isDirectory)
            let email = String(account.dropFirst("GoogleDrive-".count))
            let suffix = accounts.count > 1 ? " (\(email))" : ""
            return ["My Drive", "Shared drives"].compactMap { name in
                let url = root.appending(path: name, directoryHint: .isDirectory)
                var folder: ObjCBool = false
                guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &folder), folder.boolValue
                else { return nil }
                return Folder(name: name + suffix, url: url)
            }
        }
    }

    /// Where a Docs, Sheets, Slides, Drawings or Forms shortcut opens on the web, or nil for any other file.
    public static func webURL(forShortcut url: URL) -> URL? {
        let paths = ["gdoc": "document", "gsheet": "spreadsheets", "gslides": "presentation", "gdraw": "drawings", "gform": "forms"]
        guard let kind = paths[url.pathExtension.lowercased()],
            let data = try? Data(contentsOf: url, options: .mappedIfSafe), data.count < 64_000,
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        if let link = json["url"] as? String, let web = URL(string: link), web.scheme == "https",
            ["docs.google.com", "drive.google.com"].contains(web.host())
        {
            return web
        }
        guard let id = json["doc_id"] as? String, !id.isEmpty, id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" })
        else { return nil }
        return URL(string: "https://docs.google.com/\(kind)/d/\(id)/edit")
    }
}
