import AppKit
import FolioKit

/// The agent chat's side of the editor: showing the panel, saving before a turn and reloading after it.
extension TimelineEditor {
    /// Opens the panel with the ruler's range (and its words) in the message.
    func addRangeToChat() {
        guard let range = rangeSelection else { return NSSound.beep() }
        chat.addRange(range, project: project)
        showsChat = true
    }

    private var document: NSDocument? { window.flatMap { NSDocumentController.shared.document(for: $0) } }

    /// Writes unsaved changes to the project file, so the agent starts from what is on screen.
    func saveForAgent() async throws {
        guard let document, document.isDocumentEdited, let url = document.fileURL else { return }
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            document.save(to: url, ofType: document.fileType ?? "app.folio.video-project", for: .saveOperation) { error in
                if let error { done.resume(throwing: error) } else { done.resume() }
            }
        }
    }

    private func onDisk() throws -> Project? {
        guard let url = fileURL else { return nil }
        return try ProjectFile.decode(try Data(contentsOf: url)).rebased(onto: url.deletingLastPathComponent())
    }

    /// Whether the file holds something other than the project on screen.
    func diskDiffers() throws -> Bool { try onDisk().map { $0 != project } ?? false }

    /// Takes the project file as the project, as one undo step. Returns false when nothing differed.
    @discardableResult
    func reloadFromDisk() throws -> Bool {
        guard let disk = try onDisk(), disk != project, let url = fileURL else { return false }
        // The file changed under the document; say it's the version the document knows, or AppKit
        // would ask about a conflict at the next save.
        if let date = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date {
            document?.fileModificationDate = date
        }
        perform("Agent Edits") { $0 = disk }
        selection = []
        return true
    }
}
