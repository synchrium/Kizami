//
//  Backups.cs
//  Kizami（Windows）
//
//  Copyright (C) 2026  synchrium
//
//  控え：上書きする前のファイルを、となりの「Kizami の控え\＜ファイル名＞\」に日時つきで残す。
//  整理：今日のものは全部、30 日までは 1 日 1 つ（その日の最後）、それより古いものは消す。
//  消すのは、この形の名前（2026-11-30_151600_保存.kizami）のファイルだけ。ほかのファイルには触らない
//

using System.Globalization;
using System.IO;
using System.Text;
using System.Text.RegularExpressions;

namespace Kizami.App;

public static class Backups
{
    public static string FolderName => App.L("Kizami の控え", "Kizami Backups");
    private static readonly Regex Name = new(@"^(\d{4}-\d{2}-\d{2})_(\d{6})_[^\\/]+\.kizami$");

    public static string DirFor(string path) =>
        Path.Combine(Path.GetDirectoryName(path)!, FolderName, Path.GetFileNameWithoutExtension(path));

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
            var dir = DirFor(path);
            Directory.CreateDirectory(dir);
            var last = List(path).FirstOrDefault();
            if (last is not null && File.ReadAllText(Path.Combine(dir, last), Encoding.UTF8) == text) return (null, last);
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
        var dir = DirFor(path);
        if (!Directory.Exists(dir)) return new();
        return Directory.GetFiles(dir, "*.kizami").Select(Path.GetFileName).Where(n => n is not null && Name.IsMatch(n)).Select(n => n!)
            .OrderByDescending(n => n, StringComparer.Ordinal).ToList();
    }

    /// <summary>控えの中身（名前は一覧にあるものだけ＝ほかの場所は読まない）</summary>
    public static string? Read(string path, string name) =>
        List(path).Contains(name) ? File.ReadAllText(Path.Combine(DirFor(path), name), Encoding.UTF8) : null;

    public static string LogName => App.L("記録.log", "log.txt");
    public static string CheckName => App.L("検査結果.txt", "check.txt");

    /// <summary>記録.log に 1 件足す（大きくなったら古い半分を捨てる）。check があれば 検査結果.txt を書き直す</summary>
    public static void Log(string path, string line, string? check)
    {
        try
        {
            var dir = DirFor(path);
            Directory.CreateDirectory(dir);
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
