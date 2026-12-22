import SwiftUI

enum Mood { case rest, listen, think, act, hold, ask, trouble }

/// The mark: a Claude-style spark hanging under a paraglider. Drawn once here for the Dock and the flight.
struct Glider {
    var open = 1.0            // 0 folded, 1 full canopy
    var turn = 0.0            // spark rotation
    var cloth = Palette.coral, seam = Palette.deep, spark = Palette.coral, line = Palette.coral.opacity(0.8)
    var cells = 5, rays = 12, showCanopy = true, showSpark = true, weight = 1.0

    enum Palette {
        static let coral = Color(red: 0.851, green: 0.467, blue: 0.341), deep = Color(red: 0.745, green: 0.365, blue: 0.247)
        static let ivory = Color(red: 0.980, green: 0.976, blue: 0.961), oat = Color(red: 0.941, green: 0.890, blue: 0.827), ink = Color(red: 0.12, green: 0.09, blue: 0.075)
    }

    /// In a 100 x 100 box.
    func draw(_ g: GraphicsContext, in r: CGRect) {
        let k = min(r.width, r.height) / 100, o = max(0.02, open)
        func p(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: r.midX + (x - 50) * k, y: r.midY + (y - 50) * k) }
        let pilot = (x: 50.0, y: 76.0)
        // Points on the canopy, t from 0 (left tip) to 1 (right tip).
        func edge(_ t: Double, top: Bool) -> (x: Double, y: Double) {
            let a = .pi * (1 - t), w = 44 * (0.22 + 0.78 * o)
            let y = top ? 39 - 33 * sin(a) * o : 39 - 18.5 * sin(a) * o
            return (50 + w * cos(a), y + (1 - o) * 16)
        }
        if showCanopy {
            for i in 0...cells where i % 2 == 0 || cells < 5 || weight == 1 {
                let e = edge(Double(i) / Double(cells), top: false); var l = Path(); l.move(to: p(e.x, e.y)); l.addLine(to: p(pilot.x, pilot.y - 6))
                g.stroke(l, with: .color(line), style: StrokeStyle(lineWidth: 1.5 * k * weight, lineCap: .round))
            }
            for i in 0..<cells {
                let a = Double(i) / Double(cells), b = Double(i + 1) / Double(cells); var c = Path()
                let n = 10
                for j in 0...n { let q = edge(a + (b - a) * Double(j) / Double(n), top: true); j == 0 ? c.move(to: p(q.x, q.y)) : c.addLine(to: p(q.x, q.y)) }
                // Each cell billows a little along its lower edge.
                let q0 = edge(b, top: false), q1 = edge(a, top: false), m = edge((a + b) / 2, top: false)
                c.addLine(to: p(q0.x, q0.y)); c.addQuadCurve(to: p(q1.x, q1.y), control: p(m.x, m.y - 5 * o)); c.closeSubpath()
                g.fill(c, with: .color(i % 2 == 0 ? cloth : seam)); g.stroke(c, with: .color(i % 2 == 0 ? cloth : seam), style: StrokeStyle(lineWidth: 0.8 * k, lineJoin: .round))
            }
        }
        if showSpark {
            let long = 19.0, uneven = [0, -2.5, 1.2, -1.5, 0.8, -3, 0.4, -1.8, 1.4, -2.2, 0.6, -1.0]
            for i in 0..<rays {
                let a = turn + Double(i) / Double(rays) * 2 * .pi + [0, 0.05, -0.04, 0.03][i % 4], len = long + (rays == 12 ? uneven[i] : 0)
                var l = Path(); l.move(to: p(pilot.x, pilot.y)); l.addLine(to: p(pilot.x + cos(a) * len, pilot.y + sin(a) * len))
                g.stroke(l, with: .color(spark), style: StrokeStyle(lineWidth: 4.1 * k * weight, lineCap: .round))
            }
        }
    }
}

