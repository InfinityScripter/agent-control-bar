import Cocoa

// The status item itself: its picture, the pages of its moving icons and the three icon styles.
extension StatusController {
    // MARK: render

    func renderMenuBar(now: Double) {
        guard let button = statusItem.button else { return }
        let display = agentDisplay
        let agents = MenuBarAgent.shown(display, board: board, claude: limits?.set,
                                       claudeStatus: limitsStatus, oauthLimits: oauthLimits,
                                       codex: codexWindows, now: now)
        // A resting Cursor has no slot, but it is still selected: the count keeps its ring at 0
        // rather than turning into the icon-only glyph between Cursor's turns.
        let ring = menuBarAppearance == .workingCount && !(agents.isEmpty && display.barProviders.isEmpty)
        if agents.isEmpty || ring {
            barOrder = []
            // The loop below never runs on this path; a slot that left mid-work keeps no width.
            for id in barRenders.keys { barRenders[id]?.textColumn = 0 }
            let count = agents.reduce(0) { $0 + $1.working }
            let waiting = agents.reduce(0) { $0 + $1.waiting }
            let key = (ring ? MenuBarImage.workingCountKey(working: count, waiting: waiting) : "icon-only")
                + "|sessions:\(panelVisibility.sessions)"
            if barImageKey != key {
                let image = ring
                    ? MenuBarImage.workingCount(count, waiting: waiting, amber: Self.amber)
                    : NSImage(systemSymbolName: "command.square", accessibilityDescription: "Open session panel")
                barOverlay.show([], imageSize: .zero)
                setMenuBarImage(button, image)
                setMenuBarHelp(button, description: image?.accessibilityDescription ?? "Open session panel")
                barImageKey = key
            }
            return
        }
        barOrder = agents.map(\.provider.id)
        // A provider taken out of the bar mid-work would come back with the width it had then.
        for id in barRenders.keys where !barOrder.contains(id) { barRenders[id]?.textColumn = 0 }
        let scale = button.window?.backingScaleFactor ?? 2
        var blocks: [MenuBarImage.Block] = [], keys: [String] = [], descriptions: [String] = []
        var tempos: [Double] = []
        for agent in agents {
            let provider = agent.provider.id
            var render = barRenders[provider] ?? BarRender(agent: agent)
            render.agent = agent
            var chosen: MenuBarIcon?
            switch agent.provider {
            case .claude: chosen = animStyle
            case .codex: chosen = .pet(codexPetID)
            default: chosen = nil
            }
            let petRow = PetRow.forSessionState(agent.lead?.eff ?? "idle", provider: provider)
            var ticks: [NSImage]?
            if case .pet(let id) = chosen, let pet = petIconFrames(id: id, provider: provider) {
                let frames = pet.frames(for: petRow)
                if !frames.isEmpty { ticks = frames }
            }
            if chosen?.isPet == true && ticks == nil { chosen = provider == "claude" ? .crab : nil }
            render.icon = chosen
            render.ticks = ticks
            render.color = chosen == .crab && agent.mood.keepsColorInSystem ? brand : iconColor
            render.animate = agent.animates(chosen)
            let fps: Double, frameCount: Int
            switch chosen {
            case .web: fps = spriteFPS; frameCount = frames.count
            case .code: fps = Double(codeGlyphs.count * codeSub) / codeCycle; frameCount = codeGlyphs.count * codeSub
            case .crab: fps = agent.mood.framesPerSecond(working: agent.working)
                frameCount = crabFrameSet.frames(for: agent.mood).count
            case .pet: fps = PetIconFrames.fps; frameCount = ticks?.count ?? 1
            case nil: fps = 1; frameCount = 1
            }
            let variant = chosen?.isPet == true ? String(petRow.rawValue)
                                               : (chosen?.variant(mood: agent.mood) ?? "")
            let motionKey = (chosen?.raw ?? provider) + "|" + variant
                + (render.animate ? "|animated" : "|still")
            render.motion.update(key: motionKey, fps: fps, now: now)
            let marker = agent.markerColor(fallback: chosen == nil, permissionColor: Self.amber)
            let cacheKey = [motionKey, marker.map { "\($0)" } ?? "", render.color.map { "\($0)" } ?? "template",
                            agent.signature, button.effectiveAppearance.name.rawValue, "\(scale)"].joined(separator: "|")
            if render.cacheKey != cacheKey {
                render.cacheKey = cacheKey
                render.still = blockImage(render, frame: 0)
                render.frames = []
                // Pages carry their ink, so they need the bar's colour now. The button's appearance
                // holds it outside a draw: a light system with a dark bar reads VibrantDark. AppKit
                // changes it only while it draws the item for each display.
                for frame in 0..<(render.animate && frameCount > 1 ? frameCount : 0) {
                    // A pet holds one picture for several ticks: the same pixels, not drawn again.
                    if let ticks, let last = render.frames.last, ticks[frame] === ticks[frame - 1] {
                        render.frames.append(last)
                    } else if let page = blockImage(render, frame: frame)
                        .bitmap(scale: scale, appearance: button.effectiveAppearance) {
                        render.frames.append(page)
                    }
                }
            }
            let label = agent.label(lead: agent.lead.map {
                isActiveState($0.eff) ? statusText($0, eff: $0.eff) : ""
            } ?? "")
            let timer = agent.timer(show: showTimer, now: now)
            render.textColumn = MenuBarImage.textColumn(
                label: label, timer: timer,
                working: isWorkingState(agent.lead?.eff ?? ""), previous: render.textColumn)
            barRenders[provider] = render
            blocks.append(.init(image: render.still, label: label, timer: timer, textWidth: render.textColumn,
                                playing: !render.frames.isEmpty))
            keys.append(cacheKey + "|" + label + "|" + timer + "|\(render.textColumn)")
            tempos.append(fps)
            descriptions.append(blockDescription(agent))
        }
        let boxes = MenuBarImage.iconBoxes(blocks)
        let key = keys.joined(separator: ";")
        let image = barImageKey == key ? nil : MenuBarImage.compose(blocks)
        if let image { setMenuBarImage(button, image); barImageKey = key }
        barOverlay.show(barOrder.indices.compactMap { i in
            guard let render = barRenders[barOrder[i]], !render.frames.isEmpty else { return nil }
            return .init(provider: barOrder[i], key: render.cacheKey + "|\(tempos[i])", box: boxes[i],
                         still: render.still, frames: render.frames, fps: tempos[i],
                         elapsed: render.motion.elapsed(at: now))
        }, imageSize: button.image?.size ?? .zero)
        setMenuBarHelp(button, description: descriptions.joined(separator: "\n"))
    }

