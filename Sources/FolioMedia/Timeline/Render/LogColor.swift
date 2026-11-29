import CoreImage
import CoreImage.CIFilterBuiltins
import CoreVideo
import Foundation
import Synchronization

/// Reads log footage into the render's working space (linear light, Rec.709 primaries).
///
/// The decoded frame is taken without colour management, so its pixels are the camera's
/// log code values. One generated 3D LUT does the rest: the log curve back to scene light,
/// Rec.2020 to Rec.709 primaries, and either a filmic roll-off (SDR) or a soft shoulder (HDR).
nonisolated enum LogColor {
    /// Apple Log, from Apple's Apple Log Profile white paper.
    enum AppleLog {
        static let r0 = -0.05641088, rt = 0.01, c = 47.28711236
        static let beta = 0.00964052, gamma = 0.08550479, delta = 0.69336945
        /// The code value where the curve turns from a parabola into a log.
        static var pt: Double { c * (rt - r0) * (rt - r0) }

        /// Code value (0…1) to scene-linear light (18 % grey is 0.18).
        static func decode(_ p: Double) -> Double {
            if p >= pt { return pow(2, (p - delta) / gamma) - beta }
            return p > 0 ? (p / c).squareRoot() + r0 : r0
        }

        static func encode(_ r: Double) -> Double {
            if r >= rt { return gamma * log2(r + beta) + delta }
            return r > r0 ? c * (r - r0) * (r - r0) : 0
        }
    }

    /// Linear Rec.2020 to linear Rec.709 (both D65), rows are output channels.
    static let rec2020To709: [[Double]] = [
        [1.660491, -0.587641, -0.072850],
        [-0.124550, 1.132900, -0.008349],
        [-0.018151, -0.100579, 1.118730],
    ]

    /// The frame `buffer` as `input` says to read it.
    static func image(_ buffer: CVPixelBuffer, _ input: LogInput, scene: RenderScene) -> CIImage {
        switch input.conversion {
        case .none:
            // Tagged as the project's space: a LUT applied in that space then sees the raw code values.
            return CIImage(cvPixelBuffer: buffer, options: [.colorSpace: scene.colorSpace.cgColorSpace])
        case .toneMapped:
            return convert(CIImage(cvPixelBuffer: buffer, options: [.colorSpace: NSNull()]), input, hdr: scene.colorSpace.isHDR)
        }
    }

    /// `image` holds raw log code values; the result is linear light in the working space.
    static func convert(_ image: CIImage, _ input: LogInput, hdr: Bool) -> CIImage {
        var codes = image
        if input.exposure != 0 {
            // A stop is `gamma` code values on the log segment, so exposure is an offset there.
            let shift = AppleLog.gamma * input.exposure
            codes = codes.applyingFilter("CIColorMatrix", parameters: ["inputBiasVector": CIVector(x: shift, y: shift, z: shift, w: 0)])
        }
        let filter = CIFilter.colorCube()
        filter.inputImage = codes.applyingFilter("CIColorClamp")
        filter.cubeDimension = Float(cubeSize)
        filter.cubeData = cube(hdr: hdr)
        return filter.outputImage ?? image
    }

    static let cubeSize = 64
    private static let cubes = Mutex<[Bool: Data]>([:])

    static func cube(hdr: Bool) -> Data {
        if let hit = cubes.withLock({ $0[hdr] }) { return hit }
        let made = makeCube(size: cubeSize) { output(fromCode: $0, hdr: hdr) }
        cubes.withLock { $0[hdr] = made }
        return made
    }

    /// One log code triple to output light: decode, change primaries, roll off.
    static func output(fromCode code: [Double], hdr: Bool) -> [Double] {
        let linear = code.map(AppleLog.decode)
        let m = rec2020To709
        return (0..<3).map { row in
            let v = max(0, m[row][0] * linear[0] + m[row][1] * linear[1] + m[row][2] * linear[2])
            return hdr ? shoulder(v) : filmic(v)
        }
    }

    /// ACES-style curve (Narkowicz fit), scaled so 18 % grey lands near Rec.709's 0.44 code value.
    static func filmic(_ x: Double) -> Double {
        let v = 0.8 * x
        return min(1, max(0, (v * (2.51 * v + 0.03)) / (v * (2.43 * v + 0.59) + 0.14)))
    }

    /// HDR: scene light kept as is up to 2× reference white, then eased toward 6× (about 1,200 nits).
    static func shoulder(_ x: Double) -> Double {
        x <= 2 ? x : 2 + 4 * (x - 2) / (x - 2 + 4)
    }

    /// RGBA float32 cube data, red fastest, from a function of the (r, g, b) grid point.
    static func makeCube(size n: Int, _ f: ([Double]) -> [Double]) -> Data {
        var values = [Float]()
        values.reserveCapacity(n * n * n * 4)
        let step = 1 / Double(n - 1)
        for b in 0..<n {
            for g in 0..<n {
                for r in 0..<n {
                    let out = f([Double(r) * step, Double(g) * step, Double(b) * step])
                    values += [Float(out[0]), Float(out[1]), Float(out[2]), 1]
                }
            }
        }
        return values.withUnsafeBufferPointer { Data(buffer: $0) }
    }
}
