import CryptoKit
import FolioKit
import Foundation

/// File fingerprints in the format `shasum -a 256` prints.
nonisolated enum Checksum {
    /// Reads in 1 MB chunks, so a 50 GB disk image hashes without filling memory.
    static func sha256(of url: URL) throws -> String {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            throw FolioError("Folio couldn’t read “\(url.lastPathComponent)”.")
        }
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