    private func setMenuBarImage(_ button: NSStatusBarButton, _ image: NSImage?) {
        button.contentTintColor = nil
        button.imagePosition = .imageOnly
        button.attributedTitle = NSAttributedString(string: "")
        button.image = image
    }

    /// One provider's icon with its badge, limit bars and signed-out mark, at one frame of the loop.
    private func blockImage(_ render: BarRender, frame: Int) -> NSImage {
        let icon = iconImage(provider: render.agent.provider, icon: render.icon, mood: render.agent.mood,
                             ticks: render.ticks, color: render.color, frame: frame, animate: render.animate)
        let badged = render.agent.markedIcon(icon, fallback: render.icon == nil, permissionColor: Self.amber)
        let size = NSSize(width: Gauge.iconMaxW, height: 18)
        let fixed = NSImage(size: size, flipped: false) { _ in
            let width = min(size.width, badged.size.width)
            badged.draw(in: NSRect(x: (size.width - width) / 2, y: 0, width: width, height: 18),
                        from: .zero, operation: .sourceOver, fraction: 1)
            return true
        }
        fixed.isTemplate = badged.isTemplate
        let gauged = render.agent.gauge.image(icon: fixed)
        return render.agent.signedOut ? signedOutIcon(gauged, bars: !render.agent.gauge.isEmpty) : gauged
    }

    /// The block in words, for the tooltip and VoiceOver.
    private func blockDescription(_ agent: MenuBarAgent) -> String {
        let session = agent.lead
        // The slot the other agents share is named after the one it speaks for.
        var title = agent.provider == .other ? Provider.agentTitle(session?.provider ?? "") : agent.provider.title
        if let session, session.modelService != .ofSession(session.provider) {
            title = "\(session.modelService.title) via \(title)"
        }
        var description = "\(title): \(session?.eff ?? "idle")"
        if let session { description += ", " + sessionMenuLine(session) }
        if agent.questionMarker { description += ", Question. " + Session.asyncQuestionHint }
        if agent.waiting > 1 { description += ", " + MenuBarImage.needsYou(agent.waiting) }
        if agent.signedOut {
            // Appended, not substituted: replacing the line dropped what the session is doing
            // for as long as the account stayed signed out.
            description += ". " + LimitsStatus.menuBarTip
        } else if !agent.gauge.isEmpty {
            description += agent.reserve ? ", Reserve: " : ", limits: "
            description += agent.gauge.rows.map { "\(Gauge.spoken($0.0)) \(Gauge.leftPercent($0.1))% left" }.joined(separator: ", ")
        }
        return description
    }

