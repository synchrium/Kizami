//
//  MCP.swift
//  Kizami
//
//  Copyright (C) 2026  synchrium
//
//  AI と一緒に：MCP（Model Context Protocol）の入り口。
//  会話のパネルが Claude Code に渡すほか、ターミナルの Claude Code などに `/Applications/Kizami.app/Contents/MacOS/Kizami --mcp` を登録しても使える
//  （そのときは、いちばん前の窓のチャート）。
//
//    標準入力・出力で JSON-RPC（1 行 1 つ）→ 動いている Kizami へ知らせ（AIBridge）→ 画面の aiRequest が答える
//
//  ・触れるのは開いているチャート 1 つだけ（ほかのファイルは読めない・書けない）
//  ・直すと、前の中身は控えに残り、⌘Z で戻せる
//

import AppKit
import Foundation

enum MCPServer {
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    /// 会話のパネルから動かしたときの窓の id（--window）
    static let window: String = {
        let a = CommandLine.arguments
        if let i = a.firstIndex(of: "--window"), i + 1 < a.count { return a[i + 1] }
        return ""
    }()

    static func run() {
        setvbuf(stdout, nil, _IOLBF, 0)
        DistributedNotificationCenter.default().addObserver(forName: AIBridge.reply, object: nil, queue: nil) { note in
            guard let info = note.userInfo as? [String: String], let rid = info["rid"] else { return }
            Waiter.shared.fulfill(rid, info["result"] ?? "null")
        }
        let work = DispatchQueue(label: "kizami.mcp")
        Thread {
            while let line = readLine(strippingNewline: true) {
                let l = line
                work.async { handle(l) }
            }
            work.async { exit(0) }
        }.start()
        RunLoop.main.run()
    }

    // MARK: JSON-RPC

    private static let outLock = NSLock()
    private static func send(_ obj: [String: Any]) {
        guard let d = try? JSONSerialization.data(withJSONObject: obj, options: [.withoutEscapingSlashes]) else { return }
        outLock.withLock {
            FileHandle.standardOutput.write(d)
            FileHandle.standardOutput.write(Data("\n".utf8))
        }
    }

