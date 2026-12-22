import AppKit
import Carbon.HIToolbox
import ParaglideCore

/// Mouse and keyboard. Points are global, top-left. Approach follows Spacedive's Computer.swift
/// (MIT, Abuzar Akhtar): private event source, tagged events, eased moves.
@MainActor
final class Hands {
    nonisolated static let tag: Int64 = 0x611DE + Int64(getpid())     // each running copy knows only its own events
    private let source = CGEventSource(stateID: .privateState)
    private let cursor: CursorOverlay
    private var holding = false, rest: (p: CGPoint, hand: CGPoint, at: Double)?
    /// What this `type` line has put down so far, so a cut-off line can be picked up where it stopped.
    var typed = ""
    init(cursor: CursorOverlay) { self.cursor = cursor }

    static var pointer: CGPoint { CGEvent(source: nil)?.location ?? .zero }

    /// Claude's own pointer travels; the real one stays with the user.
    func glide(to p: CGPoint) async throws { try await cursor.fly(to: p) }

    /// Puts the real pointer somewhere, for things that only react to it: hovering, scrolling, dragging.
    func point(at p: CGPoint) { mouse(.mouseMoved, p) }

    /// Borrows the real pointer for a blink and puts it back, wherever the user has moved it to meanwhile.
    private func borrow(_ p: CGPoint, _ f: () async throws -> Void) async throws {
        // A put-back from a moment ago may still be on its way, so trust that over what macOS says right now.
        let h0 = Gate.shared.handMoved, mine: CGPoint
        if let r = rest, Eyes.now - r.at < 0.1 { mine = CGPoint(x: r.p.x + h0.x - r.hand.x, y: r.p.y + h0.y - r.hand.y) } else { mine = Self.pointer }
        mouse(.mouseMoved, p)
        func back() {
            let h = Gate.shared.handMoved, q = CGPoint(x: mine.x + h.x - h0.x, y: mine.y + h.y - h0.y)
            mouse(.mouseMoved, q); rest = (q, h, Eyes.now)
            if Log.echo { Log.write("borrow", ["from": "\(Int(mine.x)),\(Int(mine.y))", "hand": "\(Int(h.x - h0.x)),\(Int(h.y - h0.y))", "to": "\(Int(q.x)),\(Int(q.y))"]) }
        }
        do { try await f() } catch { back(); throw error }
        back()
    }

    func click(_ p: CGPoint, count: Int = 1, right: Bool = false) async throws {
        try await glide(to: p)
        try await Gate.shared.steady(limit: 0.35)
        cursor.click()
        try await borrow(p) {
            try await Task.sleep(for: .milliseconds(14))       // buttons that wait for the pointer to arrive
            for n in 1...max(1, count) {
                guard mouse(right ? .rightMouseDown : .leftMouseDown, p, right ? .right : .left, n) else { throw CancellationError() }
                try? await Task.sleep(for: .milliseconds(14))     // the up always follows the down
                mouse(right ? .rightMouseUp : .leftMouseUp, p, right ? .right : .left, n)
                if n < count { try await Task.sleep(for: .milliseconds(55)) }
            }
            try? await Task.sleep(for: .milliseconds(24))
        }
    }

    /// The one time both pointers are the same: a hand on the mouse here means "mine".
    func drag(_ a: CGPoint, _ b: CGPoint) async throws {
        try await glide(to: a)
        try await Gate.shared.steady(limit: 0.35)
        try await borrow(a) {
            holding = true; Gate.shared.set(dragging: true); cursor.press(true)
            defer { Gate.shared.set(dragging: false); cursor.press(false) }
            mouse(.leftMouseDown, a)
            do {
                try await Task.sleep(for: .milliseconds(120))
                let t0 = Eyes.now, d = max(0.35, min(0.7, hypot(b.x - a.x, b.y - a.y) / 1400)); var t = 0.0
                while t < 1 {
                    try Task.checkCancellation()
                    t = min(1, (Eyes.now - t0) / d); let e = t * t * (3 - 2 * t), q = CGPoint(x: a.x + (b.x - a.x) * e, y: a.y + (b.y - a.y) * e)
                    mouse(.leftMouseDragged, q); cursor.follow(q); try await Task.sleep(for: .milliseconds(8))
                }
                try await Task.sleep(for: .milliseconds(120))
            } catch { release(); throw error }
            release()
        }
    }

