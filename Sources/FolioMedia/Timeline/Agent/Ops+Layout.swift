import FolioKit
import Foundation

/// Layout presets: full frame, split, picture-in-picture, sidebar and grid.
nonisolated extension VideoOps {
    static let layoutOps: [String: OpHandler] = [
        "apply_layout": OpHandler(keys: [
            "layout", "slots", "clips", "fit", "corner", "size", "margin", "stacked", "sidebar", "sidebar_width", "rows", "columns",
        ]) { a, p, _ in
            guard let preset = try a.choice("layout", LayoutPreset.self) else {
                throw a.fail("“layout” is required: \(LayoutPreset.allCases.map(\.rawValue).joined(separator: ", ")).")
            }
            var options = LayoutOptions()
            if let c = try a.choice("corner", LayoutOptions.Corner.self) { options.corner = c }
            if let s = try a.double("size", in: 0.1...0.6) { options.insetSize = s }
            if let m = try a.double("margin", in: 0...0.3) { options.margin = m }
            if let s = try a.bool("stacked") { options.stacked = s }
            if let side = try a.string("sidebar") {
                guard side == "left" || side == "right" else { throw a.fail("“sidebar” is left or right.") }
                options.sidebarOnLeft = side == "left"
            }
            if let w = try a.double("sidebar_width", in: 0.1...0.6) { options.sidebarWidth = w }
            if let r = try a.int("rows") { options.rows = r }
            if let c = try a.int("columns") { options.columns = c }
            if let fit = try a.string("fit") {
                guard fit == "fill" || fit == "fit" else { throw a.fail("“fit” is fill (crop to the slot) or fit (whole picture, bars).") }
                options.fill = fit == "fill"
            }
            let slots = preset.slots(options, canvas: p.settings.canvas)
            var assignments: [(slot: String, clips: [ClipID])] = []
            var anchors: [String: (x: Double, y: Double)] = [:]
            if let entries = try a.array("slots") {
                for entry in entries {
                    guard let o = entry as? [String: Any] else { throw a.fail("“slots” are objects {slot, clips, anchor_x, anchor_y}.") }
                    let e = AgentArgs(o, context: a.context + " › slot")
                    try e.only(["slot", "clips", "clip", "anchor_x", "anchor_y"])
                    let name = try e.requiredString("slot")
                    let refs: [ClipID] = try (e.array("clips") ?? (e.has("clip") ? [e.values["clip"]!] : [])).map { try clipRef($0, in: p) }
                    guard !refs.isEmpty else { throw e.fail("Give “clips” (or “clip”) for the slot.") }
                    assignments.append((name, refs))
                    if e.has("anchor_x") || e.has("anchor_y") {
                        anchors[name] = (try e.double("anchor_x", in: 0...1) ?? 0.5, try e.double("anchor_y", in: 0...1) ?? 0.5)
                    }
                }
            } else if let list = try a.array("clips") {
                guard list.count <= slots.count else {
                    throw a.fail(
                        "The \(preset.rawValue) layout has \(slots.count) slots (\(slots.map(\.name).joined(separator: ", "))), not \(list.count)."
                    )
                }
                for (slot, ref) in zip(slots, list) { assignments.append((slot.name, [try clipRef(ref, in: p)])) }
            } else {
                throw a.fail("Say which clips go where: “clips” (in slot order) or “slots”.")
            }
            try p.applyLayout(preset, options, assignments: assignments, anchors: anchors)
            var result: [String: Any] = [
                "layout": preset.rawValue, "slots": slots.map(\.name), "framed": assignments.map(\.clips.count).reduce(0, +),
            ]
            // An inset on a track below the main picture would be hidden behind it.
            if preset == .pip, let inset = assignments.first(where: { $0.slot == "inset" })?.clips.first,
                let main = assignments.first(where: { $0.slot == "main" })?.clips.first,
                let i = p.location(of: inset)?.track, let m = p.location(of: main)?.track, i < m
            {
                result["warnings"] = ["The inset is on a track below the main picture, so it is hidden: move its track above (move_track)."]
            }
            return result
        }
    ]
}
