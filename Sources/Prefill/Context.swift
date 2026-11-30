import AppKit
import ApplicationServices
import AutocompleteCore
import CoreGraphics
import MacContextCapture
import PrefillBridge
import ScreenCaptureKit

struct FieldContext: @unchecked Sendable {
    var appName = ""
    var bundleID = ""
    var windowTitle = ""
    var pageURL: String?
    var role = ""
    var subrole: String?
    var descriptors: [String: String] = [:]
    var textBefore = ""
    var textAfter = ""
    var screenBefore = ""
    var screenAfter = ""
    var recentStream = ""
    var inBrowserChrome = false
    /// Caret rect (or field frame fallback) in Cocoa global screen coordinates.
    var anchorCocoaRect: CGRect?
    /// Full field frame in Cocoa global screen coordinates.
    var fieldCocoaRect: CGRect?
    /// Enclosing composer container frame (e.g. Slack's full rounded composer box or T3 Code's card) in Cocoa coordinates.
    var containerCocoaRect: CGRect?
    /// Raw AX field frame (CoreGraphics top-left coordinates) used for sampling exact field background color.
    var fieldAXRect: CGRect?
    /// Sampled interior background color of the field (masks built-in placeholders like "Ask Gmail" cleanly).
    var sampledBackground: SampledFieldColor?
    var pid: pid_t?
    /// Compact JPEG image attached via clipboard screenshot paste (`⌘V`).
    var attachedImageJPEG: Data? = nil
    /// Optional spoken or metadata note describing the attached screenshot.
    var attachedImageNote: String? = nil
    var rawContext: TextFieldContext

    var isSingleLine: Bool {
        if role == "AXTextField" || role == "AXSearchField" || role == "AXComboBox" || subrole == "AXSearchField" || inBrowserChrome {
            return true
        }
        if role == "AXTextArea" || role == "AXWebArea" || role == "AXDocument" {
            return false
        }
        if let f = fieldCocoaRect, f.height > 0, f.height <= 44 {
            return true
        }
        return false
    }

    var label: String {
        ["label", "title", "placeholder", "description", "id"].compactMap { descriptors[$0] }.first ?? ""
    }
}

enum ContextBuilder {
    /// Builds the fast metadata & field-text portion of `FieldContext` from a `MacContextCapture`
    /// snapshot (plus optional DOM/URL attributes from the resolved `AXUIElement`).
    @MainActor
    static func buildBase(
        snapshot: FocusedFieldSnapshot,
        element: AXUIElement?,
        pid: pid_t?
    ) -> FieldContext {
        let base = snapshot.context
        var d: [String: String] = [:]
        if let p = base.placeholder, !p.isEmpty { d["placeholder"] = p }
        if let firstLabel = base.labels.first, !firstLabel.isEmpty { d["label"] = firstLabel }

        var role = ""
        var subrole: String?
        var pageURL: String? = base.target.domain.map { "https://\($0)" }

        if let el = element {
            role = el.role ?? ""
            subrole = el.subrole
            if let t = el.element(kAXTitleUIElementAttribute), let s = t.value ?? t.string(kAXTitleAttribute) { d["label"] = s }
            if let v = el.string(kAXTitleAttribute) { d["title"] = v }
            if let v = el.string(kAXPlaceholderValueAttribute) { d["placeholder"] = v }
            if let v = el.string(kAXDescriptionAttribute) { d["description"] = v }
            if let v = el.string(kAXHelpAttribute) { d["help"] = v }
            if let v = el.string("AXDOMIdentifier") { d["id"] = v }
            if let classes = el.raw("AXDOMClassList") as? [String], !classes.isEmpty {
                d["classes"] = classes.joined(separator: " ")
            }
            if let fullURL = webAreaURL(from: el) {
                pageURL = fullURL
            }
        }

        let cleanedDescriptors = d
            .mapValues { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.value.isEmpty }

        let anchor = snapshot.caretRect ?? base.geometry.cursorRect ?? base.geometry.fieldRect
        let inBrowserChrome = PrefillCompatibility.isBrowserChrome(base)

        var rawBefore = String(base.beforeCursor.suffix(3000))
        var rawAfter = String(base.afterCursor.prefix(1000))
        // ProseMirror / TipTap / Slack empty editors expose a stray "\n" or repeat the placeholder in AXValue.
        let trimmedAfter = rawAfter.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedAfter.isEmpty || (rawBefore.isEmpty && trimmedAfter == cleanedDescriptors["placeholder"]) {
            rawAfter = ""
        }
        let trimmedBefore = rawBefore.trimmingCharacters(in: .whitespacesAndNewlines)
        if rawAfter.isEmpty && (trimmedBefore.isEmpty || trimmedBefore == cleanedDescriptors["placeholder"]) {
            rawBefore = ""
        }

        let axColor = element.flatMap { probeAXFieldColor(from: $0) }
        let isSingle = role == "AXTextField" || role == "AXSearchField" || role == "AXComboBox" || subrole == "AXSearchField" || inBrowserChrome
        let containerRect = resolveContainerCocoaRect(
            element: element,
            fieldCocoaRect: base.geometry.fieldRect,
            isSingleLine: isSingle
        )

        return FieldContext(
            appName: base.target.appName,
            bundleID: base.target.bundleIdentifier,
            windowTitle: base.target.windowTitle ?? "",
            pageURL: pageURL,
            role: role,
            subrole: subrole,
            descriptors: cleanedDescriptors,
            textBefore: rawBefore,
            textAfter: rawAfter,
            screenBefore: "",
            screenAfter: "",
            recentStream: "",
            inBrowserChrome: inBrowserChrome,
            anchorCocoaRect: anchor,
            fieldCocoaRect: base.geometry.fieldRect,
            containerCocoaRect: containerRect,
            fieldAXRect: element?.frame,
            sampledBackground: axColor,
            pid: pid,
            rawContext: base
        )
    }

