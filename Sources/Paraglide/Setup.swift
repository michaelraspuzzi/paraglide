import AppKit
import AVFoundation
import SwiftUI
import ParaglideCore

/// First launch: one permission at a time, and only one thing on screen at a time.
///
/// macOS's own pop-ups for Accessibility and Screen Recording are never used: they stack up, hide behind windows and do
/// not say when they are done. Instead a card says why, System Settings opens on the right list, and a strip under it
/// holds the app itself, ready to be dragged in. The moment macOS says yes, the next card comes up.
@MainActor
final class Setup: NSObject, ObservableObject {
    @Published private(set) var step = SetupStep.claude
    /// The tick after a step, before the next one.
    @Published private(set) var ticked = false
    @Published private(set) var dropped = false
    @Published private(set) var claudeMissing = false
    @Published private(set) var micOff = false
    /// Claude can be started; setup is over.
    var claudeReady: () -> Void = {}, finished: () -> Void = {}
    private(set) var running = false
    private var state = SetupState(), card: NSPanel?, strip: NSPanel?, loop: Task<Void, Never>?, follow: Timer?
    private var inSettings = false, openedAt = 0.0, probedAt = 0.0, claudeAt = 0.0, probing = false, toldClaude = false, checkingClaude = false
    /// Development only: steps are granted by hand and System Settings stays closed.
    static let pretend = CommandLine.arguments.contains("--pretend")

    /// Voice is optional, so it alone never brings setup back.
    static var needed: Bool { pretend || Brain.findClaude() == nil || !AXIsProcessTrusted() || !CGPreflightScreenCaptureAccess() || UserDefaults.standard.bool(forKey: "settingUp") }

    // MARK: Running

    func start() {
        guard !running else { return showCard() }
        running = true; UserDefaults.standard.set(true, forKey: "settingUp")
        state = SetupState(); state.voiceSkipped = UserDefaults.standard.bool(forKey: "voiceSkipped")
        Log.write("setup", ["on": true])
        loop = Task { [weak self] in
            var first = true
            while !Task.isCancelled {
                guard let self else { return }
                await self.look()
                if first { first = false; self.step = self.state.next; if self.step == .done { return self.finish() }; self.showCard() }
                else if self.state.next != self.step { await self.move(to: self.state.next) }
                if self.step == .done, !self.running { return }
                try? await Task.sleep(for: .milliseconds(350))
            }
        }
    }

    /// Reads what is allowed right now. Nothing here makes macOS ask anything.
    private func look() async {
        if !Self.pretend {
            state.hands = AXIsProcessTrusted()
            let mic = AVCaptureDevice.authorizationStatus(for: .audio)
            state.voice = mic == .authorized; micOff = mic == .denied || mic == .restricted
            state.sightLive = CGPreflightScreenCaptureAccess()
            if state.sightLive { state.sight = true }
            else if step == .sight || step == .restart, Eyes.now - probedAt > 1.2, !probing {
                probing = true; probedAt = Eyes.now
                state.sight = await Task.detached { Probe.canSee() }.value; probing = false
            }
            if !state.claude, !checkingClaude, Eyes.now - claudeAt > 2 {
                claudeAt = Eyes.now
                claudeMissing = Brain.findClaude() == nil
                if !claudeMissing { checkingClaude = true; state.claude = await Task.detached { Probe.loggedIn() }.value; checkingClaude = false }
            }
        }
        if state.claude, !toldClaude { toldClaude = true; claudeReady() }
    }

    private func move(to next: SetupStep) async {
        Log.write("setup", ["done": step.rawValue, "next": next.rawValue])
        // Allowed, but macOS is still asking whether to quit and reopen: stay right there.
        if step == .sight, next == .restart { step = next; if !inSettings { showCard() }; return }
        hideStrip(); if inSettings { inSettings = false; Settings.app?.hide() }
        ticked = true; showCard()
        try? await Task.sleep(for: .milliseconds(850))
        dropped = false; step = next; ticked = false
        if next == .done { try? await Task.sleep(for: .seconds(2.2)); finish() }
    }

