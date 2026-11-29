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

    /// Gives `document` full (owner) access with `ownerPassword` when the password that
    /// opened it isn't enough. Throws `OwnerPasswordNeeded` when there's no owner password
    /// or it's wrong.
    static func grantOwnerAccess(_ document: PDFDocument, ownerPassword: String?, name: String) throws {
        guard document.isEncrypted, document.permissionsStatus != .owner else { return }
        guard let ownerPassword, !ownerPassword.isEmpty else { throw OwnerPasswordNeeded(name: name, wrong: false) }
        guard document.unlock(withPassword: ownerPassword), document.permissionsStatus == .owner else {
            throw OwnerPasswordNeeded(name: name, wrong: true)
        }
    }

    /// The file has a separate owner password, and removing protection needs it.
    struct OwnerPasswordNeeded: LocalizedError {
        let name: String, wrong: Bool
        var errorDescription: String? {
            wrong
                ? "That owner password doesn't unlock “\(name)”."
                : "“\(name)” has a separate owner password, and removing its protection needs it. "
                    + "Agents and the CLI read it from FOLIO_OWNER_PASSWORD or the second line of --password-stdin."
        }
    }

    /// A copy of `document` with no password and no restrictions.
    ///
    /// PDFKit keeps a file's encryption when it rewrites it, so the pages move into a new
    /// document instead (which empties `document`). Lifting restrictions needs full (owner)
    /// access: the open password alone isn't enough when the file has a separate owner password.
    static func unprotected(_ document: PDFDocument, name: String) throws -> PDFDocument {
        guard !document.isLocked else { throw FolioError("Unlock “\(name)” first.") }
        guard document.isEncrypted else { throw FolioError("“\(name)” has no password to remove.") }
        guard document.permissionsStatus == .owner else { throw OwnerPasswordNeeded(name: name, wrong: false) }
        let plain = PDFDocument()
        let outline = document.outlineRoot.map { OutlineCopy($0, in: document) }
        while document.pageCount > 0, let page = document.page(at: 0) {
            document.removePage(at: 0)
            plain.insert(page, at: plain.pageCount)
        }
        plain.documentAttributes = document.documentAttributes
        plain.outlineRoot = outline?.make(in: plain)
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

    /// A table of contents by page index, rebuilt in a new document: the original entries'
    /// destinations don't survive moving their pages.
    private struct OutlineCopy {
        var label: String?, page: Int?, point: CGPoint, isOpen: Bool, children: [OutlineCopy]

        init(_ outline: PDFOutline, in document: PDFDocument) {
            let destination = outline.destination ?? (outline.action as? PDFActionGoTo)?.destination
            label = outline.label
            page = destination?.page.map { document.index(for: $0) }.flatMap { $0 == NSNotFound ? nil : $0 }
            point = destination?.point ?? CGPoint(x: 0, y: kPDFDestinationUnspecifiedValue)
            isOpen = outline.isOpen
            children = (0..<outline.numberOfChildren).compactMap { outline.child(at: $0).map { OutlineCopy($0, in: document) } }
        }

        func make(in document: PDFDocument) -> PDFOutline {
            let outline = PDFOutline()
            outline.label = label
            if let page, let target = document.page(at: page) { outline.destination = PDFDestination(page: target, at: point) }
            for (index, child) in children.enumerated() { outline.insertChild(child.make(in: document), at: index) }
            outline.isOpen = isOpen
            return outline
        }
    }
}