    /// Walks up 1–4 AX ancestors on multi-line composers (Slack, T3 Code, Claude, ChatGPT, Discord)
    /// to find the full rounded composer container so Prefill takes over the entire box cleanly.
    @MainActor
    private static func resolveContainerCocoaRect(
        element: AXUIElement?,
        fieldCocoaRect: CGRect?,
        isSingleLine: Bool
    ) -> CGRect? {
        guard let fieldRect = fieldCocoaRect, !fieldRect.isEmpty else { return nil }
        guard !isSingleLine, let el = element else { return fieldRect }

        let primaryH = NSScreen.screens.first?.frame.height ?? 900
        let containerRoles: Set<String> = ["AXGroup", "AXScrollArea", "AXGenericElement", "AXSection"]
        var ancestors: [CGRect] = []
        var cursor = el.parent
        for _ in 0..<4 {
            guard let node = cursor else { break }
            let r = node.role ?? ""
            if r == "AXWindow" || r == "AXApplication" || r == "AXWebArea" { break }
            if containerRoles.contains(r), let axFrame = node.frame, axFrame.width > 0, axFrame.height > 0 {
                let cocoa = CGRect(
                    x: axFrame.origin.x,
                    y: primaryH - axFrame.origin.y - axFrame.height,
                    width: axFrame.width,
                    height: axFrame.height
                )
                ancestors.append(cocoa)
            }
            cursor = node.parent
        }
        return ContainerLayout.selectEnclosingContainer(fieldRect: fieldRect, ancestorRects: ancestors)
    }

