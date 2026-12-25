import Cocoa

/// The two independent blocks the one status item shows, using the board after its single tick.
struct MenuBarAgent {
    let provider: Provider
    let lead: Session?
    let mood: CrabMood
    let working: Int
    let gauge: Gauge
    var reserve = false
    /// Claude Code is signed out and the icon says so: dimmed bars and a mark. Never set for Codex.
    var signedOut = false
    var asyncQuestion = false
    /// The sessions the panel lists under Needs you, Codex questions among them.
    var waiting = 0

    /// Everything that changes what the block looks like, for the icon cache key.
    var signature: String {
        gauge.signature + (signedOut ? "|signed-out" : "")
            + (asyncQuestion ? "|question" : "") + (badge ? "|permission" : "")
    }

    var startedAt: Double { lead.map { isWorkingState($0.eff) ? $0.startedAt : 0 } ?? 0 }
    var badge: Bool { lead?.eff == "permission" }
    var questionMarker: Bool { provider == .codex && asyncQuestion && !badge }

    /// One icon stands for all of an agent's sessions, so the words say how many of them wait.
    func label(lead words: String) -> String { waiting > 1 ? "Needs you \(waiting)" : words }

    func animates(_ icon: MenuBarIcon?) -> Bool {
        icon?.restsInMotion == true || (icon != nil && mood != .sleeping)
    }

    func markerColor(fallback: Bool, permissionColor: NSColor) -> NSColor? {
        if badge { return permissionColor }
        return fallback && isWorkingState(lead?.eff ?? "") ? .labelColor : nil
    }

    func markedIcon(_ icon: NSImage, fallback: Bool, permissionColor: NSColor) -> NSImage {
        if questionMarker {
            let size = NSSize(width: icon.size.width + 2, height: icon.size.height)
            let image = NSImage(size: size, flipped: false) { _ in
                icon.draw(in: NSRect(origin: .zero, size: icon.size), from: .zero, operation: .sourceOver, fraction: 1)
                let box = NSRect(x: size.width - 9, y: size.height - 9, width: 9, height: 9)
                NSGraphicsContext.current?.saveGraphicsState()
                NSGraphicsContext.current?.compositingOperation = .destinationOut
                NSBezierPath(ovalIn: box.insetBy(dx: -0.5, dy: -0.5)).fill()
                NSGraphicsContext.current?.restoreGraphicsState()
                if let mark = NSImage(systemSymbolName: "questionmark.circle.fill", accessibilityDescription: nil) {
                    NSColor.labelColor.setFill(); box.fill()
                    mark.draw(in: box, from: .zero, operation: .destinationIn, fraction: 1)
                }
                return true
            }
            image.isTemplate = icon.isTemplate
            image.accessibilityDescription = "Codex, Question"
            return image
        }
        guard let color = markerColor(fallback: fallback, permissionColor: permissionColor) else { return icon }
        return attentionBadgeIcon(icon, color: color)
    }

    static func shown(_ display: AgentDisplay, board: SessionBoard, claude: LimitsSet?,
                      claudeStatus: LimitsStatus?, oauthLimits: Bool, codex: LimitsSet?,
                      now: Double) -> [MenuBarAgent] {
        guard !display.iconOnly else { return [] }
        let figures = display.limits(claude: claude, codex: codex, forBar: true)
        return (Provider.sessionProviders + [.other]).compactMap { provider in
            let own = board.sessions.values.filter {
                (provider == .other ? Provider.isOther($0.provider) : $0.provider == provider.id)
                    && !display.hiddenServices.contains($0.modelService)
            }
            if Provider.all.contains(provider) {
                // A selected service can run inside another agent, such as Z.ai in Claude Code.
                guard display.inBar(provider.id) || !own.isEmpty else { return nil }
            } else {
                // An agent outside Provider.all has no limit bars in the menu bar (Antigravity's
                // figures live in the panel only) and no pet, so it has nothing to draw at rest and
                // a resting slot would be a bare glyph that reads as a stray pointer. It appears
                // only while it needs the icon.
                guard own.contains(where: { isActiveState($0.eff) }) else { return nil }
            }
            let lead = board.lead(for: Set(own.map(\.provider)), hiding: display.hiddenServices)
            let limits = LimitsBoard(claude: provider == .claude ? figures.claude : nil,
                                     codex: provider == .codex ? figures.codex : nil)
            return MenuBarAgent(provider: provider, lead: lead,
                mood: CrabMood.display(forEffectiveStates: own.map(\.eff), leadState: lead?.eff),
                working: own.filter { isWorkingState($0.eff) }.count,
                gauge: limits.gauge(at: now),
                reserve: provider == .codex && limits.codexBarWindows(at: now).first?.window.title == "Reserve",
                signedOut: provider == .claude
                    && LimitsStatus.signedOutShown(claudeStatus, oauthLimits: oauthLimits, figuresTs: claude?.ts,
                                                   claudeShown: display.inPanel(provider.id)),
                asyncQuestion: provider == .codex && own.contains(where: { $0.asyncQuestion }),
                waiting: own.filter {
                    SessionActivityGroup(state: $0.eff, asyncQuestion: $0.asyncQuestion) == .needsYou
                }.count)
        }
    }

