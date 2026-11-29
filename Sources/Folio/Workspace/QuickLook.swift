import AppKit
import FolioKit
import Quartz

/// Space-bar previews through the system Quick Look panel, like Finder.
///
/// The panel finds its data source by walking the responder chain; `AppDelegate`
/// answers for the app and hands the panel this object.
final class QuickLook: NSObject {
    static let shared = QuickLook()

    private(set) var urls: [URL] = []

    var isVisible: Bool { QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible }

    /// Opens the panel on `urls`, or closes it if it's already open (Space toggles).
    func toggle(_ urls: [URL]) {
        if isVisible {
            QLPreviewPanel.shared().orderOut(nil)
            return
        }
        guard !urls.isEmpty else { return }
        self.urls = urls
        QLPreviewPanel.shared().makeKeyAndOrderFront(nil)
        QLPreviewPanel.shared().reloadData()
    }

    /// Opens the panel on `urls` even when it's already open (it never toggles it closed).
    func show(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        self.urls = urls
        QLPreviewPanel.shared().makeKeyAndOrderFront(nil)
        QLPreviewPanel.shared().reloadData()
    }

    private var pendingFollow: DispatchWorkItem?

    /// Follows the selection while the panel is open, as Finder does. On Space (or a cloud placeholder) each preview
    /// downloads the file, so arrowing through a folder waits for the selection to settle.
    func follow(_ urls: [URL]) {
        pendingFollow?.cancel()
        guard isVisible, !urls.isEmpty, urls != self.urls else { return }
        let apply = { [self] in
            self.urls = urls
            QLPreviewPanel.shared().reloadData()
        }
        guard urls.contains(where: CloudFiles.isStreaming) else { return apply() }
        let work = DispatchWorkItem(block: apply)
        pendingFollow = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }
}

extension QuickLook: @preconcurrency QLPreviewPanelDataSource {
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { urls.count }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        urls[index] as NSURL
    }
}
