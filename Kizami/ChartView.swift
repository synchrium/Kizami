//
//  ChartView.swift
//  Kizami
//
//  Copyright (C) 2026  synchrium
//
//  index.html を載せた WKWebView と、画面とのやりとり。
//  開いたとき：ganttLoad(json) で中身を渡す。画面で変えたら changed で JSON が来るので書類に入れる（書類が「編集済み」になり自動保存）。
//  PDF：画面を「書き出しの形」（線のある期間だけ・白地・見出しつき）にして、その大きさのまま 1 枚の PDF にする
//

import SwiftUI
import WebKit
import UniformTypeIdentifiers

@MainActor
final class ChartController: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    let webView: WKWebView
    var onChange: ((String) -> Void)?
    /// 画面が最後に送ってきた中身（＝ Kizami が知っている中身）。ほかのアプリの書き換えかどうかはこれと比べる
    var lastKnown: String?
    var initialJSON: String?
    var fileURL: URL?
    private var loaded = false

    override init() {
        let cfg = WKWebViewConfiguration()
        cfg.preferences.setValue(true, forKey: "developerExtrasEnabled")
        cfg.userContentController.addUserScript(WKUserScript(source: "window.GANTT_APP = true;", injectionTime: .atDocumentStart, forMainFrameOnly: true))
        cfg.userContentController.addUserScript(WKUserScript(source: "window.KIZAMI_LANG = '\(kizamiLang)'; window.KIZAMI_VERSION = '\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?")'; window.KIZAMI_EDITION = '\(kizamiEdition)';", injectionTime: .atDocumentStart, forMainFrameOnly: true))
        // アプリ全体の設定（会社カレンダーなど）。全部の窓で同じ
        let appSet = UserDefaults.standard.string(forKey: "appSettings") ?? "null"
        cfg.userContentController.addUserScript(WKUserScript(source: "window.GANTT_APPSET = \(appSet);", injectionTime: .atDocumentStart, forMainFrameOnly: true))
        webView = GanttWebView(frame: .zero, configuration: cfg)
        super.init()
        (webView as? GanttWebView)?.controller = self
        cfg.userContentController.add(self, name: "gantt")
        webView.navigationDelegate = self
        webView.setValue(false, forKey: "drawsBackground")
        // ほかの窓でアプリ全体の設定を変えたら、この窓にも
        NotificationCenter.default.addObserver(forName: .appSettingsChanged, object: nil, queue: .main) { [weak self] n in
            guard let self, (n.object as AnyObject?) !== self, let j = n.userInfo?["json"] as? String else { return }
            MainActor.assumeIsolated { self.webView.evaluateJavaScript("applyAppSet(\(self.jsString(j)))") }
        }
        if let url = Bundle.main.url(forResource: "index", withExtension: "html") {
            webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard !loaded else { return }
        loaded = true
        let arg = initialJSON.map { jsString($0) } ?? "null"
        webView.evaluateJavaScript("ganttLoad(\(arg))")
        // 開いてすぐキー（⌘^・⌘Z など）が画面に届くように
        webView.window?.makeFirstResponder(webView)
    }

    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let m = message.body as? [String: Any], let op = m["op"] as? String else { return }
        switch op {
        case "changed":
            if let j = m["json"] as? String { backupBeforeChange(); lastKnown = j; onChange?(j) }
        case "editing":
            (webView as? GanttWebView)?.editing = m["on"] as? Bool ?? false
        case "pdf":
            exportPDF()
        case "appSettings":
            if let j = m["json"] as? String, (try? JSONSerialization.jsonObject(with: Data(j.utf8))) != nil {
                UserDefaults.standard.set(j, forKey: "appSettings")
                NotificationCenter.default.post(name: .appSettingsChanged, object: self, userInfo: ["json": j])
            }
        case "zoom":
            if let z = m["value"] as? Double, z >= 0.3, z <= 3 { webView.pageZoom = CGFloat(z) }
        case "theme":
            let t = m["value"] as? String ?? "auto"
            UserDefaults.standard.set(t, forKey: "theme")
            applyTheme(t)
        case "log":
            if let url = fileURL { KizamiBackups.log(url, line: m["line"] as? String ?? "", check: m["check"] as? String) }
        case "listBackups":
            let names = fileURL.map { KizamiBackups.list($0) } ?? []
            let arr = names.map { ["name": $0] }
            if let d = try? JSONSerialization.data(withJSONObject: arr), let j = String(data: d, encoding: .utf8) { run("backupsListed(\(j))") }
        case "readBackup":
            if let url = fileURL, let n = m["name"] as? String, let t = KizamiBackups.read(url, n) {
                run("backupLoaded(\(jsString(n)), \(jsString(m["act"] as? String ?? "cmp")), \(jsString(t)))")
            }
        case "saveFile":
            saveText(name: m["name"] as? String ?? "calendar.kizamical", text: m["text"] as? String ?? "")
        case "openFile":
            openText()
        case "cmd":   // はじめかたの「ファイルを開く…」
            if m["name"] as? String == "open" { NSDocumentController.shared.openDocument(nil) }
        default: break
        }
    }

    func run(_ js: String) { webView.evaluateJavaScript(js) }

    /// 外で書き換えられた中身を画面に。前の中身は控えに残す（⌘Z でも戻せる）
    func externalChange(_ j: String?) {
        guard let j, j != lastKnown else { return }
        if let url = fileURL, let old = lastKnown { report(KizamiBackups.keepText(url, old, why: kizamiLang == "ja" ? "外から変更の前" : "before_outside_change")) }
        lastKnown = j
        run("ganttReload(\(jsString(j)))")
    }

    /// Mac は自動で保存されるので、変え始めたとき（とその後 10 分おき）に、ディスクの今の中身を控えに残す
    private var lastBackup = Date.distantPast
    private func backupBeforeChange() {
        guard let url = fileURL, Date().timeIntervalSince(lastBackup) > 600 else { return }
        lastBackup = Date()
        report(KizamiBackups.keep(url, why: kizamiLang == "ja" ? "保存" : "save"))
    }

    /// 控えを作った・同じなので作らなかった、を画面の記録へ
    private func report(_ r: (made: String?, same: String?)) {
        guard r.made != nil || r.same != nil else { return }
        run("kzBackup(\(r.made.map(jsString) ?? "null"), \(r.same.map(jsString) ?? "null"))")
    }

    /// カレンダーの書き出し（画面から頼まれる）
    private func saveText(name: String, text: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        if let dir = fileURL?.deletingLastPathComponent() { panel.directoryURL = dir }   // 開いているファイルと同じフォルダーから
        guard let window = webView.window else { return }
        panel.beginSheetModal(for: window) { r in
            guard r == .OK, let url = panel.url else { return }
            try? Data(text.utf8).write(to: url, options: .atomic)
        }
    }

    /// カレンダーの読み込み（.kizamical か CSV。Excel の CSV は Shift_JIS のことが多い）
    private func openText() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        guard let window = webView.window else { return }
        panel.beginSheetModal(for: window) { [weak self] r in
            guard let self, r == .OK, let url = panel.url, let data = try? Data(contentsOf: url) else { return }
            guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .shiftJIS) else { return }
            let t = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
            self.webView.evaluateJavaScript("calendarFileLoaded(\(jsString(t)), \(jsString(url.lastPathComponent)))")
        }
    }

    /// チャート全体を 1 枚の PDF に（大きさは中身のまま）
    /// チャート全体を 1 枚の PDF に（大きさは中身のまま）。見えない 2 枚目の画面で作るので、今の画面はちらつかない
    private var job: ExportJob?
    func exportPDF() {
        guard job == nil else { return }
        webView.evaluateJavaScript("JSON.stringify(exportState())") { [weak self] r, _ in
            guard let self, let st = r as? String else { return }
            let j = ExportJob(state: st) { [weak self] pdf, title in
                guard let self else { return }
                self.job = nil
                if let pdf { self.save(pdf: pdf, name: title) }
            }
            self.job = j
            j.start()
        }
    }

    private func save(pdf: Data, name: String) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        panel.nameFieldStringValue = "\(name.replacingOccurrences(of: "/", with: "-")) \(f.string(from: Date())).pdf"
        if let dir = fileURL?.deletingLastPathComponent() { panel.directoryURL = dir }
        guard let win = webView.window else { return }
        panel.beginSheetModal(for: win) { resp in
            guard resp == .OK, let url = panel.url else { return }
            do {
                try pdf.write(to: url)
                NSWorkspace.shared.open(url)   // すぐ見て確かめられるように
            } catch {
                NSAlert(error: error).beginSheetModal(for: win)
            }
        }
    }

    func jsString(_ s: String) -> String {
        let d = try? JSONSerialization.data(withJSONObject: [s])
        let a = d.flatMap { String(data: $0, encoding: .utf8) } ?? "[\"\"]"
        return String(a.dropFirst().dropLast())   // ["…"] → "…"
    }
}

