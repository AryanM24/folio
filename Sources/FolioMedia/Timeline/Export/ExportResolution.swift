import CoreGraphics

/// The frame size an export asks for, named by the short edge (a 9:16 timeline at "1080p"
/// is 1080×1920). `match` keeps the timeline's canvas. Unlike a delivery preset, a named
/// size may scale up: the timeline renders at that size, so titles and effects stay sharp.
nonisolated enum ExportResolution: String, CaseIterable, Sendable, Identifiable {
    case p720 = "720p"
    case p1080 = "1080p"
    /// 2560×1440, as most editors name it.
    case p2k = "2k"
    case p4k = "4k"
    case match

    var id: String { rawValue }

    var title: String {
        switch self {
        case .p720: "720p"
        case .p1080: "1080p"
        case .p2k: "2K (1440p)"
        case .p4k: "4K (2160p)"
        case .match: "Match timeline"
        }
    }

    var shortEdge: Int? {
        switch self {
        case .p720: 720
        case .p1080: 1080
        case .p2k: 1440
        case .p4k: 2160
        case .match: nil
        }
    }

    /// The canvas at this resolution: same shape, even sides.
    func canvas(for canvas: CanvasSize) -> CanvasSize {
        guard let edge = shortEdge else { return canvas }
        let scale = Double(edge) / Double(max(1, min(canvas.width, canvas.height)))
        return CanvasSize(width: Int((Double(canvas.width) * scale).rounded()), height: Int((Double(canvas.height) * scale).rounded()))
    }
}