    private func finish() {
        guard running else { return }
        running = false; loop?.cancel(); follow?.invalidate(); hideStrip()
        UserDefaults.standard.set(false, forKey: "settingUp"); Log.write("setup", ["on": false, "step": step.rawValue])
        guard let c = card, c.isVisible else { return finished() }
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.22; c.animator().alphaValue = 0 }) { MainActor.assumeIsolated { c.orderOut(nil); self.finished() } }
    }

    /// "Later", or the ✕.
    func later() { if !toldClaude { toldClaude = true; claudeReady() }; finish() }
    func skipVoice() { state.voiceSkipped = true; if !Self.pretend { UserDefaults.standard.set(true, forKey: "voiceSkipped") } }

    // MARK: The button

    func act() {
        switch step {
        case .claude:
            if claudeMissing { NSWorkspace.shared.open(URL(string: "https://claude.com/claude-code")!) } else { logIn() }
        case .hands: openSettings("Privacy_Accessibility", clear: "Accessibility")
        case .sight: openSettings("Privacy_ScreenCapture", clear: "ScreenCapture")
        case .voice:
            if micOff { openSettings("Privacy_Microphone", clear: nil) }
            else if !Self.pretend { AVCaptureDevice.requestAccess(for: .audio) { _ in } }
        case .restart: Self.restart()
        case .done: finish()
        }
    }

    /// Claude Code's own login, in Terminal, where the user can see it. Paraglide never touches the login.
    private func logIn() {
        guard let c = Brain.findClaude() else { return }
        let f = Paths.support.appendingPathComponent("Log in to Claude.command")
        try? "#!/bin/zsh\nclear\n'\(c)' auth login\necho; echo 'All set. You can close this window.'\n".write(to: f, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: f.path)
        NSWorkspace.shared.open(f)
    }

    private func openSettings(_ pane: String, clear service: String?) {
        dropped = false; inSettings = true; openedAt = Eyes.now
        card?.orderOut(nil)
        if Self.pretend { return showStrip() }
        Task {
            // Allowed a moment ago? Then there is nothing to clear and nothing to ask.
            if service == "ScreenCapture", await Task.detached(operation: { Probe.canSee() }).value { inSettings = false; state.sight = true; return }
            // An entry from an older build looks switched on and does nothing. It goes first, so the list shows the truth.
            if let service, let id = Bundle.main.bundleIdentifier { await Task.detached { Probe.run("/usr/bin/tccutil", ["reset", service, id], seconds: 4) }.value }
            let c = NSWorkspace.OpenConfiguration(); c.activates = true
            _ = try? await NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!, configuration: c)
            openedAt = Eyes.now; showStrip()
        }
    }

    /// Starts a fresh copy once this one is gone, so two never overlap.
    static func restart() {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.1; done; open \"$2\"", "sh", "\(getpid())", Bundle.main.bundlePath]
        try? p.run(); Doctor.leaving("setup"); NSApp.terminate(nil)
    }

    // MARK: Windows

    private func panel(_ size: NSSize, _ view: some View, key: Bool) -> NSPanel {
        let p = SetupPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.takesKeys = key; p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = true; p.level = .floating; p.hidesOnDeactivate = false; p.isReleasedWhenClosed = false
        p.appearance = NSAppearance(named: .aqua); p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let h = SetupHost(rootView: AnyView(view)); h.sizingOptions = []; p.contentView = h
        return p
    }

    private func showCard() {
        if card == nil {
            card = panel(SetupCard.size, SetupCard(setup: self), key: true); card?.isMovableByWindowBackground = true
            if let s = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main { card?.setFrameOrigin(NSPoint(x: s.visibleFrame.midX - SetupCard.size.width / 2, y: s.visibleFrame.midY - SetupCard.size.height / 2 + 40)) }
        }
        guard let c = card, !c.isVisible else { return }
        c.alphaValue = 0; c.makeKeyAndOrderFront(nil); NSAnimationContext.runAnimationGroup { $0.duration = 0.2; c.animator().alphaValue = 1 }
    }

    private func showStrip() {
        guard inSettings, running else { return }
        if strip == nil { strip = panel(DragStrip.size, DragStrip(setup: self, onDrop: { [weak self] in self?.dropped = true; Log.write("setup", ["dropped": true]) }), key: false) }
        follow?.invalidate()
        let t = Timer(timeInterval: 1 / 30, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.track() } }
        RunLoop.main.add(t, forMode: .common); follow = t; track()
    }
    private func hideStrip() { follow?.invalidate(); follow = nil; strip?.orderOut(nil) }

    /// Keeps the strip under the Settings window, wherever it goes, and hides it when something else is in front.
    private func track() {
        guard let strip else { return }
        if Self.pretend { if !strip.isVisible { strip.center(); strip.orderFrontRegardless() }; return }
        guard let w = Settings.window() else {
            if strip.isVisible { strip.orderOut(nil) }
            // Settings was closed: back to the card.
            if Eyes.now - openedAt > 12 { hideStrip(); inSettings = false; showCard() }
            return
        }
        openedAt = min(openedAt, Eyes.now - 11)
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "", ours = [Settings.id, Bundle.main.bundleIdentifier ?? "-", "com.apple.SecurityAgent", "com.apple.LocalAuthentication.UIAgent"]
        guard ours.contains(front) || NSEvent.pressedMouseButtons != 0 && strip.isVisible else { if strip.isVisible { strip.orderOut(nil) }; return }
        let screen = (NSScreen.screens.max { a, b in let x = a.frame.intersection(w), y = b.frame.intersection(w); return x.width * x.height < y.width * y.height })?.visibleFrame ?? w
        let at = Settings.place(DragStrip.size, under: w, on: screen)
        if strip.frame.origin != at { strip.setFrameOrigin(at) }
        if !strip.isVisible { strip.orderFrontRegardless() }
    }

    /// Development only.
    func grant(_ s: String) { state.grant(s) }
    var facts: [String: Any] { ["running": running, "step": step.rawValue, "ticked": ticked, "card": card?.isVisible ?? false, "strip": strip?.isVisible ?? false, "stripAt": strip.map { "\($0.frame)" } ?? "", "settings": Settings.window().map { "\($0)" } ?? ""] }
    init(posed: SetupStep = .claude, ticked t: Bool = false, dropped d: Bool = false, missing: Bool = false) { super.init(); step = posed; ticked = t; dropped = d; claudeMissing = missing }
}

