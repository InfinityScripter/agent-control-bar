import SwiftUI

// Sprite animation without a frame timer. The pictures are handed to Core Animation once, as one
// looping keyframe animation, and the render server turns the pages: the process does nothing per
// frame. Measured at 9 frames a second: a new status item image per frame cost 4.7% of a core with
// two displays, the same frames played here 0.02%. See docs/motion.md.

extension CALayer {
    static let flipBookKey = "flipBook"

    /// Loops `frames`, each held for its own duration, starting `elapsed` seconds into the loop.
    /// Only the animation knows the frames; the layer's own `contents` is left as it is.
    func playFlipBook(_ frames: [CGImage], durations: [Double], elapsed: Double) {
        let total = durations.reduce(0, +)
        guard frames.count > 1, frames.count == durations.count, total > 0 else {
            return removeAnimation(forKey: Self.flipBookKey)
        }
        var page = 0.0
        let flip = CAKeyframeAnimation(keyPath: "contents")
        flip.values = frames
        flip.calculationMode = .discrete
        // Discrete timing takes one time more than there are values: each page's start, then 1.
        flip.keyTimes = [0] + durations.map { page += $0; return NSNumber(value: min(1, page / total)) }
        flip.duration = total
        flip.repeatCount = .infinity
        flip.beginTime = convertTime(CACurrentMediaTime(), from: nil) - elapsed
        // Sprites change a few times a second. Without a ceiling the render server may look for
        // the next page at the display's full rate.
        let rate = Float(1 / (durations.min() ?? 0.1))
        flip.preferredFrameRateRange = CAFrameRateRange(minimum: min(8, rate), maximum: max(30, rate), preferred: rate)
        add(flip, forKey: Self.flipBookKey)
    }
}

/// A looping sprite in SwiftUI, scaled to fit and never smoothed: the art is pixels drawn at a
/// size, and smoothing turns a small animal into a smudge.
///
/// The loop is read off a fixed instant and not off the moment the view appeared, so every sprite
/// on screen steps together and a row that comes back is where it would have been.
struct FlipBookView: NSViewRepresentable {
    let frames: [NSImage]
    let durations: [Double]

    func makeNSView(context: Context) -> FlipBookLayerView { FlipBookLayerView() }
    func updateNSView(_ view: FlipBookLayerView, context: Context) {
        view.show(frames, durations: durations)
    }
}

final class FlipBookLayerView: NSView {
    private var frames: [NSImage] = []
    private var durations: [Double] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        layer?.contentsGravity = .resizeAspect
        layer?.magnificationFilter = .nearest
        layer?.minificationFilter = .nearest
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Clicks belong to the row or the picker cell under the picture.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ frames: [NSImage], durations: [Double]) {
        // Called on every refresh of the panel; the pictures themselves are cached by the atlas.
        guard durations != self.durations || !frames.elementsEqual(self.frames, by: ===) else { return }
        self.frames = frames
        self.durations = durations
        play()
    }

    /// A closed panel parks its content outside the window: nothing plays there, and coming back
    /// starts the loop again.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        play()
    }

    /// The pages of a template carry the label colour they were drawn with.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if frames.contains(where: \.isTemplate) { play() }
    }

    private func play() {
        guard window != nil else { layer?.removeAnimation(forKey: CALayer.flipBookKey); return }
        let pages = frames.compactMap { $0.bitmap(scale: 2, appearance: effectiveAppearance) }
        layer?.contents = pages.first
        layer?.playFlipBook(pages, durations: durations, elapsed: Date().timeIntervalSinceReferenceDate)
    }
}

extension NSImage {
    /// The image as pixels. A template comes out in the label colour of `appearance`, because
    /// nothing tints a layer's contents later.
    func bitmap(scale: CGFloat, appearance: NSAppearance) -> CGImage? {
        let width = Int((size.width * scale).rounded(.up)), height = Int((size.height * scale).rounded(.up))
        guard width > 0, height > 0,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.scaleBy(x: scale, y: scale)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        appearance.performAsCurrentDrawingAppearance {
            labelTinted.draw(in: NSRect(origin: .zero, size: size))
        }
        return context.makeImage()
    }

    /// A template filled with the label colour of whatever appearance it is drawn in, which is the
    /// colour the menu bar gives a template. Any other image is returned as it is.
    var labelTinted: NSImage {
        guard isTemplate else { return self }
        return NSImage(size: size, flipped: false) { [self] rect in
            draw(in: rect)
            NSColor.labelColor.setFill()
            rect.fill(using: .sourceAtop)
            return true
        }
    }
}
