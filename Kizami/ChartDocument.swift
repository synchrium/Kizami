//
//  ChartDocument.swift
//  Kizami
//
//  Copyright (C) 2026  synchrium
//
//  1 つのチャート＝1 つのファイル（.kizami）。中身は画面（index.html）の doc をそのまま JSON にしたもの。
//  Swift は中身を解釈せず、そのまま持って書くだけ（形を変えるのは画面の側だけ）
//

import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let kizami = UTType(exportedAs: "io.github.synchrium.kizami", conformingTo: .json)
}

struct ChartDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.kizami] }

    /// 画面の doc の JSON。新しいチャートなら nil（画面が空のチャートを作る）
    var json: String?

    init() {}

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents, let s = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        // Kizami のファイルとして読めないもの（JSON の誤り・rows が無い）は開かない＝空のチャートで上書きしてしまわない
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], o["rows"] is [Any] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        json = s
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data((json ?? "{}").utf8))
    }
}
