import SwiftUI
import Combine
import ParaglideCore

final class BarPanel: NSPanel {
    var keyAllowed = false
    override var canBecomeKey: Bool { keyAllowed }
    override var canBecomeMain: Bool { false }
    /// A click on the words starts typing at once, whatever app is in front.
    var pressed: ((NSPoint) -> Void)?
    override func sendEvent(_ e: NSEvent) { if e.type == .leftMouseDown, !isKeyWindow { pressed?(e.locationInWindow) }; super.sendEvent(e) }
}
/// Buttons on the bar work on the first click, without a click to wake it.
final class BarHost: NSHostingView<BarView> { override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true } }

@MainActor
final class BarController: NSObject, NSWindowDelegate {
    let panel: BarPanel, agent: Agent, model = BarModel()
    private let flight = Flight()
    /// Stays away while setup is on screen.
    var held = false
    private var out = false, through = false, tuck: Task<Void, Never>?, watch: [Any] = []
    /// Where the Dock icon is, and how to empty or fill it.
    var icon: () -> NSPoint? = { nil }, setHome: (Bool) -> Void = { _ in }
    init(agent: Agent) {
        self.agent = agent
        panel = BarPanel(contentRect: NSRect(x: 0, y: 0, width: 560, height: 70), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()
        panel.level = .statusBar; panel.isOpaque = false; panel.backgroundColor = .clear; panel.appearance = NSAppearance(named: .aqua); panel.hasShadow = false; panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true; panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]; panel.delegate = self
        let host = BarHost(rootView: BarView(agent: agent, model: model, focus: { [weak self] in self?.open() }, done: { [weak self] in self?.dismiss() }, close: { [weak self] in self?.close() }))
        host.sizingOptions = []; panel.contentView = host
        model.resized = { [weak self] h in self?.fit(h) }
        agent.releaseKeyboard = { [weak self] in self?.release() }
        agent.needsAnswer = { [weak self] in self?.open() }
        // The bar is cut out of the screenshots, so the model cannot know it covers something.
        agent.passThrough = { [weak self] p in
            guard let self else { return }
            self.through = p.map { p in self.parts().contains { $0.contains(p) } } ?? false; self.hitTest()
        }
        agent.cursor.home = { [weak self] in
            guard let self else { return .zero }
            if self.out, let r = self.parts(["bar"]).first { return CGPoint(x: r.midX, y: r.midY) }
            let q = self.icon() ?? .zero; return CGPoint(x: q.x, y: CGDisplayBounds(CGMainDisplayID()).height - q.y)
        }
        panel.pressed = { [weak self] _ in
            guard let self, let r = self.parts(["words"]).first, r.contains(Hands.pointer) else { return }
            self.open()
        }
        model.moved = { [weak self] in self?.tellGate(); self?.hitTest() }
        place()
        watch.append(agent.$state.receive(on: RunLoop.main).sink { [weak self] s in self?.stateChanged(s) })
        watch.append(agent.$reply.receive(on: RunLoop.main).sink { [weak self] s in self?.answered(s) })
        // The panel is wider than the glass. Only the glass takes the mouse; everything around it belongs to the app below.
        panel.ignoresMouseEvents = true
        watch.append(NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] _ in MainActor.assumeIsolated { self?.hitTest() } } as Any)
        watch.append(NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .leftMouseUp]) { [weak self] e in MainActor.assumeIsolated { self?.hitTest() }; return e } as Any)
    }

    /// Development only.
    var facts: [String: Any] { ["out": out, "key": panel.isKeyWindow, "through": panel.ignoresMouseEvents, "tucked": model.tucked, "state": "\(agent.state)", "yours": agent.yours, "parts": Dictionary(uniqueKeysWithValues: ["bar", "words", "pause", "close", "reply"].compactMap { n in parts([n]).first.map { (n, [Int($0.minX), Int($0.minY), Int($0.width), Int($0.height)]) } })] }

    /// The pieces of glass on screen, in global top-left points.
    private func parts(_ names: [String] = ["bar", "pause", "close", "reply"]) -> [CGRect] {
        guard out else { return [] }
        let f = panel.frame, top = CGDisplayBounds(CGMainDisplayID()).height - f.maxY
        return names.compactMap { model.parts[$0] }.map { $0.offsetBy(dx: f.minX, dy: top) }
    }
    private func hitTest() {
        if !panel.ignoresMouseEvents, NSEvent.pressedMouseButtons != 0, !through { return }     // being dragged
        let off = through || !parts().contains { $0.insetBy(dx: -6, dy: -6).contains(Hands.pointer) }
        if panel.ignoresMouseEvents != off { panel.ignoresMouseEvents = off }
    }

    // MARK: Coming out and going home

    private var sparkSpot: NSPoint { NSPoint(x: panel.frame.midX, y: panel.frame.maxY - 10 - 23) }

    /// The bar can take keys from the first frame; the flight is only for the eyes.
    func reveal() {
        guard !out, !held else { return }
        out = true; place()
        model.landed = false; model.unfurled = false
        panel.alphaValue = 1; panel.orderFrontRegardless(); setHome(false); tellGate()
        flight.fly(from: icon() ?? NSPoint(x: sparkSpot.x, y: sparkSpot.y - 600), to: sparkSpot, out: true, duration: 0.80) { [weak self] in
            guard let self, self.out else { return }
            self.agent.beatNow()
        }
        // The spark touches down as a drop of glass, and the drop opens into the bar.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.70) { [weak self] in if self?.out == true { self?.model.landed = true } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.77) { [weak self] in if self?.out == true { self?.model.unfurled = true } }
    }

    func goHome() {
        guard out else { return }
        out = false; tuck?.cancel(); release(); tellGate(); hitTest()
        model.unfurled = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.20) { [weak self] in
            guard let self, !self.out else { return }
            self.model.landed = false
            self.flight.fly(from: self.sparkSpot, to: self.icon() ?? self.sparkSpot, out: false, duration: 0.86) { [weak self] in
                guard let self, !self.out else { return }
                self.panel.orderOut(nil); self.setHome(true)
            }
        }
    }

    /// It comes out by itself and then stays, so the next request is one click away. Only the user sends it home.
    private func stateChanged(_ s: Agent.State) { if ![.idle, .starting].contains(s) { reveal() } }

    /// The answer stays long enough to read, then folds away. Clicking the bar brings it back.
    private func answered(_ s: String) {
        tuck?.cancel(); model.tucked = false
        guard !s.isEmpty else { return }
        tuck = Task { [weak self] in
            var left = min(45, max(12, 8 + Double(s.count) / 14))
            while left > 0 {
                try? await Task.sleep(for: .milliseconds(500))
                guard let self, !Task.isCancelled else { return }
                if self.agent.state == .idle, !self.panel.isKeyWindow, !self.parts(["reply"]).contains(where: { $0.contains(Hands.pointer) }) { left -= 0.5 }
            }
            self?.model.tucked = true
        }
    }

    /// The ✕: stops whatever is running and goes home.
    func close() { agent.halt("Closed"); model.draft = ""; agent.thinkAhead(""); goHome() }

    /// A click on the Dock icon: out if it is home, home if it is out. Work in progress is never hidden.
    func tapIcon() { if !out || agent.isWorking { open() } else { close() } }

    private func place() {
        guard let s = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }
        var p = NSPoint(x: s.visibleFrame.midX, y: s.visibleFrame.maxY - 6)
        // Where the user last dragged it, if that is on this screen.
        if let a = UserDefaults.standard.array(forKey: "barAt") as? [Double], a.count == 2, s.visibleFrame.insetBy(dx: 60, dy: 30).contains(NSPoint(x: a[0], y: a[1])) { p = NSPoint(x: a[0], y: a[1]) }
        panel.setFrameOrigin(NSPoint(x: p.x - 280, y: p.y - panel.frame.height))
    }
    private func fit(_ h: CGFloat) {
        var f = panel.frame; guard abs(f.height - h) > 0.5 else { return }
        f.origin.y += f.height - h; f.size.height = h; panel.setFrame(f, display: true); tellGate()
    }
    var isOpen: Bool { panel.isKeyWindow }
    func toggle() { isOpen ? dismiss() : open() }
    func open() {
        guard !held else { return }
        reveal()
        if let s = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }), !s.frame.contains(NSPoint(x: panel.frame.midX, y: panel.frame.midY)) { place() }
        panel.keyAllowed = true; panel.makeKeyAndOrderFront(nil); model.focused += 1; model.tucked = false; sync(); agent.getReady()
    }
    /// Done typing. The bar stays.
    func dismiss() { model.draft = ""; agent.thinkAhead(""); release() }
    /// Hands the keyboard back to the app underneath, or typed text would land in the bar.
    func release() {
        guard panel.keyAllowed else { return }
        panel.keyAllowed = false
        if panel.isKeyWindow { panel.orderOut(nil); panel.orderFrontRegardless() }
        sync()
    }
    func windowDidResignKey(_ n: Notification) { sync() }
    func windowDidBecomeKey(_ n: Notification) { sync() }
    private func sync() { let approving = { if case .approve = agent.state { return true } else { return false } }(); model.isKey = panel.isKeyWindow; agent.barBusy = panel.isKeyWindow && !approving; tellGate() }
    /// Input on or in the bar is talking to Paraglide, not taking over.
    private func tellGate() { Gate.shared.set(barKey: panel.isKeyWindow, parts: parts()) }
    func windowDidMove(_ n: Notification) {
        tellGate()
        if NSEvent.pressedMouseButtons != 0 { UserDefaults.standard.set([Double(panel.frame.midX), Double(panel.frame.maxY)], forKey: "barAt") }
    }
}