    /// Best-effort Accessibility color probe (requires no Screen Recording permission).
    /// Reads `NSAttributedString.Key.backgroundColor` / `foregroundColor` if the app exposes
    /// `AXAttributedStringForRange` so dark-mode apps on light-mode macOS get dark masks automatically.
    private static func probeAXFieldColor(from element: AXUIElement) -> SampledFieldColor? {
        var r = CFRange(location: 0, length: 1)
        guard let rv = AXValueCreate(.cfRange, &r) else { return nil }
        var out: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            element,
            kAXAttributedStringForRangeParameterizedAttribute as CFString,
            rv,
            &out
        ) == .success,
              let attr = out as? NSAttributedString,
              attr.length > 0 else {
            return nil
        }
        let attrs = attr.attributes(at: 0, effectiveRange: nil)
        if let bg = attrs[.backgroundColor] as? NSColor,
           let rgb = bg.usingColorSpace(.sRGB),
           rgb.alphaComponent > 0.85 {
            return SampledFieldColor(red: rgb.redComponent, green: rgb.greenComponent, blue: rgb.blueComponent)
        }
        if let fg = attrs[.foregroundColor] as? NSColor,
           let rgb = fg.usingColorSpace(.sRGB) {
            let fgLum = 0.2126 * rgb.redComponent + 0.7152 * rgb.greenComponent + 0.0722 * rgb.blueComponent
            // Light foreground text implies a dark text field (e.g. T3 Code / Slack Dark on Light macOS).
            if fgLum > 0.65 {
                return SampledFieldColor(red: 0.11, green: 0.11, blue: 0.12)
            }
        }
        return nil
    }

    /// Walks surrounding AX siblings off the main thread to populate `screenBefore` and `screenAfter`.
    static func enrichScreenText(_ ctx: FieldContext, element: AXUIElement?) -> FieldContext {
        guard let element else { return ctx }
        var enriched = ctx
        let collector = TextCollector(focused: element, deadline: Date().addingTimeInterval(0.7))
        enriched.screenBefore = collector.preceding(maxChars: 6000)
        enriched.screenAfter = collector.following(maxChars: 1200)
        return enriched
    }

    /// Optional ScreenCaptureKit + Vision OCR fallback when AX sibling text is empty and Screen
    /// Recording permission is already granted (never triggers a surprise permission prompt).
    static func enrichWithOCRIfAvailable(_ ctx: FieldContext) async -> FieldContext {
        var updated = ctx
        if updated.textBefore.isEmpty,
           let pid = updated.pid,
           let axFrame = updated.fieldAXRect,
           CGPreflightScreenCaptureAccess() {
            if let sampled = await sampleFieldBackground(pid: pid, axFieldFrame: axFrame) {
                updated.sampledBackground = sampled
            }
        }
        guard updated.screenBefore.isEmpty,
              !updated.inBrowserChrome,
              let pid = updated.pid,
              CGPreflightScreenCaptureAccess() else {
            return updated
        }
        let capturer = ScreenCaptureKitWindowTextCapturer()
        let fieldText = updated.textBefore + updated.textAfter
        if let ocrText = try? await capturer.captureWindowText(
            pid: pid,
            fieldText: fieldText,
            maxLines: 40,
            maxChars: 2500
        ), !ocrText.isEmpty {
            updated.screenBefore = ocrText
        }
        return updated
    }

    static func sampleFieldBackground(pid: pid_t, axFieldFrame: CGRect) async -> SampledFieldColor? {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) else {
            return nil
        }
        let midpoint = CGPoint(x: axFieldFrame.midX, y: axFieldFrame.midY)
        let matching = content.windows.filter {
            $0.owningApplication?.processID == pid && $0.isOnScreen && $0.windowLayer == 0
        }
        guard let window = matching.first(where: { $0.frame.contains(midpoint) })
            ?? matching.max(by: { ($0.frame.width * $0.frame.height) < ($1.frame.width * $1.frame.height) }),
              window.frame.width > 10, window.frame.height > 10 else {
            return nil
        }
        let cfg = SCStreamConfiguration()
        cfg.width = Int(window.frame.width.rounded())
        cfg.height = Int(window.frame.height.rounded())
        cfg.showsCursor = false
        cfg.ignoreShadowsSingleWindow = true
        let filter = SCContentFilter(desktopIndependentWindow: window)
        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg) else {
            return nil
        }
        let localRect = CGRect(
            x: axFieldFrame.minX - window.frame.minX,
            y: axFieldFrame.minY - window.frame.minY,
            width: axFieldFrame.width,
            height: axFieldFrame.height
        )
        return FieldColorSampler.sample(from: image, fieldLocalRect: localRect)
    }

    private static func webAreaURL(from element: AXUIElement) -> String? {
        var node: AXUIElement? = element
        for _ in 0..<64 {
            guard let n = node else { break }
            if n.role == "AXWebArea" {
                if let u = n.raw(kAXURLAttribute) as? URL { return u.absoluteString }
                if let s = n.raw(kAXURLAttribute) as? String, !s.isEmpty { return s }
                return nil
            }
            if n.role == "AXWindow" { break }
            node = n.parent
        }
        return nil
    }
}

