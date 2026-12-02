#if PREFILL_TEST
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Windows.Forms;

namespace Prefill.Windows;

internal static class SelfTest
{
    internal static int Run()
    {
        try
        {
            var input = typeof(NativeInput).GetNestedType("Input", System.Reflection.BindingFlags.NonPublic)!;
            Check(System.Runtime.InteropServices.Marshal.SizeOf(input) == (IntPtr.Size == 8 ? 40 : 28), "Windows INPUT ABI");
            var target = new TargetField(1, "edit", Rectangle.Empty, "Hello", "already there");
            Check(!target.Matches(target with { Id = "other" }), "a changed field must be rejected");
            Check(!target.Matches(target with { Before = "different" }), "changed content must be rejected");
            Check(Writer.Clean("world", target) == " world", "word boundary");
            Check(Writer.Clean("already there", target) is null, "duplicated suffix");
            Check(Writer.Clean("bad\tinput", target) is null, "unsafe control characters");
            Check(new WriterSettings().Endpoint().IsLoopback, "local default");
            try
            {
                _ = (new WriterSettings() with { BaseUrl = "http://example.com" }).Endpoint();
                throw new InvalidDataException("Insecure remote HTTP was accepted.");
            }
            catch (InvalidOperationException) { }
            TestEditor();
            Console.WriteLine("Prefill Windows self-test passed.");
            return 0;
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine(ex);
            return 1;
        }
    }

    private static void TestEditor()
    {
        var directory = Directory.CreateTempSubdirectory("prefill-editor-");
        var start = new ProcessStartInfo(Environment.ProcessPath!) { UseShellExecute = false };
        start.ArgumentList.Add("--test-editor");
        start.ArgumentList.Add(directory.FullName);
        using var editor = Process.Start(start) ?? throw new InvalidOperationException("Test editor failed to launch.");
        try
        {
            WaitFor(() => File.Exists(Path.Combine(directory.FullName, "ready")), "test editor launch");
            var target = Task.Run(TargetField.Read).Result;
            Check(target?.Before == "Prefill fixture" && target.After.Length == 0, "UI Automation reads focused edit at caret");
            Check(NativeInput.Insert(target!.Window, " works ✓"), "Unicode insertion returned success");
            WaitFor(() => File.Exists(Path.Combine(directory.FullName, "inserted")), "expected insertion");
            File.WriteAllText(Path.Combine(directory.FullName, "focus-password"), "");
            WaitFor(() => File.Exists(Path.Combine(directory.FullName, "password-focused")), "password field focus");
            Check(Task.Run(TargetField.Read).Result is null, "password fields must not be read");
        }
        finally
        {
            if (!editor.HasExited)
            {
                editor.Kill();
                editor.WaitForExit();
            }
            directory.Delete(true);
        }
    }

    private static void WaitFor(Func<bool> condition, string message)
    {
        var deadline = Stopwatch.StartNew();
        while (deadline.Elapsed < TimeSpan.FromSeconds(8) && !condition()) Thread.Sleep(25);
        Check(condition(), message);
    }

    private static void Check(bool condition, string message)
    {
        if (!condition) throw new InvalidDataException(message);
    }

    internal static int Editor(string directory)
    {
        using var form = new Form { Text = "Prefill test editor", Width = 420, TopMost = true };
        var field = new TextBox { Text = "Prefill fixture", Dock = DockStyle.Top, AccessibleName = "Test field" };
        var password = new TextBox { UseSystemPasswordChar = true, Dock = DockStyle.Top };
        using var timer = new System.Windows.Forms.Timer { Interval = 50 };
        form.Controls.Add(password);
        form.Controls.Add(field);
        field.TextChanged += (_, _) =>
        {
            if (field.Text == "Prefill fixture works ✓") File.WriteAllText(Path.Combine(directory, "inserted"), "");
        };
        form.Shown += (_, _) =>
        {
            form.Activate();
            field.Focus();
            field.SelectionStart = field.TextLength;
            File.WriteAllText(Path.Combine(directory, "ready"), "");
            timer.Start();
        };
        timer.Tick += (_, _) =>
        {
            if (!File.Exists(Path.Combine(directory, "focus-password"))) return;
            password.Focus();
            File.WriteAllText(Path.Combine(directory, "password-focused"), "");
            timer.Stop();
        };
        Application.Run(form);
        return 0;
    }
}
#endif
