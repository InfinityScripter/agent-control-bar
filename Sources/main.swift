import Carbon.HIToolbox
import Cocoa
import UserNotifications

final class StatusController: NSObject, NSWindowDelegate {
    let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let root = (NSHomeDirectory() as NSString).appendingPathComponent(".claude/control-bar")
    let claudeDesktopBundleID = "com.anthropic.claudefordesktop"

    // MARK: MCP + limits
    lazy var mcp = MCPModel(
        path: (root as NSString).appendingPathComponent("mcp.json"))
    /// Codex's servers, written by `mcpbar.py codex-mcp refresh` in exactly mcp.json's shape so
    /// one parser reads both. A second model rather than a merged file: the two are rewritten by
    /// two different commands on their own schedules, and a single file would need one writer to
    /// hold the other's data intact through every refresh.
    lazy var codexMCP = MCPModel(
        path: (root as NSString).appendingPathComponent("codex/mcp.json"))
    var limits: Limits?
    /// Current Codex quota or a dated session fallback, read from codex/limits.json.
    /// The provider keeps its own file and mtime gate.
    var codexWindows: LimitsSet?
    /// How many of this app's own hooks Codex has not been told to trust, read from
    /// codex/hooks.json. An untrusted hook is one Codex skips, and every one of ours writes the
    /// session file — so a count above zero means Codex is writing down less than it would, and
    /// with the whole set unapproved it writes down nothing at all.
    var codexHooksUntrusted = 0
    var cursorHooksEnabled: Bool?
    var cursorHooksBusy = false
    var cursorHookError: String?
    /// Nil until Settings has asked the installer, like Cursor's.
    var antigravityHooksEnabled: Bool?
    var antigravityHooksBusy = false
    var antigravityHookError: String?
    /// One snapshot for every agent T3 Code runs that this app shows; see T3RunSnapshot.
    var t3Snapshot = T3RunSnapshot()
    var t3Sessions: [String: Session] { t3Snapshot.sessions }
    var t3NativeIDs: [String: String] { t3Snapshot.nativeIDs }
    var t3PollID: UUID?
    var nextT3Poll: Double = 0
    /// What hooks/answer.js is waiting on, and the ones answered here (PermissionAnswers.swift).
    var asks: [PermissionAsk] = []
    var answeredAsks: Set<String> = []
    var t3CursorEnabled = UserDefaults.standard.bool(forKey: "t3CursorEnabled")
    var t3AntigravityEnabled = UserDefaults.standard.bool(forKey: "t3AntigravityEnabled")
    var t3OpenCodeEnabled = UserDefaults.standard.bool(forKey: "t3OpenCodeEnabled")
    /// How many of this app's hooks Codex lists at all, from the same file. Nil when the file was
    /// written before the count was recorded — see CodexHookTrust.
    var codexHooksListed: Int?
    /// True while an Approve click is in flight, so the button can say so. Not a general busy
    /// flag: the periodic ask is invisible on purpose and must not flicker a button.
    var codexHooksChecking = false
    /// The last Approve click got no answer out of Codex. Cleared by the next click and by the
    /// next answer Codex gives, whoever asked.
    var codexApproveFailed = false
    /// Whether Codex has ever answered about the hooks on this run. Separate from the count above
    /// because zero has two meanings otherwise — "all approved" and "never asked" — and Settings
    /// must not report the first when it means the second.
    var codexHooksAnswered = false
    var codexHistory: CodexHistoryState = .idle
    var claudeHistory: ClaudeHistoryState = .idle
    var serviceUsage = ServiceUsageBoard()
    var mcpBusy = false
    var recheckTimer: Timer?
    /// How often the MCP picture is rebuilt from scratch in the background. Measured at ~34s a
    /// run, essentially all of it `claude mcp list` starting every configured server and waiting
    /// — which is why it is not on the render path. Without it the picture never updates at all,
    /// which is how a server that had reconnected went on showing a red cross indefinitely.
    static let mcpRefreshInterval: TimeInterval = 600
    /// Opening the menu rebuilds the picture if it is older than this. Short enough that what is
    /// on screen is worth trusting, long enough that opening the menu repeatedly is free.
    static let mcpOpenStaleAfter: TimeInterval = 120
    /// Everything the MCP half needs to run: the interpreter and the script. Asked afresh for
    /// every run — one stat — rather than remembered: which copy wins is BackendCommand.backend's
    /// decision, and the paths it chooses between can both move under a process that runs for days.
    var backend: (python: String, script: String) {
        let pathsFile = (root as NSString).appendingPathComponent("paths.json")
        return BackendCommand.backend(
            bundledScript: Bundle.main.resourceURL?.appendingPathComponent("scripts/mcpbar.py").path,
            paths: {
                FileManager.default.contents(atPath: pathsFile)
                    .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            },
            exists: FileManager.default.fileExists(atPath:))
    }

