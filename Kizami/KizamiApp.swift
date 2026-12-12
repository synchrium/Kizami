//
//  KizamiApp.swift
//  Kizami（きざみ）
//
//  Copyright (C) 2026  synchrium
//
//  ガントチャート。ホイールで 1日〜1か月の刻みを切り替えられる。書類のアプリ（⌘N・⌘O・⌘S・自動保存・最近使ったファイル）。
//  画面はすべて index.html（WKWebView）。取り消しは画面が持つので、編集メニューの取り消しは画面に頼む
//

import SwiftUI

struct KizamiApp: App {
    init() {
        AIBridge.install()   // 会話のパネル・MCP の入り口から、開いているチャートを読み書きする
        // 前に選んだ外観を、窓を出す前に
        let t = UserDefaults.standard.string(forKey: "theme") ?? "auto"
        DispatchQueue.main.async { applyTheme(t) }
    }

    var body: some Scene {
        DocumentGroup(newDocument: ChartDocument()) { file in
            ChartView(document: file.$document, fileURL: file.fileURL)
                .frame(minWidth: 900, minHeight: 520)
        }
        .defaultSize(width: 1400, height: 860)
        .commands { ChartCommands() }
    }
}

/// 今の窓の画面（メニューから頼むため）
struct ChartKey: FocusedValueKey { typealias Value = ChartController }
extension FocusedValues {
    var chart: ChartController? {
        get { self[ChartKey.self] }
        set { self[ChartKey.self] = newValue }
    }
}

struct ChartCommands: Commands {
    @FocusedValue(\.chart) var chart

    var body: some Commands {
        // 取り消しは画面の履歴で（書類の UndoManager ではなく）
        CommandGroup(replacing: .undoRedo) {
            Button("取り消す") { chart?.run("appUndo(false)") }
                .keyboardShortcut("z")
                .disabled(chart == nil)
            Button("やり直す") { chart?.run("appUndo(true)") }
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(chart == nil)
        }
        CommandGroup(replacing: .appSettings) {
            Button("設定…") { chart?.run("openSettings()") }
                .keyboardShortcut(",")
                .disabled(chart == nil)
        }
        CommandGroup(replacing: .help) {
            Button("Kizami の使い方") { chart?.run("openHelp()") }
                .keyboardShortcut("/")
                .disabled(chart == nil)
            Button("AI 向けの説明を書き出す…") { chart?.run("exportAiGuide()") }
                .disabled(chart == nil)
        }
        CommandGroup(after: .toolbar) {
            Button("拡大") { chart?.run("zoomStep(1, true)") }
                .keyboardShortcut("+")
                .disabled(chart == nil)
            Button("縮小") { chart?.run("zoomStep(-1, true)") }
                .keyboardShortcut("-")
                .disabled(chart == nil)
            Button("実際のサイズ") { chart?.run("zoomStep(0, true)") }
                .keyboardShortcut("0")
                .disabled(chart == nil)
            Divider()
            Button("絞り込み…") { chart?.run("$('fpop').dataset.k = 'name'; openFilter('name')") }
                .keyboardShortcut("f")
                .disabled(chart == nil)
            Button("絞り込みを解除") { chart?.run("clearFilter()") }
                .disabled(chart == nil)
            Divider()
            Button("カレンダーを表示／隠す") { chart?.run("toggleCalPanel()") }
                .keyboardShortcut("k", modifiers: [.command, .option])
                .disabled(chart == nil)
            Button("記録を表示／隠す") { chart?.run("toggleLog()") }
                .keyboardShortcut("l", modifiers: [.command, .option])
                .disabled(chart == nil)
            Button("メモの一覧を表示／隠す") { chart?.run("toggleMemo()") }
                .keyboardShortcut("m", modifiers: [.command, .option])
                .disabled(chart == nil)
            Button("完了したものを隠す／出す") { chart?.run("toggleHideDone()") }
                .keyboardShortcut("h", modifiers: [.command, .shift])
                .disabled(chart == nil)
            Button("詳細を表示／隠す") { chart?.run("toggleInsp()") }
                .keyboardShortcut("i", modifiers: [.command, .option])
                .disabled(chart == nil)
            Button("AI と話す（会話のパネル）") { chart?.run("toggleChat()") }
                .keyboardShortcut("j", modifiers: [.command, .option])
                .disabled(chart == nil)
        }
        CommandGroup(after: .saveItem) {
            Divider()
            Button("PDF として書き出す…") { chart?.exportPDF() }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(chart == nil)
            Button("控えのフォルダーを開く") { chart?.openBackupFolder() }
                .disabled(chart == nil)
        }
    }
}