final class SetupPanel: NSPanel { var takesKeys = false; override var canBecomeKey: Bool { takesKeys }; override var canBecomeMain: Bool { false } }
final class SetupHost: NSHostingView<AnyView> { override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true } }

/// The System Settings window. Its place is public; no permission needed.
@MainActor
enum Settings {
    static let id = "com.apple.systempreferences"
    static var app: NSRunningApplication? { NSRunningApplication.runningApplications(withBundleIdentifier: id).first }
    static func window() -> NSRect? {
        guard let pid = app?.processIdentifier, let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        let top = CGDisplayBounds(CGMainDisplayID()).height
        return all.compactMap { w -> NSRect? in
            guard w[kCGWindowOwnerPID as String] as? pid_t == pid, w[kCGWindowLayer as String] as? Int == 0, let b = w[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: b), r.width > 450, r.height > 300 else { return nil }
            return NSRect(x: r.minX, y: top - r.maxY, width: r.width, height: r.height)
        }.max { $0.width * $0.height < $1.width * $1.height }
    }
    /// Under the list, or over the window's lower edge when there is no room below.
    nonisolated static func place(_ s: NSSize, under w: NSRect, on screen: NSRect) -> NSPoint {
        let side = 232.0, x = w.minX + side + (w.width - side - s.width) / 2, below = w.minY - s.height - 10
        return NSPoint(x: min(max(x, screen.minX + 8), screen.maxX - s.width - 8).rounded(), y: (below >= screen.minY + 6 ? below : max(w.minY + 12, screen.minY + 6)).rounded())
    }
}

