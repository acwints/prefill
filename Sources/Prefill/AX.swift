import AppKit
import ApplicationServices

enum AXRoles {
    static let textInputs: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]
    static let secure = "AXSecureTextField"
}

extension AXUIElement {
    func raw(_ name: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(self, name as CFString, &v) == .success ? v : nil
    }

    func string(_ name: String) -> String? {
        guard let s = raw(name) as? String, !s.isEmpty else { return nil }
        return s
    }

    func element(_ name: String) -> AXUIElement? {
        guard let v = raw(name), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    func elements(_ name: String) -> [AXUIElement] {
        guard let arr = raw(name) as? [AnyObject] else { return [] }
        return arr.compactMap { CFGetTypeID($0) == AXUIElementGetTypeID() ? ($0 as! AXUIElement) : nil }
    }

    func axValue(_ name: String) -> AXValue? {
        guard let v = raw(name), CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        return (v as! AXValue)
    }

    var role: String? { string(kAXRoleAttribute) }
    var subrole: String? { string(kAXSubroleAttribute) }
    var parent: AXUIElement? { element(kAXParentAttribute) }
    var children: [AXUIElement] { elements(kAXChildrenAttribute) }
    var value: String? { raw(kAXValueAttribute) as? String }

    var frame: CGRect? {
        guard let p = axValue(kAXPositionAttribute), let s = axValue(kAXSizeAttribute) else { return nil }
        var pt = CGPoint.zero, sz = CGSize.zero
        AXValueGetValue(p, .cgPoint, &pt)
        AXValueGetValue(s, .cgSize, &sz)
        return CGRect(origin: pt, size: sz)
    }

    var selectedRange: CFRange? {
        guard let v = axValue(kAXSelectedTextRangeAttribute) else { return nil }
        var r = CFRange()
        return AXValueGetValue(v, .cfRange, &r) ? r : nil
    }

    func bounds(for range: CFRange) -> CGRect? {
        var r = range
        guard let rv = AXValueCreate(.cfRange, &r) else { return nil }
        var out: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(self, kAXBoundsForRangeParameterizedAttribute as CFString, rv, &out) == .success,
              let out, CFGetTypeID(out) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        AXValueGetValue(out as! AXValue, .cgRect, &rect)
        return rect.height > 0 ? rect : nil
    }

    /// Batched attribute read; missing attributes come back as nil.
    func multi(_ names: [String]) -> [AnyObject?] {
        var arr: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(self, names as CFArray, AXCopyMultipleAttributeOptions(rawValue: 0), &arr) == .success,
              let a = arr as? [AnyObject], a.count == names.count else {
            return names.map { _ in nil }
        }
        return a.map { v in
            if CFGetTypeID(v) == AXValueGetTypeID(), AXValueGetType(v as! AXValue) == .axError { return nil }
            return v
        }
    }

    @discardableResult
    func set(_ name: String, _ value: CFTypeRef) -> Bool {
        AXUIElementSetAttributeValue(self, name as CFString, value) == .success
    }

    var isTextInput: Bool {
        guard let role else { return false }
        if subrole == AXRoles.secure { return false }
        return AXRoles.textInputs.contains(role)
    }
}
