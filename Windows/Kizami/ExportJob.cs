//
//  ExportJob.cs
//  Kizami（Windows）
//
//  Copyright (C) 2026  synchrium
//
//  PDF の書き出し：画面の外に置いた見えない窓で index.html を開き、今の状態（exportState）を渡して書き出しの形にし、
//  その大きさをそのまま紙の大きさにして 1 枚の PDF にする（用紙に合わせて分けない・縮めない）。今の画面には触らないのでちらつかない
//

using System.Text.Json;
using System.Text.Json.Nodes;
using System.Windows;
using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.Wpf;

namespace Kizami.App;

public sealed class ExportJob(string state, string path)
{
    public async Task<bool> Run()
    {
        var view = new WebView2();
        var win = new Window
        {
            Width = 1600, Height = 1000, Left = -32000, Top = -32000,
            WindowStyle = WindowStyle.None, ShowInTaskbar = false, ShowActivated = false, Content = view,
        };
        try
        {
            win.Show();
            await view.EnsureCoreWebView2Async(await ChartWindow.Env);
            var core = view.CoreWebView2;
            await core.AddScriptToExecuteOnDocumentCreatedAsync(ChartWindow.Shim);
            await core.AddScriptToExecuteOnDocumentCreatedAsync($"window.KIZAMI_LANG = '{App.Lang}'; window.KIZAMI_REGION = '{App.Region}';");
            await core.AddScriptToExecuteOnDocumentCreatedAsync($"window.GANTT_APPSET = {ChartWindow.AppSetJson()};");
            ChartWindow.ServeResources(core);
            var loaded = new TaskCompletionSource<bool>();
            core.NavigationCompleted += (_, e) => loaded.TrySetResult(e.IsSuccess);
            core.Navigate($"{ChartWindow.Host}/index.html");
            if (!await loaded.Task) return false;

            var r = await core.ExecuteScriptAsync($"JSON.stringify(exportFrom({state}))");
            var o = JsonNode.Parse(JsonSerializer.Deserialize<string>(r) ?? "{}") as JsonObject;
            var w = o?["w"]?.GetValue<double>() ?? 0; var h = o?["h"]?.GetValue<double>() ?? 0;
            if (w <= 0 || h <= 0) return false;
            await Task.Delay(150);   // 書き出しの形が描かれるのを待つ

            var ps = core.Environment.CreatePrintSettings();
            ps.Orientation = CoreWebView2PrintOrientation.Portrait;
            ps.PageWidth = (w + 2) / 96.0;    // インチ（CSS の 96px＝1 インチ）
            ps.PageHeight = (h + 2) / 96.0;
            ps.MarginTop = ps.MarginBottom = ps.MarginLeft = ps.MarginRight = 0;
            ps.ScaleFactor = 1;
            ps.ShouldPrintBackgrounds = true;
            ps.ShouldPrintHeaderAndFooter = false;
            ps.ShouldPrintSelectionOnly = false;
            return await core.PrintToPdfAsync(path, ps);
        }
        catch { return false; }
        finally { win.Close(); }
    }
}