@MainActor final class BarModel: ObservableObject {
    @Published var draft = ""
    @Published var focused = 0
    @Published var isKey = false
    @Published var landed = false
    @Published var unfurled = false
    @Published var tucked = false
    /// Where each piece of glass is inside the panel.
    var parts: [String: CGRect] = [:] { didSet { if parts != oldValue { moved?() } } }
    var moved: (() -> Void)?, resized: ((CGFloat) -> Void)?
    static var shortcut = "⌃Space"
}

struct BarView: View {
    @ObservedObject var agent: Agent
    @ObservedObject var model: BarModel
    let focus: () -> Void, done: () -> Void, close: () -> Void
    @FocusState private var typing: Bool
    @Namespace private var glass
    @Environment(\.accessibilityReduceTransparency) private var solid
    private var question: String? { if case .approve(let q) = agent.state { return q } else { return nil } }
    private var busy: Bool { agent.isWorking || agent.state == .paused }
    private var quiet: Bool { agent.state == .idle && !agent.micOn && agent.heard.isEmpty }
    private var line: String {
        if agent.micOn || !agent.heard.isEmpty { return agent.heard.isEmpty ? "Listening" : agent.heard }
        switch agent.state {
        case .starting: return "Starting Claude"
        case .thinking: return agent.status.isEmpty ? "Thinking" : agent.status
        case .acting: return agent.status
        case .paused: return agent.yours ? "Your turn" : "Paused"
        case .approve(let q): return Risk.head(q) + (Risk.head(q).hasSuffix("?") ? "" : "?")
        case .asking: return "Answer here"
        case .problem: return "Something needs you"
        case .idle: return "Ask Paraglide"
        }
    }
    /// A drop when it lands, wide enough to type in, and small while it waits or works.
    private var width: CGFloat { !model.unfurled ? 46 : question != nil ? 500 : model.isKey || agent.micOn ? 420 : 300 }

