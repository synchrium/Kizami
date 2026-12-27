//
//  ChartWindow.cs
//  Kizami（Windows）
//
//  Copyright (C) 2026  synchrium
//
//  1 つのチャートの窓：上にメニュー、その下に index.html を載せた WebView2。
//  画面は Mac では window.webkit.messageHandlers.gantt.postMessage({op, …}) で知らせてくる。
//  Windows でも同じ名前で呼べるように、ページより先に「つなぎ」（Shim）を入れて WebView2 のメッセージにつなぐ。
//  キーは Ctrl を ⌘ として渡す（画面の ⌘ のキーがそのまま Ctrl で効く）。ファイルの操作（Ctrl+N・O・S）は画面が知らせてくる
//

using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.Wpf;

namespace Kizami.App;

public sealed class ChartWindow : Window
{
    public const string Host = "https://kizami.app";
    private static Task<CoreWebView2Environment>? _env;
    public static Task<CoreWebView2Environment> Env =>
        _env ??= CoreWebView2Environment.CreateAsync(null, Path.Combine(Paths.Local, "WebView2"));

    public string? FilePath { get; private set; }
    private readonly WebView2 _view = new() { DefaultBackgroundColor = System.Drawing.Color.Transparent };
    private readonly Menu _menu = new();
    private string? _initialJson;
    private bool _loaded, _dirty, _closingOk;
    /// <summary>Kizami が知っているディスクの中身（開いた・保存した中身）。外から変わったかはこれと比べる</summary>
    private string? _lastDisk;
    private FileSystemWatcher? _watch;
    private readonly System.Windows.Threading.DispatcherTimer _watchTimer = new() { Interval = TimeSpan.FromMilliseconds(400) };
    private bool _asking;
    private ExportJob? _job;
    /// <summary>会話のパネルと AI の入り口が、この窓を見分ける印</summary>
    public string ChatId { get; } = Guid.NewGuid().ToString("N");
    private readonly Chat _chat;
    private readonly CancellationTokenSource _aiStop = new();
    private readonly Dictionary<int, TaskCompletionSource<JsonNode?>> _evals = [];
    private int _evalNext;

    public const string Shim = """
        (() => {
          window.webkit = { messageHandlers: { gantt: { postMessage: msg => window.chrome.webview.postMessage(msg) } } };
          window.GANTT_APP = true;
          window.KIZAMI_PLATFORM = 'win';
          // Ctrl を ⌘ として扱う（画面は Mac の ⌘ で書いてある）。ページのどの処理よりも先に入れ替える
          for (const t of ['keydown', 'keyup', 'mousedown', 'mouseup', 'click', 'auxclick', 'contextmenu', 'pointerdown', 'pointerup', 'dblclick'])
            addEventListener(t, e => {
              const c = e.ctrlKey, m = e.metaKey;
              try { Object.defineProperty(e, 'metaKey', { value: c, configurable: true }); Object.defineProperty(e, 'ctrlKey', { value: m, configurable: true }); } catch {}
            }, true);
        })();
        """;

    public ChartWindow(string? path)
    {
        FilePath = path;
        if (path is not null)
        {
            try
            {
                var text = File.ReadAllText(path, Encoding.UTF8);
                if (Broken(text) is { } why) throw new InvalidDataException(why);
                _initialJson = text; _lastDisk = text;
                App.Settings.AddRecent(path);
            }
            catch (Exception ex)
            {
                MessageBox.Show(App.L($"「{Path.GetFileName(path)}」は Kizami のファイルとして読めませんでした。元のファイルは変えていません。\n\n{ex.Message}",
                    $"“{Path.GetFileName(path)}” could not be read as a Kizami file. The file was not changed.\n\n{ex.Message}"), "Kizami", MessageBoxButton.OK, MessageBoxImage.Warning);
                FilePath = null; _initialJson = null;
            }
        }
        var s = App.Settings;
        Width = s.Width; Height = s.Height;
        MinWidth = 800; MinHeight = 480;
        if (s.Maximized) WindowState = WindowState.Maximized;
        // 画面（タスクバーを除く）より大きいと、上のタイトルバー（最小化・最大化・閉じる）が画面の外に出てしまう
        var wa = SystemParameters.WorkArea;
        Width = Math.Min(Width, wa.Width); Height = Math.Min(Height, wa.Height);
        MinWidth = Math.Min(MinWidth, wa.Width); MinHeight = Math.Min(MinHeight, wa.Height);
        WindowStartupLocation = WindowStartupLocation.Manual;
        Left = wa.Left + (wa.Width - Width) / 2; Top = wa.Top + (wa.Height - Height) / 2;
        // 2 つ目からは少しずらす（はみ出さない範囲で）
        var n = Application.Current.Windows.OfType<ChartWindow>().Count();
        if (n > 0) { Left = Math.Min(wa.Left + 80 + n * 28, wa.Right - Width); Top = Math.Min(wa.Top + 60 + n * 28, wa.Bottom - Height); Left = Math.Max(Left, wa.Left); Top = Math.Max(Top, wa.Top); }

        BuildMenu();
        var dock = new DockPanel();
        DockPanel.SetDock(_menu, Dock.Top);
        dock.Children.Add(_menu);
        dock.Children.Add(_view);
        Content = dock;
        UpdateTitle();

        Loaded += async (_, _) => { ApplyTheme(); await InitView(); };
        // 焦点が画面（WebView）の外（メニューなど）にあるときも、ファイルの操作と F1 が効くように
        PreviewKeyDown += (_, e) =>
        {
            var ctrl = (Keyboard.Modifiers & ModifierKeys.Control) != 0;
            var shift = (Keyboard.Modifiers & ModifierKeys.Shift) != 0;
            Action? act = e.Key switch
            {
                Key.F1 => () => Run("openHelp()"),
                Key.N when ctrl => () => App.OpenWindow(null),
                Key.O when ctrl => OpenDialog,
                Key.S when ctrl => () => _ = Save(shift),
                Key.E when ctrl && shift => ExportPdf,
                Key.W when ctrl && !shift => CloseChart,
                Key.Q when ctrl && !shift => App.QuitAll,
                _ => null,
            };
            if (act is null) return;
            e.Handled = true;
            act();
        };
        Closing += OnClosing;
        _chat = new Chat(this);
        Closed += (_, _) => { _chat.Stop(); _aiStop.Cancel(); };
    }

