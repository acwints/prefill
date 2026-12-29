//
//  WrappedLineLayoutCacheTests.swift
//  MacContextCaptureTests
//

import AppKit
import AutocompleteCore
import XCTest
@testable import MacContextCapture

final class WrappedLineLayoutCacheTests: XCTestCase {
    private func style(font: NSFont = .systemFont(ofSize: 15), width: CGFloat = 200) -> WrappedLineLayoutCache.Style {
        .init(font: font, availableWidth: width, widthBias: 0.95, widthPointOffsetBias: 0)
    }

    func testMeasuresALineOncePerStyle() {
        let cache = WrappedLineLayoutCache()
        var measured = 0
        func read(_ line: String, _ style: WrappedLineLayoutCache.Style) {
            _ = cache.layout(for: line, style: style) { measured += 1; return (0, 1) }
        }

        read("one line", style())
        read("one line", style())
        XCTAssertEqual(measured, 1)

        read("one line", style(width: 201))
        read("one line", style(font: .boldSystemFont(ofSize: 15)))
        XCTAssertEqual(measured, 3)

        // Equal as `String`, encoded differently.
        read("caf\u{E9}", style())
        read("cafe\u{301}", style())
        XCTAssertEqual(measured, 5)
    }

    func testStaysWithinItsLimitWhenOneDocumentHasMoreLines() {
        let cache = WrappedLineLayoutCache(limit: 4)
        for _ in 0..<2 {
            for line in 0..<11 {
                let layout = cache.layout(for: "line \(line)", style: style()) { (line, 0) }
                XCTAssertEqual(layout.lineIndex, line)
                XCTAssertLessThanOrEqual(cache.count, 4)
            }
        }
    }

    func testRepeatedLayoutsMatchLinesMeasuredAlone() {
        let lines = [
            "", "plain words that are long enough to wrap in a narrow field", "\ttabs\t\tinside",
            "👨‍👩‍👧‍👦 🇬🇧 emoji family and flag", "שלום עולם مرحبا بالعالم", "caf\u{E9}", "cafe\u{301}",
            String(repeating: "x", count: 300), "trailing spaces   ", ""
        ]
        for font in [NSFont.systemFont(ofSize: 15), .monospacedSystemFont(ofSize: 12, weight: .regular)] {
            for width: CGFloat in [60, 200, 700] {
                func layout(_ text: String) -> (lineIndex: Int, xOffset: CGFloat) {
                    AXCaretGeometryResolver.estimatedSoftWrappedCaretLayout(
                        in: text,
                        selection: NSRange(location: (text as NSString).length, length: 0),
                        availableWidth: width,
                        font: font
                    )
                }
                for separator in ["\n", "\r\n"] {
                    let text = lines.joined(separator: separator)
                    // CRLF counts as two breaks, so it adds one empty line per separator.
                    let breaks = (lines.count - 1) * separator.utf16.count
                    let expected = lines.reduce(0) { $0 + layout($1).lineIndex } + breaks
                    for _ in 0..<2 {
                        XCTAssertEqual(layout(text).lineIndex, expected)
                        XCTAssertEqual(layout(text).xOffset, 0)
                    }
                }
            }
        }
    }

    func testUsableNativeCaretIsLeftAloneInWrappedText() {
        let current = CapturedCaretGeometry(
            rect: CGRect(x: 300, y: 300, width: 2, height: 17),
            source: "AXBoundsForRange",
            quality: CaretGeometryQuality.exact
        )
        let result = FocusedFieldReader.repairedCaretGeometry(
            beforeCursor: String(repeating: "several words ", count: 200),
            fieldRect: CGRect(x: 100, y: 100, width: 700, height: 500),
            current: current
        )
        XCTAssertEqual(result.rect, current.rect)
        XCTAssertEqual(result.source, current.source)
        XCTAssertEqual(result.quality, current.quality)
    }
}