/// Small questions answered by another process.
enum Probe {
    static let flag = "--can-see"
    /// A running app goes on hearing "no" until it restarts. A fresh copy of it hears the truth.
    static func canSee() -> Bool {
        guard let exe = Bundle.main.executablePath else { return false }
        var attr: posix_spawnattr_t?; posix_spawnattr_init(&attr); defer { posix_spawnattr_destroy(&attr) }
        // Asked in its own name, not on behalf of this process, whose answer is already settled.
        if let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_spawnattrs_setdisclaim") {
            _ = unsafeBitCast(f, to: (@convention(c) (UnsafeMutablePointer<posix_spawnattr_t?>, Int32) -> Int32).self)(&attr, 1)
        }
        let args: [UnsafeMutablePointer<CChar>?] = [strdup(exe), strdup(flag), nil]; defer { args.forEach { free($0) } }
        var pid = pid_t(); guard posix_spawn(&pid, exe, nil, &attr, args, environ) == 0 else { return false }
        var status: Int32 = 0; waitpid(pid, &status, 0)
        return status & 0x7f == 0 && (status >> 8) & 0xff == 10
    }
    static func loggedIn() -> Bool {
        guard let c = Brain.findClaude(), let out = run(c, ["auth", "status"], seconds: 12), let o = try? JSONSerialization.jsonObject(with: Data(out.utf8)) as? [String: Any] else { return false }
        return o["loggedIn"] as? Bool ?? false
    }
    @discardableResult static func run(_ path: String, _ args: [String], seconds: Double) -> String? {
        let p = Process(), out = Pipe(); p.executableURL = URL(fileURLWithPath: path); p.arguments = args; p.standardOutput = out; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
        p.environment = Brain.environment; p.currentDirectoryURL = FileManager.default.temporaryDirectory
        guard (try? p.run()) != nil else { return nil }
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { if p.isRunning { p.terminate() } }
        let d = out.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        return String(decoding: d, as: UTF8.self)
    }
}

// MARK: - What it looks like

private func paper(_ r: CGFloat) -> some View {
    RoundedRectangle(cornerRadius: r, style: .continuous).fill(LinearGradient(colors: [Color(red: 0.995, green: 0.992, blue: 0.985), Color(red: 0.972, green: 0.962, blue: 0.945)], startPoint: .top, endPoint: .bottom))
        .overlay { RoundedRectangle(cornerRadius: r, style: .continuous).strokeBorder(.white.opacity(0.9), lineWidth: 1) }
}

struct SetupCard: View {
    static let size = NSSize(width: 420, height: 446)
    @ObservedObject var setup: Setup
    var posed: Double? = nil