    // ---- メニュー（キーは画面で受ける。ここは表示だけ）

    private void BuildMenu()
    {
        MenuItem Item(string text, string? keys, Action act)
        {
            var mi = new MenuItem { Header = text, InputGestureText = keys ?? "" };
            mi.Click += (_, _) => act();
            return mi;
        }
        var file = new MenuItem { Header = App.L("ファイル(_F)", "_File") };
        file.Items.Add(Item(App.L("新しいチャート", "New Chart"), "Ctrl+N", () => App.OpenWindow(null)));
        file.Items.Add(Item(App.L("開く…", "Open…"), "Ctrl+O", OpenDialog));
        var recent = new MenuItem { Header = App.L("最近開いたファイル(_R)", "Open _Recent") };
        recent.Items.Add(new MenuItem());   // 中身は開いたときに作る（▶ を出すための仮）
        recent.SubmenuOpened += (_, _) =>
        {
            recent.Items.Clear();
            var list = App.Settings.Recent;
            if (list.Count == 0) { recent.Items.Add(new MenuItem { Header = App.L("（まだありません）", "(None)"), IsEnabled = false }); return; }
            for (var k = 0; k < list.Count; k++)
            {
                var path = list[k];
                var mi = new MenuItem { Header = $"_{(k + 1) % 10} {Path.GetFileNameWithoutExtension(path).Replace("_", "__")}", ToolTip = path,
                    InputGestureText = Path.GetFileName(Path.GetDirectoryName(path)) ?? "" };
                mi.Click += (_, _) => OpenPath(path);
                recent.Items.Add(mi);
            }
            recent.Items.Add(new Separator());
            recent.Items.Add(Item(App.L("一覧を消す", "Clear Menu"), "", () => { App.Settings.Recent.Clear(); App.Settings.Save(); }));
        };
        file.Items.Add(recent);
        file.Items.Add(new Separator());
        file.Items.Add(Item(App.L("保存", "Save"), "Ctrl+S", () => _ = Save(false)));
        file.Items.Add(Item(App.L("名前を付けて保存…", "Save As…"), "Ctrl+Shift+S", () => _ = Save(true)));
        file.Items.Add(Item(App.L("PDF として書き出す…", "Export as PDF…"), "Ctrl+Shift+E", ExportPdf));
        file.Items.Add(new Separator());
        file.Items.Add(Item(App.L("控えのフォルダーを開く", "Open Backup Folder"), "", OpenBackupFolder));
        file.Items.Add(new Separator());
        file.Items.Add(Item(App.L("設定…", "Settings…"), "Ctrl+,", () => Run("openSettings()")));
        file.Items.Add(new Separator());
        // 閉じる：このチャートだけ（最後の 1 枚なら、アプリは残して新しいチャートに）。終了：全部の窓を閉じてアプリを終わる
        file.Items.Add(Item(App.L("閉じる", "Close"), "Ctrl+W", CloseChart));
        file.Items.Add(Item(App.L("終了", "Exit"), "Ctrl+Q", App.QuitAll));
        var edit = new MenuItem { Header = App.L("編集(_E)", "_Edit") };
        edit.Items.Add(Item(App.L("取り消す", "Undo"), "Ctrl+Z", () => Run("appUndo(false)")));
        edit.Items.Add(Item(App.L("やり直す", "Redo"), "Ctrl+Shift+Z", () => Run("appUndo(true)")));
        var view = new MenuItem { Header = App.L("表示(_V)", "_View") };
        view.Items.Add(Item(App.L("拡大", "Zoom In"), "Ctrl++", () => Run("zoomStep(1, true)")));
        view.Items.Add(Item(App.L("縮小", "Zoom Out"), "Ctrl+-", () => Run("zoomStep(-1, true)")));
        view.Items.Add(Item(App.L("実際のサイズ", "Actual Size"), "Ctrl+0", () => Run("zoomStep(0, true)")));
        view.Items.Add(new Separator());
        view.Items.Add(Item(App.L("絞り込み…", "Filter…"), "Ctrl+F", () => Run("$('fpop').dataset.k = 'name'; openFilter('name')")));
        view.Items.Add(Item(App.L("絞り込みを解除", "Clear Filter"), "", () => Run("clearFilter()")));
        view.Items.Add(new Separator());
        view.Items.Add(Item(App.L("カレンダーを表示／隠す", "Show/Hide Calendar"), "Ctrl+Alt+K", () => Run("toggleCalPanel()")));
        view.Items.Add(Item(App.L("記録を表示／隠す", "Show/Hide Log"), "Ctrl+Alt+L", () => Run("toggleLog()")));
        view.Items.Add(Item(App.L("メモの一覧を表示／隠す", "Show/Hide Notes List"), "Ctrl+Alt+M", () => Run("toggleMemo()")));
        view.Items.Add(Item(App.L("完了したものを隠す／出す", "Hide/Show Done Items"), "Ctrl+Shift+H", () => Run("toggleHideDone()")));
        view.Items.Add(Item(App.L("詳細を表示／隠す", "Show/Hide Details"), "Ctrl+Alt+I", () => Run("toggleInsp()")));
        view.Items.Add(Item(App.L("AI と話す（会話のパネル）", "Chat with AI"), "Ctrl+Alt+J", () => Run("toggleChat()")));
        view.Items.Add(Item(App.L("稲妻線", "Progress Line"), "", () => Run("$('boltBtn').click()")));
        view.Items.Add(Item(App.L("今日へ", "Go to Today"), "", () => Run("goToday()")));
        var help = new MenuItem { Header = App.L("ヘルプ(_H)", "_Help") };
        help.Items.Add(Item(App.L("Kizami の使い方", "Kizami Help"), "F1", () => Run("openHelp()")));
        help.Items.Add(Item(App.L("AI 向けの説明を書き出す…", "Export Guide for AI…"), "", () => Run("exportAiGuide()")));
        help.Items.Add(Item(App.L($"Kizami {App.Version} について", $"About Kizami {App.Version}"), "", () =>
            MessageBox.Show(App.L($"Kizami {App.Version}\nホイールで刻みが変わるガントチャート\n\n© 2026 synchrium", $"Kizami {App.Version}\nA Gantt chart whose scale changes with the wheel\n\n© 2026 synchrium"), "Kizami", MessageBoxButton.OK, MessageBoxImage.Information)));
        // Fluent の上の段は、作りの中に決め打ちの余白（外 4＋内 10）があって広すぎる。
        // Padding は見出しの外側に「足される」ので、マイナスにして打ち消す（文字の間隔が約 14px、Excel のタブくらい）
        foreach (var top in new[] { file, edit, view, help })
        {
            top.Padding = new Thickness(-8, -4, -8, -4);
            _menu.Items.Add(top);
        }
        _menu.FontFamily = new FontFamily("Yu Gothic UI");
        _menu.FontSize = 13;
        _menu.Padding = new Thickness(6, 0, 6, 0);
    }

