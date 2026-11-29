import Foundation

/// An edit op defined outside `VideoOps.swift`: its keys (checked before it runs, like the
/// built-in ops) and what it does to the project. Feature files (multicam, masks, snapshots…)
/// declare a `[String: OpHandler]` and add it to `VideoOps.extensions`, so new ops don't
/// all land in one switch.
nonisolated struct OpHandler: Sendable {
    let keys: Set<String>
    let apply: @Sendable (_ args: AgentArgs, _ project: inout Project, _ context: VideoOps.Context) async throws -> [String: Any]
}

nonisolated extension VideoOps {
    /// Every op from feature files, by name. Add a feature's table with `.merging(…) { a, _ in a }`.
    static let extensions: [String: OpHandler] = [String: OpHandler]()
        .merging(timelineOps) { a, _ in a }
        .merging(layoutOps) { a, _ in a }
        .merging(clipOps) { a, _ in a }
        .merging(markerOps) { a, _ in a }
        .merging(multicamOps) { a, _ in a }
        .merging(maskOps) { a, _ in a }
        .merging(textOps) { a, _ in a }
        .merging(captionOps) { a, _ in a }
        .merging(colorOps) { a, _ in a }
        .merging(wordOps) { a, _ in a }
        .merging(speechOps) { a, _ in a }
        .merging(beatOps) { a, _ in a }
        .merging(audioCleanupOps) { a, _ in a }
        .merging(libraryOps) { a, _ in a }
        .merging(assetOps) { a, _ in a }
        .merging(reframeOps) { a, _ in a }
        .merging(batchOps) { a, _ in a }
}