extension Notification.Name { static let appSettingsChanged = Notification.Name("appSettingsChanged") }

/// 外観（Mac に合わせる・ライト・ダーク）。窓の枠も画面も一緒に変わる
@MainActor func applyTheme(_ t: String) {
    NSApp.appearance = t == "light" ? NSAppearance(named: .aqua) : t == "dark" ? NSAppearance(named: .darkAqua) : nil
}

/// 文字を書いていないときの Space はここで受けて画面に伝える。
/// WKWebView に渡すとキー入力のたびにカーソルが隠れるので、押しっぱなしの手のひらが点滅する
final class GanttWebView: WKWebView {
    weak var controller: ChartController?
    var editing = false
    private var spaceHeld = false

    private func isPlainSpace(_ e: NSEvent) -> Bool {
        e.keyCode == 49 && e.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
    }
    override func keyDown(with e: NSEvent) {
        if isPlainSpace(e) && (!editing || spaceHeld) {
            if !e.isARepeat && !spaceHeld { spaceHeld = true; controller?.run("spaceKey(true)") }
            return
        }
        super.keyDown(with: e)
    }
    override func keyUp(with e: NSEvent) {
        if e.keyCode == 49 && spaceHeld {
            spaceHeld = false; controller?.run("spaceKey(false)")
            return
        }
        super.keyUp(with: e)
    }
}