    private var keys: String { BarModel.shortcut.isEmpty ? "the Dock icon" : BarModel.shortcut }
    private var words: (String, String, String) {
        switch setup.step {
        case .claude: setup.claudeMissing ? ("First, Claude Code", "Paraglide runs on your own Claude plan, through Claude Code. Install it, then come back here.", "Get Claude Code")
            : ("Log in to Claude", "Terminal opens and Claude Code takes you to its login page. Paraglide never sees your password.", "Log in")
        case .hands: ("Let Claude click and type", "It gets a pointer of its own, so you can watch. Click or type any time and it gives way. macOS calls this Accessibility.", "Open Settings")
        case .voice: setup.micOff ? ("Turn the microphone back on", "Switch on Paraglide in the list to talk to it. Your voice stays on this Mac.", "Open Settings")
            : ("Talk to it, if you like", "Hold \(keys) and speak. It is turned into text on this Mac, and nothing listens until you ask.", "Allow microphone")
        case .sight: ("Let Claude see your screen", "It looks only while it works on something you asked for. Password managers are always left out.", "Open Settings")
        case .restart: ("One quick restart", "macOS lets Paraglide see the screen after it reopens. It comes straight back.", "Restart Paraglide")
        case .done: ("You’re all set", "Tap \(keys) for the bar, or hold it to talk. If macOS asks about the screen once more, choose Allow.", "Start")
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            SetupArt(step: setup.step, ticked: setup.ticked, posed: posed).frame(height: 186).clipShape(.rect(cornerRadius: 18, style: .continuous)).padding(8)
            VStack(spacing: 8) {
                Text(words.0).font(.system(size: 22, weight: .semibold)).tracking(-0.3)
                Text(words.1).font(.system(size: 13.5)).lineSpacing(2.5).multilineTextAlignment(.center).opacity(0.62).frame(width: 330).frame(height: 58, alignment: .top)
            }
            .padding(.top, 14).id(setup.step).transition(.opacity)
            Spacer(minLength: 0)
            Button { setup.act() } label: { Text(words.2).font(.system(size: 14.5, weight: .medium)).foregroundStyle(.white).frame(width: 220, height: 38).background(.black.opacity(0.88), in: .capsule).contentShape(.capsule) }
                .buttonStyle(.plain).keyboardShortcut(.defaultAction).disabled(setup.ticked).opacity(setup.ticked ? 0.35 : 1)
            Button(setup.step == .voice ? "Skip" : "Later") { setup.step == .voice ? setup.skipVoice() : setup.later() }
                .buttonStyle(.plain).font(.system(size: 12.5)).opacity(setup.step == .done || setup.ticked ? 0 : 0.5).frame(height: 30).disabled(setup.step == .done || setup.ticked)
            HStack(spacing: 6) {
                ForEach(SetupStep.shown, id: \.self) { s in
                    let here = s == setup.step || s == .sight && setup.step == .restart, past = SetupStep.allCases.firstIndex(of: s)! < SetupStep.allCases.firstIndex(of: setup.step)! && !here
                    Capsule().fill(past || here ? Glider.Palette.coral : .black.opacity(0.13)).opacity(past ? 0.45 : 1).frame(width: here ? 18 : 6, height: 6)
                }
            }
            .padding(.top, 4).padding(.bottom, 16)
            .accessibilityElement().accessibilityLabel("Step \((SetupStep.shown.firstIndex(of: setup.step) ?? 3) + 1) of 4")
        }
        .foregroundStyle(.black.opacity(0.88)).frame(width: Self.size.width, height: Self.size.height).background { paper(26) }
        .animation(.easeInOut(duration: 0.28), value: setup.step).animation(.spring(response: 0.32, dampingFraction: 0.7), value: setup.ticked)
        .environment(\.colorScheme, .light)
    }
}