    var body: some View {
        VStack(spacing: 8) {
            GlassEffectContainer(spacing: 10) {
                HStack(spacing: 8) {
                    bar.background { frost(.capsule) }.overlay { Rim(mood: agent.mood, level: agent.level, beat: agent.beat) }.glassEffect(.regular.interactive(), in: .capsule).glassEffectID("bar", in: glass).part("bar", model)
                    if busy, question == nil, model.unfurled {
                        Button { agent.state == .paused ? agent.resume() : agent.tookOver("Paused by you") } label: {
                            Image(systemName: agent.state == .paused ? "play.fill" : "pause.fill").font(.system(size: 12, weight: .bold)).frame(width: 34, height: 34).contentShape(Circle()).contentTransition(.symbolEffect(.replace))
                        }
                        .buttonStyle(.plain).background { frost(.circle) }.glassEffect(.regular.interactive(), in: .circle).glassEffectID("pause", in: glass).part("pause", model)
                        .help(agent.state == .paused ? "Keep going" : "Pause").accessibilityLabel(agent.state == .paused ? "Keep going" : "Pause")
                    }
                }
            }
            .overlay(alignment: .topLeading) {
                if model.unfurled { CloseDot(act: close).part("close", model).offset(x: -3, y: -6).transition(.scale.combined(with: .opacity)) }
            }
            .opacity(model.landed || model.unfurled ? 1 : 0).scaleEffect(model.landed || model.unfurled ? 1 : 0.4)
            // What exactly goes out, in full, before you say yes to it.
            if let q = question, model.unfurled, q.count > Risk.head(q).count + 3 {
                ScrollView { Text(q.dropFirst(Risk.head(q).count).trimmingCharacters(in: CharacterSet(charactersIn: " :“”\"\n")).replacingOccurrences(of: "\\n", with: "\n")).font(.system(size: 13.5)).lineSpacing(2).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                    .scrollBounceBehavior(.basedOnSize).frame(maxHeight: 220).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 18).padding(.vertical, 12).frame(width: 500)
                    .background { frost(.rect(cornerRadius: 20)) }.glassEffect(.regular, in: .rect(cornerRadius: 20)).part("reply", model)
                    .transition(.offset(y: -10).combined(with: .opacity))
            }
            if !agent.reply.isEmpty, question == nil, model.unfurled, !model.tucked {
                VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .top, spacing: 8) {
                    Text(agent.reply).font(.system(size: 13.5)).lineSpacing(2).fixedSize(horizontal: false, vertical: true).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    if !agent.isWorking { icon("xmark", "Dismiss", 11) { agent.clearReply() }.opacity(0.55) }
                }
                if !agent.next.isEmpty, agent.state == .idle {
                    Button { agent.doNext() } label: {
                        HStack(spacing: 7) { Image(systemName: "arrow.turn.down.right").font(.system(size: 10.5, weight: .semibold)).opacity(0.55); Text(agent.next).font(.system(size: 13, weight: .medium)).lineLimit(2).multilineTextAlignment(.leading) }
                            .padding(.horizontal, 12).padding(.vertical, 7).background(.black.opacity(0.07), in: .rect(cornerRadius: 14, style: .continuous)).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).padding(.leading, -4).help("Do this next").accessibilityLabel("Do this next: \(agent.next)")
                }
                }
                .padding(.leading, 18).padding(.trailing, 10).padding(.vertical, 11).frame(width: 420)
                .background { frost(.rect(cornerRadius: 20)) }.glassEffect(.regular, in: .rect(cornerRadius: 20)).part("reply", model)
                .transition(.offset(y: -10).combined(with: .opacity))
            }
        }
        .foregroundStyle(.black.opacity(0.86))
        .padding(10).frame(width: 560).fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { model.resized?($0) }
        .frame(maxHeight: .infinity, alignment: .top)
        .onChange(of: model.focused) { typing = false; DispatchQueue.main.async { typing = true } }
        .onChange(of: model.draft) { agent.drafting = !model.draft.isEmpty; if !model.draft.isEmpty { agent.thinkAhead(model.draft) } }
        .onChange(of: model.isKey) { if !model.isKey { typing = false } }
        .animation(.spring(response: 0.36, dampingFraction: 0.78), value: width)
        .animation(.spring(response: 0.30, dampingFraction: 0.70), value: model.landed)
        .animation(.easeOut(duration: 0.2), value: agent.reply).animation(.easeOut(duration: 0.25), value: model.tucked)
        .environment(\.colorScheme, .light).environment(\.appearsActive, true)
    }

    /// macOS turns glass dark over dark windows when the bar is not in front, which it hardly ever is. This thin, clear
    /// frost keeps it light everywhere, with the desktop still glowing through and a bright edge on top.
    private func frost(_ s: some InsettableShape) -> some View {
        s.fill(LinearGradient(colors: [Color(red: 0.98, green: 0.99, blue: 1).opacity(solid ? 1 : 0.95), Color(red: 0.94, green: 0.965, blue: 1).opacity(solid ? 1 : 0.86)], startPoint: .top, endPoint: .bottom))
            .overlay { s.strokeBorder(LinearGradient(colors: [.white, .white.opacity(0.35), .white.opacity(0.7)], startPoint: .top, endPoint: .bottom), lineWidth: 1) }
    }

    private var bar: some View {
        HStack(spacing: 10) {
            ZStack(alignment: .leading) {
                if model.draft.isEmpty { Text(line).opacity(quiet ? 0.5 : 0.92).lineLimit(1).truncationMode(agent.micOn ? .head : .tail).allowsHitTesting(false).contentTransition(.opacity) }
                TextField("", text: $model.draft).textFieldStyle(.plain).focused($typing).onSubmit(send).tint(Glider.Palette.coral)
                    .onExitCommand { if question != nil { agent.answer(false) } else if agent.isWorking { agent.halt("Stopped") }; done() }
                    .accessibilityLabel("Ask Paraglide")
            }
            .font(.system(size: 16)).frame(maxHeight: .infinity).contentShape(Rectangle()).part("words", model)
            .simultaneousGesture(TapGesture().onEnded { if !model.isKey { focus() } })
            if question != nil {
                pill("No", filled: false) { agent.answer(false) }
                pill("Allow", filled: true) { agent.answer(true) }
            } else {
                if quiet, !model.isKey, !BarModel.shortcut.isEmpty { Shortcut(keys: BarModel.shortcut).allowsHitTesting(false) }
                icon(agent.micOn ? "mic.fill" : "mic", agent.micOn ? "Stop listening" : "Hands-free voice", 15) { agent.talk(!agent.micOn, handsFree: true) }.opacity(quiet ? 0.5 : 0.92)
                if busy {
                    Button { agent.halt("Stopped") } label: { RoundedRectangle(cornerRadius: 2.5).fill(.white).frame(width: 10, height: 10).frame(width: 30, height: 30).background(.black, in: .circle).contentShape(Circle()) }
                        .buttonStyle(.plain).help("Stop (Esc)").accessibilityLabel("Stop").transition(.scale.combined(with: .opacity))
                }
            }
        }
        .padding(.leading, 20).padding(.trailing, busy || question != nil ? 8 : 12)
        .opacity(model.unfurled ? 1 : 0)
        .frame(width: width, height: 46, alignment: .leading).clipShape(.capsule).contentShape(.capsule)
    }

    private func send() {
        let t = model.draft; model.draft = ""
        if t.isEmpty { if question != nil { agent.answer(true) } else if agent.state == .paused { agent.resume() } else if !agent.next.isEmpty, agent.state == .idle, !model.tucked { agent.doNext(); done() } else { done() }; return }
        agent.submit(t); done()
    }
    private func pill(_ t: String, filled: Bool, _ f: @escaping () -> Void) -> some View {
        Button(action: f) { Text(t).font(.system(size: 13.5, weight: .medium)).foregroundStyle(filled ? .white : .black.opacity(0.86)).fixedSize().padding(.horizontal, 14).frame(height: 30).background(filled ? AnyShapeStyle(.black) : AnyShapeStyle(.black.opacity(0.07)), in: .capsule).contentShape(.capsule) }.buttonStyle(.plain)
    }
    private func icon(_ n: String, _ help: String, _ size: CGFloat, _ f: @escaping () -> Void) -> some View {
        Button(action: f) { Image(systemName: n).font(.system(size: size)).frame(width: 26, height: 28).contentShape(Rectangle()) }.buttonStyle(.plain).help(help).accessibilityLabel(help)
    }
}

