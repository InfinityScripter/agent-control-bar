import SwiftUI

/// The pages of the Settings window.
///
/// A flat list, not the sectioned and searchable sidebar a large app needs: there are five pages,
/// and a search field over five rows is furniture rather than navigation. The shape is here to
/// grow into — a case added here shows up in the sidebar and in the switch below, and nowhere
/// else has to be told about it.
enum SettingsPage: String, CaseIterable, Identifiable {
    case general, appearance, motion, sounds, about

    /// The page itself, so the sidebar's selection is a page rather than a raw string.
    var id: SettingsPage { self }

    var title: String {
        switch self {
        case .general:    return "General"
        case .appearance: return "Appearance"
        case .motion:     return "Motion"
        case .sounds:     return "Sounds"
        case .about:      return "About"
        }
    }

    var icon: String {
        switch self {
        case .general:    return "gearshape"
        case .appearance: return "paintbrush"
        case .motion:     return "wand.and.rays"
        case .sounds:     return "speaker.wave.2"
        case .about:      return "info.circle"
        }
    }
}

/// Everything that used to sit under Options in the dropdown, plus the version line and the
/// release notes. They moved out for the same reason: a panel read at a glance — which sessions
/// are running, which servers answered, how much of the limit is gone — should not also be where
/// an animation style gets picked or a version number is parked.
struct SettingsView: View {
    @ObservedObject var store: SettingsStore
    private let _page = State<SettingsPage?>(initialValue: .general)
    private var page: SettingsPage? {
        get { _page.wrappedValue }
        nonmutating set { _page.wrappedValue = newValue }
    }

