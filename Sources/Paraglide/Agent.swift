import AppKit
import ParaglideCore

@MainActor
final class Agent: ObservableObject {
    enum State: Equatable { case starting, idle, thinking, acting, paused, approve(String), asking, problem }
    /// Development only: show a state on the bar without a task behind it.
    func pose(_ s: String) { state = s == "ask" ? .approve("Send this message to Dana?") : s == "pause" ? .paused : s == "think" ? .thinking : .idle }
    @Published private(set) var state: State = .starting { didSet { Gate.shared.set(working: isWorking) } }
    @Published private(set) var status = ""            // what it is doing
    @Published private(set) var reply = ""             // last answer or question
    @Published private(set) var next = ""              // a follow-up it offers
    @Published private(set) var heard = ""             // live transcript
    @Published private(set) var latency = 0.0          // last screenshot-to-first-action
    @Published private(set) var usage = 0.0
    @Published private(set) var micOn = false
    @Published var level = 0.0              // how loud the user is, 0-1
    @Published private(set) var beat = 0.0  // when the last action landed
    @Published var askFirst = UserDefaults.standard.object(forKey: "askFirst") as? Bool ?? true { didSet { UserDefaults.standard.set(askFirst, forKey: "askFirst") } }
    @Published var headStart = UserDefaults.standard.object(forKey: "headStart") == nil || UserDefaults.standard.bool(forKey: "headStart") { didSet { UserDefaults.standard.set(headStart, forKey: "headStart"); if !headStart { thinkAhead("") } } }
    @Published var speak = UserDefaults.standard.bool(forKey: "speak") { didSet { UserDefaults.standard.set(speak, forKey: "speak") } }
    @Published var model = UserDefaults.standard.string(forKey: "model") ?? "claude-sonnet-5-6" { didSet { UserDefaults.standard.set(model, forKey: "model"); if model != oldValue { remodel() } } }

    var mood: Mood {
        if micOn || talking { return .listen }
        switch state {
        case .thinking, .starting: return .think
        case .acting: return .act
        case .paused: return .hold
        case .approve, .asking: return .ask
        case .problem: return .trouble
        case .idle: return .rest
        }
    }
    /// Development only: Claude's pointer pressing three spots, without touching anything.
    func demo() { Task { let b = CGDisplayBounds(Eyes.target()); cursor.show(); for (x, y, s) in [(0.30, 0.42, "Search"), (0.62, 0.30, "New message"), (0.55, 0.66, "Save")] { cursor.caption(s); try? await cursor.fly(to: CGPoint(x: b.minX + b.width * x, y: b.minY + b.height * y)); cursor.click(); try? await Task.sleep(for: .milliseconds(700)) }; cursor.hide(after: 0.2) } }
    func beatNow() { beat = Date().timeIntervalSinceReferenceDate }

    var isWorking: Bool { [.thinking, .acting].contains(state) || { if case .approve = state { return true } else { return false } }() }
    /// The bar gives the keyboard back before anything is typed, and lets clicks through.
    var releaseKeyboard: (() -> Void)?
    var passThrough: ((CGPoint?) -> Void)?
    var needsAnswer: (() -> Void)?
    /// The user stepped in by hand. Claude waits, watches, and carries on once they let go.
    @Published private(set) var yours = false
    @Published var carryOn = UserDefaults.standard.object(forKey: "carryOn") == nil || UserDefaults.standard.bool(forKey: "carryOn") { didSet { UserDefaults.standard.set(carryOn, forKey: "carryOn") } }
    private var waiter: Task<Void, Never>?, takes: [Double] = []
    /// True while the user is typing in the bar or talking: hands wait, the plan survives.
    var barBusy = false { didSet { if barBusy != oldValue { barTouched = Eyes.now } } }
    var drafting = false { didSet { barTouched = Eyes.now } }
    private var barTouched = 0.0
    /// Someone typing gets all the time they need. A bar that is only open, or a line left half written, holds nothing up for long.
    private var barHolds: Bool { barBusy && Eyes.now - barTouched < (drafting ? 20 : 3) }
    /// When the last thing happened. Nothing for a long time means something is stuck, whatever it is.
    private var alive = 0.0, revived = 0, guardian: Task<Void, Never>?
    private var plan = "", planChecked = false
    /// Development only: the next step never comes back, to see whether the watchdog does its job.
    var stick = false
    /// Pages something has been written on during this task, where Reply or Post may send it.
    private var drafts: Set<String> = []
    private var drawingOn: String?, lastKey = ""

    let voice = Voice(), mouth = Mouth(), cursor = CursorOverlay()
    private let eyes = Eyes()
    private lazy var hands = Hands(cursor: cursor)
    private var brain: Brain?, spare: Brain?
    private var runnerDone = true, voiceTask: Task<Void, Never>?, lastWord = 0.0
    private var runner: Task<Void, Never>?, turn: AsyncStream<Brain.Event>.Continuation?
    private var approval: CheckedContinuation<Bool, Never>?
    private var journal = Journal(), seeded = false, lastUsed = Date(), talking = false
    private var allowedApps: Set<String> = [], unreported: [String] = []
    private let journalURL = Paths.support.appendingPathComponent("journal.json")
    private let trace: URL? = Dev.value("--trace").map { URL(fileURLWithPath: $0) }
    private var step = 0
    /// The task has used the mouse or keyboard, so a hand on them means "mine now".
    private var usedHands = false
    /// What the user just agreed to, so the matching button does not ask a second time.
    private var granted: String?, grantedAt = 0, grantedIn: String?
    /// The user's own words in this task, and the sites they said yes to: what decides which web addresses need asking.
    private var said = "", sites: Set<String> = []
    /// Mid-way through one `type` line that already passed its checks.
    private var typing = false

    /// A turn started before the user has finished asking. Nothing in it runs until they do.
    private struct Ahead { let text: String, brain: Brain, shot: Eyes.Shot, context: AX.Context, events: AsyncStream<Brain.Event>, sent: Double, front: pid_t?, cont: AsyncStream<Brain.Event>.Continuation; var over = false }
    private var ahead: Ahead?, wasted = false, guesses = 0, guessing: Task<Void, Never>?

    private static let maxShots = Dev.value("--rotate-after").flatMap { Int($0) } ?? 40