    /// One freehand line through all the points, at a steady hand's speed.
    func stroke(_ pts: [CGPoint]) async throws {
        guard let a = pts.first else { return }
        try await glide(to: a)
        try await Gate.shared.steady(limit: 0.35)
        try await borrow(a) {
            holding = true; Gate.shared.set(dragging: true); cursor.press(true)
            defer { Gate.shared.set(dragging: false); cursor.press(false) }
            mouse(.leftMouseDown, a)
            do {
                try await Task.sleep(for: .milliseconds(40))
                let legs = zip(pts, pts.dropFirst()).map { hypot($1.x - $0.x, $1.y - $0.y) }, total = max(1, legs.reduce(0, +))
                let t0 = Eyes.now, d = max(0.2, min(0.9, total / 2200)); var i = 0, before = 0.0
                while true {
                    try Task.checkCancellation()
                    let far = min(1, (Eyes.now - t0) / d) * total
                    // Every corner is touched, however fast the hand is.
                    while i < legs.count, before + legs[i] <= far { before += legs[i]; i += 1; mouse(.leftMouseDragged, pts[i]) }
                    if i == legs.count { break }
                    let e = (far - before) / legs[i], q = CGPoint(x: pts[i].x + (pts[i + 1].x - pts[i].x) * e, y: pts[i].y + (pts[i + 1].y - pts[i].y) * e)
                    mouse(.leftMouseDragged, q); cursor.follow(q); try await Task.sleep(for: .milliseconds(6))
                }
                cursor.follow(pts[pts.count - 1]); try await Task.sleep(for: .milliseconds(40))
            } catch { release(); throw error }
            release()
        }
    }

    func release() { if holding { holding = false; mouse(.leftMouseUp, Self.pointer) } }

