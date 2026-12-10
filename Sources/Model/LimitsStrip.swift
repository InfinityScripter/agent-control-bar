import AppKit

// The panel's limits strip as rows, laid out the way T3 Code lays out a provider's windows in its
// thread details: one well per provider, a header, then one row per window with the name and what
// is left, the bar, the pace arrow and the reset. Everything a row says, which windows get a row
// and how much height the strip takes is decided here, where the model check can see it; the
// SwiftUI views only lay it out. The panel's snapshot code is not compiled by the model check, and
// a tile keyed by its title there let Codex's two reserve windows share one id unnoticed.

// MARK: - Colour

/// How close a window is to running out, judged on what is LEFT, as T3 Code's thread details judge
/// it. No level is the normal case: colour in a bar means only "little left", never which kind of
/// window it is — a coloured bar that is not a warning teaches the eye to skip the ones that are.
///
/// An enum, not a status string: it is worked out in Swift from a percentage and never crosses a
/// JSON file, like LimitPace.
enum LimitLevel: Equatable {
    case warning, critical

    /// T3's thresholds. The menu bar's bars read them too (Gauge.level), so the icon and the
    /// panel change colour on the same figure; they used to be 75% and 90% used.
    static let warningLeft = 20
    static let criticalLeft = 10

    init?(remaining: Int) {
        if remaining <= Self.criticalLeft {
            self = .critical
        } else if remaining <= Self.warningLeft {
            self = .warning
        } else {
            return nil
        }
    }

    /// The bar's fill: T3's --warning and --error. Amber reads the same on both appearances.
    var fill: UsageInk {
        switch self {
        case .warning: return UsageInk(light: 0xfe9a00, dark: 0xfe9a00)
        case .critical: return UsageInk(light: 0xfb2c36, dark: 0xfb414a)
        }
    }

    /// The figure's own colour (T3's --warning-foreground and --error-foreground): the fill
    /// colours as text are about 2.2:1 on a light panel, these about 4.6:1 (worked out, not
    /// measured). The same pair the Usage window draws its warnings in.
    var figure: UsageInk {
        switch self {
        case .warning: return UsageInk(light: 0xbb4d00, dark: 0xffb900)
        case .critical: return UsageInk(light: 0xc10007, dark: 0xff6467)
        }
    }
}

extension LimitPace {
    /// The word UsageLimitText.paceLabel takes, so the panel's arrow says the Usage window's
    /// sentence rather than a second wording of the same three states.
    var word: String {
        switch self {
        case .ahead: return "ahead"
        case .on: return "on"
        case .under: return "under"
        }
    }

    /// The row's arrow. Here rather than in the view so the model check can measure the widest
    /// one beside the widest countdown.
    var glyph: String {
        switch self {
        case .ahead: return "arrow.up.right"
        case .on: return "arrow.right"
        case .under: return "arrow.down.right"
        }
    }
}

// MARK: - Words

enum LimitRowText {
    /// The badge belongs to the name on screen only ("Fable · 7d"). The window's key stays what it
    /// is: it is the row's id, and a summary names a row by it.
    static func name(title: String, badge: String?) -> String {
        badge.map { title + " · " + $0 } ?? title
    }

    /// Names that do not fit the row's first column beside "100%" (the model check measures them),
    /// shortened on screen only; the tooltip and VoiceOver keep the full name. Keyed by the window's
    /// key, which no other provider's window uses.
    static let shortNames = ["monthly_spend": "Spend · mo", "individual": "Credits · mo"]

    /// The row's countdown, from the Usage window's formatter. Its word for the last minute,
    /// "Resets momentarily", is 18 characters in a 62pt column, so that one minute is the panel's
    /// own. A reset that has passed is a dash: what comes next is not knowable, see
    /// NamedWindow.emptied.
    static func reset(_ resetsAt: Double?, now: Double) -> String {
        guard let resetsAt, resetsAt > now else { return "—" }
        if resetsAt - now < 60 { return "↻ <1m" }
        return UsageLimitText.resetsIn(resetsAt, now: now, style: .refill) ?? "—"
    }