    private func setMenuBarHelp(_ button: NSStatusBarButton, description: String) {
        let tip = panelVisibility.sessions
            ? description + "\nOption-click to open a single waiting session or show Live."
            : description
        guard button.toolTip != tip else { return }
        button.toolTip = tip
        button.setAccessibilityLabel(description)
    }

    // MARK: icon

    /// The signed-out look of a finished block: the bars at reduced opacity and a mark beside
    /// them, inside the same bounds (see Gauge.signedOutLayout).
    func signedOutIcon(_ gauged: NSImage, bars: Bool) -> NSImage {
        let size = gauged.size
        let (stripX, markBox) = Gauge.signedOutLayout(size: size, bars: bars)
        let image = NSImage(size: size, flipped: false) { _ in
            let kept = NSRect(x: 0, y: 0, width: stripX, height: size.height)
            let strip = NSRect(x: stripX, y: 0, width: size.width - stripX, height: size.height)
            gauged.draw(in: kept, from: kept, operation: .sourceOver, fraction: 1)
            if strip.width > 0 { gauged.draw(in: strip, from: strip, operation: .sourceOver, fraction: 0.45) }
            // The "!" of the filled symbol is a cutout, and a dimmed bar showing through it reads
            // as a smudge: clear a halo first.
            NSGraphicsContext.current?.saveGraphicsState()
            NSGraphicsContext.current?.compositingOperation = .destinationOut
            NSBezierPath(ovalIn: markBox.insetBy(dx: -1, dy: -1)).fill()
            NSGraphicsContext.current?.restoreGraphicsState()
            if let symbol = NSImage(systemSymbolName: "exclamationmark.circle.fill", accessibilityDescription: nil) {
                NSColor.labelColor.setFill()
                markBox.fill()
                symbol.draw(in: markBox, from: .zero, operation: .destinationIn, fraction: 1)
            }
            return true
        }
        image.isTemplate = gauged.isTemplate
        image.accessibilityDescription = LimitsStatus.menuBarTip
        return image
    }

    static func loadFrames() -> [NSImage] { decodePNGs(claudeSparkFramePNGs) }
    static func decodePNGs(_ list: [String]) -> [NSImage] {
        list.compactMap { Data(base64Encoded: $0).flatMap(NSImage.init(data:)) }
    }

    func iconImage(provider: Provider, icon: MenuBarIcon?, mood: CrabMood, ticks: [NSImage]?,
                   color: NSColor?, frame: Int, animate: Bool) -> NSImage {
        if let ticks, !ticks.isEmpty { return ticks[frame % ticks.count] }
        guard let icon else {
            let symbol = NSImage(systemSymbolName: provider.glyph, accessibilityDescription: provider.title)
                ?? NSImage(size: NSSize(width: 18, height: 18))
            symbol.isTemplate = true
            return symbol
        }
        if icon == .crab { return crabIcon(color: color, frame: frame, mood: mood) }
        if !animate { return tint(logoSet.isEmpty ? frames : logoSet, color: color, frame: 0) }
        if icon == .web { return tint(frames, color: color, frame: frame) }
        let i = (frame / codeSub) % codeGlyphs.count
        let local = (CGFloat(frame % codeSub) + 0.5) / CGFloat(codeSub) // 0…1 within this glyph
        // Scale envelope per glyph: rise, hold at peak, fall, so each lands before the swap.
        let env: CGFloat
        if local < 0.30 { let u = local / 0.30; env = u * u * (3 - 2 * u) }
        else if local > 0.70 { let u = (1 - local) / 0.30; env = u * u * (3 - 2 * u) }
        else { env = 1 }
        let scale = codeDip + (codePeaks[i] - codeDip) * env
        return codeIcon(color: color, glyph: i, scale: scale)
    }

