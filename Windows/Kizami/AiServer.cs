//
//  AiServer.cs
//  Kizami（Windows）
//
//  Copyright (C) 2026  synchrium
//
//  AI と一緒に：MCP の入り口（`Kizami.exe --mcp --window <id>`、Mcp.cs）からの頼みごとを、その窓の画面へ渡して、返事を戻す。
//  Mac 版の AIBridge.swift の代わり。窓ごとに名前付きパイプを 1 つ（この PC のこのユーザーだけがつなげる。1 行の JSON で頼み、1 行で返す）。
//  窓を閉じたらパイプも閉じる。触れるのはその窓のチャートだけ
//

using System.IO;
using System.IO.Pipes;
using System.Text;
using System.Text.Json.Nodes;

namespace Kizami.App;

public static class AiServer
{
    public static string PipeName(string window) => "synchrium.Kizami.ai." + window;

    public static void Start(ChartWindow chart, CancellationToken stop)
    {
        var name = PipeName(chart.ChatId);
        _ = Task.Run(async () =>
        {
            while (!stop.IsCancellationRequested)
            {
                NamedPipeServerStream? pipe = null;
                try
                {
                    pipe = new NamedPipeServerStream(name, PipeDirection.InOut, NamedPipeServerStream.MaxAllowedServerInstances,
                        PipeTransmissionMode.Byte, PipeOptions.Asynchronous | PipeOptions.CurrentUserOnly);
                    await pipe.WaitForConnectionAsync(stop);
                }
                catch (OperationCanceledException) { pipe?.Dispose(); return; }
                catch { pipe?.Dispose(); await Task.Delay(1000); continue; }
                _ = Serve(pipe, chart);
            }
        });
    }

    private static async Task Serve(NamedPipeServerStream pipe, ChartWindow chart)
    {
        using (pipe)
        {
            try
            {
                var reader = new StreamReader(pipe, new UTF8Encoding(false), false, 4096, leaveOpen: true);
                var line = await reader.ReadLineAsync();
                if (line is null || JsonNode.Parse(line) is not JsonObject req) return;
                string S(string k) => req[k] is JsonValue v && v.TryGetValue<string>(out var s) ? s : "";
                var op = S("op"); var args = S("args"); if (args.Length == 0) args = "{}";
                var result = await chart.Dispatcher.InvokeAsync(() => chart.AiRequest(op, args)).Task.Unwrap();
                await pipe.WriteAsync(new UTF8Encoding(false).GetBytes(result + "\n"));
                await pipe.FlushAsync();
            }
            catch { }
        }
    }
}