    var body: some View {
        NavigationSplitView {
            List(selection: _page.projectedValue) {
                ForEach(SettingsPage.allCases) { item in
                    Label(item.title, systemImage: item.icon).tag(item)
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 168, ideal: 180, max: 220)
        } detail: {
            detail.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        // .balanced rather than .prominentDetail: the sidebar is four rows and never needs to be
        // collapsed out of the way, and the detail pane is the same width either way.
        .navigationSplitViewStyle(.balanced)
    }

    @ViewBuilder
    private var detail: some View {
        // An unset selection is only possible for the instant before the sidebar settles; General
        // is what the window opens on, so it is also what an empty selection shows.
        switch page ?? .general {
        case .general:    GeneralSettings(store: store)
        case .appearance: AppearanceSettings(store: store)
        case .motion:     MotionSettings(store: store)
        case .sounds:     SoundsSettings(store: store)
        case .about:      AboutSettings(store: store)
        }
    }
}

private struct GeneralSettings: View {
    @ObservedObject var store: SettingsStore

    /// The environment variable wins over the switch, and a disabled switch with no explanation
    /// reads as broken, so the footer says which of the two is in charge.
    private var analyticsFooter: String {
        if store.analyticsBlockedByEnvironment {
            return "Switched off by \(AnalyticsPing.optOutVariable) in this app\u{2019}s environment; "
                + "the setting here does nothing while it is set."
        }
        return "Once a day, so the project can count how many copies are in use: app version, "
            + "macOS version, chip and install channel, with no identifier of any kind. The first "
            + "ping waits a day after this switch is first seen. Off means the request never "
            + "happens. PRIVACY.md has the exact bytes."
    }

    // The two footers below are typed constants rather than `+` chains written inside Text().
    // In there every `+` between literals multiplies the overloads the type checker has to weigh,
    // and this body — a nine-part chain and a three-part one — was past what Swift 6.0.3 will
    // solve at all: "unable to type-check this expression in reasonable time". CI's newer compiler
    // took it, which is how it shipped; the plugin compiles the app on the user's own Mac, with
    // whatever Swift that Mac's Command Line Tools carry, and there `build.sh` simply failed.
    private static let limitsFooter: String = "Polls Anthropic's usage endpoint with your own Claude "
        + "OAuth token, which is sent to api.anthropic.com and nowhere else. The same request "
        + "brings the plan, the account e-mail and the banked reset credits the Usage window "
        + "shows; they stay on this Mac. With this off, the 5h and 7d bars only move when a "
        + "status line happens to write them, and the Usage window has no account details.\n\n"
        + "Limit reset odds asks whenreset.app at most every 15 minutes for its estimate of an early "
        + "Claude or Codex limit reset, built from past vendor announcements. A plain public request "
        + "with no key and nothing about you in it. Off removes the card and stops the request."

    private static let notificationsFooter: String = "Silent while this is off: MCP servers going "
        + "down or coming back, a signed-out Claude Code account, app updates and the one-time "
        + "notice about the anonymous usage ping. macOS asks for permission once per app; after a "
        + "refusal only System Settings can switch them back on."

    // The one switch here that costs a macOS permission, so the footer says so before the switch is
    // touched rather than after — the modal on enabling is the second telling, not the first.
    private static let exactFocusFooter: String = "Off, a click on a session brings its terminal to "
        + "the front, and macOS lands you on whichever window you used last. On, it jumps to the "
        + "exact window and tab that session runs in.\n\n"
        + "This needs to control your terminal, so macOS asks once on the next click. Terminal and "
        + "iTerm only — every other terminal keeps the old behaviour, because none of them tells "
        + "anyone which tab is which. Revoke it any time in Privacy & Security → Automation."

    private static let codexFooter: String = "Current account limits are requested through Codex every five minutes "
        + "and when the menu-bar panel opens, using Codex's own sign-in. If Codex cannot answer, "
        + "the latest usable session snapshot is shown with its original measurement time. Once "
        + "a day Codex is also asked for the account e-mail the Usage window shows.\n\n"
        + "The second switch lists Codex's own MCP servers in the MCP tab, with the same switches. "
        + "Asking Codex for the tool names starts each configured server, the way Codex itself "
        + "does — so with a slow server, turn this off and the servers stop being asked."

    /// Whether Codex is running this app's hooks, and the two things a person can do about it.
    ///
    /// Here as well as in the panel, because the two answer different questions. The panel's block
    /// appears only while sessions are missing and goes away the moment they are not — it is the
    /// explanation for something being wrong. This row is the standing answer to "is it on?", which
    /// is a thing to be able to check afterwards, and at leisure, rather than only in the minute it
    /// broke. It is also the only place the state shows for somebody who approved on install and
    /// never saw the block at all.
    private var codexHooksRow: some View {
        HStack {
            switch store.codexHooks {
            case .notAsked:
                Label("Hook trust: not asked yet", systemImage: "questionmark.circle")
            case .notInstalled:
                Label("Hooks not installed in Codex", systemImage: "exclamationmark.triangle")
            case .approved:
                Label("Hooks approved", systemImage: "checkmark.circle")
            case .waiting(let n):
                Label(n == 1 ? "1 hook not approved" : "\(n) hooks not approved",
                      systemImage: "exclamationmark.triangle")
            }
            Spacer()
            Button("Show file") { store.revealCodexHooks() }
                .help("Opens ~/.codex/hooks.json in the Finder — the exact entries Codex asks you "
                      + "to trust. They all run one script this app installed; it writes one small "
                      + "file per session and reads nothing else.")
            Button("Approve") { store.approveCodexHooks() }
                .help("Has Codex record its approval of this app's hooks — only these, with the "
                      + "hash Codex computes itself — then asks it again.")
        }
    }

    var body: some View {
        Form {
            Section {
                Picker("Appearance", selection: store.menuBarAppearance) {
                    Text("Agent icons").tag(MenuBarAppearance.agentIcons)
                    Text("Working session count").tag(MenuBarAppearance.workingCount)
                    Text("Icon only").tag(MenuBarAppearance.iconOnly)
                }
                // "in menu bar", because the dropdown rows keep their own timers regardless: a
                // switch reading "Show timer" that leaves timers visible reads as broken.
                Toggle("Timer in menu bar", isOn: store.showTimer)
                    .disabled(store.menuBarAppearance.wrappedValue != .agentIcons)
                Toggle("Thinking words", isOn: store.thinkingWords)
            } header: {
                Text("Menu bar")
            } footer: {
                Text("Icon only keeps the panel one click away. Choose the subscriptions shown below.")
            }
            Section {
                ForEach(ModelService.allCases) { service in
                    Toggle(service.selectionTitle, isOn: store.modelServiceVisible(service))
                }
            } header: {
                Text("Subscriptions and services")
            } footer: {
                Text("Choose which subscriptions appear in the menu bar and panel. The working count includes sessions using the selected services.")
            }
            Section {
                Toggle("Limits", isOn: store.panelBlock(\.limits))
                Toggle("Chance", isOn: store.panelBlock(\.chance))
                Toggle("Sessions", isOn: store.panelBlock(\.sessions))
                Toggle("MCP", isOn: store.panelBlock(\.mcp))
                Button("Show all") { store.showAllPanelBlocks() }
                    .help("Shows every panel block without enabling disabled data sources.")
            } header: {
                Text("Panel")
            } footer: {
                Text("Choose which blocks appear in the panel. Data collection and notifications stay on their existing settings.")
            }
            // Only once macOS holds a refusal: before the app has ever asked, System Settings has
            // no row for it and the button would open a pane with nothing to switch.
            if store.notificationsDenied {
                Section {
                    Label("Off in System Settings", systemImage: "bell.slash")
                        .foregroundStyle(.secondary)
                    Button("Open notification settings\u{2026}") { store.openNotificationSettings() }
                } header: {
                    Text("Notifications")
                } footer: {
                    Text(Self.notificationsFooter)
                }
            }
            Section {
                Toggle("Exact terminal focus", isOn: store.exactTerminalFocus)
            } header: {
                Text("Sessions")
            } footer: {
                Text(Self.exactFocusFooter)
            }
            Section {
                ForEach(ServiceUsageBoard.services) { service in
                    serviceAccountRow(service)
                }
            } header: {
                Text("Connected accounts")
            } footer: {
                Text("Keys stay in macOS Keychain. Enabled accounts refresh every five minutes or when you open the panel. Hide a service to pause its checks.")
            }
            Section {
                Toggle("Limits via Anthropic API", isOn: store.oauthLimits)
                if !store.limitsPollStatus.isEmpty {
                    Text(store.limitsPollStatus)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Toggle("Limit reset odds", isOn: store.resetOdds)
            } header: {
                Text("Limits")
            } footer: {
                Text(Self.limitsFooter)
            }
            Section {
                Toggle("Codex limits", isOn: store.codexLimits)
                Toggle("Codex MCP servers", isOn: store.codexServers)
                if store.codexPresent {
                    codexHooksRow
                    if store.codexApproveFailed {
                        Text(CodexHookTrust.noAnswer)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("Codex")
            } footer: {
                Text(Self.codexFooter)
            }
            cursorSection
            antigravitySection
            grokSection
            opencodeSection
            if store.analyticsConfigured {
                Section {
                    Toggle("Anonymous usage ping", isOn: store.analytics)
                        .disabled(store.analyticsBlockedByEnvironment)
                } header: {
                    Text("Usage")
                } footer: {
                    Text(analyticsFooter)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var cursorSection: some View {
        Section {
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
        } header: {
            Text("Cursor")
        } footer: {
            Text("Editor and terminal sessions use ~/.cursor/hooks.json. T3 Code sessions use the local thread status.")
        }
    }

    private var antigravitySection: some View {
        Section {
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
            Toggle("Antigravity limits", isOn: store.antigravityLimits)
            if !store.antigravityPollStatus.isEmpty {
                Text(store.antigravityPollStatus)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Antigravity")
        } footer: {
            Text(Self.antigravityFooter)
        }
    }

    private static let antigravityFooter: String = "T3 Code sessions are read from its local thread "
        + "status, read-only. Terminal sessions add hooks to ~/.gemini/config/hooks.json under the "
        + "key agent-control-bar; agy sessions already running appear after agy restarts. Terminal "
        + "sessions are experimental and not yet tested with a live agy run. Other Antigravity apps "
        + "that read the same file report their sessions here too.\n\n"
        + "Runs agy usage every 15 minutes, and when the panel opens if the last check is over 5 "
        + "minutes old, using agy's own sign-in. Each check starts agy, which may report its own "
        + "usage to Google. Only quota names, percentages and reset times are kept; nothing else agy "
        + "prints is saved."

    private var grokSection: some View {
        Section {
            Toggle("Grok limits", isOn: store.grokLimits)
            pollLine(store.grokInstalled ? store.pollStatus(Provider.grok.id) : Self.grokMissing)
        } header: {
            Text("Grok")
        } footer: {
            Text(Self.grokFooter)
        }
    }

    private var opencodeSection: some View {
        Section {
            Toggle("OpenCode Go limits", isOn: store.opencodeLimits)
            pollLine(store.opencodeInstalled ? store.pollStatus(Provider.opencode.id) : Self.opencodeMissing)
        } header: {
            Text("OpenCode Go")
        } footer: {
            Text(Self.opencodeFooter)
        }
    }

    @ViewBuilder
    private func pollLine(_ text: String) -> some View {
        if !text.isEmpty {
            Text(text)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private static let grokMissing: String = "grok was not found in ~/.local/bin, /opt/homebrew/bin or /usr/local/bin."
    private static let opencodeMissing: String = "No OpenCode data on this Mac."
    private static let grokFooter: String = "Runs grok usage every 15 minutes, and when the panel opens if "
        + "the last check is over 5 minutes old. grok answers with its own sign-in, through its own "
        + "service; this app sends nothing to xAI. When grok is signed in through Cursor, the app "
        + "also sends that sign-in's token from ~/.grok/auth.json to Cursor, which issued it, to "
        + "split the plan into Cursor models and Other models; the token is read, never saved or "
        + "changed. Only the plan name, percentages and reset times are kept."
    private static let opencodeFooter: String = "Asks opencode.ai for OpenCode Go's limits every 15 "
        + "minutes, and when the panel opens if the last check is over 5 minutes old. Each check "
        + "sends the key OpenCode stored on this Mac to opencode.ai, the service it belongs to; the "
        + "key is read, never saved or changed. Only percentages and reset times are kept. Turn "
        + "this off to send nothing."

    private func serviceAccountRow(_ service: ModelService) -> some View {
        let account = store.serviceAccount(service)
        let visible = store.modelServiceVisible(service).wrappedValue
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(service.accountTitle)
                    .fontWeight(.medium)
                Spacer()
                Button(account.status.hasKey ? "Replace key…" : "Set key…") { store.editServiceKey(service) }
                if account.status.hasKey || !visible || account.status == .failed(.keychainUnavailable) {
                    Button("Remove key") { store.removeServiceKey(service) }
                }
                Button("Refresh") { store.refreshServiceUsage(service) }
                    .disabled(!visible || account.request != nil)
            }
            Text(serviceAccountStatus(account, visible: visible))
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private func serviceAccountStatus(_ account: ServiceUsageBoard.Account, visible: Bool) -> String {
        if !visible { return "Hidden. Account checks are paused." }
        if account.request != nil { return "Checking account…" }
        switch account.status {
        case .unknown, .notConfigured: return "Set a key to show account figures."
        case .keySaved: return "Key saved in macOS Keychain."
        case .ready(_, let measuredAt):
            return "Updated " + measuredAt.formatted(.relative(presentation: .named))
        case .failed(let error): return error.message
        }
    }
}

private struct AppearanceSettings: View {
    @ObservedObject var store: SettingsStore

    private static let colorFooter: String =
        "System draws the icon as a template — black on a light menu bar, white on a dark one — "
        + "the way every other menu bar icon behaves. Orange keeps the brand colour on both."

    private static let petIconFooter: String =
        "A pet is drawn in its own colours, so the Color setting does not apply to it: the two "
        + "drawn styles are a single shape that can be filled with one colour, and a painted "
        + "sprite has nothing left of itself once it is flattened into one.\n\n"
        + "A pet shows the same three things the crab does — resting, working, waiting for you — "
        + "but it has one animation for working rather than the crab's four degrees of busy."

    private static let codexPetFooter: String =
        "Codex uses this pet in its menu bar icon and session rows. The Codex companion is the "
        + "default where the desktop app is installed. Missing art shows the Codex symbol in the bar."

    private static let petFooter: String =
        "A small animated character at the head of each session row: it rests while the session "
        + "is idle, works while the session works, and looks up when the session needs you.\n\n"
        + "Pets you installed for Codex in ~/.codex/pets are listed here, and so are the ones the "
        + "ChatGPT desktop app brought with it — those are read out of that app where it sits and "
        + "are not copied anywhere, so they are here only while it is installed. The list is "
        + "re-read each time this window opens."

    var body: some View {
        Form {
            Section {
                MenuBarIconPicker(store: store)
                Picker("Color", selection: store.iconSystem) {
                    Text("Orange").tag(false)
                    Text("System").tag(true)
                }
                .disabled(store.iconIsPet)
            } header: {
                Text("Menu bar icon")
            } footer: {
                Text(store.iconIsPet ? Self.petIconFooter : Self.colorFooter)
            }
            Section {
                PetPicker(store: store, selection: store.pet, role: "the pet your Claude rows use")
            } header: {
                Text(store.codexPresent ? "Claude session rows" : "Session rows")
            } footer: {
                Text(Self.petFooter)
            }
            if store.codexPresent {
                Section {
                    PetPicker(store: store, selection: store.codexPet,
                              role: "the pet your Codex icon and rows use")
                } header: {
                    Text("Codex icon and session rows")
                } footer: {
                    Text(Self.codexPetFooter)
                }
            }
            Section {
                Picker("Layout", selection: store.limitsLayout) {
                    ForEach(PanelLimitsLayout.allCases) { layout in
                        Text(layout.title).tag(layout)
                    }
                }
            } header: {
                Text("Limits strip")
            } footer: {
                // Said plainly, because with one provider the picker visibly does nothing, and a
                // setting that appears to do nothing reads as broken.
                Text(store.limitsLayout.wrappedValue.detail + Self.layoutFooter)
            }
        }
        .formStyle(.grouped)
    }

    private static let layoutFooter: String = " This only changes anything once a second provider has figures: "
        + "with one, the strip looks the same either way."
}

private struct MotionSettings: View {
    @ObservedObject var store: SettingsStore

    var body: some View {
        Form {
            Section {
                Picker("Level", selection: store.motionLevel) {
                    ForEach(Motion.Level.allCases, id: \.self) { level in
                        Text(level.title).tag(level)
                    }
                }
            } header: {
                Text("Animation in the panel")
            } footer: {
                Text(store.motionLevel.wrappedValue.detail)
            }
            // Said here rather than left as a mystery: with Reduce Motion on, picking Expressive
            // changes very little, and a setting that visibly does nothing reads as broken.
            if Motion.systemReducesMotion {
                Section {
                    Label("Reduce Motion is on in System Settings, so movement is replaced by a "
                          + "crossfade whatever is picked above.",
                          systemImage: "info.circle")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct SoundsSettings: View {
    @ObservedObject var store: SettingsStore

    var body: some View {
        Form {
            Section {
                Picker("Chime", selection: store.soundThreshold) {
                    Text("Off").tag(0.0)
                    Text("Every turn").tag(0.1)
                    Text("1 min+").tag(60.0)
                    Text("5 min+").tag(300.0)
                    Text("15 min+").tag(900.0)
                }
            } header: {
                Text("When a turn finishes")
            } footer: {
                Text("A threshold rather than a switch: a chime after every two-second turn is "
                     + "noise, one after a turn you walked away from is the point.")
            }
            Section {
                Picker("Sound", selection: store.needsYouSound) {
                    Text("Off").tag("")
                    ForEach(NeedsYouSound.choices, id: \.self) { name in
                        Text(name).tag(name)
                    }
                }
            } header: {
                Text("When Claude needs you")
            } footer: {
                Text("Picking a sound plays it once. Nothing is played when the session's own "
                     + "window is already the one you are looking at.")
            }
        }
        .formStyle(.grouped)
    }
}

/// Where this copy stands. It is here rather than in the panel because a version number is looked
/// up once in a while and read never — the panel says something is out of date when it is, and
/// that banner is the only thing about updating that belongs in a glance.
private struct AboutSettings: View {
    @ObservedObject var store: SettingsStore

    /// A typed constant rather than a `+` chain inside Text(), for the reason spelled out above
    /// GeneralSettings' footers: that shape took the General page past what Swift 6.0.3 would
    /// type-check at all.
    private static let hooksFooter: String = "Sessions reach this app only through hooks \u{2014} "
        + "small Node scripts Claude Code and Codex run on every prompt and tool call. This copy "
        + "writes them into ~/.claude/settings.json and ~/.codex/hooks.json each time it starts, "
        + "then checks that the node they call actually starts. While either fails, it tries again "
        + "every few minutes and says why here and in the panel.\n\n"
        + "Codex skips any hook until it is approved, so the button also approves this app's "
        + "hooks in Codex. Only a click does that, never a launch."

    private static let brewPendingNote: String = "Homebrew has not picked this release up yet. "
        + "Its cask usually follows within a day, and the upgrade command appears here once it has."

    /// The cause is selectable here and not in the panel: this is a normal window, and a path or a
    /// library name is exactly what someone wants to paste into a terminal or a bug report.
    @ViewBuilder
    private var hooksStatus: some View {
        if !store.hooksManaged {
            Label("Not managed by this copy \u{2014} it is not in Applications",
                  systemImage: "minus.circle")
                .foregroundStyle(.secondary)
        } else if let problem = store.hooksHealth.problem {
            Label(problem.title, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(problem.reason)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            if let hint = problem.hint {
                Text(hint)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        } else if case .codexNotWritten(let reason) = store.hooksHealth {
            Label("Installed for Claude", systemImage: "checkmark.circle")
                .foregroundStyle(.secondary)
            Label("Codex hooks weren\u{2019}t written", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(reason)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        } else if store.hooksHealth == .ok {
            Label("Installed", systemImage: "checkmark.circle")
                .foregroundStyle(.secondary)
        } else {
            Label("Checking\u{2026}", systemImage: "clock")
                .foregroundStyle(.secondary)
        }
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("Version", value: store.version)
                Button("What\u{2019}s new in \(store.version)") { store.showWhatsNew() }
            } header: {
                Text(store.appName)
            }
            Section {
                hooksStatus
                if store.hooksManaged {
                    Button(store.hooksChecking ? "Checking\u{2026}" : "Install hooks again") {
                        store.checkHooks()
                    }
                    .disabled(store.hooksChecking)
                }
            } header: {
                Text("Hooks")
            } footer: {
                Text(Self.hooksFooter)
            }
            Section {
                if let newer = store.newerVersion {
                    LabeledContent("Latest release", value: newer)
                    Button("What\u{2019}s new in \(newer)") { store.showLatestNotes() }
                    // Homebrew owns the bundle, and a DMG swapped under it would be undone by the
                    // next `brew upgrade` — so the command is handed over rather than performed.
                    // Only once the cask has the release, though: until then brew answers
                    // "already up to date", and the page says to wait instead.
                    if case .brew = store.updateOffer {
                        LabeledContent("Update with", value: store.brewUpgradeCommand)
                            .textSelection(.enabled)
                    } else if case .brewPending = store.updateOffer {
                        Text(Self.brewPendingNote)
                            .foregroundStyle(.secondary)
                    }
                } else if store.updateProblem == nil {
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
            } header: {
                Text("Updates")
            } footer: {
                Text("Checked once a day against the project\u{2019}s GitHub releases and the "
                     + "Homebrew cask. Nothing about this machine is sent anywhere \u{2014} both "
                     + "are plain public reads.")
            }
        }
        .formStyle(.grouped)
    }
}