    // nil color => adaptive template image (system draws it black/white per the menu bar).
    func codeIcon(color: NSColor?, glyph: Int, scale: CGFloat) -> NSImage {
        let s: CGFloat = 18
        guard glyph < codeGlyphMasks.count else { return NSImage(size: NSSize(width: s, height: s)) }
        let mask = codeGlyphMasks[glyph]
        let img = NSImage(size: NSSize(width: s, height: s), flipped: false) { _ in
            let dw = s * scale
            let r = NSRect(x: (s - dw) / 2, y: (s - dw) / 2, width: dw, height: dw)
            if let c = color {
                c.setFill(); r.fill()
                mask.draw(in: r, from: .zero, operation: .destinationIn, fraction: 1.0)
            } else {
                mask.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1.0)
            }
            return true
        }
        img.isTemplate = (color == nil)
        return img
    }

    // Rasterize a single glyph into a centered 60x60 alpha mask filling ~92%.
    static func glyphMask(_ g: String) -> NSImage {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 180), .foregroundColor: NSColor.black,
        ]
        let str = NSAttributedString(string: g, attributes: attrs)
        let sz = str.size()
        let big = NSImage(size: sz, flipped: false) { _ in str.draw(at: .zero); return true }
        guard let rep = big.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)) else {
            return NSImage(size: NSSize(width: 60, height: 60))
        }
        let w = rep.pixelsWide, h = rep.pixelsHigh, data = rep.bitmapData!
        var minx = w, miny = h, maxx = -1, maxy = -1
        for y in 0..<h { for x in 0..<w where data[(y*w+x)*4+3] > 20 {
            minx = min(minx, x); maxx = max(maxx, x); miny = min(miny, y); maxy = max(maxy, y)
        }}
        guard maxx >= 0 else { return NSImage(size: NSSize(width: 60, height: 60)) }
        let bw = CGFloat(maxx - minx + 1), bh = CGFloat(maxy - miny + 1)
        let out: CGFloat = 60, fill = out * 0.92
        let scale = fill / max(bw, bh)
        let dw = bw * scale, dh = bh * scale
        // NSBitmapImageRep origin is top-left; convert the bbox to bottom-left for drawing.
        let srcRect = NSRect(x: CGFloat(minx), y: CGFloat(h - maxy - 1), width: bw, height: bh)
        return NSImage(size: NSSize(width: out, height: out), flipped: false) { _ in
            big.draw(in: NSRect(x: (out - dw)/2, y: (out - dh)/2, width: dw, height: dh),
                     from: srcRect, operation: .sourceOver, fraction: 1.0)
            return true
        }
    }

    // nil color (System) => adaptive shaded template (see adaptiveCrabFrame in CrabRender.swift);
    // non-nil (Orange) => the original full-color sprite, drawn as-is.
    func crabIcon(color: NSColor?, frame: Int, mood: CrabMood) -> NSImage {
        let fullColor = crabFrameSet.frames(for: mood)
        let pool = color == nil ? (crabTemplateFrames[mood] ?? fullColor) : fullColor
        guard !pool.isEmpty else { return NSImage(size: NSSize(width: 18, height: 18)) }
        let src = pool[frame % pool.count]
        let rep = src.representations.first
        let pw = CGFloat(rep?.pixelsWide ?? Int(src.size.width))
        let ph = CGFloat(rep?.pixelsHigh ?? Int(src.size.height))
        let h: CGFloat = 18, w = (ph > 0 ? h * (pw / ph) : h)
        let img = NSImage(size: NSSize(width: w, height: h), flipped: false) { rect in
            src.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1.0)
            return true
        }
        img.isTemplate = (color == nil)
        return img
    }

    // Paint `color` through a frame mask's alpha (destinationIn) so frames recolor.
    func tint(_ set: [NSImage], color: NSColor?, frame: Int) -> NSImage {
        let s: CGFloat = 18
        guard !set.isEmpty else { return NSImage(size: NSSize(width: s, height: s)) }
        let mask = set[frame % set.count]
        let img = NSImage(size: NSSize(width: s, height: s), flipped: false) { rect in
            if let c = color {
                c.setFill()
                rect.fill()
                mask.draw(in: rect, from: .zero, operation: .destinationIn, fraction: 1.0)
            } else {
                mask.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1.0)
            }
            return true
        }
        img.isTemplate = (color == nil) // nil => adaptive black/white in the menu bar
        return img
    }
}