    /// Whether `name` shows whole in the first column beside its figure, the word "left" already
    /// gone, as the row drops it before it cuts a name. Measured in the fonts the row draws in: a
    /// service's model or bucket name has no length limit, and one that does not fit is cut on
    /// screen, so the tooltip has to say it.
    static func fits(_ name: String, beside remaining: Int) -> Bool {
        let nameWidth = (name as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 11)]).width
        let figureWidth = ("\(remaining)%" as NSString)
            .size(withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)]).width
        return nameWidth + LimitsStripLayout.nameGap + figureWidth <= LimitsStripLayout.nameColumn
    }

    static let evenSpending = "The line is where even spending would be."

    /// The row's tooltip, up to three lines: what is left and where even spending would be, what
    /// the line is, and when the window resets as a clock time with the countdown after it.
    /// `name` leads the first line when the row shows it shortened or cut: the tooltip is the only
    /// place a sighted reader can find out what "Spend · mo" stands for.
    static func tip(name: String? = nil, remaining: Int, timeLeft: Int?, resetsAt: Double?, now: Double,
                    locale: Locale, timeZone: TimeZone) -> String {
        var lines = [(name.map { $0 + ": " } ?? "") + "\(remaining)% left"
            + (timeLeft.map { " · \($0)% of the window left" } ?? "")]
        if timeLeft != nil { lines.append(evenSpending) }
        if let resetsAt, resetsAt > now {
            let countdown = resetsAt - now < 60 ? "in <1m"
                : UsageLimitText.resetsIn(resetsAt, now: now, style: .short) ?? ""
            lines.append("Resets " + UsageLimitText.resetTime(resetsAt, now: now, locale: locale, timeZone: timeZone)
                + " · " + countdown)
        }
        return lines.joined(separator: "\n")
    }

    /// What VoiceOver says for a row: the Usage window's parts in its order, and its pace sentence
    /// word for word, so the two surfaces describe one window the same way.
    static func spoken(name: String, remaining: Int, timeLeft: Int?, pace: LimitPace?,
                       resetsAt: Double?, now: Double) -> String {
        var parts = ["\(name): \(remaining)% left"]
        if let resetsAt, resetsAt > now,
           let countdown = UsageLimitText.resetsIn(resetsAt, now: now, style: .full) {
            parts.append(countdown)
        }
        if let timeLeft { parts.append("\(timeLeft)% of the window left") }
        if let pace { parts.append(UsageLimitText.paceLabel(pace.word)) }
        return parts.joined(separator: ", ")
    }
}

// MARK: - Rows and groups

/// One window as a row of the strip.
struct LimitRow: Equatable, Identifiable {
    /// The window's key. Not its name: Codex's two reserve windows are both called Reserve.
    let id: String
    let name: String
    /// What is left, in whole percent: the figure and the solid part of the bar.
    let remaining: Int
    /// Whether the spent part is hatched. Hatching says "this comes back", so only a window that
    /// knows when it resets gets it.
    let refills: Bool
    /// How much of the window's time is left, in percent, and how the spending stands against it.
    /// Nil together, when the window has no clock.
    let timeLeft: Int?
    let pace: LimitPace?
    let reset: String
    let tip: String
    /// The arrow's own tooltip. The row's tooltip stays three lines; the pace sentence would be
    /// a fourth.
    let paceTip: String?
    let spoken: String

    init(_ window: NamedWindow, now: Double, locale: Locale = .current, timeZone: TimeZone = .current) {
        let resetsAt = window.window.resets.flatMap { $0 > now ? $0 : nil }
        let full = LimitRowText.name(title: window.title, badge: window.badge)
        let shown = LimitRowText.shortNames[window.key] ?? full
        id = window.key
        name = shown
        remaining = window.window.remaining
        refills = resetsAt != nil
        timeLeft = window.timeLeftPercent(at: now)
        pace = window.pace(at: now)
        reset = LimitRowText.reset(resetsAt, now: now)
        let named = shown != full || !LimitRowText.fits(shown, beside: remaining)
        tip = LimitRowText.tip(name: named ? full : nil, remaining: remaining, timeLeft: timeLeft, resetsAt: resetsAt,
                               now: now, locale: locale, timeZone: timeZone)
        paceTip = pace.map { UsageLimitText.paceLabel($0.word) }
        // The full name, and the badge as words: "7d" read out is "seven d".
        let fullName = ([window.title] + [window.badge.map(Gauge.spoken)].compactMap { $0 }).joined(separator: ", ")
        spoken = LimitRowText.spoken(name: fullName, remaining: remaining, timeLeft: timeLeft, pace: pace,
                                     resetsAt: resetsAt, now: now)
    }