struct AppIcon: View {
    /// `home: false` is the tile while the glider is out: only its pale shape stays.
    var home = true
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 185, style: .continuous)
                .fill(LinearGradient(colors: [Color(red: 0.992, green: 0.984, blue: 0.969), Color(red: 0.945, green: 0.918, blue: 0.878)], startPoint: .top, endPoint: .bottom))
                .frame(width: 824, height: 824).shadow(color: .black.opacity(0.28), radius: 12, y: 10)
            Canvas { g, s in
                Glider(turn: 0.12, seam: Color(red: 0.925, green: 0.640, blue: 0.535), line: Color(red: 0.87, green: 0.62, blue: 0.52)).draw(g, in: CGRect(origin: .zero, size: s))
            }.frame(width: 640, height: 640).opacity(home ? 1 : 0.22).rotationEffect(.degrees(-9)).offset(x: 0, y: 4)
        }.frame(width: 1024, height: 1024)
    }
    @MainActor static func image(home: Bool) -> NSImage? {
        let r = ImageRenderer(content: AppIcon(home: home).scaleEffect(0.5).frame(width: 512, height: 512)); r.scale = 1
        return r.cgImage.map { NSImage(cgImage: $0, size: NSSize(width: 128, height: 128)) }
    }
    /// Development only: writes an .iconset folder for iconutil.
    @MainActor static func iconset(to dir: String) {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        func save(_ v: some View, _ side: Int, _ name: String) {
            let r = ImageRenderer(content: v.frame(width: Double(side), height: Double(side))); r.scale = 1
            if let i = r.cgImage, let d = NSBitmapImageRep(cgImage: i).representation(using: .png, properties: [:]) { try? d.write(to: URL(fileURLWithPath: "\(dir)/\(name).png")) }
        }
        for s in [16, 32, 128, 256, 512] { for k in [1, 2] { save(AppIcon().scaleEffect(Double(s * k) / 1024), s * k, "icon_\(s)x\(s)\(k == 2 ? "@2x" : "")") } }
    }
}

/// The spark dives between the Dock icon and the bar. One smooth line each way, no swinging: streamlined while it is fast,
/// and the canopy opens as it slows down, so it always lands softly.
@MainActor
final class Flight: NSObject {
    private let panel: NSPanel, state = FlightState(), art: NSHostingView<FlightView>
    private var link: CADisplayLink?, t0 = 0.0, frames = 0, last = 0.0, gap = 0.0, plan: Dive?, landed: () -> Void = {}
    private static let side: CGFloat = 280
    override init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 300), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        art = NSHostingView(rootView: FlightView(state: state))
        super.init()
        panel.level = .popUpMenu; panel.backgroundColor = .clear; panel.isOpaque = false; panel.hasShadow = false; panel.ignoresMouseEvents = true; panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let v = NSView(); v.wantsLayer = true; art.sizingOptions = []; v.addSubview(art); panel.contentView = v
    }
    func fly(from a: NSPoint, to b: NSPoint, out: Bool, duration: Double, landed: @escaping () -> Void) {
        link?.invalidate(); link = nil
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { panel.orderOut(nil); landed(); return }
        // The window stands still over the whole route and only the art inside moves, in step with the display.
        let m = Self.side / 2, route = NSRect(x: min(a.x, b.x) - m, y: min(a.y, b.y) - m, width: abs(a.x - b.x) + 2 * m, height: abs(a.y - b.y) + 2 * m)
        plan = Dive(a: a, b: b, out: out, duration: duration); self.landed = landed; t0 = CACurrentMediaTime(); frames = 0; last = 0; gap = 0
        panel.setFrame(route, display: false); show(0); panel.orderFrontRegardless()
        let l = panel.contentView!.displayLink(target: self, selector: #selector(tick(_:))); l.add(to: .main, forMode: .common); link = l
    }
    @objc private func tick(_ l: CADisplayLink) {
        guard let plan else { return l.invalidate() }
        if last > 0 { gap = max(gap, l.timestamp - last) }; last = l.timestamp; frames += 1
        let t = min(1, max(0, (l.targetTimestamp - t0) / plan.duration)); show(t)
        if t >= 1 { l.invalidate(); link = nil; self.plan = nil; landed(); panel.orderOut(nil); Log.write("flight", ["out": plan.out, "frames": frames, "worst_gap_ms": Int(gap * 1000)]) }
    }
    private func show(_ t: Double) {
        guard let plan else { return }
        let p = plan.at(t), o = panel.frame.origin
        art.frame = NSRect(x: p.x - o.x - Self.side / 2, y: p.y - o.y - Self.side / 2, width: Self.side, height: Self.side)
        state.f = plan.frame(t)
    }
}

