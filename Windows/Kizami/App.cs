//
//  App.cs
//  Kizami（Windows）
//
//  Copyright (C) 2026  synchrium
//
//  ホイールで刻みが変わるガントチャート。画面は Mac 版と同じ index.html（WebView2 に載せる）、ファイル（.kizami）の形も Mac と同じ。
//  1 つのチャート＝1 つの窓。起動のときに渡されたファイル（ダブルクリック・「プログラムから開く」）を開く。
//  落ちたら理由を出して %LOCALAPPDATA%\Kizami\crash.log に残す
//

using System.IO;
using System.Reflection;
using System.Windows;

namespace Kizami.App;

public sealed class App : Application
{
    /// 画面の言語（Windows の表示言語が日本語なら日本語、ほかは英語）
    public static string Lang => System.Globalization.CultureInfo.CurrentUICulture.TwoLetterISOLanguageName == "ja" ? "ja" : "en";
    public static string L(string ja, string en) => Lang == "ja" ? ja : en;

    /// Windows の「国または地域」（"JP" など。新しいファイルの祝日の最初の値に使う）。取れなければ地域の形式から
    public static string Region { get; } = FindRegion();

    [System.Runtime.InteropServices.DllImport("kernel32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)]
    private static extern int GetUserDefaultGeoName([System.Runtime.InteropServices.Out] char[] name, int count);

    private static string FindRegion()
    {
        var name = "";
        try
        {
            var buf = new char[16];
            var n = GetUserDefaultGeoName(buf, buf.Length);   // 終わりの 0 も数に入る
            if (n > 1) name = new string(buf, 0, n - 1);
        }
        catch (EntryPointNotFoundException) { }   // Windows 10 1709 より前
        if (name.Length == 0) try { name = System.Globalization.RegionInfo.CurrentRegion.TwoLetterISORegionName; } catch (ArgumentException) { }
        return name.Length > 0 && name.All(char.IsAsciiLetterOrDigit) ? name : "";
    }

    public static string Version =>
        typeof(App).Assembly.GetCustomAttribute<AssemblyInformationalVersionAttribute>()?.InformationalVersion ?? "0.1.0";

    /// <summary>無料版・Pro 版（KIZAMI_FREE を付けてビルドすると無料版＝GitHub で配る版）</summary>
#if KIZAMI_FREE
    public const string Edition = "free";
#else
    public const string Edition = "pro";
#endif

    public static AppSettings Settings { get; private set; } = new();

    private static string CrashLog => Path.Combine(Paths.Local, "crash.log");

    private static void Report(Exception ex)
    {
        try
        {
            Directory.CreateDirectory(Paths.Local);
            File.AppendAllText(CrashLog, $"{DateTime.Now:yyyy-MM-dd HH:mm:ss}\n{ex}\n\n");
        }
        catch { }
        MessageBox.Show(L($"困ったことが起きました。\n\n{ex.GetType().Name}: {ex.Message}\n\nくわしくは {CrashLog} にあります。",
            $"Something went wrong.\n\n{ex.GetType().Name}: {ex.Message}\n\nDetails are in {CrashLog}."),
            "Kizami", MessageBoxButton.OK, MessageBoxImage.Warning);
    }

    [STAThread]
    public static void Main(string[] args)
    {
        // AI（Claude Code）とつなぐ入り口として動くときは、窓を出さない
        if (args.Contains("--mcp")) { McpServer.Run(args); return; }

        var app = new App();
        app.DispatcherUnhandledException += (_, e) => { Report(e.Exception); e.Handled = true; };
        AppDomain.CurrentDomain.UnhandledException += (_, a) => { if (a.ExceptionObject is Exception ex) Report(ex); };
        TaskScheduler.UnobservedTaskException += (_, a) => { Report(a.Exception); a.SetObserved(); };

        Settings = AppSettings.Load();
        app.ThemeMode = ThemeFor(Settings.Theme);   // メニューなどを Windows 11 の見た目に
        app.ShutdownMode = ShutdownMode.OnLastWindowClose;
        var files = args.Where(a => !a.StartsWith("--") && File.Exists(a)).ToList();
        if (files.Count == 0) OpenWindow(null);
        else foreach (var f in files) OpenWindow(f);
        app.Run();
    }

    /// <summary>終了：変更のある窓を 1 つずつ聞いてから、全部の窓を閉じる。どれかでキャンセルしたら何も閉じない</summary>
    public static async void QuitAll()
    {
        var wins = Current.Windows.OfType<ChartWindow>().ToList();
        foreach (var w in wins)
            if (!await w.AskSave()) return;
        foreach (var w in wins) w.CloseNow();
    }

    /// <summary>窓を開く。同じファイルの窓があれば前に出す</summary>
    public static void OpenWindow(string? path)
    {
        if (path is not null)
        {
            var full = Path.GetFullPath(path);
            foreach (var w in Current.Windows.OfType<ChartWindow>())
                if (string.Equals(w.FilePath, full, StringComparison.OrdinalIgnoreCase)) { w.Activate(); return; }
            path = full;
        }
        new ChartWindow(path).Show();
    }

    /// <summary>アプリ全体の設定（稼働カレンダーなど）を変えた窓から：ほかの窓にも伝える</summary>
    public static void BroadcastAppSettings(ChartWindow from, string json)
    {
        foreach (var w in Current.Windows.OfType<ChartWindow>())
            if (w != from) w.Run($"applyAppSet({Js.Str(json)})");
    }

    /// <summary>設定の外観（auto・light・dark）→ WPF の Fluent の明暗</summary>
    public static ThemeMode ThemeFor(string t) => t switch { "light" => ThemeMode.Light, "dark" => ThemeMode.Dark, _ => ThemeMode.System };

    public static void ApplyThemeAll()
    {
        Current.ThemeMode = ThemeFor(Settings.Theme);
        foreach (var w in Current.Windows.OfType<ChartWindow>()) w.ApplyTheme();
    }
}

public static class Paths
{
    /// <summary>%LOCALAPPDATA%\Kizami（WebView2 の中身・crash.log）</summary>
    public static string Local => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Kizami");
    /// <summary>%APPDATA%\Kizami（設定）</summary>
    public static string Roaming => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "Kizami");
}

public static class Js
{
    /// <summary>文字を JavaScript の文字列に</summary>
    public static string Str(string s) => System.Text.Json.JsonSerializer.Serialize(s);
}