    var pollTimer: Timer?
    /// Kept between opens rather than rebuilt: it holds the sidebar's selection and whatever size
    /// the window was dragged to.
    var settingsWindow: NSWindow?
    /// Built on the first open. It stores nothing itself — only bindings back to this object.
    lazy var settingsStore = SettingsStore(controller: self)
    /// The Usage window (Cost, Tokens, Limits), kept between opens like Settings. Its behaviour is
    /// in UsageWindow.swift and its picture in UsageData.swift; only the state lives here.
    var usageWindow: NSWindow?
    lazy var usageStore = UsageStore(controller: self)
    var usage = UsageRuntime()
    /// The key monitor behind the window's shortcuts; alive only while the window is open.
    var usageKeyMonitor: Any?
    /// The dropdown. Kept between opens so the chosen tab survives closing it.
    var panelWindow: PanelHostWindow?
    /// Watches for a click outside the panel, which is how a window of our own gets the one menu
    /// behaviour it does not inherit. Alive only while the panel is open.
    var panelClickMonitor: Any?
    /// The Live list's keys, alive for as long.
    var panelKeyMonitor: Any?
    var panelHotKey = PanelHotKey.off
    var panelHotKeyRef: EventHotKeyRef?
    var panelHotKeyHandler: EventHandlerRef?
    var panelHotKeyFailed = false
    /// When the panel last closed, so the click that closed it cannot also reopen it. See
    /// togglePanel().
    var panelClosedAt: Double = 0
    /// Only the latest Option-click may reopen Live if its launch fails.
    var quickOpenID: UUID?
    /// The app the panel was opened over, for handing the keyboard back. See
    /// handPanelFocusBack().
    var panelOpenedOver: NSRunningApplication?
    lazy var panelStore = PanelStore(controller: self)
    struct BarRender {
        var agent: MenuBarAgent
        var icon: MenuBarIcon? = nil
        var ticks: [NSImage]? = nil
        var color: NSColor? = nil
        var animate = false
        var motion = MenuBarMotion()
        var label = ""
        var textColumn: CGFloat = 0
        var cacheKey = ""
        /// The block at rest, and every picture of its loop when it moves.
        var still = NSImage()
        var frames: [CGImage] = []
    }
    var barRenders: [String: BarRender] = [:]
    var barOrder: [String] = []
    var barImageKey = ""
    let barOverlay = StatusIconOverlay()

    /// Whether the app may quit on its own yet; see checkLifecycle().
    var idleQuit = IdleQuit(launchedAt: Date(),
                            firstLaunch: FirstRun.isDue(.standard))
    // "Hide idle after" setting (seconds): hide a resting session's ROW once it's been quiet this long.
    // Render-only — it never deletes the file or affects liveness (that's pid-driven now), and the
    // most-recent session is always kept visible (floor at one). 0 = Never. Defaults to 15 min.
    // No UI writes it: it is a `defaults write` knob for someone who wants a different number.
    var stalePruneAge: TimeInterval { UserDefaults.standard.object(forKey: "hideIdleAfter") as? Double ?? 900 }

