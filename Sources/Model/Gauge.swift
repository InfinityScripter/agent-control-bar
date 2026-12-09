import Cocoa

/// The two numbers worth a glance without opening anything: how much of the 5-hour limit is gone,
/// and how much of the weekly one. Each bar is labelled, because an unlabelled pair of bars only
/// says "something is filling up".
///
/// Context deliberately does NOT appear here. It is per session, and someone can have ten
/// sessions open — there is no single honest number to draw, and picking the busiest one would
/// be a figure that jumps between projects for no visible reason. Context lives in the menu,
/// on the row of the session it belongs to. Limits are per account, so one bar is the truth.
struct Gauge {
    var fiveHour: Double?
    var sevenDay: Double?
    /// What the two bars are called. Claude's pair is fixed, so it is the default; Codex reports
    /// the length of its own windows and a plan can carry a pair that is neither 5 hours nor a
    /// week, which is why the labels are passed in rather than spelled here.
    var labels: (String, String) = ("5h", "7d")
    /// How much of each window's time is left, 0…1, or nil for a window with no clock. A window
    /// with one gets the line where even spending would be, and its spent part hatched.
    var timeLeft: (Double?, Double?) = (nil, nil)

    /// Everything that changes what the bars look like, in one string — the part of the cache key
    /// for a composed menu bar icon that this type owns.
    var signature: String {
        zip(rows, marks).map { row, mark in
            "\(row.0)\((row.1 * 100).rounded().clampedInt)"
                + (mark.map { "|\(($0 * 100).rounded().clampedInt)" } ?? "")
        }.joined(separator: ",")
    }

    /// The time left for each of `rows`, in the same order.
    private var marks: [Double?] {
        zip([fiveHour, sevenDay], [timeLeft.0, timeLeft.1]).compactMap { value, mark in
            value == nil ? nil : .some(mark)
        }
    }

    var rows: [(String, Double)] {
        [(labels.0, fiveHour), (labels.1, sevenDay)].compactMap { label, value in
            value.map { (label, $0) }
        }
    }
    var isEmpty: Bool { rows.isEmpty }

    // Geometry is the width budget, so it lives in one place. The menu bar is not elastic: an
    // item that does not fit is not clipped, it is parked off-screen behind the overflow
    // chevron. Labelled bars cost about 57pt beside the icon. They were 20 by 3 points, which
    // has no room for a hatch or for a line that can be told from the bar's end.
    static let barW: CGFloat = 32, barH: CGFloat = 6
    /// Half the slot cut for the line, and how far the line stands clear of either end.
    static let markSlot: CGFloat = 1.5
    static let labelW: CGFloat = 15, labelGap: CGFloat = 3
    static let rowH: CGFloat = 9, rowGap: CGFloat = 2
    static let sideInset: CGFloat = 3, iconGap: CGFloat = 5
    /// Ceiling, not a fixed size: the crab frames are wider than tall and must keep their shape.
    static let iconMaxW: CGFloat = 28

    /// Where the signed-out look dims and where its mark sits, inside the block's own bounds: the
    /// block never grows (a wider item is parked behind the overflow chevron), and the mark must
    /// not cover a bar. It used to sit in the top-right corner of the bar area and hid the right
    /// half of the top bar; with bars it now sits just left of the strip, over the icon's corner
    /// and the gap. Without bars it sits on the icon's top-right corner.
    static func signedOutLayout(size: NSSize, bars: Bool, mark: CGFloat = 8)
        -> (stripX: CGFloat, markBox: NSRect) {
        let stripX = bars ? max(0, size.width - sideInset - labelW - labelGap - barW) : size.width
        let markX = max(0, min(stripX - mark, size.width - mark))
        return (stripX, NSRect(x: markX, y: max(0, size.height - mark - 1), width: mark, height: mark))
    }

    /// Honest fill width: round(percent × track width) in device pixels, nothing else. The old
    /// formula floored the fill at barH (3pt of a 20pt track), so every value from 0 to 15%
    /// drew the same stub and 18% read as "almost empty". A wrong small number must still be
    /// a small number, not a lie in either direction.
    static func fillWidth(_ value: Double, trackWidth: CGFloat = barW, scale: CGFloat = 2) -> CGFloat {
        let pct = min(max(value, 0), 1)
        let honest = (trackWidth * pct * scale).rounded() / scale
        // One device pixel is the floor for anything above zero — the battery gauge makes the
        // same promise, so "critically low" and "empty" stay distinguishable.
        return pct > 0 ? max(honest, 1 / scale) : 0
    }

