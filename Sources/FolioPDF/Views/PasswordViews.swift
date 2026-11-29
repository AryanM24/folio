import FolioKit
import SwiftUI

/// Covers the canvas of a locked PDF until its password is entered.
struct UnlockView: View {
    let model: PDFEditorModel
    @State private var password = ""
    @State private var wrong = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("This PDF is locked").font(.system(size: 15, weight: .semibold))
                Text("Enter its password to open it.").font(.system(size: 13)).foregroundStyle(Hero.muted)
            }
            SecureField("Password", text: $password)
                .textFieldStyle(.hero)
                .onSubmit(unlock)
                .onChange(of: password) { wrong = false }
            if wrong {
                Text("That password doesn't open this PDF.").font(.system(size: 12)).foregroundStyle(Hero.dangerSoftForeground)
            }
            HStack {
                Spacer()
                Button("Unlock", action: unlock)
                    .buttonStyle(.hero(.primary))
                    .keyboardShortcut(.defaultAction)
                    .disabled(password.isEmpty)
            }
        }
        .padding(24)
        .frame(width: 340)
        .background(Hero.surface, in: .rect(cornerRadius: Hero.Radius.xxl))
        .overlay { RoundedRectangle(cornerRadius: Hero.Radius.xxl).strokeBorder(Hero.border) }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Hero.background)
    }

    private func unlock() {
        guard !password.isEmpty else { return }
        wrong = !model.unlock(with: password)
        if wrong { password = "" }
    }
}

/// "Remove Password…" when the file has a separate owner password: asks for it.
struct OwnerPasswordSheet: View {
    let model: PDFEditorModel
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Enter the owner password").font(.system(size: 15, weight: .semibold))
                Text("This PDF has a separate owner password, and removing its protection needs it.")
                    .font(.system(size: 13)).foregroundStyle(Hero.muted)
            }
            SecureField("Owner password", text: $password).textFieldStyle(.hero).onSubmit(save)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(.hero(.secondary))
                    .keyboardShortcut(.cancelAction)
                Button("Save Unlocked Copy…", action: save)
                    .buttonStyle(.hero(.primary))
                    .keyboardShortcut(.defaultAction)
                    .disabled(password.isEmpty)
            }
        }
        .padding(24)
        .frame(width: 420)
        .background(Hero.surface)
    }

    private func save() {
        guard !password.isEmpty else { return }
        let password = password
        dismiss()
        Task { await model.exportUnprotected(ownerPassword: password) }
    }
}

/// "Protect with Password…": a password, typed twice, and what readers may do.
struct ProtectSheet: View {
    let model: PDFEditorModel
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var confirm = ""
    @State private var permissions = PDFSecurity.Permissions.all

    private var mismatch: Bool { !confirm.isEmpty && confirm != password }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Protect with password").font(.system(size: 15, weight: .semibold))
                Text("Folio saves a protected copy. This PDF stays as it is.")
                    .font(.system(size: 13)).foregroundStyle(Hero.muted)
            }
            SecureField("Password", text: $password).textFieldStyle(.hero)
            SecureField("Confirm password", text: $confirm).textFieldStyle(.hero)
            if mismatch {
                Text("The passwords don't match.").font(.system(size: 12)).foregroundStyle(Hero.dangerSoftForeground)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("People with the password can").font(.system(size: 13, weight: .medium))
                HeroTabs(PDFSecurity.Permissions.allCases.map { ($0, $0.title, nil) }, selection: $permissions)
                if permissions != .all {
                    Text("Folio sets a random owner password, so these limits can't be lifted later.")
                        .font(.system(size: 12)).foregroundStyle(Hero.muted)
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(.hero(.secondary))
                    .keyboardShortcut(.cancelAction)
                Button("Save Protected Copy…") {
                    let (password, permissions) = (password, permissions)
                    dismiss()
                    Task { await model.exportProtected(password: password, permissions: permissions) }
                }
                .buttonStyle(.hero(.primary))
                .keyboardShortcut(.defaultAction)
                .disabled(password.isEmpty || confirm != password)
            }
        }
        .padding(24)
        .frame(width: 460)
        .background(Hero.surface)
    }
}