    func scroll(_ p: CGPoint, dir: String, amount: Int) async throws {
        try await glide(to: p)
        try await Gate.shared.steady(limit: 0.35)
        let px = amount * 90, steps = max(3, min(18, amount * 2))
        try await borrow(p) {
            for i in 0..<steps {
                try Task.checkCancellation()
                let d = Int32(px * (i + 1) / steps - px * i / steps)
                let y: Int32 = dir == "down" ? -d : dir == "up" ? d : 0, x: Int32 = dir == "right" ? -d : dir == "left" ? d : 0
                post(CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2, wheel1: y, wheel2: x, wheel3: 0), [])
                try await Task.sleep(for: .milliseconds(9))
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    @discardableResult private func mouse(_ t: CGEventType, _ p: CGPoint, _ b: CGMouseButton = .left, _ clicks: Int = 1) -> Bool {
        let e = CGEvent(mouseEventSource: source, mouseType: t, mouseCursorPosition: p, mouseButton: b)
        if t != .mouseMoved { e?.setIntegerValueField(.mouseEventClickState, value: Int64(clicks)) }
        return post(e, [])
    }

    /// Flags are always set outright, so a key the user is holding (push to talk!) never leaks in.
    @discardableResult private func post(_ e: CGEvent?, _ flags: CGEventFlags) -> Bool {
        e?.flags = flags
        e?.setIntegerValueField(.eventSourceUserData, value: Self.tag)
        return e.map { Gate.shared.post($0) } ?? false
    }

    // MARK: Keyboard

    static let codes: [String: Int] = {
        var m: [String: Int] = ["return": 36, "enter": 36, "tab": 48, "space": 49, "backspace": 51, "delete": 51, "esc": 53, "escape": 53, "forwarddelete": 117,
                                "home": 115, "end": 119, "pageup": 116, "pagedown": 121, "left": 123, "right": 124, "down": 125, "up": 126,
                                "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f11": 103, "f12": 111, "plus": 24, "minus": 27]
        for (k, c) in zip("asdfghjklzxcvbnmqwertyuiop", [0, 1, 2, 3, 5, 4, 38, 40, 37, 6, 7, 8, 9, 11, 45, 46, 12, 13, 14, 15, 17, 16, 32, 34, 31, 35]) { m[String(k)] = c }
        for (k, c) in zip("1234567890-=[]\\;',./`", [18, 19, 20, 21, 23, 22, 26, 28, 25, 29, 27, 24, 33, 30, 42, 41, 39, 43, 47, 44, 50]) { m[String(k)] = c }
        return m
    }()
    private static let shifted: [Character: Character] = Dictionary(uniqueKeysWithValues: zip("!@#$%^&*()_+{}|:\"<>?~", "1234567890-=[]\\;',./`"))
    private static let mods: [String: CGEventFlags] = ["cmd": .maskCommand, "command": .maskCommand, "shift": .maskShift, "alt": .maskAlternate, "option": .maskAlternate,
                                                       "opt": .maskAlternate, "ctrl": .maskControl, "control": .maskControl, "fn": .maskSecondaryFn]

    func key(_ combo: String) async throws {
        var flags: CGEventFlags = [], code: Int?
        var parts = combo.lowercased().split(whereSeparator: { $0 == "+" || $0 == " " }).map(String.init)
        if combo.hasSuffix("++") || combo == "+" { parts.append("plus") }
        for p in parts {
            if let m = Self.mods[p] { flags.insert(m) } else if let c = Self.codes[p] { code = c } else { throw Oops("unknown key \(p)") }
        }
        guard let code else { throw Oops("no key in \(combo)") }
        if (123...126).contains(code) || [115, 116, 117, 119, 121].contains(code) { flags.insert(.maskSecondaryFn) }
        try Task.checkCancellation()
        guard stroke(code, true, flags) else { throw CancellationError() }
        try? await Task.sleep(for: .milliseconds(8))
        stroke(code, false, flags)
        try await Task.sleep(for: .milliseconds(8))
    }

    @discardableResult private func stroke(_ code: Int, _ down: Bool, _ flags: CGEventFlags) -> Bool {
        post(CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: down), flags)
    }

    /// One real key press per character: Calculator and games read keys, not text.
    func type(_ text: String, softReturn: Bool) async throws {
        for c in text {
            try Task.checkCancellation()
            if c == "\n" { try await key(softReturn ? "shift+return" : "return"); continue }
            let base = Self.shifted[c] ?? Character(c.lowercased()), shift = Self.shifted[c] != nil || c.isUppercase
            let code = Self.codes[c == " " ? "space" : c == "\t" ? "tab" : String(base)] ?? 0
            let u = Array(String(c).utf16)
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: down)
                e?.keyboardSetUnicodeString(stringLength: u.count, unicodeString: u)
                if !post(e, shift ? .maskShift : []), down { throw CancellationError() }
            }
            typed.append(c)
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    // MARK: Apps

    static func findApp(_ name: String, exact: Bool = false) -> URL? {
        func plain(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }
        let want = plain(name.replacingOccurrences(of: ".app", with: ""))
        guard !want.isEmpty else { return nil }
        let dirs = ["/Applications", "/System/Applications", "/System/Applications/Utilities", "/Applications/Utilities", NSHomeDirectory() + "/Applications",
                    "/System/Library/CoreServices", "/System/Volumes/Preboot/Cryptexes/App/System/Applications"]
        let apps = dirs.flatMap { (try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: $0), includingPropertiesForKeys: nil)) ?? [] }.filter { $0.pathExtension == "app" }
        func title(_ u: URL) -> String { plain(u.deletingPathExtension().lastPathComponent) }
        if let hit = apps.first(where: { title($0) == want }) { return hit }
        return exact ? nil : apps.filter { title($0).contains(want) }.min { title($0).count < title($1).count }
    }

    /// Apps and web links only: no file: or custom schemes from a screen-driven model.
    func open(_ what: String) async throws -> String {
        let t = what.trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
        let isWeb = t.lowercased().hasPrefix("http://") || t.lowercased().hasPrefix("https://")
        if !isWeb, let app = Self.findApp(t) {
            if let id = Bundle(url: app)?.bundleIdentifier, Guarded.hidden.contains(id) { throw Oops("\(t) is off limits") }
            let c = NSWorkspace.OpenConfiguration(); c.activates = true
            _ = try await NSWorkspace.shared.openApplication(at: app, configuration: c)
            return "opened \(app.deletingPathExtension().lastPathComponent)"
        }
        guard isWeb || (t.contains(".") && !t.contains(" ")), let u = URL(string: isWeb ? t : "https://" + t), u.host != nil else { throw Oops("no app or site called \(t)") }
        guard NSWorkspace.shared.open(u) else { throw Oops("could not open \(t)") }
        return "opened \(u.host ?? t) in the browser"
    }
}
