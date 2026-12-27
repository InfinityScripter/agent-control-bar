import Cocoa
import SwiftUI

enum PanelPreview {
    enum Scene: String, CaseIterable {
        case live, limits, thresholds, unavailable, noWindow, empty, warning, crowded, packed, approval, search, searchNoWindow, manyProviders
        case details, history, historyFailure, claudeHistory
        case servers, serverFailure, checking, noServers, disabled, failed, permission, authorization
    }

    static func run() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Motion.level = .off
        guard CommandLine.arguments.count == 2 else { exit(2) }
        let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for scene in Scene.allCases {
                let widths: [CGFloat] = scene == .live || scene == .history
                    ? [PanelLayout.minimumWidth, PanelLayout.standardWidth, 340, 420] : [PanelLayout.minimumWidth]
                for width in widths {
                    for dark in [false, true] {
                        try autoreleasepool {
                            let name = "\(scene.rawValue)-\(Double(width).clampedInt)-\(dark ? "dark" : "light").png"
                            let store = try fixture(scene, width: width)
                            let file = folder.appendingPathComponent(name)
                            try capture(store, dark: dark, file: file)
                        }
                    }
                }
            }
        } catch {
            FileHandle.standardError.write(Data("Panel preview failed: \(error)\n".utf8))
            exit(1)
        }
    }

    private static func fixture(_ scene: Scene, width: CGFloat) throws -> PanelStore {
        var snapshot = PanelSnapshot()
        snapshot.width = width
        snapshot.maximumHeight = PanelLayout.maximumHeight(visibleHeight: scene == .packed ? 480 : 900)
        snapshot.contentCap = scene == .crowded || scene == .packed ? PanelTheme.minContentHeight : 560
        snapshot.visibility.limits = false
        var tab = PanelTab.sessions
        switch scene {
        case .live, .limits, .thresholds, .unavailable, .noWindow, .crowded, .packed:
            let missingWindow = scene == .unavailable || scene == .noWindow
            let ready = session("Release notes", state: "permission", status: "Needs you")
            let question = session("Check checkout on the release branch", state: "tool",
                                   status: "Running tests", question: true, available: !missingWindow, provider: .codex)
            let working = session("Docs", state: "tool", status: "Building")
            snapshot.sessions = missingWindow ? [question] : [ready, question, working]
            snapshot.offersCodexHistory = true
            snapshot.visibility.limits = true
            let groups = [group("claude", left: scene == .thresholds ? 1 : 19),
                          group("codex", left: scene == .thresholds ? 100 : 0)]
            snapshot.limits = LimitsStrip(groups: groups, switcher: scene != .limits, shown: "claude")
            if scene == .packed {
                snapshot.limitsNotices = [
                    PanelLimitsNotice(provider: "claude", title: "Sign in to Claude Code to update your limits",
                                      hint: "The last check returned no figures. Sign in, then refresh.", offerSignIn: true),
                    PanelLimitsNotice(provider: "codex", title: "Codex limits could not be refreshed",
                                      hint: "Check your connection, then try again in Codex.", offerSignIn: false)
                ]
            }
        case .approval:
            var row = session("Review changes", state: "permission", status: "Needs you")
            let key = String(repeating: "a", count: 32)
            row.ask = PermissionAsk(json: ["id": key, "session": row.sessionID, "pid": 42, "ts": 123,
                                           "command": "git diff --stat -- Sources/PanelView.swift"], name: key + ".json")
            precondition(row.ask != nil)
            snapshot.sessions = [row]
        case .search, .searchNoWindow:
            snapshot.hiddenIdle = 3
            snapshot.sessions = [session("Release notes", state: "permission", status: "Needs you"),
                                 session("Invoices", state: "tool", status: "Running tests",
                                         available: scene == .search, provider: scene == .search ? .claude : .cursor)]
        case .manyProviders:
            snapshot.visibility.limits = true
            let groups = Provider.limitsOrder.map { group($0.id, left: 0) }
            snapshot.limits = LimitsStrip(groups: groups, switcher: true, shown: "claude")
        case .details:
            let detail = PanelSessionDetail(model: "Example", dirty: 3, tokens: 54_000, window: 200_000,
                                            cost: 1.21, duration: 754, linesAdded: 129, linesRemoved: 87,
                                            cwd: "/Projects/Checkout")
            snapshot.sessions = [session("Checkout", state: "tool", status: "Running tests", detail: detail)]
        case .history, .historyFailure, .claudeHistory:
            snapshot.offersCodexHistory = true
            snapshot.offersClaudeHistory = true
            let data = Data("""
            {"threads":[
              {"id":"00000000-0000-0000-0000-000000000001","name":"Investigate a slow checkout and document the fix",
               "cwd":"/Projects/Checkout","updatedAt":1795091862,"branch":"session/session-flow","source":"cli"},
              {"id":"00000000-0000-0000-0000-000000000002","name":"Invoice export",
               "cwd":"/Projects/Billing","updatedAt":1795091760,"branch":"main","source":"app"}
            ],"hasMore":true,"codexHome":"/Fixtures/.codex"}
            """.utf8)
            snapshot.claudeHistory = .loaded(try JSONDecoder().decode(ClaudeHistory.self, from: data))
            let history = try JSONDecoder().decode(CodexHistory.self, from: data)
            snapshot.codexHistory = scene == .history ? .loaded(history, canOpenInCodex: true)
                : .failed(upgradeRequired: false)
        case .empty:
            break
        case .warning:
            snapshot.hooks = PanelHooks(title: "Session hooks need attention before chats can appear",
                                        reason: "Node could not run the session hook.", hint: nil, checking: false)
        case .servers, .serverFailure, .checking, .noServers, .disabled, .failed, .permission, .authorization:
            tab = .mcp
            snapshot.mcp.checking = scene == .checking
            switch scene {
            case .disabled: break
            case .servers: snapshot.mcp.configProviders = [.claude, .codex]
            case .authorization, .serverFailure: snapshot.mcp.configProviders = [.claude]
            default: snapshot.mcp.configProviders = [.codex]
            }
            if scene == .failed { snapshot.mcp.error = "Could not read the server list." }
            if scene == .permission {
                snapshot.mcp.error = "Operation not permitted on a network volume."
                snapshot.mcp.errorIsPermission = true
            }
            if scene == .authorization { snapshot.mcp.waitingAuth = ["Calendar"] }
            if scene == .serverFailure {
                let server = PanelServer(id: "claude:Docs", serverName: "Docs", provider: "claude",
                                         name: "Docs", state: "failed", tail: "failed", enabled: true,
                                         checking: false, prefix: "Docs", tip: "Documentation", tools: [])
                snapshot.mcp.visible = 1
                snapshot.mcp.change = "↓ Docs"
                snapshot.mcp.changeIsBad = true
                snapshot.mcp.refusal = SwitchRefusal(provider: "claude", reason: "The configuration is read-only.")
                snapshot.mcp.groups = [PanelServerGroup(id: "local", title: "Claude", servers: [server])]
            }
            if scene == .servers {
                let server = PanelServer(id: "claude:Docs", serverName: "Docs", provider: "claude",
                                         name: "Docs", state: "ok", tail: "1/1", enabled: true,
                                         checking: false, prefix: "Docs", tip: "Documentation",
                                         tools: [PanelTool(name: "Search", help: "Search docs", enabled: true)])
                snapshot.mcp.live = 1
                snapshot.mcp.visible = 1
                snapshot.mcp.toolsLine = "1/1 tool"
                snapshot.mcp.groups = [PanelServerGroup(id: "local", title: "Claude", servers: [server])]
            }
        }
        let store = PanelStore(snapshot: snapshot)
        store.tab = tab
        if scene == .history || scene == .historyFailure { store.sessionView = .codex }
        if scene == .claudeHistory { store.sessionView = .claude }
        if scene == .search || scene == .searchNoWindow {
            store.liveQuery = "Invoices"
            let search = store.liveSearch
            precondition(search.rows.count == 1 && search.rows[0].name == "Invoices")
            precondition(search.hiddenAttention == 1, "The hidden request must still be counted")
            if scene == .searchNoWindow {
                precondition(search.target == nil, "No Open shortcut without a destination")
                let row = search.rows[0]
                precondition(row.resumeCommand != nil)
                store.openSession(row)
                precondition(store.expanded.contains(row.id))
            } else {
                precondition(search.target?.name == "Invoices")
            }
        } else if let first = snapshot.sessions.first {
            store.highlight.moveByKey(to: first.id)
        }
        if scene == .details {
            store.toggleExpanded(snapshot.sessions[0].id)
        } else if scene == .unavailable {
            let row = snapshot.sessions[0]
            precondition(!row.canOpen && row.resumeCommand == nil && !row.detail.cwd.isEmpty)
            store.openSession(row)
            precondition(store.expanded.contains(row.id), "A row without a window must show details")
            precondition(store.perform(.hideDetails) && !store.expanded.contains(row.id))
            precondition(store.perform(.open) && store.expanded.contains(row.id))
        } else if scene == .live {
            store.openSession(snapshot.sessions[0])
            precondition(store.expanded.isEmpty, "A session with a destination should not expand")
        } else if scene == .authorization {
            store.toggleExpanded(PanelStore.waitingAuthID)
        } else if scene == .servers {
            store.toggleExpanded("claude:Docs")
        }
        if tab == .mcp {
            let mcp = snapshot.mcp
            precondition(mcp.isEmpty == [.checking, .disabled, .noServers].contains(scene))
            precondition(scene == .servers || (!mcp.summary.contains("0 of 0") && mcp.toolsLine.isEmpty))
        }
        return store
    }

    private static func session(_ name: String, state: String, status: String,
                                question: Bool = false, available: Bool = true,
                                provider: Provider = .claude, detail: PanelSessionDetail? = nil) -> PanelSession {
        let session = Session(json: ["provider": provider.id, "surface": "cli", "entrypoint": "cli",
                                     "cwd": "/Projects/Checkout", "term_program": available ? "Apple_Terminal" : ""],
                              id: name.replacingOccurrences(of: " ", with: "-"))
        return PanelSession(id: provider.id + ":" + session.id, sessionID: session.id, version: "fixture",
                            provider: provider.id, name: name,
                            branch: question ? "feature/restore-the-checkout-flow-for-guests" : "main",
                            status: status, eff: state, asyncQuestion: question,
                            startedAt: state == "tool" ? Date().timeIntervalSince1970 - 754 : nil,
                            pct: question ? 100 : 27, assumed: false, tag: SessionFormat.surfaceTag(session),
                            canOpen: SessionFormat.canOpen(session), threadURL: SessionFormat.codexThreadURL(session),
                            resumeCommand: SessionFormat.resumeCommand(session),
                            detail: detail ?? PanelSessionDetail(model: "Example", cwd: session.cwd))
    }

    private static func group(_ provider: String, left: Int) -> LimitGroup {
        let now: Double = 1_800_000_000
        let short = LimitRow(NamedWindow(key: "five_hour", title: "5 hours", badge: nil, minutes: 300,
                                         window: LimitWindow(used: 100 - left, resets: now + 7800)), now: now)
        let week = LimitRow(NamedWindow(key: "seven_day", title: "7 days", badge: nil, minutes: 10080,
                                        window: LimitWindow(used: 0, resets: now + 514800)), now: now)
        return LimitGroup(provider: provider, title: Provider.named(provider).title, plan: nil,
                          age: "4 min ago", rows: [short, week], worst: short)
    }

    private static func capture(_ store: PanelStore, dark: Bool, file: URL) throws {
        let root = PanelView(store: store)
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(\.colorScheme, dark ? .dark : .light)
        guard let appearance = NSAppearance(named: dark ? .darkAqua : .aqua),
              let rep = UsageRender.fittedImage(root, appearance: appearance),
              rep.size.width == store.snapshot.width, rep.size.height > 60,
              let png = rep.representation(using: .png, properties: [:]), png.count > 1024 else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSURLErrorKey: file])
        }
        guard rep.size.height <= store.snapshot.maximumHeight, hasContent(rep) else {
            throw CocoaError(.coderInvalidValue, userInfo: [NSURLErrorKey: file])
        }
        try png.write(to: file, options: .atomic)
        print("\(file.lastPathComponent) \(rep.pixelsWide)×\(rep.pixelsHigh)")
    }

    /// A valid PNG can still be a blank window. Sample inside the rounded border.
    private static func hasContent(_ rep: NSBitmapImageRep) -> Bool {
        var low: CGFloat = 1
        var high: CGFloat = 0
        for y in stride(from: 24, to: rep.pixelsHigh - 24, by: 4) {
            for x in stride(from: 24, to: rep.pixelsWide - 24, by: 4) {
                guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                      color.alphaComponent > 0.9 else { continue }
                low = min(low, color.greenComponent)
                high = max(high, color.greenComponent)
                if high - low > 0.25 { return true }
            }
        }
        return false
    }
}
