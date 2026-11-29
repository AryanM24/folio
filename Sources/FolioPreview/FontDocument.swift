import CoreText
import FolioKit
public import SwiftUI
public import UniformTypeIdentifiers

/// A font file (ttf, otf, ttc, woff, woff2), opened in the font window: a specimen of every
/// face, with Install, Inspect, Convert and Open With. Holds nothing, like ``PreviewDocument``;
/// the original is never rewritten. Mount it with `DocumentGroup(viewing: FontDocument.self)`.
public final class FontDocument: ReferenceFileDocument {
    public typealias Snapshot = Void

    public nonisolated static var readableContentTypes: [UTType] { FileKind.font.readableTypes }

    public nonisolated init(configuration: ReadConfiguration) throws {}

    public func snapshot(contentType: UTType) throws {}

    public nonisolated func fileWrapper(snapshot: Void, configuration: WriteConfiguration) throws -> FileWrapper {
        if let original = configuration.existingFile { return original }
        throw FolioError("Folio only previews fonts. Use Convert to save one in another format.")
    }
}

public struct FontView: View {
    let document: FontDocument
    @Environment(\.documentConfiguration) private var configuration

    public init(document: FontDocument) { self.document = document }

    public var body: some View {
        if let url = configuration?.fileURL {
            PreviewScreen(url: url).id(url)
        } else {
            ContentUnavailableView(
                "Open a font", systemImage: FileKind.font.symbol,
                description: Text("Choose File › Open… to look at a ttf, otf, ttc, woff or woff2 file."))
        }
    }
}

/// The faces in a font file, and installing it for this user with CoreText. Every call
/// blocks, so the views run them on a GCD thread.
nonisolated enum FontFile {
    struct Face: Identifiable, Hashable, @unchecked Sendable {
        // @unchecked: CTFontDescriptor is immutable and thread-safe.
        let descriptor: CTFontDescriptor
        let name: String
        let postScriptName: String
        var id: String { postScriptName }
    }

    /// Every face in the file (several for a .ttc), or none when CoreText can't read it.
    static func faces(_ url: URL) -> [Face] {
        let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor] ?? []
        return descriptors.map { descriptor in
            func string(_ key: CFString) -> String? { CTFontDescriptorCopyAttribute(descriptor, key) as? String }
            let postScript = string(kCTFontNameAttribute) ?? url.lastPathComponent
            return Face(descriptor: descriptor, name: string(kCTFontDisplayNameAttribute) ?? postScript, postScriptName: postScript)
        }
    }

    enum InstallResult: Equatable { case installed, alreadyInstalled }

    /// Registers the file for this user (`kCTFontManagerScopeUser`): every app sees it, after a
    /// restart too. The file isn't copied or changed, so moving or trashing it uninstalls it.
    static func install(_ url: URL) throws -> InstallResult {
        var error: Unmanaged<CFError>?
        if CTFontManagerRegisterFontsForURL(url as CFURL, .user, &error) { return .installed }
        let failure = error?.takeRetainedValue()
        if let failure, CFErrorGetCode(failure) == CTFontManagerError.alreadyRegistered.rawValue { return .alreadyInstalled }
        throw FolioError(failure.map { CFErrorCopyDescription($0) as String } ?? "CoreText didn’t install the font.")
    }

    static func uninstall(_ url: URL) throws {
        var error: Unmanaged<CFError>?
        guard CTFontManagerUnregisterFontsForURL(url as CFURL, .user, &error) else {
            throw FolioError(error.map { CFErrorCopyDescription($0.takeRetainedValue()) as String } ?? "CoreText didn’t remove the font.")
        }
    }

    /// Runs blocking CoreText work on a GCD thread, never the Swift concurrency pool.
    static func background<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(with: Result(catching: work)) }
        }
    }
}

/// Every face at a few sizes, with sample text you can change.
struct FontSpecimen: View {
    let url: URL
    @State private var faces: [FontFile.Face]?
    @State private var sample = "The quick brown fox jumps over the lazy dog"

    var body: some View {
        Group {
            if let faces, faces.isEmpty {
                ContentUnavailableView(
                    "Folio can’t read this font", systemImage: FileKind.font.symbol,
                    description: Text("CoreText couldn’t find a face in it. Convert may still work."))
            } else if let faces {
                ScrollView {
                    VStack(alignment: .leading, spacing: 28) {
                        TextField("Sample text", text: $sample)
                            .textFieldStyle(.hero)
                            .accessibilityLabel("Sample text")
                        ForEach(faces) { face in
                            VStack(alignment: .leading, spacing: 8) {
                                Text(face.name).font(.system(size: 12, weight: .medium)).foregroundStyle(Hero.muted)
                                ForEach([48.0, 24, 14], id: \.self) { size in
                                    Text(sample.isEmpty ? face.name : sample)
                                        .font(Font(CTFontCreateWithFontDescriptor(face.descriptor, size, nil)))
                                        .foregroundStyle(Hero.foreground)
                                        .lineLimit(size > 30 ? 2 : 3)
                                        .textSelection(.enabled)
                                }
                            }
                        }
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .task(id: url) { faces = (try? await FontFile.background { FontFile.faces(url) }) ?? [] }
    }
}
