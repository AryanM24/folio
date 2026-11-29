import Foundation

/// A multi-clip arrangement of the frame: split screen, picture-in-picture, sidebar, grid.
/// Each is a set of named slots (rectangles of the canvas) that clips are framed into.
nonisolated enum LayoutPreset: String, Codable, Sendable, CaseIterable {
    case full, split, pip, sidebar, grid

    var title: String {
        switch self {
        case .full: "Full Frame"
        case .split: "Split Screen"
        case .pip: "Picture in Picture"
        case .sidebar: "Sidebar"
        case .grid: "Grid"
        }
    }
}

nonisolated struct LayoutOptions: Equatable, Sendable {
    enum Corner: String, CaseIterable, Sendable { case topLeft, topRight, bottomLeft, bottomRight }

    /// Picture-in-picture: which corner the inset sits in, its width as a fraction of the
    /// canvas, and its distance from the edges as a fraction of the short side.
    var corner = Corner.bottomRight
    var insetSize = 0.3
    var margin = 0.04
    /// Split: stacked (top, bottom) instead of side by side (left, right).
    var stacked = false
    /// Sidebar: the narrow column's side and width.
    var sidebarOnLeft = false
    var sidebarWidth = 0.3
    var rows = 2
    var columns = 2
    /// `true` crops each clip to fill its slot; `false` shows all of it with bars.
    var fill = true
}

/// A rectangle of the canvas as fractions of its width and height, origin top left.
nonisolated struct LayoutSlot: Equatable, Sendable {
    var name: String
    var x: Double
    var y: Double
    var width: Double
    var height: Double
}

nonisolated extension LayoutPreset {
    /// The slots of the layout, in the order clips are assigned when none are named.
    func slots(_ o: LayoutOptions, canvas: CanvasSize) -> [LayoutSlot] {
        switch self {
        case .full: return [LayoutSlot(name: "full", x: 0, y: 0, width: 1, height: 1)]
        case .split:
            return o.stacked
                ? [
                    LayoutSlot(name: "top", x: 0, y: 0, width: 1, height: 0.5),
                    LayoutSlot(name: "bottom", x: 0, y: 0.5, width: 1, height: 0.5),
                ]
                : [
                    LayoutSlot(name: "left", x: 0, y: 0, width: 0.5, height: 1),
                    LayoutSlot(name: "right", x: 0.5, y: 0, width: 0.5, height: 1),
                ]
        case .pip:
            let w = min(max(o.insetSize, 0.1), 0.6), h = w
            let mx = o.margin * Double(min(canvas.width, canvas.height)) / Double(canvas.width)
            let my = o.margin * Double(min(canvas.width, canvas.height)) / Double(canvas.height)
            let left = o.corner == .topLeft || o.corner == .bottomLeft, top = o.corner == .topLeft || o.corner == .topRight
            return [
                LayoutSlot(name: "main", x: 0, y: 0, width: 1, height: 1),
                LayoutSlot(name: "inset", x: left ? mx : 1 - mx - w, y: top ? my : 1 - my - h, width: w, height: h),
            ]
        case .sidebar:
            let side = min(max(o.sidebarWidth, 0.1), 0.6)
            return [
                LayoutSlot(name: "main", x: o.sidebarOnLeft ? side : 0, y: 0, width: 1 - side, height: 1),
                LayoutSlot(name: "side", x: o.sidebarOnLeft ? 0 : 1 - side, y: 0, width: side, height: 1),
            ]
        case .grid:
            let rows = min(max(o.rows, 1), 6), columns = min(max(o.columns, 1), 6)
            return (0..<rows).flatMap { r in
                (0..<columns).map { c in
                    LayoutSlot(
                        name: "r\(r + 1)c\(c + 1)", x: Double(c) / Double(columns), y: Double(r) / Double(rows), width: 1 / Double(columns),
                        height: 1 / Double(rows))
                }
            }
        }
    }
}

nonisolated extension Project {
    /// Frames `clips` (video, image, title or colour clips) into `slot`: crop, scale and
    /// position are set so the clip fills the rectangle (cropping the overflow around the
    /// `anchor`, 0…1 each way, 0.5 the middle) or, without `fill`, sits whole inside it.
    mutating func frame(_ ids: [ClipID], in slot: LayoutSlot, fill: Bool, anchor: (x: Double, y: Double) = (0.5, 0.5)) throws {
        let canvasAspect = Double(settings.canvas.width) / Double(settings.canvas.height)
        let slotAspect = slot.width / slot.height * canvasAspect
        for id in ids {
            guard let (t, i) = location(of: id) else { throw EditError.clipNotFound }
            guard !tracks[t].isLocked else { throw EditError.trackLocked(tracks[t].name) }
            var clip = tracks[t].clips[i]
            guard tracks[t].kind.isVisual else {
                throw EditError.invalid("Layouts frame picture clips; \(tracks[t].name) is a sound track.")
            }
            var crop = Insets.zero
            var aspect = slotAspect
            var canvasSized = false
            switch clip.content {
            case .media(let s), .image(let s), .freeze(let s, _):
                guard let src = source(s), let w = src.width, let h = src.height, w > 0, h > 0 else {
                    throw EditError.invalid("That clip has no picture.")
                }
                let a = Double(w) / Double(h)
                if fill {
                    let ax = min(max(anchor.x, 0), 1), ay = min(max(anchor.y, 0), 1)
                    if a > slotAspect {
                        let keep = slotAspect / a
                        crop.left = (1 - keep) * ax
                        crop.right = (1 - keep) * (1 - ax)
                    } else {
                        let keep = a / slotAspect
                        crop.top = (1 - keep) * ay
                        crop.bottom = (1 - keep) * (1 - ay)
                    }
                } else {
                    aspect = a
                }
            case .color, .title: canvasSized = true
            }
            // The fitted size of what's left after the crop, then how much of the slot it takes.
            let fittedWidth = min(1, aspect / canvasAspect)
            let fittedHeight = min(1, canvasAspect / aspect)
            // Titles and colour cards are canvas-sized pictures, so they scale to the slot's smaller side.
            let scale =
                canvasSized
                ? min(slot.width, slot.height)
                : fill ? slot.width / fittedWidth : min(slot.width / fittedWidth, slot.height / fittedHeight)
            clip.transform.fit = .fit
            clip.transform.crop.setConstant(crop)
            clip.transform.scale.setConstant(scale)
            clip.transform.position.setConstant(Vec2(x: slot.x + slot.width / 2 - 0.5, y: slot.y + slot.height / 2 - 0.5))
            tracks[t].clips[i] = clip
        }
    }

    /// Applies a preset: `assignments` name the clips of each slot.
    mutating func applyLayout(
        _ preset: LayoutPreset, _ options: LayoutOptions, assignments: [(slot: String, clips: [ClipID])],
        anchors: [String: (x: Double, y: Double)] = [:]
    ) throws {
        let slots = preset.slots(options, canvas: settings.canvas)
        for a in assignments {
            guard let slot = slots.first(where: { $0.name.caseInsensitiveCompare(a.slot) == .orderedSame }) else {
                throw EditError.invalid(
                    "The \(preset.rawValue) layout has the slots \(slots.map(\.name).joined(separator: ", ")), not “\(a.slot)”.")
            }
            try frame(a.clips, in: slot, fill: options.fill, anchor: anchors[slot.name] ?? (0.5, 0.5))
        }
    }
}
