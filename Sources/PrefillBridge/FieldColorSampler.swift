import CoreGraphics
import Foundation

/// RGB color sampled from the interior background of a focused text field,
/// used to cleanly mask built-in placeholder text (e.g. "Ask Gmail") behind inline ghost text
/// and pick high-contrast ghost typography regardless of macOS vs web light/dark theme mismatches.
public struct SampledFieldColor: Equatable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double

    public init(red: Double, green: Double, blue: Double) {
        self.red = min(max(red, 0), 1)
        self.green = min(max(green, 0), 1)
        self.blue = min(max(blue, 0), 1)
    }

    public var relativeLuminance: Double {
        func linear(_ channel: Double) -> Double {
            channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    public var isLight: Bool {
        relativeLuminance >= sqrt(0.05 * 1.05) - 0.05
    }

    /// Picks the higher-contrast monochrome foreground. Black or white always reaches 4.5:1.
    public var ghostTextWhite: Double {
        isLight ? 0 : 1
    }
}

public enum FieldColorSampler {
    /// Computes the sample rectangle inside a field's local coordinates (62%–84% across width,
    /// middle 50% vertically) to avoid left-aligned placeholder text and right-edge clear/search icons.
    public static func interiorSampleRect(fieldLocalRect: CGRect, imageSize: CGSize) -> CGRect? {
        guard fieldLocalRect.width >= 24, fieldLocalRect.height >= 12,
              imageSize.width > 0, imageSize.height > 0 else {
            return nil
        }
        let sx = fieldLocalRect.minX + fieldLocalRect.width * 0.62
        let sw = max(8, min(48, fieldLocalRect.width * 0.22))
        let sy = fieldLocalRect.minY + fieldLocalRect.height * 0.25
        let sh = max(4, min(20, fieldLocalRect.height * 0.5))

        let clamped = CGRect(x: sx, y: sy, width: sw, height: sh)
            .intersection(CGRect(origin: .zero, size: imageSize))
        guard clamped.width >= 2, clamped.height >= 2 else { return nil }
        return clamped.integral
    }

    /// Computes the per-channel median color from a 32-bit RGBA buffer (robust against stray cursor/icon pixels).
    public static func medianColor(fromRGBA rgba: [UInt8], pixelCount: Int) -> SampledFieldColor? {
        guard pixelCount > 0, rgba.count >= pixelCount * 4 else { return nil }
        var rs: [UInt8] = []
        var gs: [UInt8] = []
        var bs: [UInt8] = []
        rs.reserveCapacity(pixelCount)
        gs.reserveCapacity(pixelCount)
        bs.reserveCapacity(pixelCount)

        for i in 0..<pixelCount {
            let o = i * 4
            rs.append(rgba[o])
            gs.append(rgba[o + 1])
            bs.append(rgba[o + 2])
        }
        rs.sort()
        gs.sort()
        bs.sort()
        let mid = pixelCount / 2
        return SampledFieldColor(
            red: Double(rs[mid]) / 255.0,
            green: Double(gs[mid]) / 255.0,
            blue: Double(bs[mid]) / 255.0
        )
    }

    public static func sample(from windowImage: CGImage, fieldLocalRect: CGRect) -> SampledFieldColor? {
        let imgSize = CGSize(width: windowImage.width, height: windowImage.height)
        guard let cropRect = interiorSampleRect(fieldLocalRect: fieldLocalRect, imageSize: imgSize),
              let cropped = windowImage.cropping(to: cropRect) else {
            return nil
        }
        let w = cropped.width
        let h = cropped.height
        guard w > 0, h > 0 else { return nil }

        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        let ok: Bool = rgba.withUnsafeMutableBytes { ptr in
            guard let ctx = CGContext(
                data: ptr.baseAddress,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: w * 4,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            ) else { return false }
            ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        return medianColor(fromRGBA: rgba, pixelCount: w * h)
    }
}