extension View {
    /// Tells the panel where this piece of glass is, so only the glass takes clicks.
    func part(_ name: String, _ m: BarModel) -> some View {
        onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { m.parts[name] = $0 }.onDisappear { m.parts[name] = nil }
    }
}

/// The shortcut, set like the keys in a Mac menu.
struct Shortcut: View {
    let keys: String
    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(keys.filter { "⌃⌥⌘⇧".contains($0) }).map(String.init), id: \.self) { k in Image(systemName: ["⌃": "control", "⌥": "option", "⌘": "command", "⇧": "shift"][k] ?? "control").font(.system(size: 9.5, weight: .semibold)) }
            Text(keys.filter { !"⌃⌥⌘⇧".contains($0) }.lowercased()).font(.system(size: 12, weight: .medium))
        }
        .fixedSize().opacity(0.5).padding(.horizontal, 7).frame(height: 21).background(.black.opacity(0.055), in: .rect(cornerRadius: 6.5, style: .continuous)).accessibilityHidden(true)
    }
}

/// The small ✕ on the corner, like the one on a Mac notification.
struct CloseDot: View {
    let act: () -> Void
    @State private var over = false
    var body: some View {
        Button(action: act) {
            Image(systemName: "xmark").font(.system(size: 7.5, weight: .bold)).foregroundStyle(.black.opacity(over ? 0.85 : 0.5)).frame(width: 18, height: 18)
                .background { Circle().fill(Color(red: 0.97, green: 0.98, blue: 1)).overlay { Circle().strokeBorder(.black.opacity(0.08), lineWidth: 0.5) }.shadow(color: .black.opacity(0.18), radius: 2.5, y: 1) }
                .scaleEffect(over ? 1.12 : 1).contentShape(Circle().inset(by: -6))
        }
        .buttonStyle(.plain).onHover { over = $0 }.animation(.easeOut(duration: 0.12), value: over).help("Close").accessibilityLabel("Close Paraglide")
    }
}

