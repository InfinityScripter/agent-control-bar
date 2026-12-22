import Cocoa

/// The moving icons of the status item. The button's own image holds everything that stands still
/// and leaves a gap where an animated icon belongs; this view lies over the button and fills it.
///
/// The icons are not part of the image because AppKit redraws the whole item, once per display and
/// space, each time the image changes. That was the app's largest cost while an agent worked.
///
/// The menu bar of an inactive display shows a snapshot AppKit takes of the button. It holds the
/// model values of the layers and not their animations, so each icon keeps a still frame that only
/// the snapshot sees: on the active display an animation holds it at zero opacity.
final class StatusIconOverlay: NSView {
    struct Icon {
        let provider: String
        /// Changes with anything that changes the pictures or the tempo.
        let key: String
        /// Where the icon goes in the composed image.
        let box: NSRect
        let still: NSImage
        let frames: [CGImage]
        let fps: Double
        let elapsed: Double
    }

    private var slots: [String: Slot] = [:]
    private var imageSize = NSSize.zero

    /// Clicks belong to the button.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ icons: [Icon], imageSize: NSSize) {
        self.imageSize = imageSize
        let shown = Set(icons.map(\.provider))
        for (provider, slot) in slots where !shown.contains(provider) {
            slot.removeFromSuperview()
            slots[provider] = nil
        }
        for icon in icons {
            let slot = slots[icon.provider] ?? {
                let slot = Slot()
                addSubview(slot)
                slots[icon.provider] = slot
                return slot
            }()
            slot.show(icon)
        }
        place()
    }

    /// The button takes its new width after its image has changed, so the icons follow its size.
    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        place()
    }

    private func place() {
        for slot in slots.values {
            let box = slot.box.offsetBy(dx: (bounds.width - imageSize.width) / 2,
                                        dy: (bounds.height - imageSize.height) / 2)
            slot.setFrameOrigin(backingAlignedRect(box, options: .alignAllEdgesNearest).origin)
        }
    }

    private final class Slot: NSView {
        var box: NSRect { icon?.box ?? .zero }
        private var icon: Icon?
        private let still = StillFrame()
        private let player = CALayer()

        init() {
            super.init(frame: .zero)
            wantsLayer = true
            addSubview(still)
            layer?.addSublayer(player)
        }

        required init?(coder: NSCoder) { fatalError("not used") }

        func show(_ next: Icon) {
            // Asked as well as compared: a change of displays can move the item to another window,
            // and the animation does not survive that.
            let playing = player.animation(forKey: CALayer.flipBookKey) != nil
            let changed = icon?.key != next.key
            icon = next
            guard changed || !playing else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            setFrameSize(next.box.size)
            still.frame = bounds
            player.frame = bounds
            CATransaction.commit()
            still.image = next.still
            still.needsDisplay = true
            hideStillOnScreen()
            player.playFlipBook(next.frames, durations: Array(repeating: 1 / next.fps, count: next.frames.count),
                                elapsed: next.elapsed)
        }

        /// Over at once and never removed, so it holds without the render server having to run it.
        private func hideStillOnScreen() {
            let hide = CABasicAnimation(keyPath: "opacity")
            hide.fromValue = 0
            hide.toValue = 0
            hide.duration = 0.001
            hide.fillMode = .both
            hide.isRemovedOnCompletion = false
            still.layer?.add(hide, forKey: "hidden")
        }
    }

    /// Drawn rather than set as layer contents: AppKit asks for it in the appearance of the menu
    /// bar it is taking the snapshot for, and a template has to come out in that bar's colour.
    private final class StillFrame: NSView {
        var image: NSImage?

        init() {
            super.init(frame: .zero)
            wantsLayer = true
        }

        required init?(coder: NSCoder) { fatalError("not used") }

        override func draw(_ dirtyRect: NSRect) { image?.labelTinted.draw(in: bounds) }
    }
}
