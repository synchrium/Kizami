//
//  Chat.swift
//  Kizami
//
//  Copyright (C) 2026  synchrium
//
//  下の会話のパネル：この Mac の Claude Code（claude コマンド）を後ろで動かして、返事を少しずつ画面へ流す。窓ごとに 1 つ。
//  API キーは使わない（claude にログインしているアカウントのまま）。
//  Claude が使えるのは Kizami の MCP（この窓のチャートだけ）と Web の検索・読み込みだけ。
//  ファイル・シェルなどほかの道具は渡さない。
//

import AppKit
import WebKit

@MainActor final class Chat {
    weak var chart: ChartController?
    init(_ chart: ChartController) { self.chart = chart }

    private var proc: Process?
    private var buffer = Data()
    private var errTail = Data()
    private var sawResult = false
    /// 返事の終わり（result）。Claude Code が終わりきってから画面へ（それまで「送る」に戻さない＝次を送ると「まだ書いています」になるのを防ぐ）
    private var doneEvent: [String: Any]?
    private var stopped = false
    private var reply = ""   // 今の返事（控えのフォルダーの「AIとの会話」に残す）

    private static let systemPrompt = """
    You are the assistant in Kizami's chat panel, docked at the bottom of a Kizami window (a Gantt chart app). \
    The user is looking at the chart right above this chat, so "this", "the chart", "this task" refer to it. \
    Use the kizami tools: kizami_read before answering about the chart, kizami_guide once before your first change. \
    When the user asks for a change, make it with kizami_edit (small exact replacements) and then say in one or two lines what you changed. \
    If the request is unclear or would change a lot, ask first. Count working days with the chart's calendar (weekends, holidays). \
    Keep replies short and chat-sized, in the user's language. Markdown is fine. \
    Everything you write is shown to the user, including short notes between tool calls, so write all of it in the user's language. \
    You have no access to files or a shell, only this chart and web search.
    """

    // MARK: claude コマンドの場所（アプリから開くと PATH が短いので、よくある場所を順に見る）

    private static var cachedPath: String?
    static func claudePath() -> String? {
        if let p = cachedPath, FileManager.default.isExecutableFile(atPath: p) { return p }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = ["\(home)/.local/bin/claude", "\(home)/.claude/local/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
        if let p = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) { cachedPath = p; return p }
        // ログインシェルに聞く（nvm などで入れた場合）
        let sh = Process()
        sh.executableURL = URL(fileURLWithPath: "/bin/zsh")
        sh.arguments = ["-lc", "command -v claude"]
        let out = Pipe(); sh.standardOutput = out; sh.standardError = FileHandle.nullDevice
        guard (try? sh.run()) != nil else { return nil }
        sh.waitUntilExit()
        let p = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !p.isEmpty, FileManager.default.isExecutableFile(atPath: p) else { return nil }
        cachedPath = p
        return p
    }

    // MARK: 送る・止める

    var running: Bool { proc?.isRunning == true }

