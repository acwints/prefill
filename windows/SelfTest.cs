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
            Check(Writer.Clean("Hello world", target) == " world", "repeated whole word");
            Check(Writer.Clean("Hello there", target with { Before = "Say Hel" }) == "lo there", "half-typed word");
            Check(Writer.Clean("already there", target) is null, "duplicated suffix");
            Check(Writer.Clean("bad\tinput", target) is null, "unsafe control characters");
            var local = new WriterSettings();
            Check(local.Endpoint().IsLoopback, "local default");
            Check(local.Key(null) is null, "no cloud credentials for a local endpoint");
            Check((local with { Model = "other" }).KeepSessionKey(local, "key") == "key", "same endpoint");
            Check((local with { BaseUrl = "https://example.com/v1" }).KeepSessionKey(local, "key") is null,
                "different endpoint must clear the key");
            Check((local with { Provider = WriterSettings.Anthropic }).KeepSessionKey(local, "key") is null,
                "different provider must clear the key");
            try
            {
                _ = (new WriterSettings() with { BaseUrl = "http://example.com" }).Endpoint();
                throw new InvalidDataException("Insecure remote HTTP was accepted.");
            }
            catch (InvalidOperationException) { }
            TestEditor();
            TestWindowsEditors();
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
            try { WaitFor(() => File.Exists(Path.Combine(directory.FullName, "inserted")), "expected insertion"); }
            catch (InvalidDataException)
            {
                var observed = Path.Combine(directory.FullName, "observed");
                var value = File.Exists(observed) ? File.ReadAllText(observed) : "(no TextChanged event)";
                throw new InvalidDataException($"Expected Unicode insertion in the test editor. Observed: {value}");
            }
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

    private static void TestWindowsEditors()
    {
        var directory = Directory.CreateTempSubdirectory("prefill-windows-apps-");
        try
        {
            var note = Path.Combine(directory.FullName, "sample.txt");
            File.WriteAllText(note, "Notepad fixture");
            var notepad = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows), "System32", "notepad.exe");
            CheckEditor(notepad, "Notepad fixture", [note]);

            var chrome = new[] { Environment.SpecialFolder.ProgramFiles, Environment.SpecialFolder.ProgramFilesX86 }
                .Select(folder => Path.Combine(Environment.GetFolderPath(folder), "Google", "Chrome", "Application", "chrome.exe"))
                .FirstOrDefault(File.Exists) ?? throw new FileNotFoundException("Chrome is missing from the Windows runner.");
            var page = Path.Combine(directory.FullName, "sample.html");
            File.WriteAllText(page, "<!doctype html><input aria-label='Test field' value='Chrome fixture' autofocus>");
            CheckEditor(chrome, "Chrome fixture", ["--no-first-run", "--no-default-browser-check",
                $"--user-data-dir={Path.Combine(directory.FullName, "chrome")}", new Uri(page).AbsoluteUri]);
        }
        finally { directory.Delete(true); }
    }

    private static void CheckEditor(string app, string expected, string[] arguments)
    {
        var start = new ProcessStartInfo(app) { UseShellExecute = false };
        foreach (var argument in arguments) start.ArgumentList.Add(argument);
        using var process = Process.Start(start) ?? throw new InvalidOperationException($"Could not start {app}.");
        try
        {
            WaitFor(() =>
            {
                if (!NativeInput.IsOwnedBy(NativeInput.ForegroundWindow(), process.Id)) return false;
                return Task.Run(TargetField.Read).Result is { } field && field.Before + field.After == expected;
            }, $"{Path.GetFileName(app)} editable field");
            Console.WriteLine($"Read the focused field in {Path.GetFileName(app)}.");
        }
        finally
        {
            if (!process.HasExited)
            {
                process.Kill(entireProcessTree: true);
                process.WaitForExit();
            }
        }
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
            File.WriteAllText(Path.Combine(directory, "observed"), field.Text);
            if (field.Text == "Prefill fixture works ✓") File.WriteAllText(Path.Combine(directory, "inserted"), "");
        };
        form.Shown += (_, _) =>
        {
            form.Activate();
            timer.Start();
        };
        timer.Tick += (_, _) =>
        {
            if (!File.Exists(Path.Combine(directory, "ready")))
            {
                if (NativeInput.ForegroundWindow() != form.Handle) return;
                field.Focus();
                field.Select(field.TextLength, 0);
                File.WriteAllText(Path.Combine(directory, "ready"), "");
                return;
            }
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
