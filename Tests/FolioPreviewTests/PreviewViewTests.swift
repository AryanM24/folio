import AppKit  // not Foundation: with Testing it needs an overlay the Command Line Tools lack
import FolioConvert
import Testing

@testable import FolioPreview

@Suite("Preview window", .timeLimit(.minutes(1)))
@MainActor
struct PreviewViewTests {
    @Test("3D files get the SceneKit view; everything else goes to Quick Look")
    func routesModels() {
        for ext in ["usdz", "usda", "usdc", "obj", "stl", "ply", "abc", "gltf", "glb"] {
            #expect(PreviewScreen(url: URL(fileURLWithPath: "/tmp/model.\(ext)")).isModel, "\(ext)")
        }
        for ext in ["pages", "key", "pptx", "ttf", "eps"] {
            #expect(!PreviewScreen(url: URL(fileURLWithPath: "/tmp/file.\(ext)")).isModel, "\(ext)")
        }
    }

    @Test("Inspect labels and values read as words")
    func inspectText() {
        #expect(InspectPopover.label("total_bytes") == "Total bytes")
        #expect(InspectPopover.text(.bool(true)) == "Yes")
        #expect(InspectPopover.text(.array([.string("a"), .string("b")])) == "a, b")
        #expect(InspectPopover.text(.null) == "—")
    }
}
