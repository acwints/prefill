//
//  WrappedLineLayoutCache.swift
//  MacContextCapture
//
//  Remembers how each logical line wrapped, so a refresh measures only the lines that changed.
//

import AppKit
import Foundation

/// Holds a one-way fingerprint of each line, never its text.
/// If two lines ever shared a fingerprint, the estimated caret would be misplaced, nothing more.
final class WrappedLineLayoutCache: @unchecked Sendable {
    typealias Layout = (lineIndex: Int, xOffset: CGFloat)

    /// Everything other than the line itself that changes how it wraps.
    struct Style: Hashable {
        let font: NSFont
        let availableWidth: CGFloat
        let widthBias: CGFloat
        let widthPointOffsetBias: CGFloat
    }

    /// Built from UTF-16 units: `String` treats differently encoded accents as equal, but they
    /// can measure differently.
    private struct Fingerprint: Hashable {
        let hash: Int
        let length: Int

        init(_ line: String) {
            let units = Array(line.utf16)
            var hasher = Hasher()
            units.withUnsafeBytes { hasher.combine(bytes: $0) }
            hash = hasher.finalize()
            length = units.count
        }
    }

    static let shared = WrappedLineLayoutCache()

    private let limit: Int
    private let lock = NSLock()
    private var layouts: [Style: [Fingerprint: Layout]] = [:]
    private var storedCount = 0

    init(limit: Int = 16_384) {
        self.limit = limit
    }

    var count: Int { lock.withLock { storedCount } }

    func layout(for line: String, style: Style, measure: () -> Layout) -> Layout {
        let fingerprint = Fingerprint(line)
        if let known = lock.withLock({ layouts[style]?[fingerprint] }) {
            return known
        }

        let measured = measure()
        lock.withLock {
            if storedCount >= limit {
                layouts.removeAll()
                storedCount = 0
            }
            if layouts[style, default: [:]].updateValue(measured, forKey: fingerprint) == nil {
                storedCount += 1
            }
        }
        return measured
    }
}