    func timer(show: Bool, now: Double) -> String {
        guard show, startedAt > 0 else { return "" }
        let seconds = max(0, (now - startedAt).clampedInt)
        if seconds >= 99 * 3600 { return "99h+" }
        if seconds >= 3600 { return "\(seconds / 3600)h \((seconds / 60) % 60)m" }
        return seconds >= 60 ? "\(seconds / 60)m \(seconds % 60)s" : "\(seconds)s"
    }
}

/// Each provider's origin survives the other provider's mood, icon and tempo changes.
struct MenuBarMotion {
    private var key = ""
    private var origin: Double = 0
    private var fps: Double = 1

    mutating func update(key next: String, fps rate: Double, now: Double) {
        if key != next { origin = now }
        else if fps != rate { origin = now - max(0, now - origin) * fps / rate }
        key = next
        fps = rate
    }

    /// How far into the loop the icon is, for an animation that starts now.
    func elapsed(at now: Double) -> Double { max(0, now - origin) }
}

/// Composes actual provider icons and gauges. A bounded text column keeps long tool labels and
/// clocks from overflowing the menu bar.
struct MenuBarImage {
    static func needsYou(_ count: Int) -> String {
        count == 1 ? "1 session needs you" : "\(count) sessions need you"
    }

    /// What the counter shows and says, for the icon cache key.
    static func workingCountKey(working: Int, waiting: Int) -> String { "count|\(working)|\(waiting)" }

