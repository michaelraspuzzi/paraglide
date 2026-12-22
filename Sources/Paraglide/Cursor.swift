import AppKit

private final class TopLeft: NSView { override var isFlipped: Bool { true } }

/// Claude's own mouse pointer: a second, friendly one, so yours stays yours. It leaves from the bar, glides in a soft arc,
/// leans into the turn, presses down when it clicks, and carries a small name tag that says what it is doing.
/// Click-through, on every Space, and never in the screenshots. Core Animation moves it, so it stays smooth while the app works.
@MainActor
final class CursorOverlay {
    private var panel: NSPanel?
    private let root = CALayer(), body = CALayer(), arrow = CALayer(), bloom = CAGradientLayer(), tag = CALayer(), words = CATextLayer()
    private var hideTask: Task<Void, Never>?, screen = CGRect.zero, shown = false
    /// Where the pointer rests, in global top-left points. Nil while it is at home in the bar.
    private(set) var spot: CGPoint?
    /// The middle of the bar, where it comes from and goes back to.
    var home: () -> CGPoint = { .zero }
    static let tint = NSColor(srgbRed: 0.851, green: 0.467, blue: 0.341, alpha: 1)
    private static var calm: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// Tip at 0,0, pointing up and to the right. Fat line joins round every corner.
    static let shape: CGPath = {
        let p = CGMutablePath(); p.move(to: CGPoint(x: -1.5, y: 1.5)); p.addLine(to: CGPoint(x: -20.5, y: 8.6)); p.addLine(to: CGPoint(x: -11.8, y: 11.8)); p.addLine(to: CGPoint(x: -8.6, y: 20.5)); p.closeSubpath(); return p
    }()

    private func build() {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .screenSaver; p.backgroundColor = .clear; p.isOpaque = false; p.hasShadow = false; p.ignoresMouseEvents = true; p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        // A flipped view, so its layers count from the top left like the screen does. AppKit undoes the flag on a layer it backs.
        let v = TopLeft(); v.wantsLayer = true; p.contentView = v; v.layer?.addSublayer(root); body.opacity = 0
        // A soft bloom under the tip when it presses. No rings.
        bloom.type = .radial; bloom.bounds = CGRect(x: 0, y: 0, width: 74, height: 74); bloom.position = .zero; bloom.opacity = 0
        bloom.colors = [0.75, 0.30, 0.0].map { Self.tint.withAlphaComponent($0).cgColor }; bloom.locations = [0, 0.4, 1]
        bloom.startPoint = CGPoint(x: 0.5, y: 0.5); bloom.endPoint = CGPoint(x: 1, y: 1)
        for (w, c) in [(6.5, NSColor.white), (2.6, Self.tint)] {
            let s = CAShapeLayer(); s.path = Self.shape; s.fillColor = c.cgColor; s.strokeColor = c.cgColor; s.lineWidth = w; s.lineJoin = .round; arrow.addSublayer(s)
        }
        arrow.anchorPoint = .zero; arrow.position = .zero
        arrow.shadowColor = NSColor.black.cgColor; arrow.shadowOpacity = 0.28; arrow.shadowRadius = 5; arrow.shadowOffset = CGSize(width: 0, height: 3)
        tag.backgroundColor = Self.tint.cgColor; tag.cornerCurve = .continuous; tag.cornerRadius = 11; tag.anchorPoint = .zero; tag.position = CGPoint(x: 6, y: 20); tag.isHidden = true
        tag.shadowColor = NSColor.black.cgColor; tag.shadowOpacity = 0.18; tag.shadowRadius = 5; tag.shadowOffset = CGSize(width: 0, height: 2)
        words.font = NSFont.systemFont(ofSize: 12, weight: .medium); words.fontSize = 12; words.foregroundColor = NSColor.white.cgColor; words.truncationMode = .end
        tag.addSublayer(words); [bloom, tag, arrow].forEach(body.addSublayer); root.addSublayer(body)
        panel = p
    }

    private func still(_ f: () -> Void) { CATransaction.begin(); CATransaction.setDisableActions(true); f(); CATransaction.commit() }
    private func local(_ g: CGPoint) -> CGPoint { CGPoint(x: g.x - screen.minX, y: g.y - screen.minY) }

    func show() {
        if panel == nil { build() }
        hideTask?.cancel()
        let id = Eyes.target(), b = CGDisplayBounds(id)
        if b != screen, let panel {
            screen = b
            let h = CGDisplayBounds(CGMainDisplayID()).height
            panel.setFrame(NSRect(x: b.minX, y: h - b.maxY, width: b.width, height: b.height), display: false)
            let k = panel.screen?.backingScaleFactor ?? 2
            for l in [words, arrow, tag] as [CALayer] { l.contentsScale = k }; arrow.sublayers?.forEach { $0.contentsScale = k }
        }
        panel?.orderFrontRegardless()
        if !shown || spot == nil {
            shown = true
            let from = home(); spot = from
            still { body.removeAllAnimations(); body.position = local(from); body.transform = CATransform3DIdentity }
            grow(from: 0.3, to: 1)
        }
        body.opacity = 1
    }

    private func grow(from a: Double, to b: Double) {
        let s = CASpringAnimation(keyPath: "transform.scale"); s.fromValue = a; s.toValue = b; s.damping = 15; s.stiffness = 260; s.duration = min(0.6, s.settlingDuration); body.add(s, forKey: "grow")
    }