/// 書き出し用の見えない画面：今の状態を受け取って書き出しの形にし、その大きさの 1 枚の PDF を作る
@MainActor
final class ExportJob: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    private let state: String
    private let done: (Data?, String) -> Void
    private var wv: WKWebView?
    init(state: String, done: @escaping (Data?, String) -> Void) { self.state = state; self.done = done }

    func start() {
        let cfg = WKWebViewConfiguration()
        cfg.userContentController.addUserScript(WKUserScript(source: "window.GANTT_APP = true;", injectionTime: .atDocumentStart, forMainFrameOnly: true))
        cfg.userContentController.addUserScript(WKUserScript(source: "window.KIZAMI_LANG = '\(kizamiLang)'; window.KIZAMI_VERSION = '\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?")'; window.KIZAMI_EDITION = '\(kizamiEdition)';", injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let appSet = UserDefaults.standard.string(forKey: "appSettings") ?? "null"
        cfg.userContentController.addUserScript(WKUserScript(source: "window.GANTT_APPSET = \(appSet);", injectionTime: .atDocumentStart, forMainFrameOnly: true))
        cfg.userContentController.add(self, name: "gantt")   // 書き出しの画面からの知らせは捨てる
        let wv = WKWebView(frame: NSRect(x: 0, y: 0, width: 1600, height: 1000), configuration: cfg)
        wv.appearance = NSAppearance(named: .aqua)
        wv.navigationDelegate = self
        self.wv = wv
        guard let url = Bundle.main.url(forResource: "index", withExtension: "html") else { finish(nil, ""); return }
        wv.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
    }

    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {}

    func webView(_ w: WKWebView, didFinish navigation: WKNavigation!) {
        let js = "JSON.stringify(exportFrom(\(state)))"
        w.evaluateJavaScript(js) { [weak self] r, _ in
            guard let self else { return }
            guard let s = r as? String, let o = try? JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any],
                  let ww = o["w"] as? Double, let hh = o["h"] as? Double else { self.finish(nil, ""); return }
            let title = (o["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Kizami"
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                let c = WKPDFConfiguration()
                c.rect = CGRect(x: 0, y: 0, width: ww, height: hh)
                w.createPDF(configuration: c) { res in
                    if case .success(let pdf) = res { self.finish(pdf, title) } else { self.finish(nil, title) }
                }
            }
        }
    }

    private func finish(_ pdf: Data?, _ title: String) {
        wv?.configuration.userContentController.removeScriptMessageHandler(forName: "gantt")
        wv = nil
        done(pdf, title)
    }
}