    /// The label as VoiceOver should read it. "5h" out loud is "five aitch", which is not what a
    /// screen reader should say about a five-hour window; anything the app has no word for is
    /// read as it is rather than mislabelled as one of the two it knows.
    static func spoken(_ label: String) -> String {
        guard let unit = label.last, let count = Int(label.dropLast()) else { return label }
        let word: String
        switch unit {
        case "h": word = "hour"
        case "d": word = "day"
        case "m": word = "minute"
        default: return label
        }
        return "\(count) \(word)"
    }

    static func level(_ value: Double) -> NSColor? {
        // nil means "neutral": nothing alarming, so the whole image can stay a template and
        // behave like every other menu bar icon — light on a dark bar, dark on a light one.
        // The thresholds are the panel's (LimitLevel, on what is left), so a bar beside the icon
        // and its row in the panel change colour on the same figure. The colours stay these two:
        // the menu bar cannot tell a dark bar from a light one, so it has no per-appearance pair.
        if value >= Double(100 - LimitLevel.criticalLeft) / 100 {
            return NSColor(srgbRed: 0.90, green: 0.25, blue: 0.20, alpha: 1)
        }
        if value >= Double(100 - LimitLevel.warningLeft) / 100 {
            return NSColor(srgbRed: 0.95, green: 0.60, blue: 0.10, alpha: 1)
        }
        return nil
    }

    /// `icon` is the icon the app was about to show anyway — a spark frame, a crab frame, or the
    /// amber "Needs you" badge. Template icons use their alpha as ink; full-colour icons
    /// keep their own pixels so semantic red/fire and the Orange crab survive the composite.
    ///
    /// Neutral parts are painted with NSColor.labelColor rather than a hand-picked black or
    /// white, and that is the whole trick. There is no reliable way to ask "is the menu bar
    /// dark": the bar is translucent over the wallpaper, and two independent measurements of
    /// statusItem.button.effectiveAppearance on the same dark bar disagreed — one read
    /// VibrantLight, and it flips to VibrantDark merely because the menu is open and the item is
    /// highlighted. A dynamic colour dodges the question: it resolves at draw time, against
    /// whatever appearance the menu bar is actually drawing in.
    func image(icon: NSImage?) -> NSImage {
        if isEmpty { return icon ?? NSImage(size: .zero) }
        let shown = rows
        let h = NSStatusBar.system.thickness
        // The icon keeps its own aspect: crab frames are 25.5x18, and forcing them into an 18pt
        // square squeezes them by 29%.
        let iconSize = icon.map { NSSize(width: min($0.size.width, Gauge.iconMaxW),
                                         height: min($0.size.height, h)) } ?? .zero
        let strip = Gauge.labelW + Gauge.labelGap + Gauge.barW
        let w = Gauge.sideInset * 2 + (icon != nil ? iconSize.width + Gauge.iconGap : 0) + strip
        // One coloured bar makes the whole image non-template: the system tints a template by
        // alpha alone, so a hue cannot survive in one.
        let template = shown.allSatisfy { Gauge.level($0.1) == nil } && (icon?.isTemplate ?? true)
        let blockH = CGFloat(shown.count) * Gauge.rowH
            + CGFloat(max(shown.count - 1, 0)) * Gauge.rowGap
        let y0 = ((h - blockH) / 2).rounded()   // whole points: crisp at 1x, 2x and 3x alike
        let font = NSFont.monospacedSystemFont(ofSize: 8, weight: .semibold)

        let image = NSImage(size: NSSize(width: w, height: h), flipped: false) { _ in
            var x = Gauge.sideInset
            if let icon {
                let box = NSRect(x: x, y: ((h - iconSize.height) / 2).rounded(),
                                 width: iconSize.width, height: iconSize.height)
                if !icon.isTemplate {
                    icon.draw(in: box, from: .zero, operation: .sourceOver, fraction: 1)
                } else if template {
                    // Alpha is all the system will read, so draw the frame as-is and let it ink.
                    icon.draw(in: box, from: .zero, operation: .sourceOver, fraction: 1)
                } else {
                    NSColor.labelColor.setFill()
                    box.fill()
                    icon.draw(in: box, from: .zero, operation: .destinationIn, fraction: 1)
                }
                x += iconSize.width + Gauge.iconGap
            }
            // Top row first: 5h above 7d, the same order the menu lists them in.
            for (i, row) in shown.enumerated() {
                let y = y0 + CGFloat(shown.count - 1 - i) * (Gauge.rowH + Gauge.rowGap)
                let colour = Gauge.level(row.1)
                NSAttributedString(string: row.0, attributes: [
                    .font: font,
                    .foregroundColor: colour ?? NSColor.labelColor.withAlphaComponent(0.65),
                ]).draw(at: NSPoint(x: x, y: y))

                let barX = x + Gauge.labelW + Gauge.labelGap
                let barY = y + ((Gauge.rowH - Gauge.barH) / 2).rounded()
                Gauge.drawBar(in: NSRect(x: barX, y: barY, width: Gauge.barW, height: Gauge.barH),
                              used: row.1, timeLeft: marks[i], ink: colour ?? NSColor.labelColor)
            }
            return true
        }
        image.isTemplate = template
        // Drawn bars carry no text the system can read, so without this the item is silent to
        // VoiceOver — a regression against the plain label it replaces.
        image.accessibilityDescription = shown
            .map { "\(Gauge.spoken($0.0)) limit \(Gauge.leftPercent($0.1))% left" }
            .joined(separator: ", ")
        return image
    }