    /// The end of a task: the pointer goes back into the bar it came from.
    func hide(after s: Double = 0.8) {
        guard shown else { return }
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(s))
            guard !Task.isCancelled, let self else { return }
            self.caption(""); let end = self.home(), t = self.travel(to: end, slow: true)
            self.body.opacity = 0
            let o = CABasicAnimation(keyPath: "opacity"); o.fromValue = 1; o.toValue = 0; o.beginTime = CACurrentMediaTime() + t * 0.7; o.duration = t * 0.3; o.fillMode = .backwards; self.body.add(o, forKey: "fade")
            self.shown = false; self.spot = nil
        }
    }

    /// Your turn: it stays where it is, faint, and waits.
    func wait() { hideTask?.cancel(); guard shown else { return }; stopHere(); caption(""); body.opacity = 0.45; press(false) }

    // MARK: Moving

    /// Long enough to follow with your eyes, short enough not to slow the work down.
    static func time(_ d: Double) -> Double { d < 2 ? 0 : min(0.36, 0.05 * min(1, d / 60) + 0.08 * min(1, d / 200) + d / 4200) }

    @discardableResult private func travel(to g: CGPoint, slow: Bool = false) -> Double {
        let a = spot ?? home(), d = hypot(g.x - a.x, g.y - a.y), t = Self.calm ? 0 : Self.time(d) * (slow ? 1.5 : 1)
        spot = g
        let p = local(a), q = local(g)
        still { body.position = q }
        guard t > 0 else { body.removeAnimation(forKey: "go"); return 0 }
        // A shallow arc, the way a hand moves, always bowing upward.
        let bow = min(70, d * 0.13), nx = (q.y - p.y) / max(d, 1), ny = -(q.x - p.x) / max(d, 1), up: Double = ny > 0 ? -1 : 1
        let path = CGMutablePath(); path.move(to: p); path.addQuadCurve(to: q, control: CGPoint(x: (p.x + q.x) / 2 + nx * bow * up, y: (p.y + q.y) / 2 + ny * bow * up))
        let ease = CAMediaTimingFunction(controlPoints: 0.32, 0.05, 0.18, 1)
        let go = CAKeyframeAnimation(keyPath: "position"); go.path = path; go.calculationMode = .paced; go.duration = t; go.timingFunction = ease; body.add(go, forKey: "go")
        let lean = max(-0.30, min(0.30, (q.x - p.x) / 1500 + (q.x > p.x ? 0.05 : -0.05)))
        let tilt = CAKeyframeAnimation(keyPath: "transform.rotation.z"); tilt.values = [0, lean, lean * 0.6, 0]; tilt.keyTimes = [0, 0.3, 0.65, 1]; tilt.duration = t + 0.12; tilt.calculationMode = .cubic; arrow.add(tilt, forKey: "tilt")
        return t
    }

    /// Glides over and returns when it is there. Cut short, it stops where you see it.
    func fly(to g: CGPoint) async throws {
        show()
        let t = travel(to: g)
        if t > 0 { do { try await Task.sleep(for: .seconds(t)) } catch { stopHere(); throw error } }
        try Task.checkCancellation()
    }
    private func stopHere() {
        guard body.animation(forKey: "go") != nil, let p = body.presentation()?.position else { return }
        still { body.position = p }; body.removeAnimation(forKey: "go"); spot = CGPoint(x: p.x + screen.minX, y: p.y + screen.minY)
    }
    /// Follows something else exactly, such as a drag.
    func follow(_ g: CGPoint) { spot = g; still { body.position = local(g) } }

    // MARK: Clicking and talking

    /// Down it goes, with a bloom of light; the spring back up is the click.
    func click() {
        let k = CAKeyframeAnimation(keyPath: "transform.scale"); k.values = [1, 0.70, 1.12, 0.97, 1]; k.keyTimes = [0, 0.22, 0.58, 0.8, 1]; k.duration = 0.42; k.calculationMode = .cubic; arrow.add(k, forKey: "click")
        let s = CABasicAnimation(keyPath: "transform.scale"); s.fromValue = 0.25; s.toValue = 1.15; let o = CAKeyframeAnimation(keyPath: "opacity"); o.values = [0, 1, 0]; o.keyTimes = [0, 0.25, 1]
        let g = CAAnimationGroup(); g.animations = [s, o]; g.duration = 0.5; g.timingFunction = CAMediaTimingFunction(name: .easeOut); bloom.add(g, forKey: "click")
    }
    /// Held down, for a drag.
    func press(_ down: Bool) { arrow.transform = down ? CATransform3DMakeScale(0.82, 0.82, 1) : CATransform3DIdentity }

    func caption(_ s: String) {
        let t = String(s.prefix(48)); guard panel != nil else { return }
        still {
            tag.isHidden = t.isEmpty
            let w = min(300, ceil((t as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium)]).width) + 2)
            words.string = t; words.frame = CGRect(x: 10, y: 3.5, width: w, height: 16); tag.bounds = CGRect(x: 0, y: 0, width: w + 20, height: 23)
            // Flips to the inside near an edge.
            if let g = spot { let p = local(g); tag.position = CGPoint(x: p.x + 28 + w > screen.width ? -(w + 24) : 6, y: p.y + 48 > screen.height ? -30 : p.x + 28 + w > screen.width ? 27 : 20) }
        }
    }
}
