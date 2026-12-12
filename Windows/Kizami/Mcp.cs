//
//  Mcp.cs
//  Kizami（Windows）
//
//  Copyright (C) 2026  synchrium
//
//  AI と一緒に：MCP（Model Context Protocol）の入り口。会話のパネルが Claude Code に渡す。Mac 版の MCP.swift と同じ道具。
//    標準入力・出力で JSON-RPC（1 行 1 つ）→ その窓の名前付きパイプ（AiServer）→ 画面の aiRequest が答える
//  ・触れるのは、その窓で開いているチャート 1 つだけ（ほかのファイルは読めない・書けない）
//  ・直すと、前の中身は控えに残り（保存したことのあるファイル）、Ctrl+Z で戻せる
//

using System.IO;
using System.IO.Pipes;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Kizami.App;

public static class McpServer
{
    private static readonly UTF8Encoding Utf8 = new(false);
    private static Stream _out = Stream.Null;
    private static string _window = "";

    public static void Run(string[] args)
    {
        var i = Array.IndexOf(args, "--window");
        if (i >= 0 && i + 1 < args.Length) _window = args[i + 1];
        _out = Console.OpenStandardOutput();
        using var input = new StreamReader(Console.OpenStandardInput(), Utf8);
        string? line;
        while ((line = input.ReadLine()) is not null) Handle(line);
    }

    // ---- JSON-RPC

    private static void Send(JsonObject o)
    {
        var bytes = Utf8.GetBytes(o.ToJsonString() + "\n");
        _out.Write(bytes); _out.Flush();
    }

    private static void Handle(string line)
    {
        if (string.IsNullOrWhiteSpace(line)) return;
        JsonObject? msg;
        try { msg = JsonNode.Parse(line) as JsonObject; } catch { msg = null; }
        if (msg is null) { Send(new() { ["jsonrpc"] = "2.0", ["id"] = null, ["error"] = new JsonObject { ["code"] = -32700, ["message"] = "Parse error" } }); return; }
        var method = msg["method"]?.GetValue<string>() ?? "";
        if (!msg.ContainsKey("id")) return;   // 知らせ（notifications/initialized など）は返事をしない
        var id = msg["id"]?.DeepClone();
        var prms = msg["params"] as JsonObject ?? [];
        void Ok(JsonObject r) => Send(new() { ["jsonrpc"] = "2.0", ["id"] = id, ["result"] = r });
        switch (method)
        {
            case "initialize":
            {
                var asked = prms["protocolVersion"]?.GetValue<string>() ?? "";
                Ok(new()
                {
                    ["protocolVersion"] = asked is "2025-06-18" or "2025-03-26" or "2024-11-05" ? asked : "2025-06-18",
                    ["capabilities"] = new JsonObject { ["tools"] = new JsonObject() },
                    ["serverInfo"] = new JsonObject { ["name"] = "kizami", ["version"] = App.Version },
                    ["instructions"] = Instructions,
                });
                break;
            }
            case "ping": Ok([]); break;
            case "tools/list": Ok(new() { ["tools"] = Tools() }); break;
            case "tools/call": Ok(CallTool(prms["name"]?.GetValue<string>() ?? "", prms["arguments"] as JsonObject ?? [])); break;
            default: Send(new() { ["jsonrpc"] = "2.0", ["id"] = id, ["error"] = new JsonObject { ["code"] = -32601, ["message"] = $"Method not found: {method}" } }); break;
        }
    }

    // ---- 道具

    private const string Instructions =
        "Kizami is the user's Gantt chart app. You work on the one chart open in Kizami. " +
        "Call kizami_guide once to learn the file format and its rules, then kizami_read to see the chart (2-space indented JSON). " +
        "To change it, prefer kizami_edit with small exact text replacements on that JSON; use kizami_write only for big rewrites. " +
        "Changes appear in Kizami right away; the previous state is backed up and the user can press Ctrl+Z. " +
        "Keep ids stable, keep dates as YYYY-MM-DD, and fix any problems the result reports. Write in the user's language.";

    private static JsonObject Prop(string type, string desc) => new() { ["type"] = type, ["description"] = desc };

    private static JsonObject Tool(string name, string desc, JsonObject props, params string[] required)
    {
        var schema = new JsonObject { ["type"] = "object", ["properties"] = props };
        if (required.Length > 0) schema["required"] = new JsonArray(required.Select(r => (JsonNode?)r).ToArray());
        return new() { ["name"] = name, ["description"] = desc, ["inputSchema"] = schema };
    }

