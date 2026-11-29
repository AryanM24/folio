import FolioConvert
import FolioKit
import FolioMedia
import Foundation

extension VideoTools {
    // MARK: folio_video_history

    /// Every `folio_video_edit` returns an `action_id`; this lists them, takes one back, and keeps named snapshots.
    static let history = MCPTool(
        name: "folio_video_history",
        definition: MCPTools.definition(
            "folio_video_history", title: "Video project history and snapshots",
            description:
                "The history of a .folio-video project, kept beside it in <name>.folio-video-history/. Every folio_video_edit returns an action_id (and is listed here with its ops). action list (default): actions newest first, and named snapshots. save {name, note?}: keep the project as it is now under a name (a new save with the same name replaces it). restore {name}: put a snapshot back. undo {id?}: put the project back as it was before action id (default: the latest). Like an editor's undo stack, undoing an earlier action also reverts the actions made after it, since their effects sit on top of it; the reverted ids are returned. Restore and undo are recorded as actions too, so undo that action id to get everything back. delete {name}: forget a snapshot. After restore or undo, re-read the project (folio_video_project describe): clip ids may have changed.",
            input: schema(
                [
                    "project": ["type": "string", "description": "Path ending in .folio-video"],
                    "action": ["type": "string", "enum": ["list", "save", "restore", "undo", "delete"], "default": "list"],
                    "name": ["type": "string", "description": "Snapshot name (save, restore, delete)"],
                    "note": ["type": "string"],
                    "id": ["type": "string", "description": "undo: the action id from folio_video_edit or list, such as a7"],
                ], required: ["project"]),
            output: anyObject, readOnly: false, idempotent: false)
    ) { args, context in
        await output {
            let url = try existing(try args.requiredString("project"), context)
            let action = try args.string("action") ?? "list"
            _ = try context.policy.check(url.path(percentEncoded: false), action == "list" ? .read : .write)
            // The log lives in a folder beside the project: it needs the same permission, and must be a real folder.
            let folder = VideoAgent.historyFolder(for: url)
            _ = try context.policy.check(folder.path(percentEncoded: false), action == "list" ? .read : .write)
            if (try? folder.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true {
                throw ConvertError(.unsupportedInput, "The history folder \(folder.lastPathComponent) is a link; Folio won't use it.")
            }
            let json = try await VideoAgent.history(url, request: try request(args, dropping: ["project"]))
            return (json, "\(url.lastPathComponent) history", nil)
        }
    }
}
