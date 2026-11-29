import CoreImage
import FolioImage
import FolioIntelligence
import FolioKit
import Foundation
import UniformTypeIdentifiers

/// Upscaling that never leaves this Mac: pictures through Apple's super-resolution model at 2× where
/// macOS has it (Lanczos with sharpening otherwise, and for other factors), and videos through
/// the existing on-device video upscaler.
nonisolated enum DeviceUpscale {
    static let maxSide = 8192

    static var methodDescription: String { VideoUpscaler.methodDescription }

    static func image(_ url: URL, factor: Double, into folder: URL) async throws -> URL {
        guard (1.5...4).contains(factor) else { throw FolioError("“scale” must be between 1.5 and 4 for pictures.") }
        guard var image = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]), image.extent.width > 0 else {
            throw FolioError("\(url.lastPathComponent) isn't a picture Folio can read.")
        }
        guard max(image.extent.width, image.extent.height) * factor <= Double(maxSide) else {
            throw FolioError("The result would be wider than \(maxSide) pixels. Use a smaller scale.")
        }
        image = image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
        let size = CGRect(x: 0, y: 0, width: (image.extent.width * factor).rounded(), height: (image.extent.height * factor).rounded())
        let scaled = try await SuperResolution.upscaled(image, factor: factor).cropped(to: size)
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let png = CIContext().pngRepresentation(of: scaled, format: .RGBA8, colorSpace: space) else {
            throw FolioError("Folio couldn't write the upscaled picture.")
        }
        let name = url.deletingPathExtension().lastPathComponent + " \(factor == factor.rounded() ? String(Int(factor)) : String(factor))x"
        let temp = FileManager.default.temporaryDirectory.appending(path: "folio-up-\(UUID().uuidString).png")
        try png.write(to: temp)
        return try Downloader.place(temp, name: name, ext: "png", in: folder)
    }

    /// 2× (the video upscaler's only factor), written beside the input.
    static func video(_ url: URL, progress: (@Sendable (Double) -> Void)?) async throws -> URL {
        try await VideoUpscaler.upscale(url, progress: progress)
    }
}
