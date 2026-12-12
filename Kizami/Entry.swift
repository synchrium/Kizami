//
//  Entry.swift
//  Kizami
//
//  Copyright (C) 2026  synchrium
//
//  入り口。ふつうはアプリとして開く。`Kizami --mcp` のときは、AI（Claude など）とつなぐ MCP の入り口として動く（MCP.swift）
//

import SwiftUI

@main
enum Main {
    static func main() {
        if CommandLine.arguments.contains("--mcp") {
            MCPServer.run()
        } else {
            KizamiApp.main()
        }
    }
}
