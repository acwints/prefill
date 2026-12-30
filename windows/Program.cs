using System.Drawing;
using System.IO;
using System.Net.Http;
using System.Text.Json;
using System.Windows.Forms;

namespace Prefill.Windows;

internal static class Program
{
    [STAThread]
    private static int Main(string[] args)
    {
        ApplicationConfiguration.Initialize();
        Application.SetColorMode(SystemColorMode.System);
#if PREFILL_TEST
        if (args is ["--self-test"]) return SelfTest.Run();
        if (args is ["--test-editor", var directory]) return SelfTest.Editor(directory);
#endif

        using var instance = new Mutex(true, "Local\\Prefill.Windows", out var started);
        if (!started) return 0;

        using var app = new PrefillApplication();
        Application.Run(app);
        return 0;
    }
}

internal sealed class PrefillApplication : ApplicationContext
{
    private readonly NotifyIcon tray;
    private readonly HotkeyWindow keys;
    private readonly PreviewWindow preview = new();
    private readonly System.Windows.Forms.Timer timer = new() { Interval = 200 };
    private readonly SemaphoreSlim uiAutomation = new(1);
    private WriterSettings settings = WriterSettings.Load();
    private string? sessionKey;
    private CancellationTokenSource? pending;
    private TargetField? target;
    private string? suggestion;
    private nint foreground;
    private bool configuring;
    private bool accepting;

    internal PrefillApplication()
    {
        var menu = new ContextMenuStrip();
        menu.Items.Add("Settings…", null, (_, _) => Configure());
        menu.Items.Add("Quit Prefill", null, (_, _) => ExitThread());
        tray = new NotifyIcon { Icon = SystemIcons.Application, Text = "Prefill", Visible = true, ContextMenuStrip = menu };
        tray.DoubleClick += (_, _) => Configure();
        keys = new HotkeyWindow(Hotkey);
        if (!keys.Register(1, Keys.Space)) Notify("Ctrl+Alt+Space is already in use.");
        timer.Tick += (_, _) =>
        {
            if (foreground != 0 && NativeInput.ForegroundWindow() != foreground) Clear();
        };
        timer.Start();
    }

    private async void Hotkey(int id)
    {
        if (configuring) return;
        switch (id)
        {
            case 1: await Suggest(); break;
            case 2: await Accept(); break;
            case 3: Clear(); break;
        }
    }

    private async Task<TargetField?> Read(CancellationToken token)
    {
        // An app that never answered still holds the reader, so wait for it instead of blaming this field.
        if (!await uiAutomation.WaitAsync(TimeSpan.FromSeconds(3), token)) throw new TimeoutException();
        return await Task.Run(() =>
        {
            try { return TargetField.Read(); }
            finally { uiAutomation.Release(); }
        }).WaitAsync(TimeSpan.FromSeconds(3), token);
    }

    private async Task Suggest()
    {
        if (accepting) return;
        Clear();
        foreground = NativeInput.ForegroundWindow();
        using var request = new CancellationTokenSource();
        pending = request;
        try
        {
            var candidate = await Read(request.Token);
            if (candidate is null || candidate.Window != foreground)
            {
                Notify("This field does not expose a supported, editable caret.");
                return;
            }
            var text = await Writer.Suggest(settings, sessionKey, candidate, request.Token);
            if (text is null)
            {
                Notify("The provider returned no usable suggestion.");
                return;
            }
            if (!candidate.Matches(await Read(request.Token)) || !ReferenceEquals(pending, request)) return;

            if (!keys.Register(2, Keys.Enter) || !keys.Register(3, Keys.Back))
            {
                Notify("Ctrl+Alt+Enter or Ctrl+Alt+Backspace is already in use.");
                Clear();
                return;
            }

            target = candidate;
            suggestion = text;
            preview.ShowSuggestion(text, candidate.Anchor.Location);
        }
        catch (OperationCanceledException) when (request.IsCancellationRequested) { }
        catch (TimeoutException) { Notify("The focused app did not respond. Try another field."); }
        catch (Exception ex) when (ex is HttpRequestException or OperationCanceledException or JsonException
                                            or InvalidOperationException or KeyNotFoundException or ArgumentException)
        {
            Notify(ex is HttpRequestException { StatusCode: not null } || ex is InvalidOperationException
                ? ex.Message : "Prefill could not get a suggestion. Check your provider settings.");
        }
        finally
        {
            if (ReferenceEquals(pending, request)) pending = null;
        }
    }

