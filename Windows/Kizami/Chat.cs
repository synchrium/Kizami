//
//  Chat.cs
//  Kizami（Windows）
//
//  Copyright (C) 2026  synchrium
//
//  下の会話のパネル：この PC の Claude Code（claude）を後ろで動かして、返事を少しずつ画面へ流す。窓ごとに 1 つ。Mac 版の Chat.swift と同じ。
//  API キーは使わない（claude にログインしているアカウントのまま）。
//  Claude が使えるのは Kizami の MCP（この窓のチャートだけ）と Web の検索・読み込みだけ。ファイル・シェルなどほかの道具は渡さない。
//

using System.Diagnostics;
using System.IO;
using System.Text;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;

namespace Kizami.App;

public sealed class Chat
{
    private readonly ChartWindow _chart;
    public Chat(ChartWindow chart) => _chart = chart;

    private Process? _proc;
    private bool _sawResult, _stopped;
    private readonly StringBuilder _err = new();
    private readonly StringBuilder _reply = new();   // 今の返事（控えのフォルダーの「AIとの会話」に残す）

    private const string SystemPrompt =
        "You are the assistant in Kizami's chat panel, docked at the bottom of a Kizami window (a Gantt chart app). " +
        "The user is looking at the chart right above this chat, so \"this\", \"the chart\", \"this task\" refer to it. " +
        "Use the kizami tools: kizami_read before answering about the chart, kizami_guide once before your first change. " +
        "When the user asks for a change, make it with kizami_edit (small exact replacements) and then say in one or two lines what you changed. " +
        "If the request is unclear or would change a lot, ask first. Count working days with the chart's calendar (weekends, holidays). " +
        "Keep replies short and chat-sized, in the user's language. Markdown is fine. " +
        "Everything you write is shown to the user, including short notes between tool calls, so write all of it in the user's language. " +
        "The user is on Windows, so undo is Ctrl+Z. " +
        "You have no access to files or a shell, only this chart and web search.";

    // ---- claude の場所（ネイティブ版の claude.exe、なければ npm で入れた cli.js を node で）