    var level: LimitLevel? { LimitLevel(remaining: remaining) }
    var leftFraction: Double { Double(remaining) / 100 }
    /// Where the line on the bar goes, 0…1 from the left.
    var paceMark: Double? { timeLeft.map { Double($0) / 100 } }

    /// The row in CONTROL_BAR_DUMP_MENU's text.
    var dump: String {
        let level = self.level.map { $0 == .critical ? "[critical]" : "[warning]" }
        return ([name, "\(remaining)% left", reset]
            + [timeLeft.map { "line at \($0)%" }, pace.map { "pace " + $0.word }, level].compactMap { $0 })
            .joined(separator: "  ")
    }
}

/// One provider's rows, with what its header says about them.
struct LimitGroup: Equatable, Identifiable {
    /// "claude", "codex", "antigravity" or "cursor" — also what the switcher stores, so the pick
    /// survives a provider having no figures for a while.
    let provider: String
    let title: String
    /// The short plan word ("Max", "Pro 500"), when it is known.
    let plan: String?
    /// "4 min ago": how old these figures are, measured by this provider's own stamp.
    let age: String
    let rows: [LimitRow]
    /// The row that runs out first: what the switcher's tab draws under the provider's name.
    let worst: LimitRow?
    var source: String? = nil
    /// "Early reset chance in 24h: 13% (whenreset.app)", while the odds are on and have a figure.
    var earlyReset: String? = nil

    var id: String { provider }

    var tip: String {
        let origin: String?
        switch provider {
        case Provider.codex.id:
            origin = source == "app-server" ? "from Codex account limits" : "from a Codex session snapshot"
        case Provider.antigravity.id: origin = "from agy usage"
        case Provider.grok.id:
            origin = source == "cursor-dashboard" ? "from grok usage and Cursor's plan pools" : "from grok usage"
        case Provider.opencode.id: origin = "from opencode.ai"
        default: origin = nil
        }
        return [title, plan, "measured " + age, origin, earlyReset].compactMap { $0 }.joined(separator: " · ")
    }

    /// What VoiceOver says for the provider's tab in the switcher.
    var spokenTab: String {
        tip + (worst.map { ", lowest window \($0.remaining)% left" } ?? "")
    }
}

extension LimitGroup {
    /// `windows` are the provider's rows as LimitsBoard.rows picked them.
    init(_ set: LimitsSet, windows: [NamedWindow], account: UsageAccount?, now: Double, earlyReset: String? = nil,
         locale: Locale = .current, timeZone: TimeZone = .current) {
        let rows = windows.map { LimitRow($0, now: now, locale: locale, timeZone: timeZone) }
        // Picked from the windows rather than the rows: the rule breaks a tie on which window
        // resets first, and a row carries its reset as words. Keys are unique within a provider.
        let worst = LimitsSet.worst(windows).flatMap { pick in rows.first { $0.id == pick.key } }
        self.init(provider: set.provider, title: Provider.named(set.provider).title,
                  plan: UsagePlan.short(provider: set.provider, limitsPlan: set.plan, account: account),
                  age: LimitsNote.age(of: set.ts, now: now), rows: rows, worst: worst,
                  source: set.source, earlyReset: earlyReset)
    }
}

/// A lasting state drawn as one row in place of the provider's group: "Antigravity" and a short
/// reason ("Not available in your region"). The full title and hint go to the tooltip and
/// VoiceOver. As a block it would take 66pt above the figures for as long as the state lasts — on
/// a Mac outside Antigravity's regions, always.
struct LimitCalmRow: Equatable, Identifiable {
    let provider: String
    let title: String
    let reason: String
    let tip: String

    var id: String { provider }

    /// Nil for a notice that is not calm: one that needs action or reports a failure stays an
    /// orange block over the figures.
    init?(_ notice: LimitsNotice, provider: String) {
        guard notice.calm else { return nil }
        self.provider = provider
        title = Provider.named(provider).title
        reason = notice.reason ?? notice.title
        tip = notice.title + "\n" + notice.hint
    }
}