/// What the step is about, acted out in small.
struct SetupArt: View {
    let step: SetupStep, ticked: Bool
    var posed: Double?
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60, paused: still || posed != nil)) { c in
            let t = posed ?? (still ? 1.6 : c.date.timeIntervalSinceReferenceDate)
            ZStack {
                LinearGradient(colors: [Color(red: 0.965, green: 0.885, blue: 0.825), Color(red: 0.985, green: 0.955, blue: 0.915)], startPoint: .top, endPoint: .bottom)
                Canvas { g, s in draw(g, s, t) }
                if ticked { Image(systemName: "checkmark").font(.system(size: 26, weight: .bold)).foregroundStyle(.white).frame(width: 62, height: 62).background(Glider.Palette.coral, in: .circle).shadow(color: .black.opacity(0.18), radius: 10, y: 4).transition(.scale(scale: 0.4).combined(with: .opacity)) }
            }
        }
        .accessibilityHidden(true)
    }

    private func draw(_ g: GraphicsContext, _ s: CGSize, _ t: Double) {
        let coral = Glider.Palette.coral, big = [.claude, .done, .restart].contains(step), faint = ticked ? 0.25 : 1
        // The glider drifts on every card: in the middle when it is the subject, up in the corner when it only watches.
        let side = big ? 128.0 : 54, cx = (big ? s.width / 2 : 56) + 7 * sin(t * 0.7), cy = (big ? s.height / 2 : 46) + 5 * sin(t * 1.1)
        var a = g; a.opacity = faint; a.translateBy(x: cx, y: cy); a.rotate(by: .radians(0.09 * sin(t * 0.7 + 0.9)))
        Glider(turn: 0.12, seam: Glider.Palette.ivory, line: coral.opacity(0.55)).draw(a, in: CGRect(x: -side / 2, y: -side / 2, width: side, height: side))
        var g = g; g.opacity = faint
        let mid = CGPoint(x: s.width / 2, y: s.height / 2 + 8)
        func window(_ r: CGRect) {
            var w = g; w.addFilter(.shadow(color: .black.opacity(0.13), radius: 9, y: 4)); w.fill(Path(roundedRect: r, cornerRadius: 11, style: .continuous), with: .color(.white))
            for i in 0..<3 { g.fill(Path(ellipseIn: CGRect(x: r.minX + 11 + Double(i) * 10, y: r.minY + 10, width: 5.5, height: 5.5)), with: .color(.black.opacity(0.13))) }
            for (i, k) in [0.72, 0.86, 0.5].enumerated() { g.fill(Path(roundedRect: CGRect(x: r.minX + 14, y: r.minY + 30 + Double(i) * 14, width: (r.width - 28) * k, height: 6), cornerRadius: 3), with: .color(.black.opacity(0.09))) }
        }
        switch step {
        case .hands:
            let r = CGRect(x: mid.x - 88, y: mid.y - 62, width: 176, height: 118); window(r)
            // One loop: glide in, press, rest.
            let u = (t / 2.8).truncatingRemainder(dividingBy: 1), go = Dive.ease(min(1, u / 0.42)), down = u > 0.46 && u < 0.56, spot = CGPoint(x: r.maxX - 38, y: r.maxY - 22)
            let b = CGRect(x: spot.x - 26, y: spot.y - 11, width: 52, height: 22).insetBy(dx: down ? 1.5 : 0, dy: down ? 1 : 0)
            g.fill(Path(roundedRect: b, cornerRadius: 11), with: .color(u > 0.5 ? coral : .black.opacity(0.8)))
            let p = CGPoint(x: r.minX - 26 + (spot.x + 10 - r.minX + 26) * go, y: r.maxY + 20 + (spot.y - 2 - r.maxY - 20) * go - 26 * sin(.pi * go))
            pointer(g, p, down ? 0.86 : 1)
        case .voice:
            for i in 0..<21 {
                let d = abs(Double(i) - 10) / 10, h = 8 + 58 * (1 - d * d) * (0.35 + 0.65 * abs(sin(t * 2.6 + Double(i) * 0.62) * cos(t * 1.3 + Double(i) * 0.31)))
                g.fill(Path(roundedRect: CGRect(x: mid.x - 105 + Double(i) * 10.2, y: mid.y - h / 2, width: 5, height: h), cornerRadius: 2.5), with: .color(coral.opacity(0.45 + 0.55 * (1 - d))))
            }
        case .sight:
            let r = CGRect(x: mid.x - 88, y: mid.y - 62, width: 176, height: 118); window(r)
            let f = r.insetBy(dx: -11 - 2.5 * sin(t * 1.8), dy: -11 - 2.5 * sin(t * 1.8)), l = 20.0
            for (x, y, dx, dy) in [(f.minX, f.minY, 1.0, 1.0), (f.maxX, f.minY, -1, 1), (f.minX, f.maxY, 1, -1), (f.maxX, f.maxY, -1, -1)] {
                var c = Path(); c.move(to: CGPoint(x: x, y: y + dy * l)); c.addQuadCurve(to: CGPoint(x: x + dx * l, y: y), control: CGPoint(x: x, y: y)); g.stroke(c, with: .color(coral), style: StrokeStyle(lineWidth: 3.6, lineCap: .round))
            }
        default: break
        }
    }
    /// Claude's pointer, tip up and to the right.
    private func pointer(_ g: GraphicsContext, _ p: CGPoint, _ k: Double) {
        var g = g; g.translateBy(x: p.x, y: p.y); g.scaleBy(x: k, y: k)
        var a = Path(); a.move(to: .zero); a.addLine(to: CGPoint(x: -23, y: 9)); a.addLine(to: CGPoint(x: -12.5, y: 12.5)); a.addLine(to: CGPoint(x: -9, y: 23)); a.closeSubpath()
        g.addFilter(.shadow(color: .black.opacity(0.22), radius: 3, y: 2))
        g.drawLayer { $0.stroke(a, with: .color(.white), style: StrokeStyle(lineWidth: 5, lineJoin: .round)); $0.fill(a, with: .color(Glider.Palette.coral)); $0.stroke(a, with: .color(Glider.Palette.coral), style: StrokeStyle(lineWidth: 1.6, lineJoin: .round)) }
    }
}

