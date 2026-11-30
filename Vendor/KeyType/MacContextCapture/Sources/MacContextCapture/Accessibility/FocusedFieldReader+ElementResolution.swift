import ApplicationServices
import Foundation

extension FocusedFieldReader {
    /// Resolves the focused element (including web-area descendant resolution for browsers and
    /// Electron apps) so callers can inspect additional AX attributes or walk sibling nodes.
    public func resolveTextElement(for element: AXUIElement) -> AXUIElement? {
        let bundleIdentifier = AppTargetResolver.bundleIdentifier(for: element)
        let preferDescendant = AppBundleWebAppClassifier.shared.isWebBacked(
            bundleIdentifier: bundleIdentifier
        )
        return Self.textElement(
            for: element,
            preferDescendantTextElement: preferDescendant
        )
    }

    /// Returns the currently focused resolved text element, if any.
    public func focusedTextElement() -> AXUIElement? {
        let system = AXUIElementCreateSystemWide()
        guard let element = AXCaretHelper.focusedElement(systemElement: system) else {
            return nil
        }
        return resolveTextElement(for: element)
    }

    /// Captures both the `FocusedFieldSnapshot` and its resolved `AXUIElement` in one pass.
    public func focusedSnapshotAndElement() -> (snapshot: FocusedFieldSnapshot, element: AXUIElement)? {
        let system = AXUIElementCreateSystemWide()
        guard let rawElement = AXCaretHelper.focusedElement(systemElement: system),
              let textElement = resolveTextElement(for: rawElement),
              let snapshot = snapshot(of: textElement) else {
            return nil
        }
        return (snapshot, textElement)
    }
}