struct ChartView: View {
    @Binding var document: ChartDocument
    let fileURL: URL?
    @State private var controller = ChartController()

    var body: some View {
        WebViewBox(webView: controller.webView)
            .ignoresSafeArea(.container, edges: .bottom)
            .focusedSceneValue(\.chart, controller)
            .onAppear {
                controller.initialJSON = document.json
                controller.lastKnown = document.json
                controller.fileURL = fileURL
                let doc = $document
                controller.onChange = { j in if doc.wrappedValue.json != j { doc.wrappedValue.json = j } }
            }
            .onChange(of: fileURL) { _, u in controller.fileURL = u }
            // ほかのアプリ（AI など）がファイルを書き換えると、macOS が書類を読み直して json が変わる → 画面にも読み込み直す
            .onChange(of: document.json) { _, j in controller.externalChange(j) }
    }
}

struct WebViewBox: NSViewRepresentable {
    let webView: WKWebView
    func makeNSView(context: Context) -> WKWebView { webView }
    func updateNSView(_ v: WKWebView, context: Context) {}
}

/// 画面の言語（アプリの言語。日本語でなければ英語）
let kizamiLang = (Bundle.main.preferredLocalizations.first ?? "ja").hasPrefix("ja") ? "ja" : "en"

/// 控え：ファイルのとなりの「Kizami の控え/＜ファイル名＞/」に日時つきで残す。
/// 整理：今日のものは全部、30 日までは 1 日 1 つ（その日の最後）、それより古いものは消す。消すのはこの形の名前のファイルだけ（Windows 版と同じ）
enum KizamiBackups {
    static var folderName: String { kizamiLang == "ja" ? "Kizami の控え" : "Kizami Backups" }

    static let nameRE = try! NSRegularExpression(pattern: #"^\d{4}-\d{2}-\d{2}_\d{6}_[^/]+\.kizami$"#)
    static func dir(_ url: URL) -> URL { url.deletingLastPathComponent().appendingPathComponent(folderName).appendingPathComponent(url.deletingPathExtension().lastPathComponent) }

    @discardableResult
    static func keep(_ url: URL, why: String) -> (made: String?, same: String?) {
        guard let d = try? Data(contentsOf: url), let s = String(data: d, encoding: .utf8) else { return (nil, nil) }
        return keepText(url, s, why: why)
    }

    /// 中身（text）を url の控えとして残す。直前の控えと中身が同じなら作らない。戻り値：(作った控え, 同じだった直前の控え)
    @discardableResult
    static func keepText(_ url: URL, _ text: String, why: String) -> (made: String?, same: String?) {
        let fm = FileManager.default
        guard !text.isEmpty else { return (nil, nil) }
        let dir = dir(url)
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            if let last = list(url).first, let old = try? String(contentsOf: dir.appendingPathComponent(last), encoding: .utf8), old == text { return (nil, last) }
            let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd_HHmmss"
            let name = "\(f.string(from: Date()))_\(why).kizami"
            let dst = dir.appendingPathComponent(name)
            guard !fm.fileExists(atPath: dst.path) else { return (nil, name) }
            try Data(text.utf8).write(to: dst)
            prune(dir)
            return (name, nil)
        } catch { return (nil, nil) }
    }