/// Sits under the list in System Settings and holds the app, ready to be dragged in.
struct DragStrip: View {
    static let size = NSSize(width: 432, height: 88)
    @ObservedObject var setup: Setup
    let onDrop: () -> Void
    var posed: Double? = nil
    @Environment(\.accessibilityReduceMotion) private var still
    private var drags: Bool { setup.step == .hands || setup.step == .sight }
    private var words: (String, String) {
        if setup.step == .restart { return ("Almost there", "Choose Quit & Reopen. No question on screen? Restart here.") }
        if !drags { return ("Switch on Paraglide", "It is in the list above.") }
        return setup.dropped ? ("Now check its switch", "It should be on. If macOS asks for your password or Touch ID, that is normal.") : ("Drag Paraglide into the list above", "Or press + under the list and choose it.")
    }
    var body: some View {
        HStack(spacing: 14) {
            Color.clear.frame(width: 60, height: 60) // the icon, drawn by the tile on top
            VStack(alignment: .leading, spacing: 3) {
                Text(words.0).font(.system(size: 14.5, weight: .semibold))
                Text(words.1).font(.system(size: 12)).opacity(0.6).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if setup.step == .restart {
                Button { setup.act() } label: { Text("Restart").font(.system(size: 13, weight: .medium)).foregroundStyle(.white).padding(.horizontal, 14).frame(height: 30).background(.black.opacity(0.88), in: .capsule).contentShape(.capsule) }.buttonStyle(.plain)
            } else if !setup.dropped {
                TimelineView(.animation(minimumInterval: 1 / 60, paused: still || posed != nil)) { c in
                    let u = ((posed ?? c.date.timeIntervalSinceReferenceDate) / 1.5).truncatingRemainder(dividingBy: 1)
                    Image(systemName: "arrow.up").font(.system(size: 19, weight: .bold)).foregroundStyle(Glider.Palette.coral).offset(y: still ? 0 : 9 - 18 * Dive.ease(u)).opacity(still ? 1 : sin(.pi * u)).frame(width: 30)
                }
                .accessibilityHidden(true)
            }
        }
        .padding(.leading, 14).padding(.trailing, 18).foregroundStyle(.black.opacity(0.88)).frame(width: Self.size.width, height: Self.size.height).background { paper(22) }
        .overlay { AppTile(enabled: drags, onDrop: onDrop) }
        .animation(.easeOut(duration: 0.2), value: setup.dropped).animation(.easeOut(duration: 0.2), value: setup.step).environment(\.colorScheme, .light)
    }
}

/// The app itself: what lands in the list is this very copy, so it is always the right one.
/// Lies over the whole strip, so it can be picked up anywhere: icon, words or arrow.
struct AppTile: NSViewRepresentable {
    let enabled: Bool, onDrop: () -> Void
    func makeNSView(context: Context) -> AppTileView { AppTileView() }
    func updateNSView(_ v: AppTileView, context: Context) { v.enabled = enabled; v.onDrop = onDrop }
}
final class AppTileView: NSView, NSDraggingSource {
    var enabled = true { didSet { if enabled != oldValue { window?.invalidateCursorRects(for: self) } } }
    var onDrop: () -> Void = {}
    private var from: NSPoint?
    private var lifted = false { didSet { needsDisplay = true } }
    private let picture = AppIcon.image(home: true) ?? NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
    private var icon: NSRect { NSRect(x: 14, y: (bounds.height - 60) / 2, width: 60, height: 60) }
    override var mouseDownCanMoveWindow: Bool { false }
    override func hitTest(_ p: NSPoint) -> NSView? { enabled ? super.hitTest(p) : nil }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    override func resetCursorRects() { if enabled { addCursorRect(bounds, cursor: .openHand) } }
    override func draw(_ r: NSRect) { picture.draw(in: icon.insetBy(dx: -5, dy: -5), from: .zero, operation: .sourceOver, fraction: lifted ? 0.35 : 1) }
    override func mouseDown(with e: NSEvent) { from = e.locationInWindow; if enabled { NSCursor.closedHand.set() } }
    override func mouseUp(with e: NSEvent) { from = nil; window?.invalidateCursorRects(for: self) }
    override func mouseDragged(with e: NSEvent) {
        guard enabled, let f = from, hypot(e.locationInWindow.x - f.x, e.locationInWindow.y - f.y) > 3 else { return }
        from = nil
        // Picked up by the words or the arrow, the icon comes to the pointer.
        let m = convert(f, from: nil), at = icon.contains(m) ? icon : NSRect(x: m.x - 30, y: m.y - 30, width: 60, height: 60)
        let i = NSDraggingItem(pasteboardWriter: Bundle.main.bundleURL as NSURL); i.setDraggingFrame(at, contents: picture)
        beginDraggingSession(with: [i], event: e, source: self).animatesToStartingPositionsOnCancelOrFail = true
    }
    func draggingSession(_ s: NSDraggingSession, sourceOperationMaskFor c: NSDraggingContext) -> NSDragOperation { c == .outsideApplication ? [.copy, .link, .generic] : [] }
    func ignoreModifierKeys(for s: NSDraggingSession) -> Bool { true }
    func draggingSession(_ s: NSDraggingSession, willBeginAt p: NSPoint) { lifted = true; Log.write("setup", ["drag": true]) }
    func draggingSession(_ s: NSDraggingSession, endedAt p: NSPoint, operation o: NSDragOperation) { lifted = false; Log.write("setup", ["drag": false, "took": Int(o.rawValue)]); if !o.isEmpty { onDrop() } }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .image }
    override func accessibilityLabel() -> String? { "Paraglide. Drag into the list in System Settings, or press the plus button under the list and choose Paraglide." }
}

