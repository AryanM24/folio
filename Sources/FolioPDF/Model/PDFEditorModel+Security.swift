import AppKit
import FolioKit
import PDFKit

/// Passwords: unlocking a locked PDF, and exporting protected or unprotected copies.
///
/// The password typed to unlock stays in memory for this window only (to export an
/// unprotected copy) and is never logged.
extension PDFEditorModel {
    /// Unlocks the open document. `false` when the password is wrong.
    func unlock(with password: String) -> Bool {
        guard document.access.withLock({ $0.unlock(withPassword: password) }) else { return false }
        unlockPassword = password
        isLocked = false
        mutate { _ in }
        pdfView?.layoutDocumentView()
        return true
    }

    var isProtected: Bool {
        _ = revision
        return pdf.isEncrypted
    }

    /// Saves a copy that needs `password` to open, checked by reopening it.
    func exportProtected(password: String, permissions: PDFSecurity.Permissions) async {
        commitFormEdit()
        let access = document.access
        await Exporter.save(suggestedName: "\(title) (protected)", type: .pdf, window: pdfView?.window) {
            try await Background.run {
                try access.withLock { try PDFSecurity.protectedData($0, password: password, permissions: permissions) }
            }
        }
    }

    /// "Remove Password…": asks for the owner password first when the password that
    /// opened the file doesn't give full access.
    func removePassword() {
        if pdf.permissionsStatus == .owner {
            Task { await exportUnprotected() }
        } else {
            showingOwnerPassword = true
        }
    }

    /// Saves a copy with no password or restrictions. Works on a fresh parse of the
    /// current bytes, because moving pages out would empty the open document.
    func exportUnprotected(ownerPassword: String? = nil) async {
        commitFormEdit()
        let access = document.access
        let password = unlockPassword
        let name = title
        await Exporter.save(suggestedName: "\(title) (unlocked)", type: .pdf, window: pdfView?.window) {
            try await Background.run {
                guard let data = access.withLock({ $0.dataRepresentation() }), let copy = PDFDocument(data: data) else {
                    throw FolioError("Folio couldn't read this PDF.")
                }
                if copy.isLocked, let open = password ?? ownerPassword { _ = copy.unlock(withPassword: open) }
                try PDFSecurity.grantOwnerAccess(copy, ownerPassword: ownerPassword ?? password, name: name)
                return try PDFOperations.data(try PDFSecurity.unprotected(copy, name: name))
            }
        }
    }
}