/// Reads visible text around the focused field by walking its siblings outward, nearest first.
final class TextCollector {
    let focused: AXUIElement
    let deadline: Date
    var nodes = 0
    let maxNodes = 4000
    static let attrs = [kAXRoleAttribute, kAXSubroleAttribute, kAXValueAttribute, kAXTitleAttribute,
                        kAXDescriptionAttribute, kAXPlaceholderValueAttribute, kAXChildrenAttribute]

    init(focused: AXUIElement, deadline: Date) {
        self.focused = focused
        self.deadline = deadline
    }

    var exhausted: Bool { nodes >= maxNodes || Date() > deadline }

    func preceding(maxChars: Int) -> String {
        var budget = maxChars
        var rev: [String] = []
        var node = focused
        for _ in 0..<40 {
            guard budget > 0, !exhausted, let parent = node.parent, parent.role != "AXApplication" else { break }
            let kids = parent.children
            if let i = kids.firstIndex(where: { CFEqual($0, node) }) {
                for sib in kids[..<i].reversed() {
                    collect(sib, reverse: true, budget: &budget, out: &rev)
                    if budget <= 0 || exhausted { break }
                }
            }
            node = parent
        }
        return Self.join(rev.reversed())
    }

    func following(maxChars: Int) -> String {
        var budget = maxChars
        var out: [String] = []
        var node = focused
        for _ in 0..<6 {
            guard budget > 0, !exhausted, let parent = node.parent, parent.role != "AXApplication" else { break }
            let kids = parent.children
            if let i = kids.firstIndex(where: { CFEqual($0, node) }) {
                for sib in kids[(i + 1)...] {
                    collect(sib, reverse: false, budget: &budget, out: &out)
                    if budget <= 0 || exhausted { break }
                }
            }
            node = parent
        }
        return Self.join(out)
    }

    private func collect(_ n: AXUIElement, reverse: Bool, budget: inout Int, out: inout [String]) {
        if budget <= 0 || exhausted { return }
        nodes += 1
        if CFEqual(n, focused) { return }
        let v = n.multi(Self.attrs)
        let role = v[0] as? String ?? ""
        let subrole = v[1] as? String
        var line: String?
        if role == "AXStaticText" {
            line = (v[2] as? String) ?? (v[3] as? String)
        } else if AXRoles.textInputs.contains(role), subrole != AXRoles.secure {
            let name = [v[3], v[4], v[5]].compactMap { $0 as? String }.first { !$0.isEmpty } ?? "input"
            let val = v[2] as? String ?? ""
            line = "[\(name): \(val)]"
        } else if role == "AXImage", let desc = v[4] as? String, !desc.isEmpty {
            line = "[image: \(desc)]"
        }
        if let l = line?.trimmingCharacters(in: .whitespacesAndNewlines), !l.isEmpty {
            out.append(l)
            budget -= l.count + 1
        }
        if AXRoles.textInputs.contains(role) || subrole == AXRoles.secure { return }
        guard let kids = v[6] as? [AnyObject] else { return }
        let els = kids.compactMap { CFGetTypeID($0) == AXUIElementGetTypeID() ? ($0 as! AXUIElement) : nil }
        for k in (reverse ? els.reversed() : els) {
            collect(k, reverse: reverse, budget: &budget, out: &out)
            if budget <= 0 || exhausted { return }
        }
    }

    private static func join<S: Sequence>(_ lines: S) -> String where S.Element == String {
        var result: [String] = []
        for l in lines where l != result.last { result.append(l) }
        return result.joined(separator: "\n")
    }
}
