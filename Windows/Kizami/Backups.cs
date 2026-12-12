//
//  Backups.cs
//  Kizami（Windows）
//
//  Copyright (C) 2026  synchrium
//
//  控え：開いたとき・保存の前後などの中身を、「ドキュメント\Kizami の控え\＜ファイル名＞_＜目印＞\」に日時つきで残す（場所は変えられる）。
//  目印はファイルの中の docId から作る。同じ名前の別のファイルは混ざらず、名前を変えたり移したりしても控えがついてくる。
//  前の版がファイルのとなりに作った「Kizami の控え\」は、動かさず・消さず、一覧に出すだけ。
//  AI との会話も同じフォルダーに残す（.kizami には入れないので、ファイルを渡しても会話は渡らない）。
//  整理：今日のものは全部、30 日までは 1 日 1 つ（その日の最後）、それより古いものは消す。
//  消すのは、この形の名前（2026-11-30_151600_保存.kizami）のファイルだけ。ほかのファイルには触らない
//

using System.Globalization;
using System.IO;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;

namespace Kizami.App;

public static class Backups
{
    public static string FolderName => App.L("Kizami の控え", "Kizami Backups");
    private static readonly Regex Name = new(@"^(\d{4}-\d{2}-\d{2})_(\d{6})_[^\\/]+\.kizami$");

