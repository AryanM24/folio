import FolioKit
import PDFKit
import Security

/// Opening locked PDFs, adding a password and taking one off.
///
/// Passwords pass through these functions only. They are never logged and never
/// appear in error messages.
nonisolated enum PDFSecurity {
    /// What someone who opens the file with the open password may do.
    enum Permissions: String, CaseIterable, Sendable {
        /// No restrictions.
        case all
        /// Print and fill forms; no copying text, no editing.
        case print
        /// Read only: no printing, copying or editing.
        case view

        var title: String {
            switch self {
            case .all: "Everything"
            case .print: "Print only"
            case .view: "View only"
            }
        }

        var raw: UInt {
            switch self {
            case .all: UInt.max
            case .print:
                PDFAccessPermissions.allowsHighQualityPrinting.rawValue | PDFAccessPermissions.allowsLowQualityPrinting.rawValue
                    | PDFAccessPermissions.allowsFormFieldEntry.rawValue | PDFAccessPermissions.allowsContentAccessibility.rawValue
            case .view: PDFAccessPermissions.allowsContentAccessibility.rawValue
            }
        }
    }

    /// Opens `url`, unlocking it with `password` when it's locked.
    static func open(_ url: URL, password: String?) throws -> PDFDocument {
        guard let document = PDFDocument(url: url) else {
            throw FolioError("“\(url.lastPathComponent)” isn't a PDF, or it's damaged.")
        }
        try unlock(document, password: password, name: url.lastPathComponent)
        return document
    }

    static func unlock(_ document: PDFDocument, password: String?, name: String) throws {
        guard document.isLocked else { return }
        guard let password, !password.isEmpty else {
            throw FolioError("“\(name)” is protected with a password. Give its password to open it.")
        }
        guard document.unlock(withPassword: password) else { throw FolioError("That password doesn't open “\(name)”.") }
    }

    /// A copy of `document` with no password and no restrictions.
    ///
    /// PDFKit keeps a file's encryption when it rewrites it, so the pages move into a new
    /// document instead (which empties `document`). Lifting restrictions needs full (owner)
    /// access: the open password alone isn't enough when the file has a separate owner password.
    static func unprotected(_ document: PDFDocument, name: String) throws -> PDFDocument {
        guard !document.isLocked else { throw FolioError("Unlock “\(name)” first.") }
        guard document.isEncrypted else { throw FolioError("“\(name)” has no password to remove.") }
        guard document.permissionsStatus == .owner else {
            throw FolioError("This password opens “\(name)” but doesn't allow removing its protection. Use the owner password.")
        }
        let plain = PDFDocument()
        while document.pageCount > 0, let page = document.page(at: 0) {
            document.removePage(at: 0)
            plain.insert(page, at: plain.pageCount)
        }
        plain.documentAttributes = document.documentAttributes
        return plain
    }

    /// The bytes of `document` encrypted with `password`, verified by reopening them.
    ///
    /// Without an `ownerPassword`, the owner password is the open password when nothing is
    /// restricted, and a random one otherwise, so the open password can't lift the restrictions.
    static func protectedData(
        _ document: PDFDocument, password: String, ownerPassword: String? = nil, permissions: Permissions = .all
    ) throws -> Data {
        guard !password.isEmpty else { throw FolioError("Choose a password.") }
        let owner = ownerPassword.flatMap { $0.isEmpty ? nil : $0 } ?? (permissions == .all ? password : randomPassword())
        var options: [PDFDocumentWriteOption: Any] = [.userPasswordOption: password, .ownerPasswordOption: owner]
        if permissions != .all { options[.accessPermissionsOption] = permissions.raw }
        let data = try PDFOperations.data(document, options: options)
        try verify(data, password: password, pages: document.pageCount)
        return data
    }

    /// Reopens protected output: it must be locked, open with `password`, and keep every page.
    static func verify(_ data: Data, password: String, pages: Int) throws {
        guard let reopened = PDFDocument(data: data), reopened.isEncrypted, reopened.isLocked,
            reopened.unlock(withPassword: password), reopened.pageCount == pages
        else { throw FolioError("Folio couldn't verify the protected PDF, so it didn't save it.") }
    }

    private static func randomPassword() -> String {
        var bytes = [UInt8](repeating: 0, count: 24)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).base64EncodedString()
    }
}