    private static func handle(_ line: String) {
        guard !line.trimmingCharacters(in: .whitespaces).isEmpty,
              let d = line.data(using: .utf8),
              let msg = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else {
            send(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"]]); return
        }
        let method = msg["method"] as? String ?? ""
        guard let id = msg["id"] else { return }
        let params = msg["params"] as? [String: Any] ?? [:]
        func ok(_ r: [String: Any]) { send(["jsonrpc": "2.0", "id": id, "result": r]) }
        switch method {
        case "initialize":
            let asked = params["protocolVersion"] as? String
            ok([
                "protocolVersion": ["2025-06-18", "2025-03-26", "2024-11-05"].contains(asked ?? "") ? asked! : "2025-06-18",
                "capabilities": ["tools": [String: Any]()],
                "serverInfo": ["name": "kizami", "version": version],
                "instructions": instructions,
            ])
        case "ping": ok([:])
        case "tools/list": ok(["tools": tools])
        case "tools/call":
            ok(callTool(params["name"] as? String ?? "", params["arguments"] as? [String: Any] ?? [:]))
        default:
            send(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Method not found: \(method)"]])
        }
    }

    // MARK: 道具

    static let instructions = """
    Kizami is the user's Gantt chart app. You work on the one chart open in Kizami. \
    Call kizami_guide once to learn the file format and its rules, then kizami_read to see the chart (2-space indented JSON). \
    To change it, prefer kizami_edit with small exact text replacements on that JSON; use kizami_write only for big rewrites. \
    Changes appear in Kizami right away; the previous state is backed up and the user can press ⌘Z. \
    Keep ids stable, keep dates as YYYY-MM-DD, and fix any problems the result reports. Write in the user's language.
    """

    static let tools: [[String: Any]] = [
        tool("kizami_guide", "The file format of a Kizami chart and its rules (rows, bars, milestones, links, notes, frames, versions, calendar). Read once before editing.", [:], []),
        tool("kizami_read", "Read the open chart: title, today's date, the selected row, problems found, and the whole chart as 2-space indented JSON.", [:], []),
        tool("kizami_edit", "Change the open chart by replacing exact text in the JSON from kizami_read. Each old_text must appear exactly once. All edits are applied together, or none if any fails. Returns the number of changes and any problems found.",
             ["edits": ["type": "array", "description": "Replacements, applied in order",
                        "items": ["type": "object", "properties": ["old_text": prop("string", "Exact text to replace"), "new_text": prop("string", "Text to put in its place")], "required": ["old_text", "new_text"]]],
              "note": prop("string", "One short line for the user about the change (in the user's language)")], ["edits"]),
        tool("kizami_write", "Replace the whole open chart with new JSON (same format as kizami_read). Use only for large changes.",
             ["json": prop("string", "The whole chart as JSON"),
              "note": prop("string", "One short line for the user about the change (in the user's language)")], ["json"]),
    ]

    private static func tool(_ name: String, _ desc: String, _ props: [String: Any], _ required: [String]) -> [String: Any] {
        var schema: [String: Any] = ["type": "object", "properties": props]
        if !required.isEmpty { schema["required"] = required }
        return ["name": name, "description": desc, "inputSchema": schema]
    }
    private static func prop(_ type: String, _ desc: String) -> [String: Any] { ["type": type, "description": desc] }
    private static func fail(_ msg: String) -> [String: Any] { ["content": [["type": "text", "text": msg]], "isError": true] }
    private static func text(_ s: String) -> [String: Any] { ["content": [["type": "text", "text": s]]] }

    private static func callTool(_ name: String, _ a: [String: Any]) -> [String: Any] {
        let op: String
        var args: [String: Any] = [:]
        switch name {
        case "kizami_guide": op = "guide"
        case "kizami_read": op = "read"
        case "kizami_edit": op = "edit"; args = ["edits": a["edits"] ?? [], "note": a["note"] ?? ""]
        case "kizami_write": op = "write"; args = ["json": a["json"] ?? "", "note": a["note"] ?? ""]
        default: return fail("Unknown tool: \(name)")
        }
        guard let r = ask(op, args, timeout: 30) else { return fail("Kizami did not answer. Ask the user to open the chart in Kizami.") }
        if let e = r["error"] as? String { return fail(e) }
        switch op {
        case "guide": return text(r["text"] as? String ?? "")
        case "read":
            var head = "# \(r["title"] as? String ?? "")\nToday: \(r["today"] as? String ?? "")\n"
            if let s = r["selectedRow"] as? [String: Any] { head += "Selected row: \(s["name"] as? String ?? "") (index \(s["index"] ?? ""), id \(s["id"] as? String ?? ""))\n" }
            let probs = r["problems"] as? [String] ?? []
            head += probs.isEmpty ? "Problems: none\n" : "Problems:\n" + probs.map { "- \($0)" }.joined(separator: "\n") + "\n"
            return text(head + "\n```json\n" + (r["json"] as? String ?? "") + "\n```")
        default:
            let probs = r["problems"] as? [String] ?? []
            return text("Applied. Changes: \(r["changes"] ?? 0).\n" + (probs.isEmpty ? "Problems: none" : "Problems (please fix):\n" + probs.map { "- \($0)" }.joined(separator: "\n")))
        }
    }

    // MARK: アプリとのやりとり

    final class Waiter: @unchecked Sendable {
        static let shared = Waiter()
        private let lock = NSLock()
        private var sems: [String: DispatchSemaphore] = [:]
        private var results: [String: String] = [:]
        func start(_ rid: String) -> DispatchSemaphore { lock.withLock { let s = DispatchSemaphore(value: 0); sems[rid] = s; return s } }
        func fulfill(_ rid: String, _ r: String) { lock.withLock { guard let s = sems.removeValue(forKey: rid) else { return }; results[rid] = r; s.signal() } }
        func take(_ rid: String) -> String? { lock.withLock { sems.removeValue(forKey: rid); return results.removeValue(forKey: rid) } }
    }

    static func ask(_ op: String, _ args: [String: Any], timeout: Double) -> [String: Any]? {
        let rid = UUID().uuidString
        let argStr = String(decoding: (try? JSONSerialization.data(withJSONObject: args)) ?? Data("{}".utf8), as: UTF8.self)
        let sem = Waiter.shared.start(rid)
        let info = ["rid": rid, "op": op, "args": argStr, "win": window]
        DispatchQueue.main.async {
            DistributedNotificationCenter.default().postNotificationName(AIBridge.request, object: nil, userInfo: info, deliverImmediately: true)
        }
        _ = sem.wait(timeout: .now() + timeout)
        guard let s = Waiter.shared.take(rid), let d = s.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: d) as? [String: Any]
    }
}
