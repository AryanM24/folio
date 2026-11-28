import Foundation

/// Runs blocking PDFKit, Vision and Core Image work on a GCD thread, so it never
/// ties up a thread of the Swift concurrency pool.
nonisolated enum Background {
    static func run<T>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Unchecked<T>, any Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { Unchecked(value: try work()) })
            }
        }.value
    }
}