    // Every live session and the decisions about them live in SessionBoard (Sources/Model),
    // under the model check; this class only reads the files and acts on what it returns.
    var sessionDismissalError: String?
    lazy var dismissalPath = (root as NSString).appendingPathComponent("dismissed-sessions.json")
    lazy var board: SessionBoard = {
        let isT3App: (String) -> Bool = {
            StatusController.app($0, claims: "t3code") || StatusController.app($0, claims: "t3code-dev")
        }
        do {
            return SessionBoard(engine: SessionEngine(), dismissals: try SessionDismissals.load(at: dismissalPath),
                                isT3App: isT3App)
        } catch {
            sessionDismissalError = "Could not read removed sessions. Previously removed rows may reappear."
            NSLog("ClaudeControlBar: could not read session dismissals: \(error)")
            return SessionBoard(engine: SessionEngine(), isT3App: isT3App)
        }
    }()
    var cursorEditorSeenAt = -Double.infinity
    var sessionOwners: RunningProcesses.CodexSnapshot?
    var sessionOwnerProbeRunning = false
    var lastSessionOwnerProbe: Double = 0
    var engine: SessionEngine { board.engine }
    var otherAgents = OtherAgents()
    var sessions: [String: Session] { board.sessions }  // "<provider>:<id>" -> latest parsed state
    let git = GitBranches()  // cwd -> branch, read out of .git/HEAD (Sources/Model)
    var uiConfigCache: (mtime: Date?, layout: PanelLayout)?
    // Stored state used by the extensions in Updates.swift, SessionRows.swift and
    // IconRender.swift — an extension cannot declare stored properties, so they live here.
    let releaseAPIURL = "https://api.github.com/repos/InfinityScripter/agent-control-bar/releases/latest"
    let releasePageURL = "https://github.com/InfinityScripter/agent-control-bar/releases/latest"
    var whatsNewWindow: NSWindow?
    let logoSet: [NSImage] = Data(base64Encoded: claudeLogoPNG).flatMap(NSImage.init(data:)).map { [$0] } ?? []
    var lastLifecycleCheck: Double = 0  // the quit decision is sampled far slower than the UI
    var notificationAuthorization: UNAuthorizationStatus?  // nil until the first system reply
    var lastNotifiedChangeAt: Date?     // dedupe: notifyMCPChange runs on every reload, the change lives 45 s
    var limitsMTime: Date?              // limits.json parse gate; nil forces a re-read (see loadLimits)
    /// How the last Claude poll ended, from limits-status.json; nil until the backend writes one.
    var limitsStatus: LimitsStatus?
    var limitsStatusMTime: Date?        // the same gate for limits-status.json
    var limitsNoticeSent = false        // the signed-out banner goes out once per launch
    let launchedAt = Date().timeIntervalSince1970  // the signed-out banner counts only polls made after this
    var lastLimitsPoll: Double = 0      // so a rollover cannot bring the next poll forward into a loop
    var claudeLimitsRunning = false     // a Claude request is out; ClaudeLimitsPoll keeps a second from starting beside it
    var limitsTimer: Timer?             // the five-minute poll; each Claude request pushes it back
    var rolledOverHandled: Double = 0   // the reset stamp that already brought one poll forward
    var codexLimitsStatus: LimitsStatus?
    var codexLimitsStatusMTime: Date?
    var codexLimitsPoll = CodexLimitsPoll()
    var codexLimitsTimer: Timer?
    var codexLimitsMTime: Date?         // the same gate for codex/limits.json
    var codexHooksMTime: Date?          // and for codex/hooks.json
    var codexAttentionMTime: Date?
    var codexAttentionPoll = CodexAttentionPoll()
    /// The mtimes the last hook-trust question was asked against; see askCodexAboutHooks().
    var codexTrustInputs: String?
    /// Codex's own directory. Its presence is the whole test for "is Codex installed here" —
    /// asked afresh rather than cached, so installing Codex later needs no restart.
    let codexHome = (NSHomeDirectory() as NSString).appendingPathComponent(".codex")
    /// Codex is installed: its servers and hooks can be asked about.
    var codexInstalled: Bool { FileManager.default.fileExists(atPath: codexHome) }
    /// Antigravity's quota, read from antigravity/limits.json, which only mcpbar.py writes.
    var antigravityWindows: LimitsSet?
    var antigravityLimitsMTime: Date?
    /// How the last `agy usage` check ended. It stays meaningful while the figures are gone:
    /// "not available in your region" is the usual answer, not a passing failure.
    var antigravityLimitsStatus: LimitsStatus?
    var antigravityLimitsStatusMTime: Date?
    var antigravityLimitsPoll = SlowLimitsPoll()
    var antigravityLimitsTimer: Timer?
    /// Asked afresh like codexInstalled, so installing agy later needs no restart. A few stats of
    /// fixed paths, cheap enough for agentAvailable.
    var antigravityInstalled: Bool {
        AntigravityLimits.installed(home: NSHomeDirectory()) { FileManager.default.isExecutableFile(atPath: $0) }
    }
    /// Grok's plan limit and OpenCode Go's windows, by provider id, as Antigravity's above: the
    /// figures and the last check's outcome as only mcpbar.py writes them, and the check's pace.
    var slowLimits: [String: SlowLimitsState] = [:]
    /// Asked afresh like antigravityInstalled: three stats of fixed paths.
    var grokInstalled: Bool {
        GrokLimits.installed(home: NSHomeDirectory()) { FileManager.default.isExecutableFile(atPath: $0) }
    }
    /// Read once: the environment does not change while the app runs, and agentAvailable asks
    /// whether OpenCode is here several times per tick.
    let opencodeDataDir = OpenCodeLimits.dataDir(home: NSHomeDirectory(),
                                                 environment: ProcessInfo.processInfo.environment)
    var opencodeInstalled: Bool {
        OpenCodeLimits.installed(dataDir: opencodeDataDir) { FileManager.default.fileExists(atPath: $0) }
    }
    var selfUpdating = false            // one update at a time (DMG install or source build)
    var updateBuild: Process?           // the in-flight source build; Quit terminates it (see quit())
    var updateDownload: URLSessionDownloadTask?  // the in-flight DMG download; Quit cancels it
    var updateStage: String?            // "Downloading… 43%" / "Installing…" while selfUpdating; nil otherwise
    var updateCheckRunning = false      // About's "Check now" reads "Checking…" and waits meanwhile
    var updateCheckedAt: Date?          // the last check GitHub answered with a release, this run
    var updateCheckProblem: String?     // why the last check found no release; nil once one did
    weak var whatsNewInstallButton: NSButton?     // the open "What's new" window's button, same reason
    // Never `xcrun --find`: querying xcrun with no developer tools installed pops the system's
    // "install the command line developer tools?" dialog — from a menu bar app, out of nowhere.
    // A missing toolchain must read as "not available", never as a prompt. The fixed paths cover
    // the stock installs; `xcode-select -p` (prompt-free) covers one moved with --switch.
    //
    // Warmed ONCE on a background queue at launch. This used to be a lazy var, and its first
    // touch — inside menuNeedsUpdate, on the main thread — spawned xcode-select synchronously
    // while the user was opening the menu. Until the warm-up lands (sub-second) the update row
    // takes its no-toolchain shape, which is merely the release-page fallback.
    var canBuildFromSource = false
    func warmCanBuildFromSource() {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let answer = Self.probeToolchain()
            DispatchQueue.main.async { self?.canBuildFromSource = answer }
        }
    }
    static func probeToolchain() -> Bool {
        let stock = ["/Library/Developer/CommandLineTools/usr/bin/swiftc",
                     "/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc"]
        if stock.contains(where: { FileManager.default.isExecutableFile(atPath: $0) }) { return true }
        let probe = Process()
        probe.executableURL = URL(fileURLWithPath: "/usr/bin/xcode-select")
        probe.arguments = ["-p"]
        let out = Pipe()
        probe.standardOutput = out
        probe.standardError = FileHandle.nullDevice
        guard (try? probe.run()) != nil else { return false }
        probe.waitUntilExit()
        guard probe.terminationStatus == 0,
              let root = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines), !root.isEmpty else { return false }
        return [root + "/usr/bin/swiftc",
                root + "/Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc"]
            .contains { FileManager.default.isExecutableFile(atPath: $0) }
    }
    let brand = NSColor(srgbRed: 0.851, green: 0.467, blue: 0.341, alpha: 1) // #d97757, Anthropic's official "Orange" accent
    /// Static because the panel needs it too, and a SwiftUI view has no controller to ask.
    static let amber = NSColor(srgbRed: 0.95, green: 0.73, blue: 0.18, alpha: 1) // "Needs you" badge
    let frames: [NSImage] = StatusController.loadFrames()
    let spriteFPS: Double = 9 // tune: 8 frames per loop -> ~0.9s/cycle

    /// What the menu bar is drawing: one of the three styles we draw ourselves, or a pet. The type
    /// is in Sources/Model/PetIcon.swift, with the rules about what an unreadable setting means.
    var animStyle: MenuBarIcon = .crab
    /// Which pet the session rows draw, by pet id, or "" for none. A plain string and not an enum
    /// because most of the ids come from ~/.codex/pets, which the user fills in themselves.
    var petID = "clawd"
    /// The same, for rows belonging to Codex. Two settings and not one: the companions are the
    /// other agent's own, and somebody running both wants to tell the two apart in the list at a
    /// glance — which is exactly what one pet for both would take away.
    var codexPetID = StatusController.codexDefaultPet
    /// The Codex mascot where the desktop app is installed; missing art keeps its provider glyph.
    static let codexDefaultPet = "codex"
    var petLibraryCache: [Pet]?
    var petAtlasCache: [String: PetAtlas?] = [:]
    var petPreviewCache: [PetPreview] = []
    var iconPreviewCache: [(icon: MenuBarIcon, name: String, frames: [NSImage])] = []
    var petIconCache: [String: PetIconFrames?] = [:]
    var panelVisibility = PanelVisibility()
    var menuBarAppearance = MenuBarAppearance(defaults: .standard)
    var showTimer = false
    var iconSystem = false // false = brand Orange; true = adaptive black/white (template image)
    var useThinkingWords = true     // rotate a playful verb ("Manifesting…") in place of "Thinking…"
    var oauthLimits = true          // poll Anthropic's usage endpoint for the 5h/7d/Fable limits
    var codexLimits = true          // ask Codex for current account limits
    // Off by default, unlike Claude's and Codex's: every check starts the whole agy, which sends its
    // own analytics to Google, and no successful `agy usage` reply has been seen live yet.
    var antigravityLimits = false   // run `agy usage` for Antigravity's quota; nothing runs without agy
    // On by default, like Claude's and Codex's, and gated the same way: nothing runs on a Mac
    // without grok or without OpenCode's data. grok answers from its own service with its own
    // sign-in; OpenCode Go's check sends OpenCode's stored key to opencode.ai, its own service.
    var grokLimits = true           // run `grok usage` for Grok's plan limit
    var opencodeLimits = true       // ask opencode.ai for OpenCode Go's limits with OpenCode's key
    /// Whether Codex's MCP servers are listed and switchable. On by default like the limits, and
    /// for the same reason — a machine without Codex sees nothing either way — but its own
    /// switch, because this one is the half that starts every configured server to ask it for its
    /// tools, and someone with a slow one may not want that on a ten-minute timer.
    var codexServers = true
    /// Whether a click on a CLI session focuses its exact window and tab, or only raises its
    /// terminal app. Off by default, and the ONLY setting in this app that is: it is the one that
    /// buys its behaviour with a macOS permission prompt, and a permission nobody asked for is a
    /// worse default than a click that lands one tab off.
    var exactTerminalFocus = false
    var limitsLayout = PanelLimitsLayout.rows   // how the strip shows two providers at once
    /// Which provider the switcher layout is showing. Remembered across opens: someone who
    /// switched to Codex was answering "how much Codex have I got left", not this once.
    var limitsProvider = "claude"
    var subscriptionSelection = SubscriptionSelection(defaults: .standard)
    var hiddenModelServices: Set<ModelService> { agentDisplay.hiddenServices }
    private var liveClaudeSession: Bool { sessions.values.contains { $0.provider == Provider.claude.id } }
    /// Claude Code is here, or the user said to show it: its MCP check is worth running. Not tied to
    /// Anthropic being visible, as Claude Code also runs on other services.
    var claudeCodeInUse: Bool {
        subscriptionSelection.shown.contains(.anthropic)
            || ClaudePresence.codeFound(home: NSHomeDirectory(), liveSession: liveClaudeSession) {
                FileManager.default.fileExists(atPath: $0)
            }
    }
    /// Whether this Mac has a source for an agent left on detection. Read several times per tick,
    /// so it stays cheap: state in memory plus a few stats for Claude (the first hits where Claude
    /// Code has run), one of ~/.codex (codexInstalled), at most three
    /// of agy's install paths (antigravityInstalled), three of grok's and two of OpenCode's files.
    ///
    /// A Grok or OpenCode Go whose check came back empty (no plan limit, no subscription) is still
    /// available: only the drawing hides it (LimitsStatus.hides). Leaving it out here would stop its
    /// checks too, and a plan bought later would never show up.
    private func agentAvailable(_ service: ModelService) -> Bool {
        switch service {
        case .anthropic:
            return ClaudePresence.found(home: NSHomeDirectory(), liveSession: liveClaudeSession,
                                        desktopRunning: desktopRunning) { FileManager.default.fileExists(atPath: $0) }
        case .openai: return codexInstalled
        case .cursor:
            return cursorHooksEnabled == true || t3CursorEnabled || serviceUsage[.cursor].status.hasKey
                || sessions.values.contains { $0.provider == Provider.cursor.id }
        case .antigravity:
            // agy with its limits switch on counts as a source of its own: someone who uses only
            // the agy command, with no hook and no T3 Code, would otherwise never see the limits.
            return antigravityHooksEnabled == true || t3AntigravityEnabled
                || sessions.values.contains { $0.provider == Provider.antigravity.id }
                || (antigravityLimits && antigravityInstalled)
        case .grok: return grokLimits && grokInstalled
        case .opencode: return opencodeLimits && opencodeInstalled
        // Only agents reach here. A new one without its own case stays hidden until it gets one,
        // rather than showing up for everybody.
        default: return false
        }
    }
    var agentDisplay: AgentDisplay {
        subscriptionSelection.display(available: agentAvailable, iconOnly: menuBarAppearance == .iconOnly)
    }
    var analytics = true            // the anonymous daily ping (Sources/Analytics.swift); env var and endpoint also gate it
    var resetOddsOn = true          // whenreset.app's odds of an early limit reset
    var paceAlertsOn = true         // banners when a weekly limit runs ahead of its week
    var paceAlertTracker = PaceAlertTracker()
    var limitBackOn = true          // a banner when a five-hour limit that ran low resets
    var limitBackTracker = LimitBackTracker()
    var resetOdds: ResetOdds?
    var resetOddsFetchedAt: Double = 0
    var resetOddsProblem: String?
    var resetOddsRunning = false
    var resetAnnouncementTracker = ResetAnnouncementTracker()
    let resetCelebration = ResetCelebrationPresenter()
    var soundThreshold: Double = 0  // 0 = off; else the min turn length (seconds) that chimes on completion
    var needsYouSound = NeedsYouSound.defaultChoice  // system sound name; "" = off
    var needsYouBanner = true
    var needsYouBanners: Set<String> = []   // sessions whose banner is on screen or in Notification Center
    var needsYouPlayer: NSSound?  // the loaded pick, replaced when the pick changes
    lazy var completionSound: NSSound? = {
        guard let p = Bundle.main.path(forResource: "completion", ofType: "mp3"),
              let s = NSSound(contentsOfFile: p, byReference: true) else { return nil }
        s.volume = 0.7 // the clip is loud at full system volume; play it a bit softer
        return s
    }()
    // Claude Code's SPINNER_VERBS, minus the hyphenated/tongue-twister ones. Longest kept is ~14 chars
    // ("Hullaballooing"/"Metamorphosing"); with the timer showing they can get wide in a crowded menu bar.
    let thinkingWords = [
        "Accomplishing", "Actioning", "Actualizing", "Architecting", "Baking", "Beaming", "Beboppin'",
        "Befuddling", "Billowing", "Blanching", "Bloviating", "Boogieing", "Boondoggling", "Booping",
        "Bootstrapping", "Brewing", "Bunning", "Burrowing", "Calculating", "Canoodling", "Caramelizing",
        "Cascading", "Catapulting", "Cerebrating", "Channeling", "Channelling", "Churning", "Clauding",
        "Coalescing", "Cogitating", "Combobulating", "Composing", "Computing", "Concocting", "Considering",
        "Contemplating", "Cooking", "Crafting", "Creating", "Crunching", "Crystallizing", "Cultivating",
        "Deciphering", "Deliberating", "Determining", "Doing", "Doodling", "Drizzling", "Ebbing",
        "Effecting", "Elucidating", "Embellishing", "Enchanting", "Envisioning", "Evaporating", "Fermenting",
        "Finagling", "Flambéing", "Flowing", "Flummoxing", "Fluttering", "Forging", "Forming", "Frolicking",
        "Gallivanting", "Galloping", "Garnishing", "Generating", "Gesticulating", "Germinating", "Gitifying",
        "Grooving", "Gusting", "Harmonizing", "Hashing", "Hatching", "Herding", "Honking", "Hullaballooing",
        "Hyperspacing", "Ideating", "Imagining", "Improvising", "Incubating", "Inferring", "Infusing",
        "Ionizing", "Jitterbugging", "Julienning", "Kneading", "Leavening", "Levitating", "Lollygagging",
        "Manifesting", "Marinating", "Meandering", "Metamorphosing", "Misting", "Moonwalking", "Moseying",
        "Mulling", "Mustering", "Musing", "Nebulizing", "Nesting", "Noodling", "Nucleating", "Orbiting",
        "Orchestrating", "Osmosing", "Perambulating", "Percolating", "Perusing", "Pollinating", "Pondering",
        "Pontificating", "Pouncing", "Precipitating", "Processing", "Proofing", "Propagating", "Puttering",
        "Puzzling", "Quantumizing", "Razzmatazzing", "Reticulating", "Roosting", "Ruminating", "Sautéing",
        "Scampering", "Schlepping", "Scurrying", "Seasoning", "Shenaniganing", "Shimmying", "Simmering",
        "Skedaddling", "Sketching", "Slithering", "Smooshing", "Spelunking", "Spinning", "Sprouting",
        "Stewing", "Sublimating", "Swirling", "Swooping", "Symbioting", "Synthesizing", "Tempering",
        "Thinking", "Thundering", "Tinkering", "Tomfoolering", "Transfiguring", "Transmuting", "Twisting",
        "Undulating", "Unfurling", "Unravelling", "Vibing", "Waddling", "Wandering", "Warping",
        "Whirlpooling", "Whirring", "Whisking", "Wibbling", "Working", "Wrangling", "Zesting", "Zigzagging"]
    var iconColor: NSColor? { iconSystem ? nil : brand } // nil => render as an adaptive template
    let codeGlyphs = ["✻", "✽", "✶", "✳", "✢"]
    let codePeaks: [CGFloat] = [1.0, 1.0, 1.0, 1.0, 1.0]
    let codeDip: CGFloat = 0.14 // glyph shrinks to this at each swap
    let codeSub = 18            // sub-frames per glyph (tween smoothness)
    let codeCycle: Double = 3.8 // seconds for the full loop (lower = faster)
    lazy var codeGlyphMasks: [NSImage] = codeGlyphs.map { StatusController.glyphMask($0) }
    lazy var crabFrames: [NSImage] = StatusController.decodePNGs(clawdCrabFramePNGs)
    lazy var crabFrameSet = CrabFrameSet(walking: crabFrames)
    // Template frames: bright pixels (white eyes) become transparent holes so they're
    // visible as negative space against the menu bar in System color mode.
    lazy var crabTemplateFrames: [CrabMood: [NSImage]] = Dictionary(uniqueKeysWithValues:
        CrabMood.allCases.map { mood in
            (mood, crabFrameSet.frames(for: mood).map(adaptiveCrabFrame))
        })
    override init() {
        super.init()
        let d = UserDefaults.standard
        panelVisibility = PanelVisibility(defaults: d)
        idleQuit.keepInMenuBar = d.bool(forKey: "keepInMenuBar")
        if d.object(forKey: "showTimer") != nil { showTimer = d.bool(forKey: "showTimer") }
        if d.object(forKey: "iconSystem") != nil { iconSystem = d.bool(forKey: "iconSystem") }
        if d.object(forKey: "thinkingWords") != nil { useThinkingWords = d.bool(forKey: "thinkingWords") }
        if d.object(forKey: "oauthLimits") != nil { oauthLimits = d.bool(forKey: "oauthLimits") }
        if d.object(forKey: "codexLimits") != nil { codexLimits = d.bool(forKey: "codexLimits") }
        if d.object(forKey: "antigravityLimits") != nil { antigravityLimits = d.bool(forKey: "antigravityLimits") }
        if d.object(forKey: "grokLimits") != nil { grokLimits = d.bool(forKey: "grokLimits") }
        if d.object(forKey: "opencodeLimits") != nil { opencodeLimits = d.bool(forKey: "opencodeLimits") }
        if d.object(forKey: "codexServers") != nil { codexServers = d.bool(forKey: "codexServers") }
        exactTerminalFocus = d.bool(forKey: "exactTerminalFocus")   // absent = off, which is the default
        if let s = d.string(forKey: "limitsLayout"), let l = PanelLimitsLayout(rawValue: s) { limitsLayout = l }
        if let s = d.string(forKey: "limitsProvider") { limitsProvider = s }
        if d.object(forKey: "analytics") != nil { analytics = d.bool(forKey: "analytics") }
        if d.object(forKey: "resetOdds") != nil { resetOddsOn = d.bool(forKey: "resetOdds") }
        if d.object(forKey: "paceAlerts") != nil { paceAlertsOn = d.bool(forKey: "paceAlerts") }
        paceAlertTracker = PaceAlertTracker(json: d.dictionary(forKey: "paceAlertLedger"))
        if d.object(forKey: "limitBack") != nil { limitBackOn = d.bool(forKey: "limitBack") }
        limitBackTracker = LimitBackTracker(json: d.dictionary(forKey: "limitBackLedger"))
        loadResetOddsCache()
        if d.object(forKey: "soundThreshold") != nil { soundThreshold = d.double(forKey: "soundThreshold") }
        if let s = d.string(forKey: "needsYouSound") { needsYouSound = s }
        if d.object(forKey: "needsYouBanner") != nil { needsYouBanner = d.bool(forKey: "needsYouBanner") }
        if let s = d.string(forKey: "animStyle") { animStyle = MenuBarIcon(raw: s) }
        if let s = d.string(forKey: "petID") { petID = s }   // "" is a real value here: pets off
        // Never chosen: a Mac that has been showing pets gets the Codex mascot for Codex rows,
        // and one where they were switched off keeps them off. Turning a setting off and finding
        // half of it back on after an update is the one outcome this must not produce.
        codexPetID = d.string(forKey: "codexPetID") ?? (petID.isEmpty ? "" : Self.codexDefaultPet)
        // Saved the first time it is worked out: left unsaved, it was derived from Claude's pet
        // again on every launch, so switching that one off took the Codex mascot away a restart
        // later, in a setting nobody had touched.
        if d.object(forKey: "codexPetID") == nil { d.set(codexPetID, forKey: "codexPetID") }
        if let s = d.string(forKey: "motionLevel"), let m = Motion.Level(rawValue: s) { Motion.level = m }
        // No `statusItem.menu`: with one set, AppKit swallows the click to open the menu and the
        // button's own action never fires. The panel is a window of ours, so the click has to
        // reach us — see PanelWindow.swift for why it is not an NSMenu any more.
        statusItem.button?.target = self
        statusItem.button?.action = #selector(togglePanel)
        if let button = statusItem.button {
            barOverlay.frame = button.bounds
            barOverlay.autoresizingMask = [.width, .height]
            button.addSubview(barOverlay)
        }
        renderMenuBar(now: Date().timeIntervalSince1970)
        let t = Timer(timeInterval: 0.4, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        pollTimer = t
        observeDesktopApp()
        if let s = d.string(forKey: "panelHotKey"), let k = PanelHotKey(rawValue: s) { panelHotKey = k }
        registerPanelHotKey()
        // Once the launch itself has settled. The very first launch also shows the panel: it hangs
        // from the icon, and that is how a new user finds out where the app lives.
        let firstLaunch = FirstRun.opensPanel(bundled: Bundle.main.bundleIdentifier != nil, d)
        Timer.scheduledTimer(withTimeInterval: 2, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.preparePanel()
            if firstLaunch, !self.panelIsOpen { self.openPanel(takesFocus: false) }
        }
        // Rebuilding the MCP picture is expensive (`claude mcp list` plus a tools/list round trip
        // per server) so it gets its own slow timer rather than riding the 0.4s render tick.
        Timer.scheduledTimer(withTimeInterval: Self.mcpRefreshInterval, repeats: true) {
            [weak self] _ in
            guard let self, MCPRefreshPoll.timerDue(panelOpen: self.panelIsOpen,
                                                    sessions: self.sessions.count) else { return }
            self.refreshMCP()
        }
        refreshMCP()
        // Limits come from the same endpoint /usage reads, on their own cadence: the statusLine
        // capture only fires while a terminal CLI is redrawing its TUI, so for someone working in
        // the desktop app it never fires at all — which left the bars frozen on whatever they
        // last showed. Five minutes is well clear of the endpoint's rate limiting (community
        // consensus puts the floor at three).
        limitsTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) {
            [weak self] _ in self?.pollClaudeLimits(now: Date().timeIntervalSince1970)
        }
        codexLimitsTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) {
            [weak self] _ in
            let now = Date()
            self?.pollCodexLimits(now: now.timeIntervalSince1970)
            self?.pollServiceUsage(now: now)
        }
        // Its own slow timer, and outside pollLimits(): see pollAntigravityLimits.
        antigravityLimitsTimer = Timer.scheduledTimer(withTimeInterval: AntigravityLimits.pollInterval,
                                                      repeats: true) { [weak self] _ in
            self?.pollAntigravityLimits(now: Date().timeIntervalSince1970, scheduled: true)
        }
        for provider in Provider.limitsOnly.map(\.id) {
            slowLimits[provider, default: SlowLimitsState()].timer = Timer.scheduledTimer(
                withTimeInterval: AntigravityLimits.pollInterval, repeats: true) { [weak self] _ in
                self?.pollSlowLimits(provider, now: Date().timeIntervalSince1970, scheduled: true)
            }
        }
        pollLimits()
        startNotifications()
        tick()
        // After the first tick: whether Antigravity is shown can hang on its session files, which
        // that tick is what reads, and so is the last check's status the launch may wait on.
        pollAntigravityLimits(now: Date().timeIntervalSince1970, scheduled: true)
        for provider in Provider.limitsOnly.map(\.id) {
            pollSlowLimits(provider, now: Date().timeIntervalSince1970, scheduled: true)
        }
        try? FileManager.default.removeItem(atPath: (NSHomeDirectory() as NSString).appendingPathComponent(".claude/control-bar/quit-intent"))
        // CONTROL_BAR_DUMP_MENU=1 builds the dropdown once, prints it and quits. Looking at the
        // real thing is not a reliable check: a crowded menu bar parks items off-screen behind a
        // manager's chevron (measured at x ≈ −8650 on this machine), so they are invisible while
        // perfectly healthy. This reads the menu that would be drawn.
        // CONTROL_BAR_DIAGNOSE=1 answers the single most common report — "the icon is gone" —
        // with measurements instead of guesses. A status item that does not fit beside the notch
        // is not clipped: macOS parks it off-screen behind the overflow chevron, and from the
        // outside that is indistinguishable from an app that failed to start.
        // CONTROL_BAR_DIAGNOSE=menu opens the dropdown by itself, so it can be screenshotted.
        // There is no other way to look at it: the menu closes the moment anything else takes
        // over, and a crowded menu bar can hide the item that opens it.
        if ProcessInfo.processInfo.environment["CONTROL_BAR_DIAGNOSE"] == "menu" {
            Timer.scheduledTimer(withTimeInterval: 3, repeats: false) { [weak self] _ in
                // An accessory app is not active, and performClick on an inactive app's status
                // button does nothing at all.
                NSApp.activate(ignoringOtherApps: true)
                self?.statusItem.button?.performClick(nil)
            }
        // Preview uses the production presenter without inventing an event or touching its ledger.
        } else if ProcessInfo.processInfo.environment["CONTROL_BAR_DIAGNOSE"] == "reset-preview" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                guard let self else { return }
                self.resetCelebration.show(providers: Provider.all.map(\.id),
                                           anchor: self.statusItem.button, preview: true)
            }
        // CONTROL_BAR_DIAGNOSE=settings opens the Settings window for native inspection.
        } else if ProcessInfo.processInfo.environment["CONTROL_BAR_DIAGNOSE"] == "settings" {
            Timer.scheduledTimer(withTimeInterval: 3, repeats: false) { [weak self] _ in
                self?.openSettingsWindow()
            }
        // CONTROL_BAR_DIAGNOSE=usage does the same for the Usage window.
        } else if ProcessInfo.processInfo.environment["CONTROL_BAR_DIAGNOSE"] == "usage" {
            Timer.scheduledTimer(withTimeInterval: 3, repeats: false) { [weak self] _ in
                self?.openUsageWindow()
            }
        // CONTROL_BAR_DIAGNOSE=toggle answers "does clicking the icon close the panel?" without
        // clicking it — which is the only way to ask, for the same reason CONTROL_BAR_UPDATE_NOW
        // exists: a crowded menu bar parks the status item off-screen, where neither a person nor
        // Accessibility can reach it, and that is exactly the machine this bug hid on. It replays
        // the order AppKit produces for that click and prints what the panel did.
        } else if ProcessInfo.processInfo.environment["CONTROL_BAR_DIAGNOSE"] == "toggle" {
            Timer.scheduledTimer(withTimeInterval: 2, repeats: false) { [weak self] _ in
                guard let self else { return }
                self.openPanel()
                print("after open:        \(self.panelIsOpen ? "OPEN" : "closed  <-- the panel did not open")")
                // The menu bar takes key status first, which closes the panel; the button's own
                // action arrives after it. Without a guard the action finds a closed panel and
                // opens it straight back, so the icon can open the panel but never close it.
                self.closePanel()
                self.togglePanel()
                print("after icon click:  \(self.panelIsOpen ? "OPEN  <-- it reopened itself" : "closed")")
                Timer.scheduledTimer(withTimeInterval: 0.6, repeats: false) { _ in
                    self.togglePanel()
                    print("after later click: \(self.panelIsOpen ? "OPEN" : "closed  <-- the guard is too wide")")
                    NSApp.terminate(nil)
                }
            }
        } else if ProcessInfo.processInfo.environment["CONTROL_BAR_DIAGNOSE"] != nil {
            Timer.scheduledTimer(withTimeInterval: 2, repeats: false) { [weak self] _ in
                guard let self else { return }
                for provider in self.barOrder {
                    guard let gauge = self.barRenders[provider]?.agent.gauge else { continue }
                    print("\(provider) gauge \(gauge.signature)")
                }
                print("sessions=\(self.sessions.count) mcp servers=\(self.mcp.servers.count)")
                guard let button = self.statusItem.button else {
                    print("no status item button at all"); NSApp.terminate(nil); return
                }
                print("image=\(button.image.map { "\(Int($0.size.width))x\(Int($0.size.height))" } ?? "nil")"
                    + " template=\(button.image?.isTemplate as Any) length=\(self.statusItem.length)")
                if let window = button.window {
                    let screen = NSScreen.main?.frame ?? .zero
                    print("item window=\(window.frame) visible=\(window.isVisible) screen=\(screen)")
                    print(window.frame.maxX > screen.maxX || window.frame.minX < 0
                          ? "VERDICT: parked off-screen — the menu bar is full, it is behind the › chevron"
                          : "VERDICT: on screen at x=\(Int(window.frame.minX))")
                } else {
                    print("button has no window yet")
                }
                NSApp.terminate(nil)
            }
        }
        // CONTROL_BAR_UPDATE_NOW=1 runs the one-click update at launch, without the menu: the
        // menu of a parked status item cannot be clicked — by a person or by Accessibility —
        // so this is how the download-verify-swap-restart path is exercised end to end
        // (against a local HTTP server and a seeded latestAsset, see TROUBLESHOOTING).
        if ProcessInfo.processInfo.environment["CONTROL_BAR_UPDATE_NOW"] != nil {
            Timer.scheduledTimer(withTimeInterval: 1.5, repeats: false) { [weak self] _ in
                self?.installLatestUpdate()
            }
        }
        if ProcessInfo.processInfo.environment["CONTROL_BAR_DUMP_MENU"] != nil {
            Timer.scheduledTimer(withTimeInterval: 1.5, repeats: false) { [weak self] _ in
                guard let self else { return }
                print(self.describePanel())
                NSApp.terminate(nil)
            }
        }
        enforceSingleInstance()
        retirePredecessors()
        checkHooks()
        healStatusLine()
        checkForUpdate()
        fetchResetOddsIfDue()
        // Every five minutes against a fifteen-minute throttle, for the same reason the ping
        // below is hourly: a long timer that comes due while the Mac sleeps is simply late.
        Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            self?.fetchResetOddsIfDue()
        }
        announceVersionChange()
        warmCanBuildFromSource()
        // Hourly, not daily: the app runs for weeks, and a 24h timer that fires while the Mac is
        // asleep is simply late. The throttle inside decides whether a tick sends anything.
        sendAnalyticsPingIfDue()
        Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            self?.sendAnalyticsPingIfDue()
        }
    }

    // Bundles this project shipped under earlier names. See identity.env: upstream's
    // com.local.claudestatusbar is deliberately absent — claude-status-bar is a separate
    // product the user may want, and a fork that deletes the app it forked from is a bug with
    // a very bad blast radius. The inherited routine did exactly that, by id.
    let legacyBundleIDs = ["com.local.mcpstatus", "com.local.mcpbar"]

    // MARK: hooks — the look itself is in HookSetup.swift

    /// What the last look at the hooks found. The panel and Settings both show it, and neither
    /// asks for it: the look runs on its own schedule (see checkHooks) and republishes when done.
    var hookHealth: HookHealth = .unchecked
    var hookCheckRunning = false
    var hookCheckedAt: Double = 0
    /// Failed looks in a row, which is what spaces the retries out.
    var hookFailures = 0
    var hookRetryTimer: Timer?

    // MARK: MCP backend — the runs themselves are in Backend.swift

    /// Full checks, one at a time. A check starts every configured MCP server and takes about
    /// half a minute, and two of them at once are the same servers started twice.
    let backendQueue = DispatchQueue(
        label: "io.github.infinityscripter.claude-control-bar.backend")
    /// Server and tool switches, one at a time, and not behind a check. They used to share the
    /// queue above, so a click during a check — the usual "open the panel, flip a server" — was
    /// written to the config only when the check ended, up to half a minute later: the row sprang
    /// back meanwhile and a session started in that window still loaded the server. Running
    /// beside a check is safe because the script takes care of what the single queue was for:
    /// Claude's write is under settings.lock and Codex's is made by Codex itself, and a second
    /// full check is turned away by the refresh lock each agent's check holds. What a check in
    /// flight can still do is write the picture it read before the switch, so that agent is
    /// checked once more (MCPRefreshPoll).
    let switchQueue = DispatchQueue(
        label: "io.github.infinityscripter.claude-control-bar.switch")
    /// Operations handed to the two queues and not yet finished. A plain Bool could not survive
    /// two of them: the first to return cleared it.
    var backendRunning = 0

    /// Which agents are being checked, and which are due again. A check asked for while one was
    /// running is not dropped: the run in flight started BEFORE the toggle and cannot know about
    /// it, so a server switched off mid-check kept its old row until the ten-minute timer came
    /// round — a stale answer that reads as the click having done nothing.
    var mcpRefresh = MCPRefreshPoll()
    /// The last switch the backend did not apply, for the MCP tab to say why the row sprang back.
    /// Cleared by the next switch that takes and by closing the panel.
    var mcpSwitchRefusal: SwitchRefusal?

    // MARK: self-quit lifecycle — the decision is in AppLifecycle.swift

    // Asking LaunchServices about the desktop app on a timer is a synchronous XPC round-trip;
    // workspace launch/terminate notifications keep this flag instead. The authoritative query
    // runs only at the quit decision, so a missed notification can delay a quit by one debounce
    // but can never quit under a live app.
    var desktopRunning = false

    var claudeProbedAt: Double = 0
    var claudeWasRunning = false
}

#if PANEL_PREVIEW
PanelPreview.run()
#else
// CONTROL_BAR_RENDER_USAGE=<dir> draws the Usage window from a directory of fixture files into
// PNGs and exits. First of all, before the controller exists: a status item, the timers, the
// hooks check and the backend must not start for a process that is only here to draw — it never
// reads the real state directory, the network or the Keychain. See UsageRender.swift.
if let output = ProcessInfo.processInfo.environment["CONTROL_BAR_RENDER_USAGE"] {
    exit(UsageRender.run(output: output, environment: ProcessInfo.processInfo.environment))
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let controller = StatusController()
app.delegate = controller
app.run()
#endif