    private async Task Accept()
    {
        if (target is null || suggestion is null || accepting) return;
        var expected = target;
        var text = suggestion;
        Clear();
        accepting = true;
        try
        {
            // Give the user time to release Ctrl and Alt before sending Unicode input.
            for (var i = 0; i < 30 && !NativeInput.ModifiersReleased(); i++) await Task.Delay(25);
            if (expected.Matches(await Read(CancellationToken.None)) && NativeInput.Insert(expected.Window, text))
                return;
            Notify("The suggestion was not inserted. Check the focused field and try again.");
        }
        catch (TimeoutException) { Notify("The focused app did not respond. Try another field."); }
        finally { accepting = false; }
    }

    private void Clear()
    {
        pending?.Cancel();
        pending = null;
        target = null;
        suggestion = null;
        foreground = 0;
        preview.Hide();
        keys.Unregister(2);
        keys.Unregister(3);
    }

    private void Configure()
    {
        Clear();
        configuring = true;
        try
        {
            using var form = new ProviderForm(settings);
            if (form.ShowDialog() != DialogResult.OK) return;
            var next = form.Settings;
            try
            {
                _ = next.Endpoint();
                next.Save();
                sessionKey = form.ApiKey ?? next.KeepSessionKey(settings, sessionKey);
                settings = next;
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or InvalidOperationException)
            {
                Notify(ex is InvalidOperationException ? ex.Message : "Prefill could not save provider settings.");
            }
        }
        finally { configuring = false; }
    }

    private void Notify(string message) => tray.ShowBalloonTip(4000, "Prefill", message, ToolTipIcon.Info);

    protected override void Dispose(bool disposing)
    {
        if (disposing)
        {
            Clear();
            keys.Dispose();
            timer.Dispose();
            preview.Dispose();
            tray.Dispose();
        }
        base.Dispose(disposing);
    }
}

internal sealed class HotkeyWindow : NativeWindow, IDisposable
{
    private readonly Action<int> handle;

    internal HotkeyWindow(Action<int> handle)
    {
        this.handle = handle;
        CreateHandle(new CreateParams { Parent = new nint(-3) });
    }

    internal bool Register(int id, Keys key) => NativeInput.RegisterHotKey(Handle, id, NativeInput.ControlAlt, (uint)key);
    internal void Unregister(int id) => NativeInput.UnregisterHotKey(Handle, id);

    protected override void WndProc(ref Message message)
    {
        if (message.Msg == NativeInput.HotkeyMessage) handle((int)message.WParam);
        base.WndProc(ref message);
    }

    public void Dispose() => DestroyHandle();
}

internal sealed class PreviewWindow : Form
{
    private readonly Label text = new() { AutoSize = true, MaximumSize = new Size(430, 0), ForeColor = SystemColors.WindowText };
    private readonly Label shortcut = new() { AutoSize = true, Text = "Ctrl+Alt+Enter to insert   Ctrl+Alt+Backspace to dismiss" };

    internal PreviewWindow()
    {
        ShowInTaskbar = false;
        FormBorderStyle = FormBorderStyle.FixedSingle;
        ControlBox = false;
        TopMost = true;
        StartPosition = FormStartPosition.Manual;
        AutoSize = true;
        AutoSizeMode = AutoSizeMode.GrowAndShrink;
        BackColor = SystemColors.Window;
        var body = new FlowLayoutPanel { AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink,
            WrapContents = false, FlowDirection = FlowDirection.TopDown, Padding = new Padding(8), Dock = DockStyle.Fill };
        body.Controls.Add(text);
        body.Controls.Add(shortcut);
        Controls.Add(body);
    }