    private static (string exe, string? script)? _found;
    public static (string exe, string? script)? Find()
    {
        if (_found is { } f && File.Exists(f.exe)) return f;
        var home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        var appData = Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData);
        var local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        foreach (var p in new[] { Path.Combine(home, ".local", "bin", "claude.exe"), Path.Combine(local, "Programs", "claude", "claude.exe"), Path.Combine(home, ".claude", "local", "claude.exe") })
            if (File.Exists(p)) return _found = (p, null);
        // PATH の中
        foreach (var dir in (Environment.GetEnvironmentVariable("PATH") ?? "").Split(';', StringSplitOptions.RemoveEmptyEntries))
        {
            try
            {
                var exe = Path.Combine(dir.Trim(), "claude.exe");
                if (File.Exists(exe)) return _found = (exe, null);
            }
            catch { }
        }
        // npm（%APPDATA%\npm\node_modules\@anthropic-ai\claude-code\cli.js）
        var cli = Path.Combine(appData, "npm", "node_modules", "@anthropic-ai", "claude-code", "cli.js");
        if (File.Exists(cli) && FindNode() is { } node) return _found = (node, cli);
        return null;
    }

    private static string? FindNode()
    {
        foreach (var dir in (Environment.GetEnvironmentVariable("PATH") ?? "").Split(';', StringSplitOptions.RemoveEmptyEntries))
        {
            try { var p = Path.Combine(dir.Trim(), "node.exe"); if (File.Exists(p)) return p; } catch { }
        }
        var pf = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "nodejs", "node.exe");
        return File.Exists(pf) ? pf : null;
    }

    // ---- 送る・止める

    public bool Running => _proc is { HasExited: false };

    /// <summary>始められなかったときだけ理由（busy・noclaude・start）を返す</summary>
    public string? Send(string text, string session)
    {
        if (Running) return "busy";
        if (Find() is not { } claude) return "noclaude";
        if (Environment.ProcessPath is not { } self) return "start";

        var mcp = new JsonObject { ["mcpServers"] = new JsonObject { ["kizami"] = new JsonObject { ["command"] = self, ["args"] = new JsonArray("--mcp", "--window", _chart.ChatId) } } };
        var psi = new ProcessStartInfo(claude.exe)
        {
            UseShellExecute = false, CreateNoWindow = true,
            RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true,
            StandardOutputEncoding = new UTF8Encoding(false), StandardErrorEncoding = new UTF8Encoding(false),
            WorkingDirectory = Directory.CreateDirectory(Path.Combine(Paths.Local, "chat")).FullName,
        };
        if (claude.script is { } js) psi.ArgumentList.Add(js);
        foreach (var a in new[]
        {
            "-p", text,
            "--output-format", "stream-json", "--verbose", "--include-partial-messages",
            "--strict-mcp-config", "--mcp-config", mcp.ToJsonString(),
            "--tools", "WebSearch,WebFetch",
            "--allowedTools", "mcp__kizami", "WebSearch", "WebFetch",
            "--setting-sources", "",
            "--append-system-prompt", SystemPrompt,
        }) psi.ArgumentList.Add(a);
        if (Regex.IsMatch(session, "^[0-9a-fA-F-]{36}$")) { psi.ArgumentList.Add("--resume"); psi.ArgumentList.Add(session); }

        _sawResult = false; _stopped = false; _err.Clear(); _reply.Clear();
        var p = new Process { StartInfo = psi, EnableRaisingEvents = true };
        p.OutputDataReceived += (_, e) => { if (e.Data is { } l) Handle(l); };
        p.ErrorDataReceived += (_, e) => { if (e.Data is { } l) lock (_err) { _err.AppendLine(l); if (_err.Length > 4000) _err.Remove(0, _err.Length - 4000); } };
        p.Exited += (_, _) => Finish(p);
        try { p.Start(); } catch { return "start"; }
        try { p.StandardInput.Close(); } catch { }
        p.BeginOutputReadLine(); p.BeginErrorReadLine();
        _proc = p;
        _chart.AddTalk($"\n## {DateTime.Now:yyyy-MM-dd HH:mm}\n\n**{App.L("あなた", "You")}**\n\n{text}\n");
        return null;
    }

    public void Stop()
    {
        if (_proc is not { HasExited: false } p) return;
        _stopped = true;
        try { p.Kill(entireProcessTree: true); } catch { }
    }

    // ---- 返事を読む（1 行に 1 つの JSON）

    private void Finish(Process p)
    {
        try { p.WaitForExit(); } catch { }   // 残りの出力を読み切る
        if (_proc == p) _proc = null;
        if (_reply.Length > 0)
        {
            var said = $"\n**AI**\n\n{_reply.ToString().Trim()}\n";
            System.Windows.Application.Current?.Dispatcher.BeginInvoke(() => _chart.AddTalk(said));
        }
        if (_stopped) { Emit(new() { ["k"] = "stopped" }); return; }
        if (!_sawResult)
        {
            string msg; lock (_err) msg = _err.ToString().Trim();
            Emit(new() { ["k"] = "error", ["text"] = msg.Length == 0 ? $"claude stopped (code {SafeCode(p)})" : msg[Math.Max(0, msg.Length - 600)..] });
        }
    }
    private static int SafeCode(Process p) { try { return p.ExitCode; } catch { return -1; } }

    private void Handle(string line)
    {
        JsonObject? j;
        try { j = JsonNode.Parse(line) as JsonObject; } catch { return; }
        if (j is null) return;
        string S(JsonNode? n, string k) => n?[k] is JsonValue v && v.TryGetValue<string>(out var s) ? s : "";
        switch (S(j, "type"))
        {
            case "system":
                if (S(j, "subtype") == "init") Emit(new() { ["k"] = "session", ["id"] = S(j, "session_id") });
                break;
            case "stream_event":
            {
                var e = j["event"];
                var et = S(e, "type");
                if (et == "content_block_start" && e?["content_block"] is JsonObject b)
                {
                    if (S(b, "type") == "tool_use") Emit(new() { ["k"] = "tool", ["name"] = S(b, "name") });
                    else if (S(b, "type") == "text") { if (_reply.Length > 0) _reply.Append("\n\n"); Emit(new() { ["k"] = "text" }); }
                }
                else if (et == "content_block_delta" && e?["delta"] is JsonObject d && S(d, "type") == "text_delta")
                {
                    _reply.Append(S(d, "text"));
                    Emit(new() { ["k"] = "delta", ["text"] = S(d, "text") });
                }
                break;
            }
            case "result":
            {
                _sawResult = true;
                var o = new JsonObject { ["k"] = "done", ["session"] = S(j, "session_id") };
                if (j["is_error"] is JsonValue ie && ie.TryGetValue<bool>(out var isErr) && isErr)
                    o["error"] = S(j, "result") is { Length: > 0 } r ? r : S(j, "subtype");
                Emit(o);
                break;
            }
        }
    }

    private void Emit(JsonObject o)
    {
        var js = $"chatEvent({o.ToJsonString()})";
        System.Windows.Application.Current?.Dispatcher.BeginInvoke(() => _chart.Run(js));
    }
}
