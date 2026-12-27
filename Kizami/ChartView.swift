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
import CryptoKit

@MainActor
final class ChartController: NSObject, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate {
    let webView: WKWebView
    var onChange: ((String) -> Void)?
    /// 画面が最後に送ってきた中身（＝ Kizami が知っている中身）。ほかのアプリの書き換えかどうかはこれと比べる
    var lastKnown: String?
    var initialJSON: String?
    var fileURL: URL?
    private var loaded = false
    /// 会話のパネル：この窓の id（AI の頼みごとがどの窓あてか）と、Claude Code を動かす係
    let chatID = UUID().uuidString
    lazy var chat = Chat(self)

    override init() {
        let cfg = WKWebViewConfiguration()
        cfg.preferences.setValue(true, forKey: "developerExtrasEnabled")
        cfg.userContentController.addUserScript(WKUserScript(source: "window.GANTT_APP = true;", injectionTime: .atDocumentStart, forMainFrameOnly: true))
        cfg.userContentController.addUserScript(WKUserScript(source: "window.KIZAMI_LANG = '\(kizamiLang)'; window.KIZAMI_REGION = '\(kizamiRegion)'; window.KIZAMI_VERSION = '\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?")'; window.KIZAMI_EDITION = '\(kizamiEdition)';", injectionTime: .atDocumentStart, forMainFrameOnly: true))
        // アプリ全体の設定（稼働カレンダーなど）。全部の窓で同じ
        let appSet = UserDefaults.standard.string(forKey: "appSettings") ?? "null"
        cfg.userContentController.addUserScript(WKUserScript(source: "window.GANTT_APPSET = \(appSet);", injectionTime: .atDocumentStart, forMainFrameOnly: true))
        cfg.userContentController.addUserScript(WKUserScript(source: "window.KIZAMI_CHAT = \(Chat.claudePath() != nil);", injectionTime: .atDocumentStart, forMainFrameOnly: true))
        webView = GanttWebView(frame: .zero, configuration: cfg)
        super.init()
        AIBridge.register(self)
        (webView as? GanttWebView)?.controller = self
        cfg.userContentController.add(self, name: "gantt")
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.setValue(false, forKey: "drawsBackground")
        // アプリを終わるときも、そのときの中身を控えに
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.closing() }
        }
        // 控えの場所を変えたら、どの窓にも知らせる
        NotificationCenter.default.addObserver(forName: .backupRootChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.tellBackupDir() }
        }
        // ほかの窓でアプリ全体の設定を変えたら、この窓にも
        NotificationCenter.default.addObserver(forName: .appSettingsChanged, object: nil, queue: .main) { [weak self] n in
            guard let self, (n.object as AnyObject?) !== self, let j = n.userInfo?["json"] as? String else { return }
            MainActor.assumeIsolated { self.webView.evaluateJavaScript("applyAppSet(\(self.jsString(j)))") }
        }
        if let url = Bundle.main.url(forResource: "index", withExtension: "html") {
            webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        }
    }

    // 画面の confirm()・alert()。受け取らないと何も出ず、confirm は「キャンセル」扱いになる
    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor (Bool) -> Void) {
        let a = NSAlert(); a.messageText = message
        a.addButton(withTitle: "OK"); a.addButton(withTitle: kizamiLang == "ja" ? "キャンセル" : "Cancel")
        show(a) { completionHandler($0 == .alertFirstButtonReturn) }
    }
    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor () -> Void) {
        let a = NSAlert(); a.messageText = message; a.addButton(withTitle: "OK")
        show(a) { _ in completionHandler() }
    }
    private func show(_ a: NSAlert, _ done: @escaping @MainActor (NSApplication.ModalResponse) -> Void) {
        if let w = webView.window, w.attachedSheet == nil { a.beginSheetModal(for: w) { r in done(r) } } else { done(a.runModal()) }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard !loaded else { return }
        loaded = true
        let arg = initialJSON.map { jsString($0) } ?? "null"
        webView.evaluateJavaScript("ganttLoad(\(arg))")
        opened()
        // 開いてすぐキー（⌘^・⌘Z など）が画面に届くように
        webView.window?.makeFirstResponder(webView)
    }

    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let m = message.body as? [String: Any], let op = m["op"] as? String else { return }
        switch op {
        case "changed":
            if let j = m["json"] as? String {
                backupBeforeChange()
                if let url = fileURL { KizamiBackups.remember(url, j) }
                lastKnown = j; onChange?(j)
            }
        case "backupInfo":   // 設定の「控え」
            tellBackupDir()
        case "backupOpen":
            openBackupFolder()
        case "backupChange":
            changeBackupFolder()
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
        case "chatSend":
            if let err = chat.send(m["text"] as? String ?? "", session: m["session"] as? String) {
                run("chatEvent({k: 'error', text: \(jsString(err))})")
            }
        case "chatStop":
            chat.stop()
        case "chatCheck":   // はじめての準備の「もう一度さがす」
            run("chatChecked(\(Chat.claudePath() != nil))")
        case "openURL":
            if let s = m["url"] as? String, let u = URL(string: s), ["http", "https"].contains(u.scheme ?? "") { NSWorkspace.shared.open(u) }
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

    /// AI（会話のパネル・MCP）が直す前に、今の中身を控えに残す
    func backupBeforeAI() {
        guard let url = fileURL, let cur = lastKnown else { return }
        report(KizamiBackups.keepText(url, cur, why: kizamiLang == "ja" ? "AIの変更の前" : "before_AI_change"))
    }

    /// Mac は自動で保存されるので、変え始めたとき（とその後 10 分おき）に、ディスクの今の中身を控えに残す
    private var lastBackup = Date.distantPast
    private func backupBeforeChange() {
        guard let url = fileURL, Date().timeIntervalSince(lastBackup) > 600 else { return }
        lastBackup = Date()
        report(KizamiBackups.keep(url, why: kizamiLang == "ja" ? "保存の前" : "before_save"))
    }

    // MARK: 控えの場所と AI との会話

    /// 開いた直後：そのときの中身も控えに（ほかの人から来たファイルで上書きされても、前の版が残るように）
    private func opened() {
        if let url = fileURL, let j = initialJSON {
            KizamiBackups.remember(url, j)
            report(KizamiBackups.keepText(url, j, why: kizamiLang == "ja" ? "開いたとき" : "opened"))
        }
        tellBackupDir()
    }

    /// 閉じるとき：最後の中身を控えに（Mac は自動で保存されるので、「保存の後」の代わり）
    func closing() {
        if let url = fileURL, let j = lastKnown { KizamiBackups.keepText(url, j, why: kizamiLang == "ja" ? "閉じるとき" : "closed") }
    }

    /// 保存した・名前を変えたとき
    func fileChanged(_ url: URL?) {
        fileURL = url
        if let url, let j = lastKnown { KizamiBackups.remember(url, j) }
        flushTalk()
        tellBackupDir()
    }

    /// AI 向けの説明に書く場所と、設定に出す場所を画面に知らせる
    func tellBackupDir() {
        guard loaded else { return }
        let dir = fileURL.map { KizamiBackups.dir($0).path }
            ?? KizamiBackups.root.appendingPathComponent(kizamiLang == "ja" ? "＜ファイル名＞_＜目印＞" : "<file name>_<mark>").path
        run("window.KIZAMI_BACKUP_DIR = \(jsString(dir)); backupInfo(\(jsString(KizamiBackups.root.path)))")
    }

    /// まだ書けていない会話（チャートを保存するまでは置き場所が決まらない）
    private var talk = ""
    func addTalk(_ text: String) { talk += text; flushTalk() }
    private func flushTalk() {
        if let url = fileURL, !talk.isEmpty, KizamiBackups.appendTalk(url, talk) { talk = "" }
    }

    func openBackupFolder() {
        var dir = KizamiBackups.root
        if let url = fileURL, FileManager.default.fileExists(atPath: KizamiBackups.dir(url).path) { dir = KizamiBackups.dir(url) }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(dir)
    }

    private func changeBackupFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.message = kizamiLang == "ja" ? "控えを置く場所を選んでください（中に「Kizami の控え」を作ります）" : "Choose where to keep backups (a “Kizami Backups” folder is made inside)"
        guard let window = webView.window else { return }
        // 設定の画面の上に出す
        panel.beginSheetModal(for: window) { r in
            guard r == .OK, let chosen = panel.url else { return }
            let root = chosen.lastPathComponent == KizamiBackups.folderName ? chosen : chosen.appendingPathComponent(KizamiBackups.folderName)
            UserDefaults.standard.set(root.path == KizamiBackups.defaultRoot.path ? "" : root.path, forKey: "backupRoot")
            NotificationCenter.default.post(name: .backupRootChanged, object: nil)
            let a = NSAlert()
            a.messageText = kizamiLang == "ja" ? "これからの控えは、ここに作ります" : "New backups will be kept here"
            a.informativeText = kizamiLang == "ja"
                ? "\(root.path)\n\n今までの控えは前の場所に残ります（移しません）。\nAI に控えを見てもらっている場合は、「AI 向けの説明」を書き出し直して、新しいフォルダーを見る許可を出してください。"
                : "\(root.path)\n\nEarlier backups stay where they were.\nIf an AI reads your backups, export the Guide for AI again and let it access the new folder."
            DispatchQueue.main.async { a.beginSheetModal(for: window) }
        }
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

extension Notification.Name {
    static let appSettingsChanged = Notification.Name("appSettingsChanged")
    static let backupRootChanged = Notification.Name("backupRootChanged")
}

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

    // .kizami を窓に落としたら開く（ほかのものは今までどおり）
    private func charts(_ info: NSDraggingInfo) -> [URL] {
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return urls.filter { $0.pathExtension.lowercased() == "kizami" }
    }
    override func draggingEntered(_ info: NSDraggingInfo) -> NSDragOperation { charts(info).isEmpty ? super.draggingEntered(info) : .copy }
    override func draggingUpdated(_ info: NSDraggingInfo) -> NSDragOperation { charts(info).isEmpty ? super.draggingUpdated(info) : .copy }
    override func prepareForDragOperation(_ info: NSDraggingInfo) -> Bool { charts(info).isEmpty ? super.prepareForDragOperation(info) : true }
    override func performDragOperation(_ info: NSDraggingInfo) -> Bool {
        let urls = charts(info)
        guard !urls.isEmpty else { return super.performDragOperation(info) }
        for url in urls { NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, _ in } }
        return true
    }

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
        cfg.userContentController.addUserScript(WKUserScript(source: "window.KIZAMI_LANG = '\(kizamiLang)'; window.KIZAMI_REGION = '\(kizamiRegion)'; window.KIZAMI_VERSION = '\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?")'; window.KIZAMI_EDITION = '\(kizamiEdition)';", injectionTime: .atDocumentStart, forMainFrameOnly: true))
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
            .onChange(of: fileURL) { _, u in controller.fileChanged(u) }
            .onDisappear { controller.closing() }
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
/// Mac の「地域」（"JP" など。新しいファイルの祝日の最初の値に使う。言語とは別）
let kizamiRegion = Locale.current.region?.identifier ?? ""

/// 控え：「書類/Kizami の控え/＜ファイル名＞_＜目印＞/」に日時つきで残す（場所は変えられる）。Windows 版の Backups.cs と同じ。
/// 目印はファイルの中の docId から作る。同じ名前の別のファイルは混ざらず、名前を変えたり移したりしても控えがついてくる。
/// 前の版がファイルのとなりに作った「Kizami の控え/」は、動かさず・消さず、一覧に出すだけ。AI との会話も同じフォルダーに残す。
/// 整理：今日のものは全部、30 日までは 1 日 1 つ（その日の最後）、それより古いものは消す。消すのはこの形の名前のファイルだけ
@MainActor
enum KizamiBackups {
    static var folderName: String { kizamiLang == "ja" ? "Kizami の控え" : "Kizami Backups" }
    static var defaultRoot: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent(folderName) }
    static var root: URL {
        if let s = UserDefaults.standard.string(forKey: "backupRoot"), !s.isEmpty { return URL(fileURLWithPath: s, isDirectory: true) }
        return defaultRoot
    }
    private static var sourceName: String { kizamiLang == "ja" ? "元のファイル.txt" : "source.txt" }
    private static var ids: [String: String] = [:]

    static let nameRE = try! NSRegularExpression(pattern: #"^\d{4}-\d{2}-\d{2}_\d{6}_[^/]+\.kizami$"#)

    /// 開いた・保存する中身の docId を覚える（控えのフォルダーを決めるため）
    static func remember(_ url: URL, _ json: String) {
        if let o = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any], let id = o["docId"] as? String, !id.isEmpty { ids[url.path] = id }
    }

    /// このファイルの控えのフォルダー。名前や目印が変わっていたら、前のフォルダーの名前を直して引き継ぐ
    static func dir(_ url: URL) -> URL {
        if ids[url.path] == nil, let s = try? String(contentsOf: url, encoding: .utf8) { remember(url, s) }
        // docId の無い前の版のファイルは、場所を目印にする
        let id = ids[url.path] ?? url.path.lowercased()
        let mark = SHA256.hash(data: Data(id.utf8)).prefix(3).map { String(format: "%02x", $0) }.joined()
        let fm = FileManager.default
        let dir = root.appendingPathComponent("\(url.deletingPathExtension().lastPathComponent)_\(mark)")
        guard !fm.fileExists(atPath: dir.path), let names = try? fm.contentsOfDirectory(atPath: root.path) else { return dir }
        let others = names.compactMap { n -> (dir: URL, source: String)? in
            let d = root.appendingPathComponent(n)
            return source(of: d).map { (d, $0) }
        }
        // 同じ場所のファイルで目印が変わったか、同じ目印で元のファイルがもう無い（名前を変えた・移した）
        let old = others.first { $0.source == url.path } ?? others.first { $0.dir.lastPathComponent.hasSuffix("_" + mark) && !fm.fileExists(atPath: $0.source) }
        if let old { try? fm.moveItem(at: old.dir, to: dir) }
        return dir
    }

    private static func source(of dir: URL) -> String? {
        (try? String(contentsOf: dir.appendingPathComponent(sourceName), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// フォルダーを作って、どのファイルの控えかを書いておく
    private static func prepare(_ url: URL) throws -> URL {
        let d = dir(url)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        if source(of: d) != url.path { try Data(url.path.utf8).write(to: d.appendingPathComponent(sourceName)) }
        return d
    }

    /// 前の版がファイルのとなりに作った控え（読むだけ）
    private static func besideDir(_ url: URL) -> URL {
        url.deletingLastPathComponent().appendingPathComponent(folderName).appendingPathComponent(url.deletingPathExtension().lastPathComponent)
    }

    /// AI との会話を足す。書けたら true
    static func appendTalk(_ url: URL, _ text: String) -> Bool {
        guard let d = try? prepare(url) else { return false }
        let f = d.appendingPathComponent(kizamiLang == "ja" ? "AIとの会話.md" : "chat.md")
        let add = Data(text.utf8)
        if let h = try? FileHandle(forWritingTo: f) {
            defer { try? h.close() }
            return (try? h.seekToEnd()) != nil && (try? h.write(contentsOf: add)) != nil
        }
        return (try? add.write(to: f)) != nil
    }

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
        do {
            let dir = try prepare(url)
            if let last = list(url).first, read(url, last) == text { return (nil, last) }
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
        let names = [dir(url), besideDir(url)].flatMap { (try? FileManager.default.contentsOfDirectory(atPath: $0.path)) ?? [] }
        return Set(names).filter { nameRE.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil }.sorted(by: >)
    }

    /// 控えの中身（一覧にある名前だけ）
    static func read(_ url: URL, _ name: String) -> String? {
        guard list(url).contains(name) else { return nil }
        return (try? String(contentsOf: dir(url).appendingPathComponent(name), encoding: .utf8))
            ?? (try? String(contentsOf: besideDir(url).appendingPathComponent(name), encoding: .utf8))
    }

    /// 記録.log に 1 件足す（大きくなったら古い半分を捨てる）。check があれば 検査結果.txt を書き直す
    static func log(_ url: URL, line: String, check: String?) {
        let fm = FileManager.default
        guard let d = try? prepare(url) else { return }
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
