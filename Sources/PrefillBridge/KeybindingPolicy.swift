import Foundation

public enum AcceptMode: String, Codable, CaseIterable, Sendable {
    /// Tab cycles, Space accepts on empty fields or blank trailing lines (Prefill stays silent while you type so keys never misfire).
    case smart
    /// Tab accepts, Down/Up arrows cycle (Copilot/Cursor style).
    case tabAccept
    /// Legacy alias: Tab cycles, Space accepts while popover is visible.
    case spaceAlways
}

public enum KeyAction: Equatable, Sendable {
    case next
    case prev
    case accept
    case dismiss
    case passThrough
}

/// Pure keyboard decision table for the suggestion popover, unit-tested to prevent Space/Enter misfires.
public enum KeybindingPolicy {
    public static let keyReturn: Int64 = 36
    public static let keyTab: Int64 = 48
    public static let keySpace: Int64 = 49
    public static let keyEscape: Int64 = 53
    public static let keyEnter: Int64 = 76
    public static let keyRightArrow: Int64 = 124
    public static let keyDownArrow: Int64 = 125
    public static let keyUpArrow: Int64 = 126

    public static func resolve(
        keyCode: Int64,
        shift: Bool,
        hasModifiers: Bool,
        mode: AcceptMode,
        fieldIsEmpty: Bool,
        onBlankTrailingLine: Bool = false
    ) -> KeyAction {
        guard !hasModifiers else { return .passThrough }

        if keyCode == keyEscape {
            return .dismiss
        }

        if keyCode == keyReturn || keyCode == keyEnter {
            return shift ? .passThrough : .accept
        }

        switch mode {
        case .smart, .spaceAlways:
            switch keyCode {
            case keyTab:
                return shift ? .prev : .next
            case keyDownArrow:
                return .next
            case keyUpArrow:
                return .prev
            case keySpace:
                return (mode == .spaceAlways || fieldIsEmpty || onBlankTrailingLine) ? .accept : .passThrough
            default:
                return .passThrough
            }

        case .tabAccept:
            switch keyCode {
            case keyTab:
                return shift ? .prev : .accept
            case keyDownArrow:
                return .next
            case keyUpArrow:
                return .prev
            default:
                return .passThrough
            }
        }
    }

    public static func hintText(mode: AcceptMode) -> String {
        mode == .tabAccept ? "↓↑ next · ⇥/↵ accept · esc" : "⇥ next · ␣/↵ accept · esc"
    }
}