// MARK: - The strip

/// One well under the tabs: a provider's group, or the calm row standing in its place.
enum LimitsWell: Equatable, Identifiable {
    case group(LimitGroup)
    case calm(LimitCalmRow)

    var id: String {
        switch self {
        case .group(let group): return group.provider
        case .calm(let row): return row.provider
        }
    }
}

/// Everything the strip is built from, as plain values — the same pattern as UsageInputs, so the
/// whole strip can be built and checked without a controller.
struct LimitsStripInputs {
    var now: Double
    var board: LimitsBoard
    /// account.json and codex/account.json by provider: plans and the extra rows.
    var accounts: [String: UsageAccount]
    var switcher: Bool
    /// The provider the switcher was left on.
    var pick: String
    var calm: [LimitCalmRow]
    /// The strip's one line when no provider has figures.
    var emptyNote: String
    /// The reset-odds line by provider.
    var earlyReset: [String: String]
    /// The most the strip may take: the screen less the panel's chrome, everything else above the
    /// list and the list's own minimum. Rows taller than this are drawn behind the switcher.
    var maxHeight: CGFloat = .infinity
    var locale: Locale = .current
    var timeZone: TimeZone = .current
}

struct LimitsStrip: Equatable {
    var groups: [LimitGroup] = []
    var calm: [LimitCalmRow] = []
    var switcher = false
    /// The provider the switcher shows: the remembered pick, or the first one when the pick has no
    /// figures right now.
    var shown = ""
    var emptyNote = ""

    /// Tabs only with something to switch between: one provider looks the same in either layout.
    var tabs: Bool { switcher && groups.count > 1 }

    /// The groups on screen: all of them, or the one the tabs show.
    var drawn: [LimitGroup] {
        guard tabs else { return groups }
        return [groups.first { $0.provider == shown } ?? groups[0]]
    }

    /// Whether the groups carry headers. A Claude-only strip is what most installs have always seen
    /// and keeps its bare rows; a lone Codex one would show "5 hours" and "7 days" that read
    /// exactly like Claude's, so it keeps its name. Behind the tabs the tab names the provider.
    var headers: Bool {
        guard let first = groups.first, !tabs else { return false }
        return groups.count > 1 || first.provider != Provider.claude.id
    }

    /// Whether the tabs have room for names. Each of four tabs is about 68pt and "Antigravity" with
    /// its logo needs 81, so past three they show logos only, keeping the tooltip and label.
    var tabNames: Bool { groups.count <= LimitsStripLayout.namedTabs }

    /// The footer's age line. A header carries its own provider's age, so the line is only for a
    /// group drawn without one: the lone Claude, or the provider behind the tabs. One provider
    /// keeps it to one short line beside the footer's buttons, where three providers' ages needed two.
    var footerNote: String {
        guard !headers, drawn.count == 1, let only = drawn.first else { return "" }
        return LimitsNote.footer(age: only.age)
    }

    /// The height the strip takes, from the numbers of groups and rows. The panel caps its
    /// scrolling list by the screen less everything fixed, and it has to know this before the strip
    /// is laid out.
    var height: CGFloat {
        LimitsStripLayout.height(groups: drawn.map { (rows: $0.rows.count, header: headers) }, tabs: tabs,
                                 calm: calm.count, emptyNote: groups.isEmpty && !emptyNote.isEmpty)
    }