    /// While someone waits the ring turns amber and counts them instead. The digit stays in the
    /// bar's own ink: amber text is unreadable on a light bar.
    static func workingCount(_ working: Int, waiting: Int = 0, amber: NSColor) -> NSImage {
        let count = waiting > 0 ? waiting : working
        let size = NSSize(width: 20, height: 20)
        let image = NSImage(size: size, flipped: false) { bounds in
            let ring = NSBezierPath(ovalIn: bounds.insetBy(dx: 1.4, dy: 1.4))
            if count > 0 {
                (waiting > 0 ? amber : .black).setStroke()
                ring.lineWidth = waiting > 0 ? 1.9 : 1.45
                ring.lineCapStyle = .round
                // Fit eight rounded dashes to one revolution so the join is even.
                let pitch = CGFloat.pi * ring.bounds.width / 8
                ring.setLineDash([pitch * 0.6, pitch * 0.4], count: 2, phase: 0)
            } else {
                NSColor.black.withAlphaComponent(0.58).setStroke()
                ring.lineWidth = 1.1
            }
            ring.stroke()
            let text = (count > 99 ? "99+" : String(count)) as NSString
            let fontSize: CGFloat = count > 99 ? 7 : (count > 9 ? 9.5 : 11.5)
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .semibold),
                .foregroundColor: waiting > 0 ? NSColor.labelColor : .black
            ]
            let digits = text.size(withAttributes: attributes)
            text.draw(at: NSPoint(x: (size.width - digits.width) / 2, y: (size.height - digits.height) / 2),
                      withAttributes: attributes)
            return true
        }
        // A template is inked by its alpha alone, so the amber would be lost in one.
        image.isTemplate = waiting == 0
        let busy = working == 1 ? "1 working session" : "\(working) working sessions"
        image.accessibilityDescription = waiting > 0 ? needsYou(waiting) + ", " + busy : busy
        return image
    }

    struct Block {
        let image: NSImage
        let label: String
        let timer: String
        /// See textColumn: the room the two lines are drawn in, 0 when there are none.
        let textWidth: CGFloat
        /// The icon moves, so it is left out of the picture and played over it (StatusIconOverlay).
        var playing = false
    }

    static let maxTextWidth: CGFloat = 84

    private static func font(stacked: Bool) -> NSFont {
        NSFont.monospacedDigitSystemFont(ofSize: stacked ? 9 : 11, weight: .regular)
    }

    /// The width a block's words get. Fitted to them: the column used to be a fixed 84pt, and a
    /// resting "Needs you" left a blank stretch before the next provider's icon. While the session
    /// works the column only grows — tool labels change every few seconds, and each change would
    /// otherwise shift this block's icon and every menu-bar item to its left.
    static func textColumn(label: String, timer: String, working: Bool, previous: CGFloat) -> CGFloat {
        let lines = [label, timer].filter { !$0.isEmpty }
        guard !lines.isEmpty else { return 0 }
        let font = font(stacked: lines.count == 2)
        let widest = lines.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        let fitted = min(maxTextWidth, widest.rounded(.up))
        return working ? max(fitted, min(maxTextWidth, previous)) : fitted
    }

    private static let gap: CGFloat = 10, textGap: CGFloat = 4

    private static func width(_ block: Block) -> CGFloat {
        block.image.size.width + (block.textWidth > 0 ? textGap + block.textWidth : 0)
    }

    /// Where each block's icon goes in the composed image.
    static func iconBoxes(_ blocks: [Block]) -> [NSRect] {
        let height = NSStatusBar.system.thickness
        var x: CGFloat = 0
        return blocks.map { block in
            defer { x += width(block) + gap }
            return NSRect(x: x, y: ((height - block.image.size.height) / 2).rounded(),
                          width: block.image.size.width, height: block.image.size.height)
        }
    }

    static func compose(_ blocks: [Block]) -> NSImage {
        let height = NSStatusBar.system.thickness
        let boxes = iconBoxes(blocks)
        let width = blocks.reduce(0) { $0 + Self.width($1) } + CGFloat(max(0, blocks.count - 1)) * gap
        let template = blocks.allSatisfy { $0.image.isTemplate }
        let image = NSImage(size: NSSize(width: width, height: height), flipped: false) { _ in
            for (block, box) in zip(blocks, boxes) {
                if block.playing {
                    // Left empty for the overlay.
                } else if block.image.isTemplate && !template {
                    NSColor.labelColor.setFill(); box.fill()
                    block.image.draw(in: box, from: .zero, operation: .destinationIn, fraction: 1)
                } else {
                    block.image.draw(in: box, from: .zero, operation: .sourceOver, fraction: 1)
                }
                let lines = [block.label, block.timer].filter { !$0.isEmpty }
                if !lines.isEmpty {
                    let stacked = lines.count == 2
                    let font = font(stacked: stacked)
                    let lineHeight: CGFloat = stacked ? 11 : 14
                    let paragraph = NSMutableParagraphStyle()
                    paragraph.lineBreakMode = .byTruncatingTail
                    for (row, line) in lines.enumerated() {
                        let y = stacked ? (height / 2 + (row == 0 ? 0 : -11)) : ((height - lineHeight) / 2).rounded()
                        NSAttributedString(string: line, attributes: [
                            .font: font, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph,
                        ]).draw(in: NSRect(x: box.maxX + textGap, y: y,
                                          width: block.textWidth, height: lineHeight))
                    }
                }
            }
            return true
        }
        image.isTemplate = template
        image.accessibilityDescription = blocks.map {
            [$0.image.accessibilityDescription ?? "", $0.label, $0.timer].filter { !$0.isEmpty }.joined(separator: ", ")
        }.joined(separator: "; ")
        return image
    }
}