    // ---- 画面

    private async Task InitView()
    {
        await _view.EnsureCoreWebView2Async(await Env);
        var core = _view.CoreWebView2;
        var st = core.Settings;
        st.AreBrowserAcceleratorKeysEnabled = false;   // Ctrl+F・Ctrl+P・F5 などは画面のキーにする
        st.IsStatusBarEnabled = false;
        st.IsZoomControlEnabled = false;               // Ctrl＋ホイールは刻みの切り替え
        st.IsPinchZoomEnabled = false;
        st.AreDevToolsEnabled = System.Diagnostics.Debugger.IsAttached;
        st.AreDefaultContextMenusEnabled = true;
        core.ContextMenuRequested += (_, e) => { if (!e.ContextMenuTarget.IsEditable && !e.ContextMenuTarget.HasSelection) e.Handled = true; };
        // 確認の画面（confirm・alert）は自分で出す。任せると題名が「kizami.app の内容」になる
        st.AreDefaultScriptDialogsEnabled = false;
        core.ScriptDialogOpening += OnScriptDialog;
        ApplyColorScheme();

        await core.AddScriptToExecuteOnDocumentCreatedAsync(Shim);
        await core.AddScriptToExecuteOnDocumentCreatedAsync($"window.KIZAMI_LANG = '{App.Lang}'; window.KIZAMI_REGION = '{App.Region}'; window.KIZAMI_VERSION = '{App.Version}'; window.KIZAMI_EDITION = '{App.Edition}';");
        await core.AddScriptToExecuteOnDocumentCreatedAsync($"window.KIZAMI_CHAT = {(Chat.Find() is null ? "false" : "true")};");
        await core.AddScriptToExecuteOnDocumentCreatedAsync($"window.GANTT_APPSET = {AppSetJson()};");
        ServeResources(core);
        core.WebMessageReceived += OnMessage;
        core.NavigationStarting += (_, e) => { if (!e.Uri.StartsWith(Host)) e.Cancel = true; };
        core.NewWindowRequested += (_, e) => e.Handled = true;
        core.NavigationCompleted += (_, _) =>
        {
            if (_loaded) return;
            _loaded = true;
            Run($"ganttLoad({(_initialJson is null ? "null" : Js.Str(_initialJson))})");
            Opened(_initialJson);
            Watch();
            _view.Focus();   // 開いた直後からキー（Ctrl+O など）が画面に届くように
        };
        core.Navigate($"{Host}/index.html");
        AiServer.Start(this, _aiStop.Token);
    }

    /// <summary>画面の confirm・alert を、Kizami の名前の付いた確認にする</summary>
    private void OnScriptDialog(object? sender, CoreWebView2ScriptDialogOpeningEventArgs e)
    {
        if (e.Kind == CoreWebView2ScriptDialogKind.Beforeunload) { e.Accept(); return; }
        // 知らせの中で画面を止めて待つと WebView2 が固まることがあるので、抜けてから出す
        var wait = e.GetDeferral();
        var text = e.Message;
        var ask = e.Kind == CoreWebView2ScriptDialogKind.Confirm;
        _ = Dispatcher.BeginInvoke(() =>
        {
            try
            {
                var r = MessageBox.Show(this, text, "Kizami", ask ? MessageBoxButton.OKCancel : MessageBoxButton.OK,
                    ask ? MessageBoxImage.Question : MessageBoxImage.Information);
                if (r == MessageBoxResult.OK) e.Accept();
            }
            finally { wait.Complete(); }
        });
    }

    /// <summary>アプリの中のページ（exe に入れた index.html）を https://kizami.app/ で配る</summary>
    public static void ServeResources(CoreWebView2 core)
    {
        core.AddWebResourceRequestedFilter($"{Host}/*", CoreWebView2WebResourceContext.All);
        core.WebResourceRequested += (_, e) =>
        {
            var name = new Uri(e.Request.Uri).AbsolutePath.TrimStart('/');
            var res = typeof(ChartWindow).Assembly.GetManifestResourceStream("web/" + name);
            e.Response = res is null
                ? core.Environment.CreateWebResourceResponse(null, 404, "Not Found", "")
                : core.Environment.CreateWebResourceResponse(res, 200, "OK", "Content-Type: text/html; charset=utf-8\nCache-Control: no-store");
        };
    }