    /// The strip in CONTROL_BAR_DUMP_MENU's text: the headless way to check what the panel draws
    /// and what it reserves for it.
    var dump: [String] {
        let title = groups.isEmpty
            ? (emptyNote.isEmpty ? "Limits" : "Limits — " + emptyNote)
            : (footerNote.isEmpty ? "Limits" : footerNote)
        let layout = groups.count > 1 ? (switcher ? "  [switcher]" : "  [rows]") : ""
        var lines = [title + layout + "  " + Self.points(height)]
        if tabs {
            lines.append("  [tabs] " + groups.map(\.title).joined(separator: " · ") + "  "
                + Self.points(LimitsStripLayout.tabsHeight) + (tabNames ? "" : "  [logos only]"))
        }
        let onScreen = Set(drawn.map(\.provider))
        // Every group, with the ones behind the tabs marked; in rows, in the order they are drawn.
        for well in tabs ? groups.map(LimitsWell.group) + calm.map(LimitsWell.calm) : wells {
            switch well {
            case .group(let group):
                let mark = onScreen.contains(group.provider)
                    ? (headers ? "  [header]" : "") + "  "
                        + Self.points(LimitsStripLayout.groupHeight(rows: group.rows.count, header: headers))
                    : "  [behind the switcher]"
                lines.append("  " + group.tip + mark)
                lines += group.rows.map { "    " + $0.dump }
            case .calm(let row):
                lines.append("  \(row.title) — \(row.reason)  [calm]  " + Self.points(LimitsStripLayout.calmRowHeight))
            }
        }
        return lines
    }

    /// The wells top to bottom. In rows a calm row stands where its provider's group would, in the
    /// strip's provider order, so a provider keeps its place whether it has figures or a reason.
    /// Behind the tabs it stays under the one group shown: it has no tab, and moving it above or
    /// below that group as the tabs change would make it jump.
    var wells: [LimitsWell] {
        let wells = drawn.map(LimitsWell.group) + calm.map(LimitsWell.calm)
        guard !tabs else { return wells }
        let order = Provider.limitsOrder.map(\.id)
        let rank = { (well: LimitsWell) in order.firstIndex(of: well.id) ?? order.count }
        return wells.indices.sorted { a, b in
            (rank(wells[a]), a) < (rank(wells[b]), b)
        }.map { wells[$0] }
    }

    private static func points(_ value: CGFloat) -> String { "\(Double(value).clampedInt)pt" }
}

extension LimitsStrip {
    init(_ inputs: LimitsStripInputs) {
        // A calm row takes its provider's place rather than standing beside its group: nothing
        // updates those figures while the state lasts (agy's limits file stays when a check
        // fails), and buckets whose resets have passed would read full under it.
        let calm = Set(inputs.calm.map(\.provider))
        let groups = inputs.board.rows(at: inputs.now, accounts: inputs.accounts)
            .filter { !calm.contains($0.set.provider) }
            .map { entry in
                LimitGroup(entry.set, windows: entry.windows, account: inputs.accounts[entry.set.provider],
                           now: inputs.now, earlyReset: inputs.earlyReset[entry.set.provider],
                           locale: inputs.locale, timeZone: inputs.timeZone)
            }
        self.init(groups: groups, calm: inputs.calm, switcher: inputs.switcher,
                  shown: LimitsBoard.showing(inputs.pick, among: groups.map(\.provider)) ?? inputs.pick,
                  emptyNote: inputs.emptyNote)
        // Six providers as rows run to about 560pt, past a 13-inch screen once the panel's chrome
        // and a notice or two are added, and the panel would then outgrow the screen. Behind the
        // switcher only the tallest group counts.
        if !switcher && groups.count > 1 && height > inputs.maxHeight { switcher = true }
    }
}

// MARK: - Geometry

/// The strip's measures, in points. The panel reserves the strip's height by these numbers before
/// it lays the strip out, so the views draw in fixed frames of the same heights.
enum LimitsStripLayout {
    /// Between groups, and between the tabs, the groups and the calm rows.
    static let groupGap: CGFloat = 6
    /// Inside a well, above and below its content.
    static let pad: CGFloat = 6
    static let headerHeight: CGFloat = 16
    static let headerGap: CGFloat = 2
    static let rowHeight: CGFloat = 22
    /// One row in a well: 6 + 22 + 6.
    static let calmRowHeight: CGFloat = 34
    /// The switcher: 2 of trough, 5 of tab, a 15pt line, 4, the 2.5pt hairline, 5 and 2, rounded up.
    static let tabsHeight: CGFloat = 36
    /// The empty strip's line: 9 + an 11pt line + 9, rounded up.
    static let emptyNoteHeight: CGFloat = 32
    /// How many tabs keep their names; see LimitsStrip.tabNames.
    static let namedTabs = 3