    /// What is left of a window that is `used` (0…1) spent, in whole percents: the figure the
    /// bar draws and the one the status item reads out.
    static func leftPercent(_ used: Double) -> Int {
        ((1 - min(max(used, 0), 1)) * 100).rounded().clampedInt
    }

    /// One bar, drawn the way the panel draws a limit and the way T3 Code does: the solid part
    /// is what is left, the hatched part is what has been spent and comes back at the reset, and
    /// the line is where the solid part would end by now under even spending. A window with no
    /// clock has neither line nor hatch, because nothing here knows when it comes back.
    private static func drawBar(in bar: NSRect, used: Double, timeLeft: Double?, ink: NSColor) {
        guard let ctx = NSGraphicsContext.current else { return }
        ctx.saveGraphicsState()
        defer { ctx.restoreGraphicsState() }
        let track = NSBezierPath(roundedRect: bar, xRadius: 2, yRadius: 2)
        track.setClip()
        NSColor.labelColor.withAlphaComponent(0.30).setFill()
        bar.fill()
        // The fill is a straight-edged rect clipped by the track — the way the system battery
        // gauge draws its charge. A rounded fill of its own eats the width of small values.
        let solid = fillWidth(1 - min(max(used, 0), 1))
        if timeLeft != nil {
            ink.withAlphaComponent(0.9).setStroke()
            let hatch = NSBezierPath()
            // One device pixel on a 2x screen, four points apart: any denser and the hatch
            // reads as a second, paler fill at this size.
            hatch.lineWidth = 0.5
            // Each line climbs one bar-height to the right, so the first starts a bar-height
            // before the spent part for its corner to be covered.
            var x = bar.minX + solid - bar.height
            while x < bar.maxX {
                hatch.move(to: NSPoint(x: x, y: bar.minY))
                hatch.line(to: NSPoint(x: x + bar.height, y: bar.maxY))
                x += 4
            }
            NSBezierPath(rect: NSRect(x: bar.minX + solid, y: bar.minY,
                                      width: bar.width - solid, height: bar.height)).addClip()
            hatch.stroke()
            track.setClip()
        }
        ink.setFill()
        NSRect(x: bar.minX, y: bar.minY, width: solid, height: bar.height).fill()
        guard let timeLeft else { return }
        // Every edge lands on a whole device pixel of the screen this is drawn for. On a 1x
        // display a line placed at a half point is two grey pixels instead of one black one.
        let scale = max(1, abs(ctx.cgContext.ctm.a))
        func snap(_ x: CGFloat) -> CGFloat { (x * scale).rounded() / scale }
        let at = bar.minX + markPosition(timeLeft, width: bar.width, solid: solid)
        NSRect(x: snap(at - markSlot), y: bar.minY,
               width: snap(at + markSlot) - snap(at - markSlot), height: bar.height)
            .fill(using: .clear)
        NSRect(x: snap(at - 0.5), y: bar.minY, width: 1, height: bar.height).fill()
    }

    /// Where the line goes along a bar `width` wide, from its left edge: at the time left, held
    /// half a slot clear of both ends so the slot around it stays on the bar.
    ///
    /// With anything left of the window it is held one more point clear of the left end. Near
    /// the end of a window the line sits at that end, and the slot around it would otherwise
    /// cover the whole of a small remainder — "nearly out" drawn exactly as "out". The extra
    /// point leaves a sliver of the solid part in front of the slot. The price is a line up to a
    /// point to the right of its true place in the last few percent of the window.
    static func markPosition(_ timeLeft: Double, width: CGFloat, solid: CGFloat,
                             slot: CGFloat = markSlot) -> CGFloat {
        let low = slot + (solid > 0 ? min(solid, 1) : 0)
        return min(max(low, width * timeLeft), width - slot)
    }
}
