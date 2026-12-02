using System.Runtime.InteropServices;
using System.Windows.Automation;
using System.Windows.Automation.Text;
using System.Drawing;

namespace Prefill.Windows;

internal sealed record TargetField(nint Window, string Id, Rectangle Anchor, string Before, string After)
{
    private static readonly string[] SensitiveLabels =
        ["password", "passcode", "one-time", "verification code", "security code", "api key", "secret", "address and search bar"];

    internal static TargetField? Read()
    {
        var window = NativeInput.ForegroundWindow();
        if (window == 0) return null;

        try
        {
            var field = AutomationElement.FocusedElement;
            if (field is null || !field.Current.HasKeyboardFocus || !field.Current.IsEnabled ||
                field.Current.IsPassword || field.Current.ProcessId == Environment.ProcessId ||
                !NativeInput.IsOwnedBy(window, field.Current.ProcessId))
                return null;

            var kind = field.Current.ControlType;
            if (kind != ControlType.Edit && kind != ControlType.Document) return null;
            var label = field.Current.Name + " " + field.Current.AutomationId;
            if (SensitiveLabels.Any(name => label.Contains(name, StringComparison.OrdinalIgnoreCase))) return null;
            if (!field.TryGetCurrentPattern(TextPattern.Pattern, out var pattern) || pattern is not TextPattern text)
                return null;

            var selection = text.GetSelection();
            if (selection.Length != 1) return null;
            var caret = selection[0];
            if (caret.CompareEndpoints(TextPatternRangeEndpoint.Start, caret, TextPatternRangeEndpoint.End) != 0 ||
                caret.GetAttributeValue(TextPattern.IsReadOnlyAttribute) is not false)
                return null;

            var prefix = caret.Clone();
            prefix.MoveEndpointByUnit(TextPatternRangeEndpoint.Start, TextUnit.Character, -600);
            var suffix = caret.Clone();
            suffix.MoveEndpointByUnit(TextPatternRangeEndpoint.End, TextUnit.Character, 120);

            var previousCharacter = caret.Clone();
            previousCharacter.MoveEndpointByUnit(TextPatternRangeEndpoint.Start, TextUnit.Character, -1);
            var rectangles = previousCharacter.GetBoundingRectangles();
            var bounds = field.Current.BoundingRectangle;
            if (bounds.IsEmpty || !double.IsFinite(bounds.Left) || !double.IsFinite(bounds.Top) ||
                !double.IsFinite(bounds.Bottom) || bounds.Width <= 0 || bounds.Height <= 0) return null;

            // A degenerate range often has no bounds. Use the previous glyph, then the field itself.
            var point = rectangles.Length == 0
                ? new Point((int)bounds.Left, (int)bounds.Bottom)
                : new Point((int)rectangles[^1].Right, (int)rectangles[^1].Bottom);
            if (NativeInput.ForegroundWindow() != window) return null;

            return new TargetField(window, string.Join(",", field.GetRuntimeId()), new Rectangle(point, Size.Empty),
                prefix.GetText(600), suffix.GetText(120));
        }
        catch (Exception ex) when (ex is ElementNotAvailableException or InvalidOperationException or COMException)
        {
            return null;
        }
    }

    internal bool Matches(TargetField? current) =>
        current is not null && Window == current.Window && Id == current.Id &&
        Before == current.Before && After == current.After;
}

internal static class NativeInput
{
    internal const int HotkeyMessage = 0x0312;
    internal const uint ControlAlt = 0x4003; // No repeat, Ctrl and Alt.

    [DllImport("user32.dll", EntryPoint = "GetForegroundWindow")]
    internal static extern nint ForegroundWindow();

    [DllImport("user32.dll")]
    private static extern uint GetWindowThreadProcessId(nint window, out int processId);

    [DllImport("user32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    internal static extern bool RegisterHotKey(nint window, int id, uint modifiers, uint key);

    [DllImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    internal static extern bool UnregisterHotKey(nint window, int id);

    [DllImport("user32.dll")]
    private static extern short GetAsyncKeyState(int key);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern uint SendInput(uint count, Input[] inputs, int size);

    internal static bool IsOwnedBy(nint window, int processId) =>
        GetWindowThreadProcessId(window, out var owner) != 0 && owner == processId;

    internal static bool ModifiersReleased() =>
        new[] { 0x10, 0x11, 0x12, 0x5b, 0x5c }.All(key => (GetAsyncKeyState(key) & 0x8000) == 0);

    internal static bool Insert(nint target, string text)
    {
        if (text.Length == 0 || ForegroundWindow() != target || !ModifiersReleased()) return false;
        var inputs = new Input[text.Length * 2];
        for (var i = 0; i < text.Length; i++)
        {
            inputs[i * 2] = new Input(1, new InputData { Keyboard = new KeyboardInput(0, text[i], 4, 0, 0) });
            inputs[i * 2 + 1] = new Input(1, new InputData { Keyboard = new KeyboardInput(0, text[i], 6, 0, 0) });
        }
        return SendInput((uint)inputs.Length, inputs, Marshal.SizeOf<Input>()) == inputs.Length;
    }

    [StructLayout(LayoutKind.Sequential)]
    private readonly record struct Input(uint Kind, InputData Data);

    [StructLayout(LayoutKind.Explicit)]
    private struct InputData
    {
        [FieldOffset(0)] public KeyboardInput Keyboard;
        // INPUT contains a larger MOUSEINPUT union member on x64.
        [FieldOffset(0)] private MouseInput Mouse;
    }

    [StructLayout(LayoutKind.Sequential)]
    private readonly record struct KeyboardInput(ushort VirtualKey, ushort ScanCode, uint Flags, uint Time, nuint Extra);

    [StructLayout(LayoutKind.Sequential)]
    private readonly record struct MouseInput(int X, int Y, uint Data, uint Flags, uint Time, nuint Extra);
}