    func send(_ text: String, session: String?) -> String? {
        guard !running else { return "busy" }
        guard let claude = Self.claudePath() else { return "noclaude" }
        guard let exe = Bundle.main.executablePath, let win = chart?.chatID else { return "start" }

        let mcp: [String: Any] = ["mcpServers": ["kizami": ["command": exe, "args": ["--mcp", "--window", win]]]]
        let mcpJSON = String(decoding: (try? JSONSerialization.data(withJSONObject: mcp)) ?? Data(), as: UTF8.self)
        var args = ["-p", text,
                    "--output-format", "stream-json", "--verbose", "--include-partial-messages",
                    "--strict-mcp-config", "--mcp-config", mcpJSON,
                    "--tools", "WebSearch,WebFetch",
                    "--allowedTools", "mcp__kizami", "WebSearch", "WebFetch",
                    "--setting-sources", "",
                    "--append-system-prompt", Self.systemPrompt]
        if let s = session, !s.isEmpty, s.range(of: #"^[0-9a-fA-F-]{36}$"#, options: .regularExpression) != nil { args += ["--resume", s] }

        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Kizami/chat", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let p = Process()
        p.executableURL = URL(fileURLWithPath: claude)
        p.arguments = args
        p.currentDirectoryURL = dir
        var env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        env["PATH"] = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", env["PATH"] ?? "/usr/bin:/bin"].joined(separator: ":")
        p.environment = env
        p.standardInput = FileHandle.nullDevice
        let out = Pipe(), err = Pipe()
        p.standardOutput = out; p.standardError = err

        buffer = Data(); errTail = Data(); sawResult = false; stopped = false; doneEvent = nil; reply = ""
        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            Task { @MainActor in self?.take(d) }
        }
        err.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            Task { @MainActor in self?.addErr(d) }
        }
        p.terminationHandler = { [weak self] t in
            let code = t.terminationStatus
            out.fileHandleForReading.readabilityHandler = nil
            err.fileHandleForReading.readabilityHandler = nil
            let rest = out.fileHandleForReading.readDataToEndOfFile()
            Task { @MainActor in self?.finish(rest, code: code) }
        }
        do { try p.run() } catch { return "start" }
        proc = p
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH:mm"
        chart?.addTalk("\n## \(f.string(from: Date()))\n\n**\(kizamiLang == "ja" ? "あなた" : "You")**\n\n\(text)\n")
        return nil
    }

    func stop() {
        guard let p = proc, p.isRunning else { return }
        stopped = true
        p.interrupt()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { if p.isRunning { p.terminate() } }
    }

    // MARK: 返事を読む（1 行に 1 つの JSON）

    private func addErr(_ d: Data) { errTail = (errTail + d).suffix(4000) }

    private func take(_ d: Data) {
        guard !d.isEmpty else { return }
        buffer.append(d)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<nl]
            buffer.removeSubrange(buffer.startIndex...nl)
            handle(line)
        }
    }

    private func finish(_ rest: Data, code: Int32) {
        take(rest)
        if !buffer.isEmpty { handle(buffer); buffer = Data() }
        proc = nil
        if !reply.isEmpty { chart?.addTalk("\n**AI**\n\n\(reply.trimmingCharacters(in: .whitespacesAndNewlines))\n"); reply = "" }
        if stopped { emit(["k": "stopped"]); return }
        if let d = doneEvent { doneEvent = nil; emit(d); return }
        if !sawResult {
            let msg = String(decoding: errTail, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            emit(["k": "error", "text": msg.isEmpty ? "claude stopped (code \(code))" : String(msg.suffix(600))])
        }
    }

    private func handle(_ line: Data) {
        guard let j = try? JSONSerialization.jsonObject(with: line) as? [String: Any], let type = j["type"] as? String else { return }
        switch type {
        case "system":
            if j["subtype"] as? String == "init", let s = j["session_id"] as? String { emit(["k": "session", "id": s]) }
        case "stream_event":
            guard let e = j["event"] as? [String: Any], let et = e["type"] as? String else { return }
            if et == "content_block_start", let b = e["content_block"] as? [String: Any] {
                if b["type"] as? String == "tool_use" { emit(["k": "tool", "name": b["name"] as? String ?? ""]) }
                else if b["type"] as? String == "text" { if !reply.isEmpty { reply += "\n\n" }; emit(["k": "text"]) }
            } else if et == "content_block_delta", let dl = e["delta"] as? [String: Any], dl["type"] as? String == "text_delta", let t = dl["text"] as? String {
                reply += t
                emit(["k": "delta", "text": t])
            }
        case "result":
            sawResult = true
            var o: [String: Any] = ["k": "done", "session": j["session_id"] as? String ?? ""]
            if j["is_error"] as? Bool == true { o["error"] = j["result"] as? String ?? (j["subtype"] as? String ?? "error") }
            doneEvent = o
        default: break
        }
    }

    private func emit(_ o: [String: Any]) {
        guard let d = try? JSONSerialization.data(withJSONObject: o) else { return }
        chart?.run("chatEvent(\(String(decoding: d, as: UTF8.self)))")
    }
}
