import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Prepares pasted clipboard images for multimodal requests: compact JPEG encoding and a
/// deterministic hash for matching a paste against pre-warmed suggestions.
public enum VisionImageProcessor {
    /// Deterministic short SHA-256 hex digest used to match a pasted clipboard image against a pre-warmed capture.
    public static func fingerprint(of data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    /// Downscales a `CGImage` to at most `maxDimension` pixels on its longest edge and encodes as compact JPEG
    /// for fast, low-token multimodal Vision API calls.
    public static func encodeVisionJPEG(_ image: CGImage, maxDimension: Int = 1024, quality: CGFloat = 0.78) -> Data? {
        let scaled = downscaleIfNeeded(image, maxDimension: maxDimension)
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        let opts = [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        CGImageDestinationAddImage(dest, scaled, opts)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    /// Decodes arbitrary image bytes (PNG, TIFF, JPEG from clipboard) and produces a compact Vision JPEG + hash.
    public static func prepareClipboardImage(_ rawData: Data, maxDimension: Int = 1024) -> (jpeg: Data, hash: String)? {
        guard let src = CGImageSourceCreateWithData(rawData as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(src, 0, nil),
              let jpeg = encodeVisionJPEG(cgImage, maxDimension: maxDimension) else {
            return nil
        }
        return (jpeg, fingerprint(of: rawData))
    }

    private static func downscaleIfNeeded(_ image: CGImage, maxDimension: Int) -> CGImage {
        let w = image.width
        let h = image.height
        let longest = max(w, h)
        guard longest > maxDimension, maxDimension > 0 else { return image }
        let scale = CGFloat(maxDimension) / CGFloat(longest)
        let nw = max(1, Int((CGFloat(w) * scale).rounded()))
        let nh = max(1, Int((CGFloat(h) * scale).rounded()))
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: nw,
            height: nh,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return image
        }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: nw, height: nh))
        return ctx.makeImage() ?? image
    }
}
