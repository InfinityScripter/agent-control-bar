import SwiftUI
import UserNotifications

private extension SettingsPage {
    var presentation: (icon: String, tint: Color, hint: String) {
        switch self {
        case .agents: return ("terminal.fill", .indigo, "Connect an agent, then send a new prompt to see its session in Live.")
        case .services: return ("checklist", .teal, "Choose which subscriptions to show. For Claude Code running on Z.ai, select Z.ai.")
        case .limits: return ("speedometer", .orange, "Connect accounts and choose where the app checks your remaining usage.")
        case .menuBar: return ("menubar.rectangle", .blue, "Choose what stays visible next to the clock.")
        case .panel: return ("rectangle.split.2x1.fill", .purple, "Choose what opens when you click the menu bar icon.")
        case .icons: return ("pawprint.fill", .pink, "Pick an icon or an animated pet. Changes appear immediately.")
        case .sounds: return ("bell.fill", .red, "Choose when to hear a sound or see a banner.")
        case .privacy: return ("hand.raised.fill", .blue, "See where session data and account keys are stored.")
        case .about: return ("info.circle.fill", .gray, "Check your installed version and see what changed.")
        }
    }
}

struct SettingsView: View {
    @ObservedObject var store: SettingsStore

    private var selection: Binding<SettingsPage?> {
        Binding(get: { store.navigation.isSearching ? nil : store.navigation.page },
                set: { if let page = $0 { store.navigation.select(page) } })
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                PanelSearchField(prompt: "Search settings", query: $store.navigation.query) {
                    if store.navigation.query.isEmpty {
                        Text("⌘F").foregroundStyle(.secondary).accessibilityHidden(true)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                List(selection: selection) {
                    Section("Connections") { pages([.agents, .services, .limits]) }
                    Section("Display") { pages([.menuBar, .panel, .icons]) }
                    Section("App") { pages([.sounds, .privacy, .about]) }
                }
                .listStyle(.sidebar)
            }
            .frame(width: 202)
            .background(.regularMaterial)
            Divider()
            detail
        }
        .onExitCommand(perform: store.navigation.query.isEmpty ? nil : { store.navigation.query = "" })
    }

    private func pages(_ items: [SettingsPage]) -> some View {
        ForEach(items, id: \.self) { item in
            let style = item.presentation
            HStack(spacing: 9) {
                Image(systemName: style.icon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 23, height: 23)
                    .background(style.tint.gradient, in: RoundedRectangle(cornerRadius: 6))
                    .accessibilityHidden(true)
                Text(item.rawValue).foregroundStyle(.primary)
            }
            .padding(.vertical, 3)
            .tag(item)
        }
    }