    /// A permission is missing: setup comes back.
    var needsSetup: () -> Void = {}

    // MARK: Start and sessions

    func start() {
        if let d = try? Data(contentsOf: journalURL), let j = try? JSONDecoder().decode(Journal.self, from: d) { journal = j }
        voice.onPartial = { [weak self] in self?.partial($0) }
        voice.onFinal = { [weak self] in self?.spoke($0, $1) }
        voice.names = { [weak self] in self?.namesToHear() ?? [] }
        voice.onLevel = { [weak self] in self?.level = $0 }
        voice.onProblem = { [weak self] in Log.write("problem", ["voice": $0]); self?.reply = $0 }
        brain?.close()
        do { brain = try fresh(); state = .idle } catch { Log.write("problem", ["why": error.localizedDescription]); state = .problem; reply = error.localizedDescription; return }
        refillSpare()
        voice.prepare()
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] n in
            let id = (n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            // Capture filters are fixed when they start, so a password manager opened now needs a new one.
            if let id, Guarded.hidden.contains(id) { MainActor.assumeIsolated { guard let self else { return }; self.halt("Stopped: a password manager opened"); Task { await self.eyes.stop() } } }
        }
    }

    private func screenSize() -> String {
        let b = CGDisplayBounds(Eyes.target()), k = min(1, (max(b.width, b.height) > 1800 ? 1568 : 1280) / max(b.width, b.height))
        return "\(Int(b.width * k))x\(Int(b.height * k))"
    }

    private func fresh(_ m: String? = nil) throws -> Brain {
        let b = try Brain(model: m ?? model, prompt: Prompt.system(size: screenSize(), about: About.text()))
        b.onEvent = { [weak self, weak b] e in
            guard let self, let b else { return }
            if case .usage(let u) = e { self.usage = u; return }
            guard b === self.brain else { if case .died = e, b === self.spare { self.spare = nil }; return }
            if self.turn == nil, case .turnEnd(let err?, _) = e { self.state = .problem; self.reply = Self.explain(err) }
            if self.turn == nil, case .died = e { self.brain = nil }
            if case .turnEnd = e { self.ahead?.over = true }
            self.turn?.yield(e)
        }
        b.warm()
        return b
    }

    private func refillSpare() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, self.spare == nil else { return }
            self.spare = try? self.fresh()
        }
    }

    /// Sessions, invisibly: a warm spare takes over with a short written history. Never waits for a compaction.
    private func rotate(_ why: String) {
        Log.write("rotate", ["why": why, "images": brain?.images ?? 0, "context": brain?.context ?? 0])
        brain?.close()
        if let s = spare, !s.isDead { brain = s } else { brain = try? fresh() }
        spare = nil; seeded = false
        refillSpare()
    }

    private func remodel() { spare?.close(); spare = nil; if !isWorking { rotate("model") } else { refillSpare() } }

    private func rotateIfStale() {
        guard let b = brain, !b.isDead else { return rotate("dead") }
        if b.model != model { return rotate("back to the usual model") }
        if b.images >= 20 || b.context > 60_000 { rotate("full") } else if b.images > 3, Date().timeIntervalSince(lastUsed) > 600 { rotate("idle") }
    }

    private func remember(_ who: String, _ s: String) {
        journal.add(who, s)
        let j = journal, u = journalURL
        DispatchQueue.global(qos: .utility).async {
            if let d = try? JSONEncoder().encode(j) { try? d.write(to: u, options: .atomic); try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: u.path) }
        }
    }

    func forget() { journal.clear(); remember("note", "The user cleared the history."); reply = "Fresh start."; if !isWorking { rotate("cleared") } }

    /// The about-me file changed: the next task starts with the new one.
    func reread() { spare?.close(); spare = nil; if isWorking || state == .paused { refillSpare() } else { rotate("about me") } }

    func setReply(_ s: String) { reply = s; next = "" }
    func shutDown() { runner?.cancel(); hands.release(); brain?.close(); spare?.close() }

    /// The bar opened or the user started talking: have a frame ready before they finish.
    func getReady() {
        guard !isWorking, CGPreflightScreenCaptureAccess() else { return }
        Task { try? await eyes.start(); try? await Task.sleep(for: .seconds(60)); if !isWorking, !barBusy, state != .paused { await eyes.stop() } }
    }

    // MARK: Thinking ahead

    /// The user is still typing or talking. When they slow down, start on what they have so far.
    func thinkAhead(_ draft: String) {
        guessing?.cancel()
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { dropAhead(); guesses = 0; return }
        guard headStart, !isWorking, state != .paused, guesses < 4, Names.words(text).count >= 3, Reflex.match(text) == nil else { return }
        if let a = ahead, Names.same(a.text, text) { return }
        guessing = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(160))
            guard let self, !Task.isCancelled, !self.isWorking else { return }
            if !self.eyes.running { try? await self.eyes.start() }
            let c = await AX.context()
            guard !Task.isCancelled, !self.isWorking, self.runnerDone else { return }
            self.dropAhead(); self.rotateIfStale()
            guard let brain = self.brain, let shot = self.eyes.shot() else { return }
            self.eyes.mark(); self.guesses += 1
            let (events, cont) = AsyncStream<Brain.Event>.makeStream()
            self.turn = cont
            brain.send(text: self.compose("User: " + text, results: self.unreported, c), jpeg: shot.jpeg)
            self.ahead = Ahead(text: text, brain: brain, shot: shot, context: c, events: events, sent: Eyes.now, front: NSWorkspace.shared.frontmostApplication?.processIdentifier, cont: cont)
        }
    }

    private func dropAhead() {
        guard let a = ahead else { return }
        ahead = nil; wasted = true
        if !a.over { a.brain.interrupt() }
        turn?.finish(); turn = nil
    }

    /// The early start, if it was for the same words and the same screen.
    private func takeAhead(_ text: String) -> Ahead? {
        guessing?.cancel(); guesses = 0
        guard let a = ahead else { return nil }
        guard Names.same(a.text, text), a.brain === brain, !a.brain.isDead, eyes.redrawn < 0.03, a.front == NSWorkspace.shared.frontmostApplication?.processIdentifier else { dropAhead(); return nil }
        ahead = nil; return a
    }

    /// Everything the model gets with a screenshot.
    private func compose(_ message: String, results: [String], _ c: AX.Context) -> String {
        var text = message
        if wasted { text = "(Your last reply was to an unfinished draft. None of it ran; forget it.)\n" + text; wasted = false }
        if !results.isEmpty { text += "\nYour last lines: " + results.joined(separator: "; ") }
        text += "\nFront: \(c.app)" + (c.window.isEmpty ? "" : " — \(c.window)") + (c.focus.isEmpty ? "" : ". Keyboard focus: \(c.focus)") + (c.value.map { " containing “\($0)”" } ?? "")
        if !seeded { let h = journal.brief(); if !h.isEmpty { text = "Earlier (your own log, for context; the newest User line is what matters):\n\(h)\n\n" + text }; seeded = true }
        return text
    }

    // MARK: What the user does

    func submit(_ raw: String, heardAlso: String = "", spoken: Bool = false, own: Bool = true) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        mouth.hush()
        switch Reflex.match(text) {
        case .stop: return halt("Stopped")
        case .resume where state == .paused: return resume()
        case .yes where approval != nil: return answer(true)
        case .no where approval != nil: return answer(false)
        case _ where approval != nil && Reflex.agrees(text, to: { if case .approve(let q) = state { return q } else { return "" } }()): return answer(true)
        case .yes where !next.isEmpty && !isWorking && state != .paused: return doNext()
        case .remember(let s) where !isWorking && state != .paused: About.add(s); setReply("I'll remember that."); reread(); return
        case .open(let name) where !isWorking && Hands.findApp(name, exact: true) != nil:
            remember("User", text)
            Task { do { reply = try await hands.open(name).capitalizedFirst; remember("did", reply) } catch { reply = error.localizedDescription } }
            return
        default: break
        }
        let mid = isWorking || state == .paused, early = mid ? nil : heardAlso.isEmpty ? takeAhead(text) : { dropAhead(); return nil }()
        if !mid { said = ""; sites = [] }
        if own { said += " " + text }
        // The early start already read the journal, so this line is new to neither.
        remember("User", text + (heardAlso.isEmpty ? "" : " (or: \(heardAlso))"))
        let q: String? = { if case .approve(let q) = state { return q } else { return nil } }()
        begin((q != nil ? "User (instead of Allow or No to “\(q!)”): " : mid ? "User (while you were working): " : "User: ") + text + (spoken ? Self.ears(heardAlso) : ""), isNew: !mid, early: early)
    }
    private static func ears(_ other: String) -> String {
        "\n(Spoken aloud, so words may be misheard." + (other.isEmpty ? "" : " A second recognizer, better with names but likely to lose the end, heard: “\(other)”.") + " Go by what makes sense with the screen, the log and the names you know. Said to someone else, or only half a thought? Do not act on it: carry on with what you were doing, or done with a short question.)"
    }
    func doNext() { let n = next; next = ""; if !n.isEmpty { submit(n, own: false) } }      // Claude's words, so they name no sites

    func halt(_ why: String) {
        guard isWorking || state == .paused || talking else { return }
        stopRunner(); state = .idle; status = ""; reply = ""; next = ""; cursor.hide(after: 0)
        remember("note", "User stopped you.")
        mouth.hush(); Task { await eyes.stop() }
        Log.write("halt", ["why": why])
    }

    func pause(_ why: String) {
        guard isWorking, usedHands, approval == nil else { return }
        tookOver(why)
    }

    /// The gate is already shut when this runs: nothing has left Paraglide since the user's first move.
    func tookOver(_ why: String) {
        guard isWorking else { return }
        stopRunner(); state = .paused; status = why; cursor.wait()
        Log.write("pause", ["why": why])
    }

    /// The user clicked, typed or scrolled in the middle of a task. Working together means giving way at once,
    /// then picking up from whatever the screen looks like when they are done. Again soon after, it waits longer.
    /// It always comes back by itself. To keep it waiting there is the pause button.
    func giveWay(_ why: String) {
        guard isWorking else { return }
        tookOver(why)
        takes = takes.filter { Eyes.now - $0 < 40 } + [Eyes.now]
        guard carryOn else { return }
        let quiet = [2.0, 4.0, 8.0][min(takes.count, 3) - 1]
        yours = true; if takes.count == 1 { reply = "Go ahead. I'll carry on when you're done." }
        waiter = Task { [weak self] in
            var held = 0.0
            while let self, !Task.isCancelled, self.state == .paused {
                // A hand resting on the mouse is watching, not working: movement only delays it for a moment.
                let now = Eyes.now, since = now - Gate.shared.lastHit
                if since > quiet, now - Gate.shared.lastTouch > 0.4 || since > quiet + 2, NSEvent.pressedMouseButtons == 0, !self.barHolds, !self.talking || now - self.lastWord > 4 {
                    // A menu the user has open would close under Claude's first click.
                    if held > 8 || !AX.menuOpen() { Log.write("carry_on"); return self.resume() }
                    held += 0.1
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    func resume() {
        guard state == .paused else { return }
        begin("User: keep going. They used the Mac themselves for a moment: look at the screen first, and do not type again what is already there.", isNew: false)
    }

    private func stopRunner() {
        waiter?.cancel(); waiter = nil; yours = false
        Gate.shared.close()
        runner?.cancel()
        if turn != nil { brain?.interrupt(); turn?.finish(); turn = nil }
        answer(false); hands.release(); passThrough?(nil)
    }

    func answer(_ yes: Bool) { if let a = approval { approval = nil; a.resume(returning: yes) } }

    // MARK: Voice

    func talk(_ on: Bool, handsFree: Bool = false, keep: Bool = true) {
        if on { getReady(); mouth.hush(); micOn = true; heard = ""; voiceStep { a in await a.voice.start(handsFree: handsFree); a.micOn = a.voice.listening } }
        else { micOn = false; voiceStep { a in await a.voice.stop(keep: keep); a.micOn = a.voice.listening; a.talking = false; if !keep { a.heard = "" } } }
    }
    /// One at a time, in order. A quick tap's "stop" must never overtake its "start", or the mic stays on.
    private func voiceStep(_ f: @escaping @MainActor (Agent) async -> Void) {
        let before = voiceTask
        voiceTask = Task { [weak self] in await before?.value; if let self { await f(self) } }
    }

    /// Two stages: the first words only hold the hands. A finished sentence changes the plan.
    private func partial(_ s: String) {
        if isEcho(s) { return }
        heard = s; talking = true; lastWord = Eyes.now; thinkAhead(s)
        if Reflex.match(s) == .stop, isWorking { halt("Stopped") }
    }

    /// Paraglide's own voice coming back through the mic. It must never count as the user, least of all as a yes.
    private func isEcho(_ s: String) -> Bool {
        guard mouth.recently else { return false }
        if Reflex.match(s) == .stop { return false }
        func words(_ t: String) -> Set<String> { Set(t.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)) }
        let a = words(s), b = words(mouth.last)
        return Double(a.intersection(b).count) >= Double(a.count) * 0.5
    }

    private func spoke(_ s: String, _ other: String) {
        talking = false; heard = ""
        if isEcho(s) { return }
        let differ = Spoken.differ(s, other)
        Log.write("heard", ["chars": s.count, "differ": differ, "text": Log.echo ? s : "", "other": Log.echo ? other : ""])
        guard !s.isEmpty, !Dev.has("--dry") else { return }      // --dry: development, only listen
        // Stopping is safe on either ear. A yes needs both.
        if Reflex.match(other) == .stop, isWorking { return halt("Stopped") }
        if approval != nil, differ, case .approve(let q) = state, Reflex.agrees(s, to: q) || Reflex.match(s) == .yes, !(Reflex.agrees(other, to: q) || Reflex.match(other) == .yes) { return setHeardUnsure() }
        // Went on talking right after a pause: one request, not two. Only while nothing has been done with the first half.
        var text = s, also = other
        if let l = lastSaid, Eyes.now - l.at < 6, state == .thinking, !usedHands, Reflex.match(s) == nil {
            text = l.text + " " + s; also = (l.other.isEmpty ? l.text : l.other) + " " + (other.isEmpty ? s : other)
            Log.write("joined"); stopRunner(); state = .idle; journal.dropLast("User")
        }
        lastSaid = (text, also, Eyes.now)
        submit(text, heardAlso: Spoken.differ(text, also) ? also : "", spoken: true)
    }
    private var lastSaid: (text: String, other: String, at: Double)?
    private func setHeardUnsure() { heard = "Was that a yes?"; Task { try? await Task.sleep(for: .seconds(2)); if heard == "Was that a yes?" { heard = "" } } }

    /// People, apps and places from the user's own notes, recent requests and what is open right now.
    private func namesToHear() -> [String] {
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.compactMap(\.localizedName)
        return Array((Spoken.names(in: [About.text()] + journal.entries.suffix(80).filter { $0.who != "did" }.map(\.text), limit: 70) + apps).prefix(100))
    }

    // MARK: The loop

    private func begin(_ message: String, isNew: Bool, early: Ahead? = nil) {
        let old = runner
        let wasTurn = turn != nil && early == nil
        if wasTurn || isWorking { stopRunner() }
        waiter?.cancel(); waiter = nil; if yours { reply = "" }; yours = false
        if isNew { takes = []; plan = ""; planChecked = false; drafts = []; drawingOn = nil; revived = 0 }
        next = ""; alive = Eyes.now; watchOver()
        releaseKeyboard?()
        state = .thinking; status = "Looking"; if isNew { reply = ""; allowedApps = [] }
        usedHands = false; granted = nil
        let t0 = Eyes.now
        Log.write(isNew ? "task" : "steer", ["interrupted": wasTurn, "early": early != nil])
        runnerDone = false
        runner = Task { [weak self] in
            // The last run normally ends at once. One that is truly stuck is left behind; it is cancelled and can do nothing more.
            await Self.finish(old, within: 1.5)
            guard let self, !Task.isCancelled else { return }
            if isNew, early == nil { self.rotateIfStale() }
            Gate.shared.open()
            await self.run(message, from: t0, early: early)
            if !Task.isCancelled { self.runnerDone = true }
        }
    }

    private static func finish(_ t: Task<Void, Never>?, within s: Double) async {
        guard let t else { return }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            var open = true
            func go() { if open { open = false; c.resume() } }
            Task { @MainActor in await t.value; go() }
            Task { @MainActor in try? await Task.sleep(for: .seconds(s)); go() }
        }
    }

    /// Whatever goes quiet for 25 seconds is started again from the screen as it is. After two tries it says so.
    private func watchOver() {
        guardian?.cancel()
        guardian = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled, self.isWorking else { if self?.state == .paused { continue }; return }
                if self.approval != nil || self.barHolds || self.talking { self.alive = Eyes.now; continue }
                guard Eyes.now - self.alive > Self.patience else { continue }
                self.revived += 1; Log.write("problem", ["why": "nothing happened for \(Int(Self.patience)) seconds", "doing": self.status, "try": self.revived])
                if self.revived > 2 { self.stopRunner(); return self.finish(.asking, "I got stuck on this step. How should I go on?") }
                return self.begin("(The last step hung and was dropped.) Look at the screen and carry on with the job.", isNew: false)
            }
        }
    }
    private static let patience = Dev.value("--patience").flatMap { Double($0) } ?? 40

    private func finish(_ s: State, _ text: String, who: String = "Paraglide") {
        state = s; status = ""; reply = text; lastUsed = Date(); if s != .idle { next = "" }
        if !text.isEmpty { remember(who, text) }
        if !next.isEmpty { remember("note", "You offered to: \(next)") }
        cursor.caption(""); cursor.hide(after: 0.5)      // the answer is on the bar
        if speak { mouth.say(text) }
        if s == .asking { needsAnswer?() }
        Log.write("finish", ["state": "\(s)", "text": Log.echo ? text : "", "next": Log.echo ? next : ""])
        Task { [weak self] in
            // Stay ready for a follow-up for a bit, then stop looking at the screen.
            try? await Task.sleep(for: .seconds(20))
            if let self, !self.isWorking { await self.eyes.stop() }
        }
    }

    private static func explain(_ e: String) -> String {
        let l = e.lowercased()
        if l.contains("limit") { return "Your Claude plan's limit is reached. \(e.prefix(140))" }
        if l.contains("login") || l.contains("auth") || l.contains("401") { return "Claude Code needs a login. Run `claude` in Terminal once, then try again." }
        return String(e.prefix(200))
    }

    private func run(_ first: String, from t0: Double, early: Ahead?) async {
        var early = early
        var message = first, results = unreported, asked = t0, stalls = 0, lastSignature = "", failures = 0
        unreported = []
        do {
            guard CGPreflightScreenCaptureAccess(), AXIsProcessTrusted() else { needsSetup(); throw Oops("Finish setup first, then ask again.") }
            try await eyes.start()
            for n in 1...150 {
                try Task.checkCancellation()
                if let b = brain, b.images >= Self.maxShots { rotate("long task") }
                if brain == nil || brain!.isDead { rotate("dead") }
                guard let brain else { throw Oops("Could not start Claude Code.") }
                // Look
                let head = early; early = nil
                let c = head != nil ? head!.context : await AX.context()
                guard let shot = head?.shot ?? eyes.shot() else { try await eyes.start(); try await Task.sleep(for: .milliseconds(120)); continue }
                if head == nil { eyes.mark() }
                // Think
                let events: AsyncStream<Brain.Event>, text: String, line: AsyncStream<Brain.Event>.Continuation
                if let head { events = head.events; line = head.cont; text = "(started early) " + message } else {
                    text = compose(message, results: results, c)
                    let (e, cont) = AsyncStream<Brain.Event>.makeStream()
                    events = e; line = cont; turn = cont
                    brain.send(text: text, jpeg: shot.jpeg)
                }
                let sent = Eyes.now
                state = .thinking
                // Silence from the model, before or in the middle of an answer, never hangs the task.
                var heardAt = Eyes.now, busy = false
                let limit = brain.model.contains("opus") ? 25.0 : 9     // Opus can take a while to start
                let dog = Task { while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(500)); if !busy, Eyes.now - heardAt > limit { line.yield(.died("no answer in \(Int(limit)) seconds")); return } } }
                defer { dog.cancel() }
                var parser = ActionParser(), firstAt = 0.0, token = 0.0, end: (State, String)?, lines: [String] = [], stop = false, failure: String?, unchecked = false
                results = []; typing = false
                func act(_ a: Action) async throws {
                    alive = Eyes.now
                    // Written before or after done, it belongs to the same answer.
                    if case .next(let s) = a { next = s; lines.append("\(a)"); return }
                    if firstAt == 0 { firstAt = Eyes.now; latency = firstAt - sent }
                    if end != nil || stop { if case .type = a {} else { results.append("skipped the rest") }; return }
                    try await holdHands()
                    lines.append("\(a)")
                    switch a {
                    case .done(let s):
                        // "Done" written before the actions ran is a guess, unless `expect` has seen the result.
                        // Asked to do something, and nothing was opened, pressed or typed: once, make sure that is not an answer from memory.
                        if !usedHands, !planChecked, n == 1, !journal.entries.isEmpty, Self.asksForAction(first) { planChecked = true; stop = true; next = ""; results.append("done held back once: you did nothing for this request. If it needs doing, or the current page is not in this screenshot, open it, look, and do it. If it is only a question that this screenshot or your log answers, say done again") }
                        else if unchecked { results.append("done held back: check that it worked" + review() + ", then say done again"); stop = true; next = "" }
                        else if case let r = review(), !r.isEmpty { results.append("done held back once" + r + ". If all of it is done, say done again (with next, if any); if not, carry on"); stop = true; next = "" }
                        else { end = (.idle, s) }
                    case .ask(let s): end = (.asking, s)
                    default:
                        let (r, go) = try await perform(a, shot: shot, isFirst: lines.count == 1 && head == nil)
                        if let r, results.last != r { results.append(r) }
                        if !go { stop = true }
                        switch a { case .expect: unchecked = !go; case .say, .note, .wait, .look, .bad, .move, .confirm, .plan, .next: break; default: unchecked = true }
                    }
                }
                read: for await e in events {
                    busy = true; defer { busy = false; heardAt = Eyes.now }
                    switch e {
                    case .text(let t): if token == 0 { token = Eyes.now };  for a in parser.feed(t) { try await act(a) }
                    case .turnEnd(let err, _):
                        failure = err
                        if err == nil { for a in parser.finish() { try await act(a) } }
                        break read
                    case .died(let why): failure = why; brain.interrupt(); brain.close(); break read
                    case .usage: break
                    }
                }
                dog.cancel(); turn = nil
                try Task.checkCancellation()
                step += 1; alive = Eyes.now
                Log.write("turn", ["n": n, "token_ms": ms(token == 0 ? 0 : token - sent), "lines": Log.echo ? lines : [], "told": Log.echo ? results : [], "first_ms": ms(firstAt == 0 ? 0 : firstAt - sent), "ask_to_first_ms": ms(firstAt == 0 ? 0 : firstAt - asked), "early": head != nil, "think_act_ms": ms(Eyes.now - sent), "kb": shot.jpeg.count / 1024, "actions": lines.count, "context": brain.context])
                if let trace { try? shot.jpeg.write(to: trace.appendingPathComponent(String(format: "%03d.jpg", step))); try? "\(text)\n---\n\(lines.joined(separator: "\n"))\n\(results)".write(to: trace.appendingPathComponent(String(format: "%03d.txt", step)), atomically: true, encoding: .utf8) }
                if let failure {
                    failures += 1; Log.write("problem", ["claude": String(failure.prefix(300))])
                    if failure.lowercased().contains("limit") || failure.lowercased().contains("auth") || failures > 2 { throw Oops(Self.explain(failure)) }
                    message = first + "\n(There was a hiccup. Check the screen and carry on.)"; rotate("error"); continue
                }
                if let (s, t) = end { return finish(s, t) }
                // Let the screen react
                let opened = lines.contains { $0.hasPrefix("open") }
                try await eyes.settle(react: opened ? 1.2 : lines.isEmpty ? 0.3 : 0.28, quiet: opened ? 0.25 : 0.1, limit: opened ? 2.5 : 0.7)
                // Stuck?
                let sig = lines.joined(separator: "|"), changed = eyes.redrawn > 0.001
                let waiting = lines.allSatisfy { $0.hasPrefix("wait") || $0 == "look" }
                stalls = (!changed || sig == lastSignature) && !waiting ? stalls + 1 : 0
                lastSignature = sig
                message = "Screen now" + (changed || waiting ? "." : ". Nothing visible changed: try another way.")
                if stalls == 3, brain.model != "claude-opus-5-6" {
                    Log.write("escalate")
                    self.brain?.close(); self.brain = try? fresh("claude-opus-5-6"); seeded = false
                    message = "You have been stuck. Think of a different route. \(first)"
                }
                if stalls >= 7 { return finish(.asking, "I'm stuck on this step. How should I go on?") }
                asked = Eyes.now
            }
            finish(.asking, "That was 150 steps. Should I keep going?")
        } catch is CancellationError {
            unreported = results + (typing && !hands.typed.isEmpty ? ["typing was cut off after “\(hands.typed.suffix(60))”"] : ["(interrupted)"])
        } catch {
            turn = nil
            Log.write("problem", ["why": error.localizedDescription]); finish(.problem, error.localizedDescription, who: "note")
        }
    }

    private func ms(_ s: Double) -> Int { Int(s * 1000) }

    /// The user is mid-sentence: wait, do not throw the plan away.
    private func holdHands() async throws {
        if barHolds || talking { Log.write("holding", ["bar": barBusy, "talking": talking, "mic": micOn]) }
        while barHolds || (talking && Eyes.now - lastWord < 3) { try await Task.sleep(for: .milliseconds(25)) }
        try Task.checkCancellation()
        if stick { stick = false; Log.write("sticking"); await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in stuck = c } }
    }
    private var stuck: CheckedContinuation<Void, Never>?

    /// "Fix the title" is a job; "what does Dana want?" is a question.
    static func asksForAction(_ message: String) -> Bool {
        guard let r = message.range(of: "User: ") else { return false }
        return Reflex.isJob(String(message[r.upperBound...]))
    }

    /// One look back over the plan before the job counts as finished. Costs about a second, and only on real jobs.
    private func review() -> String {
        guard !plan.isEmpty, !planChecked else { return "" }
        planChecked = true
        return ". Your plan was: \(plan). Check every step against the screen and your log, and that whoever asked for this has their answer"
    }

    /// The page in front, without counters like "(3)" that change by themselves.
    private func page(_ c: AX.Context) -> String { c.app + "|" + c.window.filter { !$0.isNumber && !"()".contains($0) } }

    private func approve(_ q: String) async -> Bool {
        guard !Task.isCancelled else { return false }
        Gate.shared.disarm()      // reaching for the Allow button is not taking over
        Log.write("approve", ["q": Log.echo ? q : ""]); state = .approve(q); cursor.caption("Waiting for your OK"); needsAnswer?()
        if speak { mouth.say(q) }
        let yes = await withCheckedContinuation { approval = $0 }
        releaseKeyboard?()
        try? await Task.sleep(for: .milliseconds(80))
        Gate.shared.arm(grace: 0.6)
        alive = Eyes.now
        // Overtaken by the user's own words or a stop: that was no answer.
        guard !Task.isCancelled else { return false }
        state = .acting
        remember("note", (yes ? "User approved: " : "User said no to: ") + q)
        return yes
    }

    private func approved(_ q: String, _ what: String) async -> Bool {
        guard askFirst else { return true }
        if let g = granted { granted = nil; if step - grantedAt <= 2, grantedIn == NSWorkspace.shared.frontmostApplication?.bundleIdentifier, Risk.covers(g, what) { return true } }
        return await approve(q)
    }

    /// Runs one line. Returns what to tell the model, and whether the rest of the turn may go on.
    private func perform(_ a: Action, shot: Eyes.Shot, isFirst: Bool) async throws -> (String?, Bool) {
        @Sendable func at(_ x: Double, _ y: Double) -> CGPoint {
            let k = shot.bounds.width / shot.size.width, b = shot.bounds.insetBy(dx: 2, dy: 2)
            return CGPoint(x: min(max(shot.bounds.minX + x * k, b.minX), b.maxX), y: min(max(shot.bounds.minY + y * k, b.minY), b.maxY))
        }
        func show(_ s: String) { state = .acting; status = s; cursor.caption(s); beatNow() }
        /// Mouse down and up on the same control is a click, however it is drawn. Clicks are what get asked about, so it has to be one.
        func presses(_ pts: [CGPoint]) async -> Bool {
            guard let a = pts.first, let b = pts.last else { return false }
            if pts.allSatisfy({ abs($0.x - a.x) < 4 && abs($0.y - a.y) < 4 }) { return true }
            guard let h = await AX.hit(a), h.frame.contains(b) else { return false }
            return AX.buttons.contains(h.role) || Risk.click(h.label) != nil
        }
        /// Coordinates came from the last screenshot. After an earlier step they still hold if the screen is
        /// mostly the same, or if the control now under the point carries the name the model expects.
        func stale(_ x: Double, _ y: Double, _ label: String, drawing: Bool = false) async throws -> Bool {
            if isFirst { return false }
            // On a canvas, its own strokes are what changed the screen. Same page still in front: keep drawing.
            if drawing, let f = drawingOn, f == page(await AX.context()) { return false }
            try await eyes.settle(react: 0.05, quiet: 0.04, limit: 0.2)
            let d = eyes.redrawn
            if d < 0.03 { return false }
            if d > 0.35 { return true }
            guard let h = await AX.hit(at(x, y)) else { return d > 0.08 }
            return !Risk.sameName(h.label, label)
        }
        /// Read at the moment of use: the last click may have brought another app forward.
        var front: NSRunningApplication? { NSWorkspace.shared.frontmostApplication }
        func guardApp(_ target: NSRunningApplication? = nil) async -> Bool {
            let front = target ?? front
            if let id = front?.bundleIdentifier, Guarded.hidden.contains(id) { return false }
            guard let id = front?.bundleIdentifier, Guarded.asks(id), !allowedApps.contains(id) else { return true }
            guard await approve("Let Paraglide control \(front?.localizedName ?? id)?") else { return false }
            allowedApps.insert(id); return true
        }
        /// What a key would set off, judged by where the keyboard really is.
        func keyRisk(_ k: String) async -> (q: String, what: String)? {
            let id = front?.bundleIdentifier, keys = Risk.normal(k).keys
            guard keys.contains("return") || keys.contains("space") else { return Risk.key(k, bundle: id).map { ("OK to \($0)?", $0) } }
            var s = await AX.spot(web: Risk.isBrowser(id))
            if keys.contains("return"), s.address != nil {
                // The last letters may still be on their way, and "github.com" can turn into "github.com.elsewhere". Wait until it holds still.
                var same = 0
                for _ in 0..<12 where same < 2 { try? await Task.sleep(for: .milliseconds(30)); let now = await AX.spot(web: true); same = now.address == s.address ? same + 1 : 0; s = now }
            }
            // Not yet all there? What was typed is judged as well.
            if keys.contains("return"), let a = s.address { return (webRisk(a) ?? (a.contains(hands.typed) ? nil : webRisk(hands.typed))).map { ($0.q, "open " + $0.site.host) } }
            let c = await AX.context()
            var f = s.focus; f.written = f.written || c.writing || drafts.contains(page(c))
            return Risk.key(k, bundle: id, focus: f).map { ("OK to \($0)?", $0) }
        }
        func webRisk(_ s: String) -> (q: String, site: Risk.Site)? {
            guard askFirst, let site = Risk.web(s, said: said, agreed: sites) else { return nil }
            return ("Open \(site.host)?" + (site.carries ? " The whole address: “\(s.prefix(160))\(s.count > 160 ? "…" : "")”" : ""), site)
        }
        func tap(_ p: inout CGPoint, _ h: AX.Hit?, _ label: String, count: Int, right: Bool) async throws -> (String?, Bool) {
            // Near misses land on the control's center; big controls keep the chosen spot.
            if let h, !h.frame.isEmpty, h.frame.width <= 60, h.frame.height <= 60, h.frame.insetBy(dx: -4, dy: -4).contains(p) { p = CGPoint(x: h.frame.midX, y: h.frame.midY) }
            let c = await AX.context(), drafted = drafts.contains(page(c)) || c.writing
            let real = h?.label ?? "", role = h?.role ?? ""
            // A click lands in the window under it, which may not be the one in front. What was written there is unknown.
            let under = AX.owner(p).flatMap { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier }, behind = under != front?.bundleIdentifier
            // Putting the cursor in a text box, or following a web address, sends nothing.
            let harmless = role.hasPrefix("AXTextA") || role.hasPrefix("AXTextF") || (role == "AXLink" && real.contains(".") && !real.contains(" ")) || (role == "AXLink" && real.contains("/") && !real.contains(" "))
            let isButton = role != "AXLink" && AX.buttons.contains(role)
            if !right, !harmless, let why = Risk.click(real, drafted: drafted, button: isButton) ?? Risk.click(label, drafted: drafted) {
                // Ask with the words that made it risky, not with whatever the page is called.
                let name = Risk.click(real, drafted: drafted, button: isButton) != nil ? real : label
                guard await approved("Click “\(name)”?", name) else { try Task.checkCancellation(); return ("user said NO to \(why)", false) }
            } else if !right, role == "AXButton", real.isEmpty, drafted || behind, Risk.isBrowser(under) || Risk.isChat(under) {
                // Nothing on the Mac says what it does, and there is something here to send. Claude's word is not enough.
                guard await approved("Click “\(label.isEmpty ? "a button" : label)”? It has no name, so it could be Send.", "send") else { try Task.checkCancellation(); return ("user said NO to that button", false) }
            }
            try Task.checkCancellation()
            guard await guardApp(AX.owner(p).flatMap { NSRunningApplication(processIdentifier: $0) }) else { return ("user did not allow this app", false) }
            passThrough?(p); defer { passThrough?(nil) }
            let owner = AX.owner(p)
            try await hands.click(p, count: count, right: right)
            for _ in 0..<20 where owner != nil && front?.processIdentifier != owner && NSRunningApplication(processIdentifier: owner!)?.activationPolicy == .regular { try await Task.sleep(for: .milliseconds(10)) }
            let what = h.map { "\($0.role.replacingOccurrences(of: "AX", with: "").lowercased()) “\($0.label)”" } ?? "\(Int(p.x)) \(Int(p.y))"
            remember("did", "clicked \(label.isEmpty ? what : label)")
            return ("clicked \(what)", true)
        }
        if case .type = a {} else { typing = false }
        switch a {
        case .say, .note, .wait, .look, .confirm, .bad, .ask, .done, .expect, .plan, .next: break
        default:
            // Never start on top of the user's own typing or clicking.
            if !usedHands {
                if Eyes.now - Gate.shared.lastHit < 0.35 { show("Waiting for you to let go") }
                while Eyes.now - Gate.shared.lastHit < 0.35 { try await Task.sleep(for: .milliseconds(15)) }
                usedHands = true; Gate.shared.arm(); cursor.show()      // no hands, no halo: a question just gets its answer
            }
        }
        switch a {
        case .say(let s): reply = s; if speak { mouth.say(s) }; return (nil, true)
        case .note(let s): remember("note", s); return (nil, true)
        case .plan(let s): plan = s; planChecked = false; status = "On it"; remember("note", "Your plan: " + s); Log.write("plan", ["steps": s.split(separator: ";").count]); return (nil, true)
        case .wait(let s): show("Waiting"); try await eyes.settle(react: s, quiet: 0.3, limit: s); return (nil, true)
        case .look: return (nil, false)
        case .confirm(let s):
            let yes = await approve(s); try Task.checkCancellation(); granted = yes ? s : nil; grantedAt = step; grantedIn = front?.bundleIdentifier
            return ("confirm \(s): user said \(yes ? "YES, do it now" : "NO, do not do it")", yes)
        case .bad(let s): return ("not an action line: \(s.prefix(60))", true)
        case .move(let x, let y, let label): show(label); try await hands.glide(to: at(x, y)); hands.point(at: at(x, y)); return (nil, true)
        case .click(let x, let y, let count, let right, let label):
            // Picking up a color from the canvas in the middle of a drawing.
            let picking = drawingOn != nil && ["i", "shift+s"].contains(lastKey)
            if try await stale(x, y, label, drawing: picking) { return ("skipped click \(label): the screen changed first", false) }
            var p = at(x, y)
            show(label.isEmpty ? "Clicking" : label)
            async let hit = AX.hit(at(x, y))
            try await hands.glide(to: p)
            let h = await hit
            return try await tap(&p, h, label, count: count, right: right)
        case .press(let name):
            show(name)
            // Named, not aimed: look for it until it shows up. An exact name wins; a longer one is taken after a moment.
            let t0 = Eyes.now
            var found: AX.Found?
            while Eyes.now - t0 < 2 {
                found = await AX.search(name, text: false)
                if let f = found, f.exact || Eyes.now - t0 > 0.3 { break }
                if found == nil, Eyes.now - t0 > 0.45, let w = await eyes.read().map({ ($0, Names.score($0.text, name)) }).filter({ $0.1 == 3 }).first {
                    found = AX.Found(exact: true, label: w.0.text, role: "AXText", frame: CGRect(x: w.0.center.x, y: w.0.center.y, width: 1, height: 1)); break
                }
                try await Task.sleep(for: .milliseconds(30))
            }
            guard let f = found else { return ("no \(name) on screen", false) }
            var p = CGPoint(x: f.frame.midX, y: f.frame.midY)
            try await hands.glide(to: p)
            // Something may cover it; what is really under the pointer decides what gets asked about.
            let h = await AX.hit(p)
            return try await tap(&p, AX.Hit(role: h?.role ?? f.role, label: h.flatMap { Risk.click($0.label) == nil ? nil : $0.label } ?? f.label, frame: f.frame, secure: h?.secure ?? false), name, count: 1, right: false)
        case .expect(let s):
            show("Checking")
            let t0 = Eyes.now
            while true {
                if await AX.search(s, text: true) != nil { return (nil, true) }
                if Eyes.now - t0 > 0.25, await eyes.read().contains(where: { Names.contains($0.text, s) }) { return (nil, true) }
                if Eyes.now - t0 > 2 { return ("expected “\(s)” but it is not on screen", false) }
                try await Task.sleep(for: .milliseconds(40))
            }
        case .drag(let a, let b, let c, let d):
            if try await stale(a, b, "", drawing: true) { return ("skipped drag: the screen changed first", false) }
            show("Dragging"); guard await guardApp() else { return ("user did not allow this app", false) }
            if await presses([at(a, b), at(c, d)]) { return ("that presses a button instead of dragging: use click", true) }
            if let h = await AX.hit(at(c, d)), h.label.lowercased() == "trash", !(await approved("Move this to the Trash?", "trash delete")) { return ("user said NO", false) }
            try await hands.drag(at(a, b), at(c, d)); remember("did", "dragged"); drawingOn = page(await AX.context()); return ("dragged", true)
        case .stroke(let v):
            if try await stale(v[0], v[1], "", drawing: true) { return ("skipped stroke: the screen changed first", false) }
            show("Drawing"); guard await guardApp() else { return ("user did not allow this app", false) }
            let pts = stride(from: 0, to: v.count, by: 2).map { at(v[$0], v[$0 + 1]) }
            if await presses(pts) { return ("that presses a button instead of drawing: use click", true) }
            try await hands.stroke(pts); remember("did", "drew a line"); drawingOn = page(await AX.context()); return ("drew", true)
        case .scroll(let x, let y, let dir, let n): show("Scrolling \(dir)"); try await hands.scroll(at(x, y), dir: dir, amount: n); return (nil, true)
        case .type(let s):
            if !typing {
                // A window or field may still be coming up.
                try await eyes.settle(react: isFirst ? 0.04 : 0.15, quiet: 0.05, limit: 0.6)
                show("Typing"); releaseKeyboard?(); hands.typed = ""
                let c = await AX.context()
                if c.secure { return ("refused: that is a password field. Ask the user to fill it in", false) }
                guard await guardApp() else { return ("user did not allow this app", false) }
                typing = true; drafts.insert(page(c))
                remember("did", "typed into \(c.app)")
            }
            // A tab moves the keyboard, and then a space or a new line presses whatever it moved to.
            let soft = Risk.isChat(front?.bundleIdentifier) || Risk.isBrowser(front?.bundleIdentifier)
            for piece in Risk.pieces(s) {
                let moved = hands.typed.isEmpty || hands.typed.last == "\t"
                if hands.typed.last == "\t" {
                    try await Task.sleep(for: .milliseconds(50))
                    if await AX.context().secure { return ("refused: that is a password field. Ask the user to fill it in", false) }
                }
                let key = piece.hasPrefix("\n") ? (soft ? "shift+return" : "return") : piece.hasPrefix(" ") ? "space" : ""
                if !key.isEmpty, moved || key == "return", let r = await keyRisk(key) {
                    guard await approved(r.q, r.what) else { try Task.checkCancellation(); return ("user said NO to \(r.what)", false) }
                }
                try Task.checkCancellation()
                try await hands.type(piece, softReturn: soft)
            }
            return ("typed", true)
        case .key(let k):
            show(k.uppercased() == k ? k : "Pressing \(k)"); releaseKeyboard?()
            if let r = await keyRisk(k) {
                guard await approved(r.q, r.what) else { return ("user said NO to \(r.what)", false) }
                if r.what.hasPrefix("open ") { sites.insert(String(r.what.dropFirst(5))) }
            }
            guard await guardApp() else { return ("user did not allow this app", false) }
            try Task.checkCancellation()
            lastKey = k.lowercased()
            do { try await hands.key(k) } catch let e as Oops { return (e.localizedDescription, true) }
            remember("did", "pressed \(k)"); return ("pressed \(k)", true)
        case .open(let s):
            show("Opening \(s.replacingOccurrences(of: "https://", with: "").prefix(40))")
            let isWeb = s.lowercased().contains("://") || Hands.findApp(s.trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))) == nil
            if isWeb, let r = webRisk(s) {
                guard await approved(r.q, "open " + r.site.host) else { try Task.checkCancellation(); return ("user said NO to opening \(r.site.host)", false) }
                try Task.checkCancellation(); sites.insert(r.site.host)
            }
            do {
                let r = try await hands.open(s); remember("did", r); try Task.checkCancellation()
                if r.hasSuffix("browser") { try await eyes.settle(react: 1.5, quiet: 0.25, limit: 4) }
                else { let t0 = Eyes.now; while Eyes.now - t0 < 3, await AX.context().window.isEmpty { try await Task.sleep(for: .milliseconds(25)) }; try await eyes.settle(react: 0.1, quiet: 0.06, limit: 0.6) }
                return (r, true)
            } catch let e as Oops { return (e.localizedDescription, false) }
        case .ask, .done, .next: return (nil, false)
        }
    }
}

extension String { var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() } }
