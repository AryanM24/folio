import AppKit
import FolioKit
import SwiftUI

extension ImageEditorModel {
    /// File › Print: the edited image, flattened at full size, fitted to the page and
    /// centered. The system print panel sets paper, orientation and scale.
    func printImage() {
        let (source, recipe, assets) = (self.source, document.recipe, document.assets)
        let name = baseName
        runBusy("Preparing to print…") {
            do {
                let image = try await offCooperativePool { try RenderPipeline.render(source, recipe: recipe, assets: assets, final: true) }
                self.runPrint(image, name: name)
            } catch {
                self.show(error, title: "Couldn’t print the image")
            }
        }
    }

    private func runPrint(_ image: CGImage, name: String) {
        let info = (NSPrintInfo.shared.copy() as? NSPrintInfo) ?? NSPrintInfo()
        info.horizontalPagination = .fit
        info.verticalPagination = .fit
        info.isHorizontallyCentered = true
        info.isVerticallyCentered = true
        if image.width > image.height { info.orientation = .landscape }
        let page = info.imageablePageBounds.size
        let view = NSImageView(frame: NSRect(origin: .zero, size: page))
        view.image = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        view.imageScaling = .scaleProportionallyUpOrDown
        let operation = NSPrintOperation(view: view, printInfo: info)
        operation.jobTitle = name
        operation.showsPrintPanel = true
        operation.printPanel.options.formUnion([.showsOrientation, .showsScaling, .showsPaperSize])
        operation.run()
    }
}

/// Puts a responder between the editor's window and its controller, so File › Print
/// (`printDocument(_:)` sent up the responder chain) prints the edited image instead of
/// asking the SwiftUI document, which can't print.
struct PrintResponderInstaller: NSViewRepresentable {
    let model: ImageEditorModel

    func makeNSView(context: Context) -> InstallerView { InstallerView(model: model) }
    func updateNSView(_ view: InstallerView, context: Context) { view.responder.model = model }

    final class InstallerView: NSView {
        let responder = PrintResponder()

        init(model: ImageEditorModel) {
            super.init(frame: .zero)
            responder.model = model
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, window.nextResponder !== responder else { return }
            responder.nextResponder = window.nextResponder
            window.nextResponder = responder
        }
    }

    final class PrintResponder: NSResponder {
        weak var model: ImageEditorModel?
        @objc func printDocument(_ sender: Any?) { model?.printImage() }
    }
}
