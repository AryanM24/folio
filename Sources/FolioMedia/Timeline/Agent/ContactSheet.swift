import CoreGraphics
import CoreText
import FolioKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Frames laid out in a grid as one PNG: what `folio_video_preview` and
/// `folio_video_inspect_media` hand back so an agent can see several moments at once.
nonisolated enum ContactSheet {
    struct Sheet {
        var png: Data
        var width: Int
        var height: Int
        var columns: Int
    }

    /// `frames` left to right, top to bottom, each drawn into a tile of the frame shape
    /// `aspect` (width / height), the whole sheet at most `maxDimension` on its long side.
    /// `labels` (one per frame) are printed in a corner of each tile.
    static func make(frames: [CGImage], aspect: Double, maxDimension: Int, labels: [String]? = nil) throws -> Sheet {
        let columns = Int(Double(frames.count).squareRoot().rounded(.up))
        let rows = (frames.count + columns - 1) / columns
        let side = Double(min(max(maxDimension, 64), 1536))
        let tileW = (aspect >= 1 ? side : side * aspect) / Double(columns)
        let tileH = tileW / aspect
        let width = Int(tileW * Double(columns)), height = Int(tileH * Double(rows))
        guard
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw FolioError("Couldn't draw the contact sheet.") }
        context.interpolationQuality = .high
        for (i, frame) in frames.enumerated() {
            let tile = CGRect(x: Double(i % columns) * tileW, y: Double(rows - 1 - i / columns) * tileH, width: tileW, height: tileH)
            context.draw(frame, in: tile)
            if let labels, labels.indices.contains(i) { draw(labels[i], in: tile, context) }
        }
        guard let image = context.makeImage() else { throw FolioError("Couldn't draw the contact sheet.") }
        return Sheet(png: try png(image), width: width, height: height, columns: columns)
    }

    static func png(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw FolioError("Couldn't encode the image.")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw FolioError("Couldn't encode the image.") }
        return data as Data
    }

    /// White text on a dark chip in the tile's lower left corner.
    private static func draw(_ text: String, in tile: CGRect, _ context: CGContext) {
        let size = max(9, tile.height * 0.07)
        let font = CTFontCreateWithName("Menlo-Bold" as CFString, size, nil)
        let attributes: [CFString: Any] = [kCTFontAttributeName: font, kCTForegroundColorFromContextAttributeName: true]
        let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, text as CFString, attributes as CFDictionary))
        let bounds = CTLineGetBoundsWithOptions(line, [])
        let pad = size * 0.3
        let chip = CGRect(x: tile.minX + pad, y: tile.minY + pad, width: bounds.width + pad * 2, height: bounds.height + pad * 1.5)
        context.setFillColor(CGColor(gray: 0, alpha: 0.6))
        context.fill(chip)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.textPosition = CGPoint(x: chip.minX + pad, y: chip.minY + pad * 0.75 - bounds.minY)
        CTLineDraw(line, context)
    }
}