    public static string DefaultRoot => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.MyDocuments), FolderName);
    public static string Root => string.IsNullOrWhiteSpace(App.Settings.BackupRoot) ? DefaultRoot : App.Settings.BackupRoot;

    private static string SourceName => App.L("元のファイル.txt", "source.txt");
    private static string TalkName => App.L("AIとの会話.md", "chat.md");
    private static readonly Dictionary<string, string> Ids = new(StringComparer.OrdinalIgnoreCase);

    /// <summary>開いた・保存する中身の docId を覚える（控えのフォルダーを決めるため）</summary>
    public static void Remember(string path, string json)
    {
        if (DocId(json) is { } id) Ids[path] = id;
    }

    private static string? DocId(string json)
    {
        try { return JsonNode.Parse(json)?["docId"] is JsonValue v && v.TryGetValue<string>(out var s) && s.Length > 0 ? s : null; }
        catch { return null; }
    }

    /// <summary>このファイルの控えのフォルダー。名前や目印が変わっていたら、前のフォルダーの名前を直して引き継ぐ</summary>
    public static string DirFor(string path)
    {
        if (!Ids.ContainsKey(path)) { try { Remember(path, File.ReadAllText(path, Encoding.UTF8)); } catch { } }
        // docId の無い前の版のファイルは、場所を目印にする
        var id = Ids.TryGetValue(path, out var known) ? known : path.ToLowerInvariant();
        var mark = Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(id)))[..6].ToLowerInvariant();
        var dir = Path.Combine(Root, $"{Path.GetFileNameWithoutExtension(path)}_{mark}");
        if (Directory.Exists(dir) || !Directory.Exists(Root)) return dir;
        try
        {
            var others = Directory.GetDirectories(Root).Select(d => (dir: d, source: SourceOf(d))).Where(x => x.source is not null).ToList();
            // 同じ場所のファイルで目印が変わった（docId が付いた・消えた）か、同じ目印で元のファイルがもう無い（名前を変えた・移した）
            var old = others.FirstOrDefault(x => string.Equals(x.source, path, StringComparison.OrdinalIgnoreCase)).dir
                ?? others.FirstOrDefault(x => x.dir.EndsWith("_" + mark) && !File.Exists(x.source)).dir;
            if (old is not null) Directory.Move(old, dir);
        }
        catch { }
        return dir;
    }

    private static string? SourceOf(string dir)
    {
        try
        {
            var f = Path.Combine(dir, SourceName);
            return File.Exists(f) ? File.ReadAllText(f, Encoding.UTF8).Trim() : null;
        }
        catch { return null; }
    }

    /// <summary>フォルダーを作って、どのファイルの控えかを書いておく</summary>
    private static string Prepare(string path)
    {
        var dir = DirFor(path);
        Directory.CreateDirectory(dir);
        if (!string.Equals(SourceOf(dir), path, StringComparison.OrdinalIgnoreCase))
            File.WriteAllText(Path.Combine(dir, SourceName), path, new UTF8Encoding(false));
        return dir;
    }

    /// <summary>前の版がファイルのとなりに作った控え（読むだけ）</summary>
    private static string BesideDir(string path) =>
        Path.Combine(Path.GetDirectoryName(path)!, FolderName, Path.GetFileNameWithoutExtension(path));

    /// <summary>AI との会話を足す。書けたら true</summary>
    public static bool AppendTalk(string path, string text)
    {
        try { File.AppendAllText(Path.Combine(Prepare(path), TalkName), text.ReplaceLineEndings("\r\n"), new UTF8Encoding(false)); return true; }
        catch { return false; }
    }

    /// <summary>path の今の中身を控えに残す（ファイルがまだ無ければ何もしない）。失敗しても例外は出さない</summary>
    public static (string? made, string? same) Keep(string path, string why)
    {
        try
        {
            if (!File.Exists(path)) return (null, null);
            return KeepText(path, File.ReadAllText(path, Encoding.UTF8), why);
        }
        catch { return (null, null); }
    }

    /// <summary>中身（text）を path の控えとして残す。直前の控えと中身が同じなら作らない。
    /// 戻り値：(作った控えの名前, 同じだった直前の控えの名前)</summary>
    public static (string? made, string? same) KeepText(string path, string? text, string why)
    {
        try
        {
            if (string.IsNullOrEmpty(text)) return (null, null);
            var dir = Prepare(path);
            var last = List(path).FirstOrDefault();
            if (last is not null && Read(path, last) == text) return (null, last);
            var name = $"{DateTime.Now:yyyy-MM-dd_HHmmss}_{why}.kizami";
            var dst = Path.Combine(dir, name);
            if (File.Exists(dst)) return (null, name);   // 同じ秒に 2 回は残さない
            File.WriteAllText(dst, text, new UTF8Encoding(false));
            Prune(dir);
            return (name, null);
        }
        catch { return (null, null); }
    }

    /// <summary>控えの名前の一覧（新しい順）</summary>
    public static List<string> List(string path)
    {
        return new[] { DirFor(path), BesideDir(path) }.Where(Directory.Exists)
            .SelectMany(d => Directory.GetFiles(d, "*.kizami")).Select(Path.GetFileName).Where(n => n is not null && Name.IsMatch(n)).Select(n => n!)
            .Distinct().OrderByDescending(n => n, StringComparer.Ordinal).ToList();
    }

    /// <summary>控えの中身（名前は一覧にあるものだけ＝ほかの場所は読まない）</summary>
    public static string? Read(string path, string name)
    {
        if (!List(path).Contains(name)) return null;
        var f = Path.Combine(DirFor(path), name);
        return File.ReadAllText(File.Exists(f) ? f : Path.Combine(BesideDir(path), name), Encoding.UTF8);
    }

    public static string LogName => App.L("記録.log", "log.txt");
    public static string CheckName => App.L("検査結果.txt", "check.txt");

    /// <summary>記録.log に 1 件足す（大きくなったら古い半分を捨てる）。check があれば 検査結果.txt を書き直す</summary>
    public static void Log(string path, string line, string? check)
    {
        try
        {
            var dir = Prepare(path);
            var f = Path.Combine(dir, LogName);
            File.AppendAllText(f, line + "\r\n", new UTF8Encoding(false));
            if (new FileInfo(f).Length > 512 * 1024)
            {
                var all = File.ReadAllText(f, Encoding.UTF8);
                var cut = all.IndexOf('\n', all.Length / 2);
                File.WriteAllText(f, all[(cut + 1)..], new UTF8Encoding(false));
            }
            if (check is not null)
                File.WriteAllText(Path.Combine(dir, CheckName), App.L($"ファイル：{Path.GetFileName(path)}\r\n", $"File: {Path.GetFileName(path)}\r\n") + check.Replace("\n", "\r\n"), new UTF8Encoding(false));
        }
        catch { }
    }

    private static void Prune(string dir)
    {
        var today = DateTime.Today;
        var list = new List<(string file, DateTime at)>();
        foreach (var f in Directory.GetFiles(dir, "*.kizami"))
        {
            var m = Name.Match(Path.GetFileName(f));
            if (!m.Success) continue;
            if (DateTime.TryParseExact(m.Groups[1].Value + m.Groups[2].Value, "yyyy-MM-ddHHmmss", CultureInfo.InvariantCulture, DateTimeStyles.None, out var at))
                list.Add((f, at));
        }
        foreach (var day in list.Where(x => x.at.Date < today).GroupBy(x => x.at.Date))
        {
            var keep = (today - day.Key).TotalDays <= 30 ? day.OrderBy(x => x.at).Last().file : null;
            foreach (var x in day) if (x.file != keep) try { File.Delete(x.file); } catch { }
        }
    }
}
