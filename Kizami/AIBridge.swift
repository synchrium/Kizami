//
//  AIBridge.swift
//  Kizami
//
//  Copyright (C) 2026  synchrium
//
//  AI と一緒に：MCP の入り口（`Kizami --mcp`、MCP.swift）からの頼みごとを、開いているチャートの画面へ渡して、返事を戻す。
//  やりとりは Mac の中だけの知らせ（DistributedNotificationCenter）。
//  どの窓か：会話のパネルから動かした Claude は、その窓の id（--window）を持っている。id が無いとき（ターミナルの Claude Code など）は、いちばん前の窓。
//  AI が直す前に、ファイルの今の中身を控えに残す（「AI の変更の前」）
//

import AppKit
import WebKit

enum AIBridge {
    static let request = Notification.Name("io.github.synchrium.Kizami.ai.request")
    static let reply = Notification.Name("io.github.synchrium.Kizami.ai.reply")

    private final class Weak { weak var c: ChartController?; init(_ c: ChartController) { self.c = c } }
    @MainActor private static var charts: [String: Weak] = [:]

    @MainActor static func register(_ c: ChartController) {
        charts = charts.filter { $0.value.c != nil }
        charts[c.chatID] = Weak(c)
    }

    @MainActor private static func target(_ id: String) -> ChartController? {
        if !id.isEmpty { return charts[id]?.c }
        let live = charts.values.compactMap(\.c)
        for w in NSApp.orderedWindows { if let c = live.first(where: { $0.webView.window === w }) { return c } }
        return live.first
    }

    @MainActor static func install() {
        DistributedNotificationCenter.default().addObserver(forName: request, object: nil, queue: .main) { note in
            guard let info = note.userInfo as? [String: String], let rid = info["rid"], let op = info["op"] else { return }
            let args = info["args"] ?? "{}", win = info["win"] ?? ""
            MainActor.assumeIsolated {
                // id つきの頼みは、その窓を持つ Kizami だけが答える（ほかの Kizami は黙る）
                guard let c = target(win) else { if win.isEmpty { post(rid, #"{"error":"No chart is open in Kizami. Ask the user to open one."}"#) }; return }
                Task { @MainActor in
                    if op == "edit" || op == "write" { c.backupBeforeAI() }
                    var result = "null"
                    do {
                        let r = try await c.webView.callAsyncJavaScript(
                            "return JSON.stringify(await aiRequest(op, JSON.parse(args)))",
                            arguments: ["op": op, "args": args], contentWorld: .page)
                        result = r as? String ?? "null"
                    } catch {
                        result = #"{"error":"Kizami could not run the request"}"#
                    }
                    post(rid, result)
                }
            }
        }
    }

    private static func post(_ rid: String, _ result: String) {
        DistributedNotificationCenter.default().postNotificationName(reply, object: nil, userInfo: ["rid": rid, "result": result], deliverImmediately: true)
    }
}