    private var detail: some View {
        let nav = store.navigation
        let topics = nav.topics(codexPresent: store.codexPresent, analyticsConfigured: store.analyticsConfigured)
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(nav.isSearching ? "Search Results" : nav.page.rawValue)
                    .font(.title2.bold())
                Text(nav.isSearching ? "Edit a setting here, or clear the search to go back." : nav.page.presentation.hint)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 12)
            Divider()
            if topics.isEmpty {
                VStack(spacing: 9) {
                    Image(systemName: "magnifyingglass").font(.title).foregroundStyle(.secondary)
                    Text("No matching settings").font(.headline)
                    Text("Try an agent name, “timer” or “API key”.").foregroundStyle(.secondary)
                    Button("Clear search") { store.navigation.query = "" }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Form {
                    ForEach(topics, id: \.self) { topic in
                        SettingsSection(topic: topic, store: store)
                    }
                }
                .formStyle(.grouped)
                .id(topics)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct SettingsSection: View {
    let topic: SettingsTopic
    @ObservedObject var store: SettingsStore

    var body: some View {
        Section {
            controls
        } header: {
            HStack(spacing: 6) {
                if let provider {
                    ProviderHeaderMark(provider: provider.id, size: 16)
                }
                Text(topic.title)
                if store.navigation.isSearching {
                    Spacer()
                    Text(topic.page.rawValue).font(.caption).foregroundStyle(.secondary)
                }
            }
        } footer: {
            if let message = explanation {
                Text(message).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private static let bugReport = URL(string:
        "https://github.com/InfinityScripter/agent-control-bar/issues/new?template=bug_report.yml")!

    private var provider: Provider? {
        switch topic {
        case .claude, .claudeLimits, .claudePet, .menuIcon: return .claude
        case .codex, .codexLimits, .codexPet, .servers: return .codex
        case .cursor: return .cursor
        case .antigravity, .antigravityLimits: return .antigravity
        case .grok: return .grok
        case .opencode, .openCodeSessions: return .opencode
        default: return nil
        }
    }

    @ViewBuilder
    private var controls: some View {
        switch topic {
        case .claude:
            claudeStatus
            if store.hooksManaged {
                Toggle("Answer permission prompts in the panel", isOn: store.answersPrompts)
            }
        case .codex: codexSetup
        case .cursor: cursorSetup
        case .antigravity: antigravitySetup
        case .openCodeSessions: Toggle("Sessions in local T3 Code", isOn: store.t3OpenCode)
        case .terminal:
            Toggle("Open the exact terminal tab", isOn: store.exactTerminalFocus)
        case .repair: repairHooks
        case .services:
            ForEach(topic.services(matching: store.navigation.searchText)) { service in
                Toggle(service.selectionTitle, isOn: store.modelServiceVisible(service))
            }
        case .accounts:
            ForEach(topic.services(matching: store.navigation.searchText)) { service in
                serviceAccountRow(service)
            }
        case .claudeLimits:
            Toggle("Check limits with Anthropic", isOn: store.oauthLimits)
            pollLine(store.limitsPollStatus)
        case .codexLimits:
            Toggle("Check limits with Codex", isOn: store.codexLimits)
        case .antigravityLimits:
            Toggle("Check limits with agy", isOn: store.antigravityLimits)
            pollLine(store.antigravityPollStatus)
        case .grok:
            Toggle("Check Grok limits", isOn: store.grokLimits)
            pollLine(store.grokInstalled ? store.pollStatus(Provider.grok.id) : "grok was not found on this Mac.")
        case .opencode:
            Toggle("Check OpenCode Go limits", isOn: store.opencodeLimits)
            pollLine(store.opencodeInstalled ? store.pollStatus(Provider.opencode.id) : "No OpenCode data on this Mac.")
        case .resetOdds:
            Toggle("Fetch predictions from whenreset.app", isOn: store.resetOdds)
        case .appearance: menuBarMode
        case .activity:
            Toggle("Show elapsed time", isOn: store.showTimer)
                .disabled(store.menuBarAppearance.wrappedValue != .agentIcons)
            if store.menuBarAppearance.wrappedValue != .agentIcons {
                Button("Switch to Agent icons to use the timer") {
                    store.menuBarAppearance.wrappedValue = .agentIcons
                }
            }
            Toggle("Rotate thinking words", isOn: store.thinkingWords)
        case .idle:
            Toggle("Keep in menu bar when idle", isOn: store.keepInMenuBar)
        case .blocks: panelBlocks
        case .layout:
            Picker("Show providers", selection: store.limitsLayout) {
                ForEach(PanelLimitsLayout.allCases) { layout in
                    Text(layout.title).tag(layout)
                }
            }
        case .shortcut:
            Picker("Open the panel from any app", selection: store.panelHotKey) {
                ForEach(PanelHotKey.allCases, id: \.self) { key in Text(key.title).tag(key) }
            }
            if store.panelHotKeyFailed {
                Label("macOS refused this shortcut. Pick another one.", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
        case .motion: motion
        case .servers:
            Toggle("Include Codex servers", isOn: store.codexServers)
        case .menuIcon:
            MenuBarIconPicker(store: store)
            Picker("Color", selection: store.iconSystem) {
                Text("Orange").tag(false)
                Text("System").tag(true)
            }
            .disabled(store.iconIsPet)
        case .claudePet:
            PetPicker(store: store, provider: .claude, selection: store.pet, role: "your Claude session icon")
        case .codexPet:
            PetPicker(store: store, provider: .codex, selection: store.codexPet, role: "your Codex icon")
        case .attention:
            Picker("Sound", selection: store.needsYouSound) {
                Text("Off").tag("")
                ForEach(NeedsYouSound.choices, id: \.self) { name in Text(name).tag(name) }
            }
            Toggle("Show a banner", isOn: store.needsYouBanner)
        case .chime:
            Picker("Chime", selection: store.soundThreshold) {
                Text("Off").tag(0.0)
                Text("Every turn").tag(0.1)
                Text("After 1 minute or more").tag(60.0)
                Text("After 5 minutes or more").tag(300.0)
                Text("After 15 minutes or more").tag(900.0)
            }
        case .paceAlerts:
            Toggle("Warn when a week is spent too fast", isOn: store.paceAlerts)
        case .limitBack:
            Toggle("Say when the 5-hour limit is back", isOn: store.limitBack)
        case .notifications: notifications
        case .analytics:
            Toggle("Send an anonymous daily report", isOn: store.analytics)
                .disabled(store.analyticsBlockedByEnvironment)
        case .access: dataAccess
        case .version:
            LabeledContent(store.appName, value: store.version)
            Button("What’s new in \(store.version)") { store.showWhatsNew() }
            Link("Report a problem", destination: Self.bugReport)
        case .updates: updates
        case .uninstall:
            if store.hooksManaged {
                Button("Uninstall…") { store.uninstall() }
                    .disabled(store.hooksChecking || store.cursorHooksBusy || store.antigravityHooksBusy)
            } else {
                Text("Only the copy in Applications can uninstall itself.")
            }
        }
    }

    @ViewBuilder
    private var notifications: some View {
        if let status = store.notificationAuthorization {
            if status == .notDetermined {
                Text("macOS will ask for permission when the first notification is ready.")
            } else {
                if status == .denied {
                    Label("Off in System Settings", systemImage: "bell.slash").foregroundStyle(.secondary)
                }
                Button("Open notification settings…") { store.openNotificationSettings() }
            }
        } else {
            Text("Notification status unavailable").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var claudeStatus: some View {
        if !store.hooksManaged {
            Label("Open the app from Applications to connect Claude Code.", systemImage: "folder")
        } else if let problem = store.hooksHealth.problem {
            Label(problem.title, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(problem.reason).textSelection(.enabled)
            if let hint = problem.hint { Text(LocalizedStringKey(hint)).textSelection(.enabled) }
        } else if store.hooksHealth == .unchecked {
            Label("Checking hooks…", systemImage: "clock")
        } else {
            Label("Session hooks installed", systemImage: "checkmark.circle.fill")
        }
    }

    @ViewBuilder
    private var codexSetup: some View {
        if case .codexNotWritten(let reason) = store.hooksHealth {
            Label("Couldn’t write the Codex hooks", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(reason).textSelection(.enabled)
        } else if store.codexPresent {
            switch store.codexHooks {
            case .notAsked:
                Label("Waiting for Codex to confirm hook status", systemImage: "clock")
            case .notInstalled:
                Label("No hooks found. Open Agents and repair session hooks.", systemImage: "exclamationmark.triangle")
            case .approved:
                Label("Session hooks approved", systemImage: "checkmark.circle.fill")
            case .waiting(let count):
                Label(count == 1 ? "1 hook needs approval" : "\(count) hooks need approval",
                      systemImage: "exclamationmark.circle.fill")
                    .foregroundStyle(.orange)
            }
            HStack {
                Button("Show file") { store.revealCodexHooks() }.help(CodexHookTrust.fileHelp)
                if store.codexHooks != .approved && store.codexHooks != .notInstalled {
                    Button(store.codexHooksChecking ? "Approving…" : "Approve") { store.approveCodexHooks() }
                        .disabled(store.codexHooksChecking)
                        .help("Ask Codex to approve only this app’s hooks.")
                }
            }
            if store.codexApproveFailed {
                Text(CodexHookTrust.noAnswer).foregroundStyle(.orange)
            }
        } else {
            Label("Open Codex once, then reopen Settings.", systemImage: "info.circle")
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var cursorSetup: some View {
        if let enabled = store.cursorHooksEnabled {
            Toggle("Editor and terminal sessions", isOn: Binding(get: { enabled }, set: store.updateCursorHooks))
                .disabled(store.cursorHooksBusy)
        } else if store.hooksManaged {
            Button(store.cursorHooksBusy ? "Checking editor hooks…" : "Check editor hooks") {
                store.updateCursorHooks(nil)
            }.disabled(store.cursorHooksBusy)
        } else {
            Text("Move the app to Applications to enable Cursor editor and terminal hooks.")
        }
        if let error = store.cursorHookError { Text(error).font(.footnote) }
        Toggle("Sessions in local T3 Code", isOn: store.t3Cursor)
    }

    @ViewBuilder
    private var antigravitySetup: some View {
        Toggle("Sessions in local T3 Code", isOn: store.t3Antigravity)
        if let enabled = store.antigravityHooksEnabled {
            Toggle("Terminal sessions (agy)", isOn: Binding(get: { enabled }, set: store.updateAntigravityHooks))
                .disabled(store.antigravityHooksBusy)
        } else if store.hooksManaged {
            Button(store.antigravityHooksBusy ? "Checking agy hooks…" : "Check agy hooks") {
                store.updateAntigravityHooks(nil)
            }.disabled(store.antigravityHooksBusy)
        } else {
            Text("Move the app to Applications to enable Antigravity terminal hooks.")
        }
        if let error = store.antigravityHookError { Text(error).font(.footnote) }
    }

    @ViewBuilder
    private var repairHooks: some View {
        if store.hooksManaged {
            let action = store.codexPresent ? "Reinstall hooks and approve in Codex" : "Install hooks again"
            Button(store.hooksChecking ? "Checking…" : action) { store.checkHooks() }
                .disabled(store.hooksChecking || store.codexHooksChecking)
        } else {
            Text("Only the copy in Applications can install hooks.")
        }
    }

    @ViewBuilder
    private func pollLine(_ message: String) -> some View {
        if !message.isEmpty {
            Text(message).font(.callout).foregroundStyle(.secondary)
        }
    }

    private func serviceAccountRow(_ service: ModelService) -> some View {
        let account = store.serviceAccount(service)
        let visible = store.modelServiceVisible(service).wrappedValue
        return VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    Text(service.accountTitle).fontWeight(.medium).fixedSize()
                    Spacer()
                    accountButtons(service, account: account, visible: visible)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text(service.accountTitle).fontWeight(.medium)
                    accountButtons(service, account: account, visible: visible)
                }
            }
            Text(serviceAccountStatus(account, visible: visible))
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private func accountButtons(_ service: ModelService, account: ServiceUsageBoard.Account, visible: Bool) -> some View {
        HStack {
            Button(account.status.hasKey ? "Replace key…" : "Set key…") { store.editServiceKey(service) }
            if account.status.hasKey || !visible || account.status == .failed(.keychainUnavailable) {
                Button("Remove key…") { store.removeServiceKey(service) }
            }
            Button("Refresh") { store.refreshServiceUsage(service) }
                .disabled(!visible || account.request != nil)
        }
        .fixedSize()
    }

    private func serviceAccountStatus(_ account: ServiceUsageBoard.Account, visible: Bool) -> String {
        if !visible { return "Hidden in Services. Account checks are paused." }
        if account.request != nil { return "Checking account…" }
        switch account.status {
        case .unknown, .notConfigured: return "Set a key to show account figures."
        case .keySaved: return "Key saved in macOS Keychain."
        case .ready(_, let measuredAt):
            return "Updated " + measuredAt.formatted(.relative(presentation: .named))
        case .failed(let error): return error.message
        }
    }

    private var menuBarMode: some View {
        HStack(spacing: 8) {
            modeChoice(.agentIcons, "Agent icons") {
                HStack(spacing: 6) {
                    ProviderHeaderMark(provider: Provider.claude.id, size: 18)
                    ProviderHeaderMark(provider: Provider.codex.id, size: 18)
                    if store.showTimer.wrappedValue {
                        Text("1m 24s").font(.caption.monospacedDigit())
                    }
                }
            }
            modeChoice(.workingCount, "Working count") {
                Image(nsImage: MenuBarImage.workingCount(2, amber: StatusController.amber)).renderingMode(.template)
            }
            modeChoice(.iconOnly, "Icon only") {
                Image(systemName: "command.square").font(.title2)
            }
        }
        .padding(.vertical, 4)
    }

    private func modeChoice<Preview: View>(_ mode: MenuBarAppearance, _ label: String,
                                          @ViewBuilder preview: () -> Preview) -> some View {
        let picked = store.menuBarAppearance.wrappedValue == mode
        let box = RoundedRectangle(cornerRadius: 9, style: .continuous)
        return Button {
            store.menuBarAppearance.wrappedValue = mode
        } label: {
            VStack(spacing: 6) {
                preview().frame(height: 24).accessibilityHidden(true)
                Text(label).font(.callout.weight(.medium))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(picked ? Color.accentColor.opacity(0.10) : Color.secondary.opacity(0.05), in: box)
            .overlay(box.strokeBorder(picked ? Color.accentColor : Color.secondary.opacity(0.22),
                                      lineWidth: picked ? 2 : 1))
            .contentShape(box)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(picked ? .isSelected : [])
    }

    @ViewBuilder
    private var panelBlocks: some View {
        Toggle("Usage limits", isOn: store.panelBlock(\.limits))
        Toggle("Reset odds card", isOn: store.panelBlock(\.chance))
        Toggle("Sessions", isOn: store.panelBlock(\.sessions))
        Toggle("MCP servers and tools", isOn: store.panelBlock(\.mcp))
        Button("Show all sections") { store.showAllPanelBlocks() }
    }

    @ViewBuilder
    private var motion: some View {
        Picker("Panel animations", selection: store.motionLevel) {
            ForEach(Motion.Level.allCases, id: \.self) { level in
                Text(level.title).tag(level)
            }
        }
        if Motion.systemReducesMotion {
            Label("Reduce Motion is on in System Settings. Moving elements use a crossfade.",
                  systemImage: "info.circle")
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var dataAccess: some View {
        Label("Session history and project paths stay on this Mac.", systemImage: "desktopcomputer")
        Label("Account keys you add here are stored in macOS Keychain.", systemImage: "key")
        Button("Review limit checks and API keys…") { store.navigation.select(.limits) }
        Button("Review session hooks and terminal access…") { store.navigation.select(.agents) }
    }

    @ViewBuilder
    private var updates: some View {
        if let newer = store.newerVersion {
            LabeledContent("Latest release", value: newer)
            Button("What\u{2019}s new in \(newer)") { store.showLatestNotes() }
        } else if store.updateProblem == nil && store.updateCheckedAt != nil {
            Label("This copy is up to date", systemImage: "checkmark.circle")
                .foregroundStyle(.secondary)
        }
        // Shown even beside a newer version already known: that version is still true,
        // but the press did not reach GitHub, and saying nothing is what made the button
        // look dead.
        if let problem = store.updateProblem {
            Label("Couldn\u{2019}t check for updates", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(problem)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
        if let checked = store.updateCheckedAt {
            LabeledContent("Last checked",
                           value: checked.formatted(.dateTime.month(.abbreviated).day().hour().minute()))
        }
        Button(store.updateChecking ? "Checking\u{2026}" : "Check now") { store.checkForUpdate() }
            .disabled(store.updateChecking)
    }

    private var explanation: String? {
        switch topic {
        case .claude:
            return "Hooks tell the app when Claude starts work or needs you. Use Code mode in the desktop app or run claude in a terminal. With answers on, a Bash command waiting in a terminal session shows whole in the panel with Allow once and Deny; the terminal keeps its own prompt."
        case .codex:
            guard store.codexPresent else { return nil }
            return "Codex skips unapproved hooks. Review this app’s scripts in ~/.codex/hooks.json before approving them. They track session activity, token counts and Git status."
        case .cursor:
            return "Editor and terminal sessions use ~/.cursor/hooks.json. T3 Code uses local thread status. You only need a key for account limits."
        case .antigravity:
            return "T3 Code reads local thread status. Terminal support is experimental. Restart agy after enabling it. Other apps using ~/.gemini/config/hooks.json may also report sessions."
        case .openCodeSessions:
            return "T3 Code reads local thread status. For OpenCode in a terminal, add the plugin from docs/integrations/opencode.md. These rows follow Other services."
        case .terminal:
            return "Terminal and iTerm can open the tab running your session. macOS will ask for Automation access on the next click. Other terminals open their last window."
        case .repair:
            return "Use this if new sessions don’t appear. The app checks Node and repairs its entries in ~/.claude/settings.json and ~/.codex/hooks.json. Clicking also approves this app’s hooks in Codex."
        case .services:
            return "Hiding a service hides its sessions and limits. It pauses Claude limit checks and checks for keys you added here. To stop Codex limit checks, turn them off in Limits & Keys."
        case .accounts:
            return "Keys are stored in macOS Keychain and sent only to their own service. Visible accounts refresh every five minutes and when the panel opens. Hide a service in Services to pause checks."
        case .claudeLimits:
            return "Sends Claude Code’s OAuth token only to api.anthropic.com for limits, plan, email and reset credits. When off, only limits from the local status line can appear."
        case .codexLimits:
            return "Uses your Codex sign-in every five minutes and when the panel opens. If Codex can’t answer, the panel shows the last usable reading and its age. Usage also checks your account email daily."
        case .antigravityLimits:
            return "Runs agy usage every 15 minutes or when the panel opens after five minutes. The command uses your sign-in and may report its own usage to Google."
        case .grok:
            return "Runs grok usage every 15 minutes or when the panel opens after five minutes. With a Cursor sign-in, the app sends the token in ~/.grok/auth.json to Cursor for separate model balances. It never saves a copy."
        case .opencode:
            return "Checks your allowance every 15 minutes or when the panel opens after five minutes. The app sends OpenCode’s key only to opencode.ai and never saves a copy."
        case .resetOdds:
            return "Checks for early Claude and Codex resets at most every 15 minutes, without sending account details. Turn this off to hide the card and stop requests."
        case .appearance:
            switch store.menuBarAppearance.wrappedValue {
            case .agentIcons: return "See which agents are active. Pick their artwork in Icons & Pets."
            case .workingCount: return "A single number shows how many sessions are working across the services you selected. While any need you, the ring turns amber and counts them instead."
            case .iconOnly: return "Keep one icon by the clock. Click it to see all your sessions."
            }
        case .activity:
            return "Elapsed time appears next to agent icons. Thinking words change while an agent works."
        case .idle:
            return "Keep the app running between sessions. Enabled account checks continue. With no session and the panel closed, the regular MCP check pauses. Choose Quit in the panel to stop checks."
        case .blocks:
            return "Hiding a section leaves its data sources and alerts on. To stop checks, open Limits & Keys."
        case .layout:
            return "Rows show all providers together. The switcher gives one provider the full width. You’ll see the difference with two or more providers."
        case .shortcut:
            return "Opens Live with the first session picked, so Return goes straight to the one that needs you. Press it again to close the panel. In the panel, use ↑ ↓ to pick a session and ← → for its details."
        case .motion:
            return store.motionLevel.wrappedValue == .off
                ? "Panel transitions and row pets stop moving. Menu bar icons still show activity."
                : store.motionLevel.wrappedValue.detail
        case .servers:
            return "To list tools in the MCP tab, Codex starts each configured server. Turn this off to skip those checks."
        case .menuIcon:
            return store.iconIsPet ? "Pets keep their original colors." : "System adapts to a light or dark menu bar. Orange stays the same."
        case .claudePet, .codexPet:
            return "Choose Default to use the agent’s logo. Reopen Settings to find new pets from ~/.codex/pets, Codex or ChatGPT."
        case .attention:
            return "Choose a sound to preview it. Both come when a session needs a reply. They stay quiet if its app is in front, unless that’s a terminal with agents in several tabs. Click the banner to open the session. T3 Code shows banners for its own sessions."
        case .chime:
            return "Play a chime only after work takes this long. Shorter turns stay quiet."
        case .paceAlerts:
            return "A notification when a weekly limit is being spent faster than the week passes: at 30% used, at 50% used and with 10% left, once each per week and per agent."
        case .limitBack:
            return "If a 5-hour limit gets down to 10% left, one notification at the time it resets. The app has to be running then: if you close your agents while you wait, turn on Keep in menu bar when idle."
        case .notifications:
            return "macOS controls banners for sessions that need you, MCP server changes, a weekly limit spent too fast, a 5-hour limit that is back, Claude sign-in problems and app updates."
        case .analytics:
            if store.analyticsBlockedByEnvironment {
                return "\(AnalyticsPing.optOutVariable) is set. The app won’t send reports."
            }
            return "Sends the app version, macOS version, chip and installation method without an identifier. The first report waits a day. Turn this off to stop reports."
        case .version:
            return "Report a problem opens a form on GitHub in your browser. The app fills in and sends nothing."
        case .access:
            return nil
        case .updates:
            return "The app checks GitHub releases once a day."
        case .uninstall:
            return "Removes the app’s hooks, restores your status line and moves the app to the Trash."
        }
    }
}
