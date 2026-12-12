//
//  AppSettings.cs
//  Kizami（Windows）
//
//  Copyright (C) 2026  synchrium
//
//  アプリ全体の設定（%APPDATA%\Kizami\settings.json）：外観、画面のアプリ設定（稼働カレンダー・日付の書き方。中身は画面の APPSET の JSON のまま）、窓の大きさ
//

using System.IO;
using System.Text.Json;

namespace Kizami.App;

public sealed class AppSettings
{
    /// <summary>auto（Windows に合わせる）・light・dark</summary>
    public string Theme { get; set; } = "auto";
    /// <summary>画面の APPSET（稼働カレンダーなど）の JSON。Swift 版の UserDefaults "appSettings" と同じ</summary>
    public string AppSet { get; set; } = "null";
    public double Width { get; set; } = 1400;
    public double Height { get; set; } = 860;
    public bool Maximized { get; set; }
    /// <summary>控えを置くフォルダー。空なら「ドキュメント\Kizami の控え」</summary>
    public string BackupRoot { get; set; } = "";
    /// <summary>最近開いた・保存したファイル（新しい順、最大 10）</summary>
    public List<string> Recent { get; set; } = [];

    public void AddRecent(string path)
    {
        Recent.RemoveAll(p => string.Equals(p, path, StringComparison.OrdinalIgnoreCase));
        Recent.Insert(0, path);
        if (Recent.Count > 10) Recent.RemoveRange(10, Recent.Count - 10);
        Save();
    }

    private static string FilePath => Path.Combine(Paths.Roaming, "settings.json");
    private static readonly JsonSerializerOptions Opt = new() { WriteIndented = true };

    public static AppSettings Load()
    {
        try { return JsonSerializer.Deserialize<AppSettings>(File.ReadAllText(FilePath)) ?? new(); } catch { return new(); }
    }

    public void Save()
    {
        try
        {
            Directory.CreateDirectory(Paths.Roaming);
            File.WriteAllText(FilePath, JsonSerializer.Serialize(this, Opt));
        }
        catch { }
    }
}