    protected override bool ShowWithoutActivation => true;
    protected override CreateParams CreateParams
    {
        get
        {
            var parameters = base.CreateParams;
            parameters.ExStyle |= 0x08000000; // WS_EX_NOACTIVATE
            return parameters;
        }
    }

    internal void ShowSuggestion(string suggestion, Point anchor)
    {
        text.Text = suggestion;
        PerformLayout();
        var screen = Screen.FromPoint(anchor).WorkingArea;
        var size = GetPreferredSize(Size.Empty);
        Location = new Point(Math.Clamp(anchor.X, screen.Left, Math.Max(screen.Left, screen.Right - size.Width)),
            Math.Clamp(anchor.Y + 4, screen.Top, Math.Max(screen.Top, screen.Bottom - size.Height)));
        Show();
    }
}

internal sealed class ProviderForm : Form
{
    private readonly RadioButton compatible = new() { Text = WriterSettings.Compatible, AutoSize = true };
    private readonly RadioButton anthropic = new() { Text = WriterSettings.Anthropic, AutoSize = true };
    private readonly RadioButton openRouter = new() { Text = WriterSettings.OpenRouter, AutoSize = true };
    private readonly TextBox endpoint = new() { Dock = DockStyle.Fill };
    private readonly TextBox model = new() { Dock = DockStyle.Fill };
    private readonly TextBox key = new() { Dock = DockStyle.Fill, UseSystemPasswordChar = true };

    internal WriterSettings Settings => new(anthropic.Checked ? WriterSettings.Anthropic :
        openRouter.Checked ? WriterSettings.OpenRouter : WriterSettings.Compatible, endpoint.Text.Trim(), model.Text.Trim());
    internal string? ApiKey => string.IsNullOrWhiteSpace(key.Text) ? null : key.Text.Trim();

    internal ProviderForm(WriterSettings current)
    {
        Text = "Prefill settings";
        StartPosition = FormStartPosition.CenterScreen;
        ClientSize = new Size(485, 230);
        FormBorderStyle = FormBorderStyle.FixedDialog;
        MaximizeBox = false;
        MinimizeBox = false;
        var providers = new FlowLayoutPanel { AutoSize = true, WrapContents = false, Dock = DockStyle.Fill };
        providers.Controls.AddRange([compatible, anthropic, openRouter]);
        anthropic.Checked = current.Provider == WriterSettings.Anthropic;
        openRouter.Checked = current.Provider == WriterSettings.OpenRouter;
        compatible.Checked = !anthropic.Checked && !openRouter.Checked;
        endpoint.Text = current.BaseUrl;
        model.Text = current.Model;
        compatible.CheckedChanged += (_, _) => endpoint.Enabled = compatible.Checked;
        endpoint.Enabled = compatible.Checked;
        var form = new TableLayoutPanel { ColumnCount = 2, Dock = DockStyle.Fill, Padding = new Padding(10) };
        form.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 130));
        form.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
        foreach (var (label, input) in new (string, Control)[]
        {
            ("Provider", providers), ("Base URL", endpoint), ("Model", model), ("API key (this session)", key)
        })
        {
            form.Controls.Add(new Label { Text = label, Anchor = AnchorStyles.Left, AutoSize = true });
            form.Controls.Add(input);
        }

        var privacy = new Label { Text = "On request, field text goes to the selected provider.", AutoSize = true };
        form.Controls.Add(privacy);
        form.SetColumnSpan(privacy, 2);
        var save = new Button { Text = "Save", DialogResult = DialogResult.OK, Anchor = AnchorStyles.Right };
        form.Controls.Add(new Label());
        form.Controls.Add(save);
        Controls.Add(form);
        AcceptButton = save;
    }
}