/// The shape of a dive. Everything is a smooth function of time, so nothing can jerk.
struct Dive {
    var a: NSPoint, b: NSPoint, out: Bool, duration: Double
    static func ease(_ x: Double) -> Double { let x = min(1, max(0, x)); return x * x * x * (x * (x * 6 - 15) + 10) }
    /// Quick off the mark, long and gentle at the end.
    private func way(_ t: Double) -> Double { Self.ease(pow(min(1, max(0, t)), 0.74)) }
    func at(_ t: Double) -> NSPoint {
        // On the way out it crests a touch above the bar, and settles down onto it under the canopy.
        let e = way(t), crest = out ? 12 * sin(.pi * Self.ease((t - 0.42) / 0.58)) : 0
        return NSPoint(x: a.x + (b.x - a.x) * Self.ease(t), y: a.y + (b.y - a.y) * e + crest)
    }
    func frame(_ t: Double) -> FlightFrame {
        let far = abs(b.y - a.y), h = 0.004, speed = min(1, abs(way(t + h) - way(t - h)) / (2 * h) / 2.35)
        let slope = far < 40 ? 0 : max(-0.34, min(0.34, (b.x - a.x) / (b.y - a.y)))
        let size = (out ? 24 + 12 * Self.ease(t) : 36 - 12 * Self.ease(t)) + min(30, far * 0.035) * sin(.pi * t)
        // The canopy opens once the speed is off and folds in the last moment before touchdown.
        return FlightFrame(size: size, lean: slope * speed, turn: 0.12, open: Self.ease((t - 0.40) / 0.24) * Self.ease((1 - t) / 0.15), fade: Self.ease((1 - t) / 0.07), speed: speed, up: out)
    }
}
struct FlightFrame { var size = 24.0, lean = 0.0, turn = 0.12, open = 0.0, fade = 1.0, speed = 0.0, up = true }
@MainActor final class FlightState: ObservableObject { @Published var f = FlightFrame() }
struct FlightView: View {
    @ObservedObject var state: FlightState
    var body: some View { FlightArt(f: state.f).frame(maxWidth: .infinity, maxHeight: .infinity) }
}
struct FlightArt: View {
    let f: FlightFrame
    var body: some View {
        Canvas { g, s in
            var g = g; g.translateBy(x: s.width / 2, y: s.height / 2); g.rotate(by: .radians(f.lean)); g.opacity = f.fade
            // The wake: a soft taper behind it, only as long as it is fast.
            let len = 105 * f.speed * f.speed, w = f.size * 0.17, d: Double = f.up ? 1 : -1
            if len > 4 {
                var wake = Path(); wake.move(to: CGPoint(x: -w, y: 0)); wake.addQuadCurve(to: CGPoint(x: 0, y: d * len), control: CGPoint(x: -w * 0.7, y: d * len * 0.5)); wake.addQuadCurve(to: CGPoint(x: w, y: 0), control: CGPoint(x: w * 0.7, y: d * len * 0.5)); wake.closeSubpath()
                g.fill(wake, with: .linearGradient(Gradient(colors: [Glider.Palette.coral.opacity(0.55 * f.speed), Glider.Palette.coral.opacity(0)]), startPoint: .zero, endPoint: CGPoint(x: 0, y: d * len)))
            }
            // Drawn out along the dive.
            g.scaleBy(x: 1 - 0.13 * f.speed, y: 1 + 0.20 * f.speed)
            // One layer, so the shadow falls behind the whole glider and not on its own rays.
            g.addFilter(.shadow(color: .black.opacity(0.26), radius: 5, y: 3))
            g.drawLayer { g in
                Glider(open: f.open, turn: f.turn, cloth: Glider.Palette.coral, seam: Glider.Palette.ivory, spark: Glider.Palette.coral, line: Color(red: 0.93, green: 0.70, blue: 0.60).opacity(min(1, f.open * 2)), showCanopy: f.open > 0.03)
                    .draw(g, in: CGRect(x: -f.size * 0.75, y: -f.size * 1.14 + f.size * 0.2 * f.open, width: f.size * 1.5, height: f.size * 1.5))
            }
        }
    }
}

/// Development only: the icon at home and out, and the flight frame by frame, without touching the screen.
@MainActor func gliderSheet(to path: String) {
    let v = VStack(spacing: 14) {
        ForEach([Color(white: 0.12), Color(white: 0.92)], id: \.self) { bg in
            HStack(spacing: 6) {
                ForEach([true, false], id: \.self) { h in AppIcon(home: h).scaleEffect(0.12).frame(width: 123, height: 123) }
                ForEach([true, false], id: \.self) { out in ForEach([0.1, 0.25, 0.38, 0.5, 0.62, 0.75, 0.9], id: \.self) { t in FlightArt(f: Dive(a: out ? NSPoint(x: 942, y: 6) : NSPoint(x: 756, y: 915), b: out ? NSPoint(x: 756, y: 915) : NSPoint(x: 942, y: 6), out: out, duration: 0.8).frame(t)).frame(width: 120, height: 250) } }
            }.padding(10).background(bg)
        }
    }
    let r = ImageRenderer(content: v); r.scale = 2
    if let c = r.cgImage, let d = NSBitmapImageRep(cgImage: c).representation(using: .png, properties: [:]) { try? d.write(to: URL(fileURLWithPath: path)) }
}