/// The only sign of life on the bar: light in the edge of the glass. Still at rest; a glint runs around it while Claude
/// thinks, it glows with your voice, and flashes on every action.
struct Rim: View {
    var mood: Mood, level: Double, beat: Double
    @Environment(\.accessibilityReduceMotion) private var still
    private var alive: Bool { [.think, .act, .listen].contains(mood) }
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60, paused: !alive || still)) { t in
            let now = t.date.timeIntervalSinceReferenceDate, kick = beat > 0 && now >= beat ? exp(-(now - beat) * 5) : 0
            let head = (now * (mood == .think ? 0.55 : 0.40)).truncatingRemainder(dividingBy: 1)
            ZStack {
                if mood == .listen { Capsule().strokeBorder(Glider.Palette.coral.opacity(0.30 + 0.70 * level), lineWidth: 1.6 + 1.8 * level) }
                else if alive {
                    // Two glints on opposite sides, each a stack of shorter and shorter arcs, so the tail fades out.
                    ForEach(0..<10, id: \.self) { i in
                        arc(head + Double(i % 5) * 0.022 + (i < 5 ? 0 : 0.5), 0.15 - Double(i % 5) * 0.022).opacity(0.20 + 0.10 * kick)
                    }
                }
            }
        }
        .animation(.easeOut(duration: 0.25), value: alive).allowsHitTesting(false).accessibilityHidden(true)
    }
    private func arc(_ from: Double, _ len: Double) -> some View {
        let a = from.truncatingRemainder(dividingBy: 1), b = a + len, line = StrokeStyle(lineWidth: 2.2, lineCap: .round)
        return ZStack {
            Capsule().inset(by: 1.2).trim(from: a, to: min(1, b)).stroke(Glider.Palette.coral, style: line)
            if b > 1 { Capsule().inset(by: 1.2).trim(from: 0, to: b - 1).stroke(Glider.Palette.coral, style: line) }
        }
    }
}
