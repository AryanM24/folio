import AppKit
import FolioKit
import Foundation

/// The Skills menu: saved edits from the skills folder, run on this project.
extension TimelineEditor {
    /// Runs the skill's ops as one undo step. Parameters take their defaults (a skill that needs
    /// a value is run by an agent, which can give it). Skills run here can read any file but
    /// can't write one.
    func run(skill: Skill) {
        let base = project
        let ops: [[String: Any]]
        do { ops = try skill.expanded([:]) } catch { return report(error, title: "Couldn’t run “\(skill.name)”") }
        let boxed = UncheckedSendable(ops)
        runActivity("Running \(skill.name)") { progress in
            var edited = base
            let context = VideoOps.Context(
                check: { path, write in
                    if write { throw FolioError("A skill run from the editor can’t write files.") }
                    return URL(filePath: path)
                },
                progress: { fraction, _ in progress(fraction) })
            _ = try await VideoOps.apply(boxed.value, to: &edited, context: context)
            guard self.project == base else { throw FolioError("The project changed while the skill ran. Run it again.") }
            let result = edited
            self.perform(skill.name) { $0 = result }
        }
    }

    /// Saves the JSON on the clipboard ({name, description, ops, parameters}) as a skill, e.g. one an agent wrote.
    func saveSkillFromClipboard() {
        guard let text = NSPasteboard.general.string(forType: .string), let data = text.data(using: .utf8) else {
            return report(FolioError("Copy the skill’s JSON first."), title: "Nothing to save")
        }
        do {
            let skill = try Skill.parse(try JSONSerialization.jsonObject(with: data))
            try SkillLibrary.shared.save(skill)
        } catch {
            report(error, title: "Couldn’t save the skill")
        }
    }

    func revealSkills() {
        try? FileManager.default.createDirectory(at: SkillLibrary.shared.root, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([SkillLibrary.shared.root])
    }
}