    private static JsonArray Tools()
    {
        JsonObject Note() => Prop("string", "One short line for the user about the change (in the user's language)");
        var item = new JsonObject
        {
            ["type"] = "object",
            ["properties"] = new JsonObject { ["old_text"] = Prop("string", "Exact text to replace"), ["new_text"] = Prop("string", "Text to put in its place") },
            ["required"] = new JsonArray("old_text", "new_text"),
        };
        return
        [
            Tool("kizami_guide", "The file format of a Kizami chart and its rules (rows, bars, milestones, links, notes, frames, versions, calendar). Read once before editing.", []),
            Tool("kizami_read", "Read the open chart: title, today's date, the selected row, problems found, and the whole chart as 2-space indented JSON.", []),
            Tool("kizami_edit", "Change the open chart by replacing exact text in the JSON from kizami_read. Each old_text must appear exactly once. All edits are applied together, or none if any fails. Returns the number of changes and any problems found.",
                new() { ["edits"] = new JsonObject { ["type"] = "array", ["description"] = "Replacements, applied in order", ["items"] = item }, ["note"] = Note() }, "edits"),
            Tool("kizami_write", "Replace the whole open chart with new JSON (same format as kizami_read). Use only for large changes.",
                new() { ["json"] = Prop("string", "The whole chart as JSON"), ["note"] = Note() }, "json"),
        ];
    }

    private static JsonObject Text(string s) => new() { ["content"] = new JsonArray(new JsonObject { ["type"] = "text", ["text"] = s }) };
    private static JsonObject Fail(string s) { var o = Text(s); o["isError"] = true; return o; }

    private static JsonObject CallTool(string name, JsonObject a)
    {
        var args = new JsonObject();
        void Pick(params string[] keys) { foreach (var k in keys) if (a[k] is { } v) args[k] = v.DeepClone(); }
        string op;
        switch (name)
        {
            case "kizami_guide": op = "guide"; break;
            case "kizami_read": op = "read"; break;
            case "kizami_edit": op = "edit"; Pick("edits", "note"); break;
            case "kizami_write": op = "write"; Pick("json", "note"); break;
            default: return Fail($"Unknown tool: {name}");
        }
        if (Ask(op, args, TimeSpan.FromSeconds(30)) is not { } r) return Fail("Kizami did not answer. Ask the user to keep the chart open in Kizami.");
        string S(JsonNode? n) => n is JsonValue v && v.TryGetValue<string>(out var s) ? s : n?.ToJsonString() ?? "";
        if (r["error"] is { } err) return Fail(S(err));
        var probs = (r["problems"] as JsonArray ?? []).Select(S).ToList();
        var list = string.Join("\n", probs.Select(p => "- " + p));
        switch (op)
        {
            case "guide": return Text(S(r["text"]));
            case "read":
            {
                var head = $"# {S(r["title"])}\nToday: {S(r["today"])}\n";
                if (r["selectedRow"] is JsonObject s) head += $"Selected row: {S(s["name"])} (index {S(s["index"])}, id {S(s["id"])})\n";
                head += probs.Count == 0 ? "Problems: none\n" : $"Problems:\n{list}\n";
                return Text($"{head}\n```json\n{S(r["json"])}\n```");
            }
            default:
                return Text($"Applied. Changes: {S(r["changes"])}.\n" + (probs.Count == 0 ? "Problems: none" : $"Problems (please fix):\n{list}"));
        }
    }

    // ---- アプリとのやりとり

    private static JsonObject? Ask(string op, JsonObject args, TimeSpan timeout)
    {
        if (_window.Length == 0) return null;
        try
        {
            using var pipe = new NamedPipeClientStream(".", AiServer.PipeName(_window), PipeDirection.InOut, PipeOptions.Asynchronous | PipeOptions.CurrentUserOnly);
            pipe.Connect(1500);
            var req = new JsonObject { ["op"] = op, ["args"] = args.ToJsonString() };
            pipe.Write(Utf8.GetBytes(req.ToJsonString() + "\n"));
            pipe.Flush();
            var reader = new StreamReader(pipe, Utf8);
            var t = reader.ReadLineAsync();
            if (!t.Wait(timeout)) return null;
            return t.Result is { } s ? JsonNode.Parse(s) as JsonObject : null;
        }
        catch { return null; }
    }
}