/// Development only: every card and strip in one picture.
@MainActor func setupSheet(to path: String) {
    func card(_ s: SetupStep, ticked: Bool = false, missing: Bool = false) -> some View { SetupCard(setup: Setup(posed: s, ticked: ticked, missing: missing), posed: 1.45) }
    let v = VStack(spacing: 18) {
        HStack(spacing: 18) { card(.claude, missing: true); card(.claude); card(.hands); card(.hands, ticked: true) }
        HStack(spacing: 18) { card(.voice); card(.sight); card(.restart); card(.done) }
        HStack(spacing: 18) { ForEach([0, 1, 2], id: \.self) { i in
            ZStack(alignment: .leading) { DragStrip(setup: Setup(posed: i == 2 ? .restart : .hands, dropped: i == 1), onDrop: {}, posed: 0.75); AppIcon().scaleEffect(70.0 / 1024).frame(width: 60, height: 60).padding(.leading, 14) }
        } }
    }.padding(24).background(Color(red: 0.55, green: 0.62, blue: 0.70))
    let r = ImageRenderer(content: v); r.scale = 1
    if let c = r.cgImage, let d = NSBitmapImageRep(cgImage: c).representation(using: .png, properties: [:]) { try? d.write(to: URL(fileURLWithPath: path)) }
}