    // A row's columns on the 266pt inside a well (the panel's 282 less 8 on each side): name and
    // figure | gap | bar | gap | pace arrow and reset. The bar takes what is left, about 70pt.
    static let nameColumn: CGFloat = 112
    static let columnGap: CGFloat = 8
    static let minBar: CGFloat = 48
    /// The widest countdown ("↻ 23h 59m", 54.6pt) beside the widest arrow (11pt) and arrowGap,
    /// rounded up. T3's 62 drops the arrow for a 7-day window's whole last day and makes a 5-hour
    /// window's arrow come and go as its minutes change width; the model check measures it.
    static let resetColumn: CGFloat = 68
    /// Between a name and its figure. 3 rather than 4 is what fits "Cursor models" beside "100%".
    static let nameGap: CGFloat = 3
    /// Between the pace arrow and the countdown. 2 rather than T3's 4 keeps the bar 2pt wider.
    static let arrowGap: CGFloat = 2

    static func groupHeight(rows: Int, header: Bool) -> CGFloat {
        pad + (header ? headerHeight + headerGap : 0) + rowHeight * CGFloat(max(0, rows)) + pad
    }

    static func height(groups: [(rows: Int, header: Bool)], tabs: Bool, calm: Int, emptyNote: Bool) -> CGFloat {
        let parts = (tabs ? [tabsHeight] : []) + groups.map { groupHeight(rows: $0.rows, header: $0.header) }
            + Array(repeating: calmRowHeight, count: max(0, calm)) + (emptyNote ? [emptyNoteHeight] : [])
        return parts.reduce(0, +) + groupGap * CGFloat(max(0, parts.count - 1))
    }
}

/// A row's bar: the Usage window's tick, slot and hatch at the panel's size.
enum LimitBarGeometry {
    static let track: CGFloat = 8
    /// The tick stands 2pt over the track above and below, so it reads as a mark, not a gap.
    static let tickWidth: CGFloat = 2
    static let tickHeight: CGFloat = 12
    /// Half the gap cut around the tick, and how far the tick stays from either end.
    static let slot: CGFloat = 3
    /// Narrower than this a tick and its 6pt gap would be most of the bar.
    static let minTickWidth: CGFloat = 12
    static let hatchLine: CGFloat = 1
    /// 5pt between lines at 45 degrees is this far apart along the bar, as in UsageViewLimits.
    static let hatchStep: CGFloat = 5 * 2.0.squareRoot()

    /// Where the tick's centre goes, from the bar's left edge; nil without a clock or room. The
    /// place is Gauge.markPosition's, as for the menu bar's bars: clear of both ends, and never
    /// over the whole of a small remainder. Then onto the device pixel grid, rounding inwards where
    /// plain rounding would cross one of those two limits.
    static func tick(_ timeLeft: Double?, width: CGFloat, solid: CGFloat, scale: CGFloat) -> CGFloat? {
        guard let timeLeft, width >= minTickWidth, scale > 0 else { return nil }
        let at = Gauge.markPosition(timeLeft, width: width, solid: solid, slot: slot)
        let low = slot + (solid > 0 ? min(solid, 1) : 0)
        let snapped = (at * scale).rounded() / scale
        return min(max(snapped, (low * scale).rounded(.up) / scale), ((width - slot) * scale).rounded(.down) / scale)
    }
}

// MARK: - Which windows are rows

/// The rows a provider gets beyond its limits file: what the account sidecar adds.
enum LimitRows {
    /// At most this many rows for Claude and Codex. The strip is fixed chrome above the session
    /// list: every row takes 22pt from the list's height cap, and a plan with five model weeks and
    /// a spend would push the list off a 13-inch screen. Claude's own windows (at most three) and
    /// Codex's (at most four, with the reserve pool) always come first; the fullest extras fill
    /// what is left, so a Codex account showing both pools has no room for its credit limit.
    static let cap = 4

    /// How far account.json may lag the limits file before its rows are left out: three of the
    /// five-minute polls. Only the poll writes account.json, while the statusLine keeps rewriting
    /// limits.json, and the group is dated by limits.json — so with the poll off or failing, a
    /// spend from last month would stand under "just now" for good.
    static let staleAfter: Double = 900