    /// <summary>アプリ全体の設定の JSON（壊れていたら null）</summary>
    public static string AppSetJson()
    {
        var j = App.Settings.AppSet;
        try { JsonNode.Parse(j); return j; } catch { return "null"; }
    }

    public void Run(string js)
    {
        if (_view.CoreWebView2 is { } c) _ = c.ExecuteScriptAsync(js);
    }

    private void OnMessage(object? sender, CoreWebView2WebMessageReceivedEventArgs e)
    {
        JsonObject? m;
        try { m = JsonNode.Parse(e.WebMessageAsJson) as JsonObject; } catch { return; }
        if (m is null) return;
        if (m["__evalId"] is JsonValue ev && ev.TryGetValue<int>(out var evalId))
        {
            if (_evals.Remove(evalId, out var tcs))
            {
                if (m["error"] is { } err) tcs.TrySetException(new InvalidOperationException(err.ToString()));
                else tcs.TrySetResult(m["value"]?.DeepClone());
            }
            return;
        }
        switch (m["op"]?.GetValue<string>())
        {
            case "chatSend":
                if (_chat.Send(m["text"]?.GetValue<string>() ?? "", m["session"]?.GetValue<string>() ?? "") is { } why)
                    Run($"chatEvent({{k: 'error', text: {Js.Str(why)}}})");
                break;
            case "chatStop":
                _chat.Stop();
                break;
            case "chatCheck":   // はじめての準備の「もう一度さがす」
                Run($"chatChecked({(Chat.Find() is null ? "false" : "true")})");
                break;
            case "openURL":
                if (Uri.TryCreate(m["url"]?.GetValue<string>(), UriKind.Absolute, out var u) && (u.Scheme == "http" || u.Scheme == "https"))
                    try { System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(u.AbsoluteUri) { UseShellExecute = true }); } catch { }
                break;
            case "changed":
                if (!_dirty) { _dirty = true; UpdateTitle(); }
                break;
            case "pdf":
                ExportPdf();
                break;
            case "zoom":
                if (m["value"] is JsonValue zv && zv.TryGetValue<double>(out var z) && z >= 0.3 && z <= 3) _view.ZoomFactor = z;
                break;
            case "theme":
                App.Settings.Theme = m["value"]?.GetValue<string>() ?? "auto";
                App.Settings.Save();
                App.ApplyThemeAll();
                break;
            case "appSettings":
                var j = m["json"]?.GetValue<string>();
                if (j is null) break;
                try { JsonNode.Parse(j); } catch { break; }
                App.Settings.AppSet = j; App.Settings.Save();
                App.BroadcastAppSettings(this, j);
                break;
            case "log":
                if (FilePath is not null) Backups.Log(FilePath, m["line"]?.GetValue<string>() ?? "", m["check"]?.GetValue<string>());
                break;
            case "listBackups":
                Run($"backupsListed({JsonSerializer.Serialize(FilePath is null ? new List<object>() : Backups.List(FilePath).Select(n => (object)new { name = n }).ToList())})");
                break;
            case "readBackup":
                if (FilePath is not null && m["name"]?.GetValue<string>() is { } bn && Backups.Read(FilePath, bn) is { } bt)
                    Run($"backupLoaded({Js.Str(bn)}, {Js.Str(m["act"]?.GetValue<string>() ?? "cmp")}, {Js.Str(bt)})");
                break;
            case "saveFile":
                SaveTextFile(m["name"]?.GetValue<string>() ?? "calendar.kizamical", m["text"]?.GetValue<string>() ?? "");
                break;
            case "openFile":
                _ = OpenTextFile();
                break;
            case "backupInfo":   // 設定の「控え」
                TellBackupDir();
                break;
            case "backupOpen":
                OpenBackupFolder();
                break;
            case "backupChange":
                Dispatcher.BeginInvoke(ChangeBackupFolder);
                break;
            case "dropOpen":   // .kizami を窓に落とした。場所は一緒に渡ってきたファイルから
                if (e.AdditionalObjects?.OfType<CoreWebView2File>().FirstOrDefault()?.Path is { } dropped)
                    Dispatcher.BeginInvoke(() => OpenDropped(dropped));   // この中で確認の窓を出さないように、抜けてから
                break;
            case "cmd":
                switch (m["name"]?.GetValue<string>())
                {
                    case "new": App.OpenWindow(null); break;
                    case "open": OpenDialog(); break;
                    case "save": _ = Save(false); break;
                    case "saveAs": _ = Save(true); break;
                    case "pdf": ExportPdf(); break;
                    case "close": CloseChart(); break;
                    case "quit": App.QuitAll(); break;
                }
                break;
        }
    }

    // ---- AI（会話のパネルの Claude）からの読み書き

    /// <summary>画面の aiRequest に答えてもらう（JSON の文字で返す）。直すときは、先に今の中身を控えに残す</summary>
    public async Task<string> AiRequest(string op, string args)
    {
        try
        {
            if (_view.CoreWebView2 is not { } core) return """{"error":"Kizami is not ready"}""";
            if ((op == "edit" || op == "write") && FilePath is { } path)
                ReportBackup(Backups.KeepText(path, await CurrentJson(), App.L("AIの変更の前", "before_AI_change")));
            var n = ++_evalNext;
            var tcs = new TaskCompletionSource<JsonNode?>(TaskCreationOptions.RunContinuationsAsynchronously);
            _evals[n] = tcs;
            await core.ExecuteScriptAsync("(async () => { try { const value = await aiRequest(" + Js.Str(op) + ", JSON.parse(" + Js.Str(args) + "));"
                + " window.chrome.webview.postMessage({ __evalId: " + n + ", value: value ?? null }); }"
                + " catch (e) { window.chrome.webview.postMessage({ __evalId: " + n + ", error: String(e?.message || e) }); } })()");
            if (await Task.WhenAny(tcs.Task, Task.Delay(TimeSpan.FromSeconds(25))) != tcs.Task) { _evals.Remove(n); return """{"error":"Kizami did not answer"}"""; }
            return (await tcs.Task)?.ToJsonString() ?? "null";
        }
        catch (Exception ex) { return new JsonObject { ["error"] = "Kizami could not run the request: " + ex.Message }.ToJsonString(); }
    }

    // ---- カレンダーの書き出し・読み込み（画面から頼まれる）

    private void SaveTextFile(string name, string text)
    {
        var md = name.EndsWith(".md", StringComparison.OrdinalIgnoreCase);
        var dlg = new Microsoft.Win32.SaveFileDialog
        {
            Filter = md ? App.L("Markdown (*.md)|*.md", "Markdown (*.md)|*.md")
                        : App.L("Kizami のカレンダー (*.kizamical)|*.kizamical", "Kizami Calendar (*.kizamical)|*.kizamical"),
            FileName = name,
        };
        // AI 向けの説明は、開いているファイルと同じフォルダーを最初に出す
        if (FilePath is not null) dlg.InitialDirectory = Path.GetDirectoryName(FilePath);
        if (dlg.ShowDialog(this) != true) return;
        try { File.WriteAllText(dlg.FileName, text, new UTF8Encoding(false)); }
        catch (Exception ex) { MessageBox.Show(this, App.L($"書き出せませんでした。\n\n{ex.Message}", $"Could not export.\n\n{ex.Message}"), "Kizami", MessageBoxButton.OK, MessageBoxImage.Warning); }
    }

    private async Task OpenTextFile()
    {
        var dlg = new Microsoft.Win32.OpenFileDialog
        {
            Filter = App.L("カレンダー (*.kizamical;*.csv)|*.kizamical;*.csv|すべてのファイル (*.*)|*.*", "Calendars (*.kizamical;*.csv)|*.kizamical;*.csv|All Files (*.*)|*.*"),
        };
        if (dlg.ShowDialog(this) != true) return;
        string text;
        try
        {
            var bytes = File.ReadAllBytes(dlg.FileName);
            // Excel の CSV は Shift_JIS のことが多い。UTF-8 として読めなければ Shift_JIS で
            try { text = new UTF8Encoding(false, true).GetString(bytes); }
            catch (DecoderFallbackException)
            {
                Encoding.RegisterProvider(CodePagesEncodingProvider.Instance);
                text = Encoding.GetEncoding(932).GetString(bytes);
            }
        }
        catch (Exception ex) { MessageBox.Show(this, App.L($"読み込めませんでした。\n\n{ex.Message}", $"Could not import.\n\n{ex.Message}"), "Kizami", MessageBoxButton.OK, MessageBoxImage.Warning); return; }
        var js = $"calendarFileLoaded({JsonSerializer.Serialize(text.TrimStart('\uFEFF'))}, {JsonSerializer.Serialize(Path.GetFileName(dlg.FileName))})";
        await _view.CoreWebView2.ExecuteScriptAsync(js);
    }

    // ---- 外から変わったら気づく（AI などがファイルを直接書き換えたとき）

    /// <summary>Kizami のファイルとして読めない理由（読めれば null）</summary>
    private static string? Broken(string text)
    {
        try
        {
            var n = JsonNode.Parse(text.TrimStart('\uFEFF')) as JsonObject;
            if (n is null) return App.L("中身が JSON のオブジェクトではありません", "The content is not a JSON object");
            if (n["rows"] is not JsonArray) return App.L("「rows」（行の一覧）がありません", "“rows” is missing");
            return null;
        }
        catch (JsonException ex) { return App.L($"JSON の書き方の誤り：{ex.Message}", $"JSON syntax error: {ex.Message}"); }
    }

    private void Watch()
    {
        _watch?.Dispose(); _watch = null;
        if (FilePath is null) return;
        try
        {
            var w = new FileSystemWatcher(Path.GetDirectoryName(FilePath)!, Path.GetFileName(FilePath))
            {
                NotifyFilter = NotifyFilters.LastWrite | NotifyFilters.FileName | NotifyFilters.Size,
            };
            // 書き換え方はいろいろ（そのまま書く・別の名前で書いて入れ替える）。どれでも少し待ってから中身を比べる
            FileSystemEventHandler h = (_, _) => Dispatcher.BeginInvoke(new Action(() => { _watchTimer.Stop(); _watchTimer.Start(); }));
            w.Changed += h; w.Created += h;
            w.Renamed += (_, e) => { if (string.Equals(e.FullPath, FilePath, StringComparison.OrdinalIgnoreCase)) h(null!, null!); };
            w.EnableRaisingEvents = true;
            _watch = w;
        }
        catch { }
        _watchTimer.Tick -= OnWatchTick; _watchTimer.Tick += OnWatchTick;
    }

    private async void OnWatchTick(object? sender, EventArgs e)
    {
        _watchTimer.Stop();
        if (_asking || FilePath is not { } path || !File.Exists(path)) return;
        string text;
        try { text = await ReadShared(path); } catch { return; }
        if (text == _lastDisk) return;
        var name = Path.GetFileName(path);
        if (Broken(text) is { } why)
        {
            // 壊れた中身は読み込まない（画面は前のまま）。Kizami で保存すると、壊れた中身は控えに残してから上書きする
            _lastDisk = text;
            Run($"externalBroken({Js.Str(why)})");
            return;
        }
        if (!_dirty)
        {
            ReportBackup(Backups.KeepText(path, _lastDisk, App.L("外から変更の前", "before_outside_change")));
            _lastDisk = text;
            Run($"ganttReload({Js.Str(text)})");
            return;
        }
        // Kizami にも保存していない変更がある：どちらを残すか聞く（残さない方も控えに残す）
        _asking = true;
        var r = MessageBox.Show(this, App.L(
            $"「{name}」がほかのアプリ（AI など）で書き換えられました。Kizami にも保存していない変更があります。\n\nはい：外の変更を読み込む（Kizami の今の内容は控えに残します）\nいいえ：Kizami の今の内容を残す（外の変更は控えに残し、次に保存すると上書きします）",
            $"“{name}” was changed by another app (such as an AI). Kizami also has unsaved changes.\n\nYes: Load the outside changes (Kizami's current content is kept as a backup)\nNo: Keep Kizami's content (the outside changes are kept as a backup and will be overwritten on the next save)"),
            "Kizami", MessageBoxButton.YesNo, MessageBoxImage.Question);
        _asking = false;
        if (r == MessageBoxResult.Yes)
        {
            ReportBackup(Backups.KeepText(path, await CurrentJson(), App.L("Kizamiの未保存", "kizami_unsaved")));
            _lastDisk = text; _dirty = false; UpdateTitle();
            Run($"ganttReload({Js.Str(text)})");
        }
        else
        {
            ReportBackup(Backups.KeepText(path, text, App.L("外の変更", "outside_change")));
            _lastDisk = text;
        }
    }

    /// <summary>控えを作った・同じなので作らなかった、を画面の記録へ</summary>
    private void ReportBackup((string? made, string? same) r)
    {
        if (r.made is null && r.same is null) return;
        Run($"kzBackup({(r.made is null ? "null" : Js.Str(r.made))}, {(r.same is null ? "null" : Js.Str(r.same))})");
    }

    /// <summary>ほかのアプリが書いている途中でも読めるように（少し待ってやり直す）</summary>
    private static async Task<string> ReadShared(string path)
    {
        for (var i = 0; ; i++)
        {
            try
            {
                using var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
                using var rd = new StreamReader(fs, Encoding.UTF8);
                return await rd.ReadToEndAsync();
            }
            catch (IOException) when (i < 5) { await Task.Delay(200); }
        }
    }

    // ---- ファイル

    private void UpdateTitle() =>
        Title = $"{(FilePath is null ? App.L("名称未設定", "Untitled") : Path.GetFileNameWithoutExtension(FilePath))}{(_dirty ? " *" : "")} - Kizami";

    private bool IsPristine => FilePath is null && !_dirty;

    private void OpenDialog()
    {
        var dlg = new Microsoft.Win32.OpenFileDialog { Filter = App.L("Kizami のチャート (*.kizami)|*.kizami|すべてのファイル (*.*)|*.*", "Kizami Charts (*.kizami)|*.kizami|All Files (*.*)|*.*") };
        if (dlg.ShowDialog(this) != true) return;
        OpenPath(dlg.FileName);
    }

    /// <summary>ファイルを開く：まだ何もしていない新しい窓ならそこに、そうでなければ新しい窓で</summary>
    private void OpenPath(string file)
    {
        if (!File.Exists(file))
        {
            MessageBox.Show(this, App.L($"「{Path.GetFileName(file)}」が見つかりません。移動か削除されたようです。一覧から外します。\n\n{file}", $"“{Path.GetFileName(file)}” was not found. It may have been moved or deleted. It will be removed from the list.\n\n{file}"), "Kizami", MessageBoxButton.OK, MessageBoxImage.Information);
            App.Settings.Recent.RemoveAll(p => string.Equals(p, file, StringComparison.OrdinalIgnoreCase)); App.Settings.Save();
            return;
        }
        if (IsPristine && Application.Current.Windows.OfType<ChartWindow>().All(w => !string.Equals(w.FilePath, file, StringComparison.OrdinalIgnoreCase)))
        {
            if (ReadChart(file) is { } json) LoadHere(file, json);
            return;
        }
        App.OpenWindow(file);
    }

    /// <summary>窓に落としたファイルは、この窓で開く。保存していない変更があれば、先に聞く</summary>
    private async void OpenDropped(string file)
    {
        if (string.Equals(FilePath, file, StringComparison.OrdinalIgnoreCase)) return;
        // ほかの窓でもう開いていれば、その窓を前に
        if (Application.Current.Windows.OfType<ChartWindow>().FirstOrDefault(w => string.Equals(w.FilePath, file, StringComparison.OrdinalIgnoreCase)) is { } other)
        {
            if (other.WindowState == WindowState.Minimized) other.WindowState = WindowState.Normal;
            other.Activate();
            return;
        }
        Activate();
        if (ReadChart(file) is not { } json) return;   // 読めないファイルなら、今のチャートはそのまま
        if (!await AskSave()) return;
        LoadHere(file, json);
    }

    /// <summary>ファイルの中身を読む。読めなければ知らせて null</summary>
    private string? ReadChart(string file)
    {
        try
        {
            var json = File.ReadAllText(file, Encoding.UTF8);
            if (Broken(json) is { } why) throw new InvalidDataException(App.L($"Kizami のファイルとして読めませんでした。元のファイルは変えていません。\n\n{why}", $"It could not be read as a Kizami file. The file was not changed.\n\n{why}"));
            return json;
        }
        catch (Exception ex)
        {
            MessageBox.Show(this, App.L($"開けませんでした。\n\n{ex.Message}", $"Could not open the file.\n\n{ex.Message}"), "Kizami", MessageBoxButton.OK, MessageBoxImage.Warning);
            return null;
        }
    }

    private void LoadHere(string file, string json)
    {
        FilePath = file; _dirty = false; _lastDisk = json; UpdateTitle();
        App.Settings.AddRecent(file);
        _talk.Clear();   // 保存していないチャートでの会話は、次のチャートに混ぜない
        Run($"ganttLoad({Js.Str(json)})");
        Opened(json);
        Watch();
        _view.Focus();
    }

    // ---- 控えの場所と AI との会話

    /// <summary>開いた直後：そのときの中身も控えに（ほかの人から来たファイルで上書きされても、前の版が残るように）</summary>
    private void Opened(string? json)
    {
        if (FilePath is { } path && json is not null)
        {
            Backups.Remember(path, json);
            ReportBackup(Backups.KeepText(path, json, App.L("開いたとき", "opened")));
        }
        TellBackupDir();
    }

    /// <summary>AI 向けの説明に書く、控えの場所を画面に知らせる</summary>
    private void TellBackupDir() =>
        Run($"window.KIZAMI_BACKUP_DIR = {Js.Str(FilePath is null ? Path.Combine(Backups.Root, App.L("＜ファイル名＞_＜目印＞", "<file name>_<mark>")) : Backups.DirFor(FilePath))}; backupInfo({Js.Str(Backups.Root)})");

    /// <summary>まだ書けていない会話（チャートを保存するまでは置き場所が決まらない）</summary>
    private readonly StringBuilder _talk = new();

    public void AddTalk(string text)
    {
        _talk.Append(text);
        FlushTalk();
    }

    private void FlushTalk()
    {
        if (FilePath is { } path && _talk.Length > 0 && Backups.AppendTalk(path, _talk.ToString())) _talk.Clear();
    }

    private void OpenBackupFolder()
    {
        try
        {
            var dir = FilePath is { } path && Directory.Exists(Backups.DirFor(path)) ? Backups.DirFor(path) : Backups.Root;
            Directory.CreateDirectory(dir);
            System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(dir) { UseShellExecute = true });
        }
        catch (Exception ex) { MessageBox.Show(this, ex.Message, "Kizami", MessageBoxButton.OK, MessageBoxImage.Warning); }
    }

    private void ChangeBackupFolder()
    {
        var dlg = new Microsoft.Win32.OpenFolderDialog { Title = App.L("控えを置く場所を選んでください（中に「Kizami の控え」を作ります）", "Choose where to keep backups (a “Kizami Backups” folder is made inside)") };
        if (dlg.ShowDialog(this) != true) return;
        var chosen = dlg.FolderName;
        var root = string.Equals(Path.GetFileName(chosen), Backups.FolderName, StringComparison.OrdinalIgnoreCase) ? chosen : Path.Combine(chosen, Backups.FolderName);
        App.Settings.BackupRoot = string.Equals(root, Backups.DefaultRoot, StringComparison.OrdinalIgnoreCase) ? "" : root;
        App.Settings.Save();
        foreach (var w in Application.Current.Windows.OfType<ChartWindow>()) w.TellBackupDir();
        MessageBox.Show(this, App.L($"これからの控えは、ここに作ります。\n{Backups.Root}\n\n今までの控えは前の場所に残ります（移しません）。\nAI に控えを見てもらっている場合は、「AI 向けの説明」を書き出し直して、新しいフォルダーを見る許可を出してください。",
            $"New backups will be kept here:\n{Backups.Root}\n\nEarlier backups stay where they were.\nIf an AI reads your backups, export the Guide for AI again and let it access the new folder."), "Kizami", MessageBoxButton.OK, MessageBoxImage.Information);
    }

    /// <summary>画面の今の中身（JSON）。書きかけの文字も入れる</summary>
    private async Task<string?> CurrentJson()
    {
        if (_view.CoreWebView2 is not { } c) return null;
        var r = await c.ExecuteScriptAsync("(() => { const t = document.activeElement?.closest?.('.t'); if (t) t.blur(); return docJSON(); })()");
        try { return JsonSerializer.Deserialize<string>(r); } catch { return null; }
    }

    private async Task<bool> Save(bool asNew)
    {
        var path = FilePath;
        if (path is null || asNew)
        {
            var title = await TitleFromPage();
            var dlg = new Microsoft.Win32.SaveFileDialog
            {
                Filter = App.L("Kizami のチャート (*.kizami)|*.kizami", "Kizami Charts (*.kizami)|*.kizami"),
                DefaultExt = ".kizami",
                FileName = string.IsNullOrWhiteSpace(title) ? App.L("新しいチャート", "New Chart") : Clean(title),
            };
            if (dlg.ShowDialog(this) != true) return false;
            path = dlg.FileName;
        }
        var json = await CurrentJson();
        if (json is null) return false;
        // 上書きする前の中身を控えに（失敗しても保存は続ける）。保存しても中身が変わらないなら控えは作らない
        string? onDisk = null; try { if (File.Exists(path)) onDisk = File.ReadAllText(path, Encoding.UTF8); } catch { }
        Backups.Remember(path, json);
        var bk = onDisk == json ? (null, null) : Backups.Keep(path, App.L("保存の前", "before_save"));
        _lastDisk = json;   // 自分で書いたものは「外の変更」にしない
        try
        {
            var tmp = path + ".tmp";
            File.WriteAllText(tmp, json, new UTF8Encoding(false));
            File.Move(tmp, path, true);
        }
        catch (Exception ex)
        {
            MessageBox.Show(this, App.L($"保存できませんでした。\n\n{ex.Message}", $"Could not save.\n\n{ex.Message}"), "Kizami", MessageBoxButton.OK, MessageBoxImage.Warning);
            return false;
        }
        var moved = FilePath != path;
        FilePath = path; _dirty = false; UpdateTitle();
        if (moved) Watch();
        App.Settings.AddRecent(path);
        ReportBackup(bk);
        ReportBackup(Backups.KeepText(path, json, App.L("保存後", "saved")));   // 保存した中身そのものも残す
        FlushTalk();
        TellBackupDir();
        Run($"kzSaved({Js.Str(Path.GetFileName(path))})");
        return true;
    }

    private async Task<string> TitleFromPage()
    {
        if (_view.CoreWebView2 is not { } c) return "";
        try { return JsonSerializer.Deserialize<string>(await c.ExecuteScriptAsync("doc.title || ''")) ?? ""; } catch { return ""; }
    }

    private static string Clean(string s)
    {
        foreach (var ch in Path.GetInvalidFileNameChars()) s = s.Replace(ch, '-');
        return s.Trim();
    }

    /// <summary>変更があれば「保存しますか？」と聞く。続けてよければ true（保存した・保存しないを選んだ）、キャンセルなら false</summary>
    public async Task<bool> AskSave()
    {
        if (!_dirty) return true;
        if (WindowState == WindowState.Minimized) WindowState = WindowState.Normal;
        Activate();
        var name = FilePath is null ? App.L("名称未設定", "Untitled") : Path.GetFileNameWithoutExtension(FilePath);
        var r = MessageBox.Show(this, App.L($"「{name}」の変更を保存しますか？", $"Save changes to “{name}”?"), "Kizami", MessageBoxButton.YesNoCancel, MessageBoxImage.Question);
        if (r == MessageBoxResult.Cancel) return false;
        if (r == MessageBoxResult.Yes && !await Save(false)) return false;
        return true;
    }

    /// <summary>このチャートだけを閉じる。ほかの窓があれば窓ごと閉じ、最後の 1 枚なら窓は残して新しいチャートにする（アプリは終わらない）</summary>
    private async void CloseChart()
    {
        if (Application.Current.Windows.OfType<ChartWindow>().Any(w => w != this)) { Close(); return; }
        if (IsPristine) return;   // もう何も開いていない
        if (!await AskSave()) return;
        _watch?.Dispose(); _watch = null; _watchTimer.Stop();
        FilePath = null; _dirty = false; _lastDisk = null; UpdateTitle();
        _talk.Clear();
        Run("ganttLoad(null)");
        TellBackupDir();
    }

    /// <summary>終了のとき：聞かずにそのまま閉じる（AskSave は済んでいる）</summary>
    public void CloseNow() { _closingOk = true; Close(); }

    private async void OnClosing(object? sender, System.ComponentModel.CancelEventArgs e)
    {
        // 窓の大きさを覚える
        App.Settings.Maximized = WindowState == WindowState.Maximized;
        if (WindowState == WindowState.Normal) { App.Settings.Width = Width; App.Settings.Height = Height; }
        App.Settings.Save();
        if (_closingOk || !_dirty) { _watch?.Dispose(); return; }
        e.Cancel = true;
        if (!await AskSave()) return;
        _closingOk = true;
        // 閉じている途中（Closing の中）で Close() を呼ぶと落ちる（「いいえ」を選んだとき）。いったん終わってから閉じ直す
        Dispatcher.BeginInvoke(new Action(Close));
    }

    // ---- PDF：見えない 2 枚目の画面で、チャート全体を中身の大きさの 1 枚に（今の画面はちらつかない）

    private async void ExportPdf()
    {
        if (_job is not null || _view.CoreWebView2 is not { } c) return;
        var stR = await c.ExecuteScriptAsync("JSON.stringify(exportState())");
        string? state;
        try { state = JsonSerializer.Deserialize<string>(stR); } catch { state = null; }
        if (state is null) return;
        var title = await TitleFromPage();
        var dlg = new Microsoft.Win32.SaveFileDialog
        {
            Filter = "PDF (*.pdf)|*.pdf",
            DefaultExt = ".pdf",
            FileName = $"{(string.IsNullOrWhiteSpace(title) ? "Kizami" : Clean(title))} {DateTime.Now:yyyy-MM-dd}",
        };
        if (FilePath is not null) dlg.InitialDirectory = Path.GetDirectoryName(FilePath);
        if (dlg.ShowDialog(this) != true) return;
        _job = new ExportJob(state, dlg.FileName);
        var ok = await _job.Run();
        _job = null;
        if (ok)
        {
            try { System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(dlg.FileName) { UseShellExecute = true }); } catch { }
        }
        else MessageBox.Show(this, App.L("PDF を書き出せませんでした。", "Could not export the PDF."), "Kizami", MessageBoxButton.OK, MessageBoxImage.Warning);
    }

    // ---- 外観（タイトルバー・メニュー・画面の明暗）

    [DllImport("dwmapi.dll")] private static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int value, int size);

    private static bool SystemIsDark()
    {
        try
        {
            using var k = Microsoft.Win32.Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize");
            return k?.GetValue("AppsUseLightTheme") is int i && i == 0;
        }
        catch { return false; }
    }

    private bool IsDark => App.Settings.Theme == "dark" || (App.Settings.Theme == "auto" && SystemIsDark());

    public void ApplyTheme()
    {
        var dark = IsDark;
        var h = new WindowInteropHelper(this).Handle;
        if (h != IntPtr.Zero) { var v = dark ? 1 : 0; _ = DwmSetWindowAttribute(h, 20, ref v, sizeof(int)); }
        Background = dark ? new SolidColorBrush(Color.FromRgb(0x1c, 0x1c, 0x1e)) : Brushes.White;
        // メニューの帯は画面の上の帯と同じ色に（中身の色・開いた一覧は Fluent が明暗に合わせる）
        _menu.Background = dark ? new SolidColorBrush(Color.FromRgb(0x24, 0x24, 0x26)) : new SolidColorBrush(Color.FromRgb(0xf7, 0xf7, 0xf9));
        ApplyColorScheme();
    }

    private void ApplyColorScheme()
    {
        if (_view.CoreWebView2 is not { } c) return;
        c.Profile.PreferredColorScheme = App.Settings.Theme switch
        {
            "light" => CoreWebView2PreferredColorScheme.Light,
            "dark" => CoreWebView2PreferredColorScheme.Dark,
            _ => CoreWebView2PreferredColorScheme.Auto,
        };
    }
}
