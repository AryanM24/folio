import AppKit
import Testing

@testable import FolioKit

/// Space drive detection's pure parts: matching paths to drives and reading `space mounts`.
@Suite struct SpaceDrivesTests {
    let root = URL(fileURLWithPath: "/Users/me/Space")
    let work = SpaceDrive(name: "Work", url: URL(fileURLWithPath: "/Users/me/Space/Work"))
    let other = SpaceDrive(name: "Other", url: URL(fileURLWithPath: "/Volumes/Other"))

    @Test func matchesFilesInsideDrives() {
        let file = URL(fileURLWithPath: "/Users/me/Space/Work/a/b.txt")
        #expect(SpaceDrives.match(file, in: [work, other], root: root) == work)
        #expect(SpaceDrives.match(URL(fileURLWithPath: "/Volumes/Other/x"), in: [work, other], root: root) == other)
        #expect(SpaceDrives.match(work.url, in: [work], root: root) == work)
    }

    @Test func folderNamesAreNotPrefixMatches() {
        #expect(SpaceDrives.match(URL(fileURLWithPath: "/Users/me/Space/Work2/x"), in: [work], root: root)?.name == "Work2")
        #expect(SpaceDrives.match(URL(fileURLWithPath: "/Volumes/OtherThing/x"), in: [other], root: root) == nil)
    }

    @Test func anythingUnderTheSpaceFolderCountsBeforeDetection() {
        let match = SpaceDrives.match(URL(fileURLWithPath: "/Users/me/Space/New/f.txt"), in: [], root: root)
        #expect(match?.name == "New")
        #expect(SpaceDrives.match(URL(fileURLWithPath: "/Users/me/Documents/f.txt"), in: [], root: root) == nil)
        #expect(SpaceDrives.match(root, in: [], root: root) == nil)
    }

    @Test func recognizesSpaceVolumes() {
        #expect(SpaceDrives.looksLikeSpace(fsType: "spacefs", format: nil, volumeName: "Work"))
        #expect(SpaceDrives.looksLikeSpace(fsType: "fskit", format: "Space Drive", volumeName: "Work"))
        #expect(SpaceDrives.looksLikeSpace(fsType: nil, format: nil, volumeName: "Space"))
        #expect(!SpaceDrives.looksLikeSpace(fsType: "apfs", format: "APFS", volumeName: "Space Gray SSD"))
    }

    @Test func readsMountLines() {
        let output = """
            NAME   MOUNTPOINT
            Work   /Users/me/Space/Work
            Photos on /Volumes/Photos
            Team Docs -> ~/Space/Team
            /Users/me/Space/Bare
            nothing mounted here
            """
        let drives = SpaceDrives.parseMounts(output)
        #expect(drives.map(\.name) == ["Work", "Photos", "Team Docs", "Bare"])
        #expect(drives[0].url.path == "/Users/me/Space/Work")
        #expect(drives[2].url.path == NSHomeDirectory() + "/Space/Team")
        #expect(SpaceDrives.parseMounts("").isEmpty)
    }
}