    /// Claude's model weeks and monthly spend, Codex's monthly credit limit, from account.json —
    /// a file the panel already re-reads every tick. A window the limits file has too is skipped:
    /// its figure wins, as in the Usage window. The rest pass the base windows' rule, so a figure
    /// measured in a window that has rolled over since reads empty. `figuresTs` is the limits
    /// file's stamp, the one the group's age shows.
    static func extras(_ account: UsageAccount?, provider: String, baseKeys: Set<String>, figuresTs: Double,
                       now: Double) -> [NamedWindow] {
        guard let account, account.ts >= figuresTs - staleAfter else { return [] }
        var windows = account.extraWindows.filter { !baseKeys.contains($0.id) }.map { extra in
            // A nameless entry is called by its kind, as the Usage window calls it.
            NamedWindow(key: extra.id, title: extra.name.isEmpty ? extra.kind.capitalized : extra.name,
                        badge: NamedWindow.short(minutes: extra.windowMinutes), minutes: extra.windowMinutes,
                        window: LimitWindow(used: used(extra.usedPercent), resets: extra.resetsAt))
        }
        if let spend = account.spend, spend.enabled, let used = spend.usedPercent, !baseKeys.contains("monthly_spend") {
            windows.append(NamedWindow(key: "monthly_spend", title: "Monthly spend", badge: nil, minutes: nil,
                                       window: LimitWindow(used: Self.used(used), resets: nil)))
        }
        return LimitsSet(provider: provider, windows: windows, source: "account", ts: account.ts, plan: nil)
            .drawable(at: now)
    }

    /// The sidecar's fractions rounded as the Usage window rounds them: what is LEFT, half up. Rounding
    /// what is used first turns 50.5% used into 49% left here and 50% there.
    private static func used(_ percent: Double) -> Int {
        100 - UsageLimitMath.remainingPercent(usedPercent: percent)
    }

    static func capped(base: [NamedWindow], extras: [NamedWindow]) -> [NamedWindow] {
        base + LimitsSet.fullest(extras, keep: cap - base.count)
    }
}

extension LimitsSet {
    /// The fullest `keep` windows, shown in the given order. Fullest because the strip is for "am I
    /// about to run out"; at equal fullness the earlier reset bites sooner, and after that the order
    /// given keeps the pick stable from one tick to the next.
    static func fullest(_ windows: [NamedWindow], keep: Int) -> [NamedWindow] {
        guard windows.count > keep else { return windows }
        let ranked = windows.indices.sorted { a, b in
            let (wa, wb) = (windows[a].window, windows[b].window)
            if wa.used != wb.used { return wa.used > wb.used }
            let (ra, rb) = (wa.resets ?? .greatestFiniteMagnitude, wb.resets ?? .greatestFiniteMagnitude)
            return ra != rb ? ra < rb : a < b
        }
        let kept = Set(ranked.prefix(max(0, keep)))
        return windows.indices.filter(kept.contains).map { windows[$0] }
    }

    /// Cursor's plan usage, as the service-usage request already fetched it, so its pools are rows
    /// like everybody's windows rather than a block of their own. The window is the billing cycle:
    /// its length is what gives a pool its line. With both pools reported, the combined figure
    /// is not a third allowance (T3 Code hides it too), so it is left out; with one, it stays.
    ///
    /// The field names are ModelServiceUsage's (its CursorPeriod), kept as the metric's id.
    init?(cursor usage: ModelServiceUsage, measuredAt: Double) {
        let ids = Set(usage.metrics.compactMap(\.id))
        let pools = ids.contains("autoPercentUsed") && ids.contains("apiPercentUsed")
        let windows = usage.metrics.compactMap { metric -> NamedWindow? in
            guard let key = metric.id, let used = metric.usedPercent, !(pools && key == "totalPercentUsed") else {
                return nil
            }
            let resets = metric.resetAt?.timeIntervalSince1970
            let minutes = metric.periodStart.flatMap { start in
                resets.map { (($0 - start.timeIntervalSince1970) / 60).clampedInt }
            }
            return NamedWindow(key: key, title: metric.title, badge: nil,
                               minutes: minutes.flatMap { $0 > 0 ? $0 : nil },
                               window: LimitWindow(used: used, resets: resets))
        }
        guard !windows.isEmpty else { return nil }
        self.init(provider: Provider.cursor.id, windows: windows, source: "cursor-api", ts: measuredAt, plan: nil)
    }
}