    /// 控えの名前（新しい順）
    static func list(_ url: URL) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir(url).path)) ?? []
        return names.filter { nameRE.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil }.sorted(by: >)
    }

    /// 控えの中身（一覧にある名前だけ）
    static func read(_ url: URL, _ name: String) -> String? {
        guard list(url).contains(name) else { return nil }
        return try? String(contentsOf: dir(url).appendingPathComponent(name), encoding: .utf8)
    }

    /// 記録.log に 1 件足す（大きくなったら古い半分を捨てる）。check があれば 検査結果.txt を書き直す
    static func log(_ url: URL, line: String, check: String?) {
        let fm = FileManager.default, d = dir(url)
        try? fm.createDirectory(at: d, withIntermediateDirectories: true)
        let f = d.appendingPathComponent(kizamiLang == "ja" ? "記録.log" : "log.txt")
        let add = Data((line + "\n").utf8)
        if let h = try? FileHandle(forWritingTo: f) { h.seekToEndOfFile(); h.write(add); try? h.close() } else { try? add.write(to: f) }
        if let a = try? fm.attributesOfItem(atPath: f.path), let size = a[.size] as? Int, size > 512 * 1024, let all = try? String(contentsOf: f, encoding: .utf8) {
            let half = all.index(all.startIndex, offsetBy: all.count / 2)
            if let nl = all[half...].firstIndex(of: "\n") { try? String(all[all.index(after: nl)...]).write(to: f, atomically: true, encoding: .utf8) }
        }
        if let check {
            let head = kizamiLang == "ja" ? "ファイル：\(url.lastPathComponent)\n" : "File: \(url.lastPathComponent)\n"
            try? (head + check).write(to: d.appendingPathComponent(kizamiLang == "ja" ? "検査結果.txt" : "check.txt"), atomically: true, encoding: .utf8)
        }
    }

    private static func prune(_ dir: URL) {
        let fm = FileManager.default
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd_HHmmss"
        let re = try! NSRegularExpression(pattern: #"^(\d{4}-\d{2}-\d{2}_\d{6})_[^/]+\.kizami$"#)
        let cal = Calendar.current, today = cal.startOfDay(for: Date())
        var list: [(URL, Date)] = []
        for u in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] {
            let n = u.lastPathComponent
            guard let m = re.firstMatch(in: n, range: NSRange(n.startIndex..., in: n)), let r = Range(m.range(at: 1), in: n), let at = f.date(from: String(n[r])) else { continue }
            list.append((u, at))
        }
        let old = Dictionary(grouping: list.filter { $0.1 < today }) { cal.startOfDay(for: $0.1) }
        for (day, items) in old {
            let days = cal.dateComponents([.day], from: day, to: today).day ?? 999
            let keep = days <= 30 ? items.max { $0.1 < $1.1 }?.0 : nil
            for (u, _) in items where u != keep { try? fm.removeItem(at: u) }
        }
    }
}

/// 無料版・Pro 版。KIZAMI_FREE を付けてビルドすると無料版（GitHub で配る版）、付けなければ Pro
#if KIZAMI_FREE
let kizamiEdition = "free"
#else
let kizamiEdition = "pro"
#endif
