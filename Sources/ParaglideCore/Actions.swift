import Foundation

/// One thing the model asked for. Points are in screenshot pixels.
public enum Action: Equatable, Sendable {
    case say(String)
    case click(x: Double, y: Double, count: Int, right: Bool, label: String)
    case move(x: Double, y: Double, label: String)
    case drag(x1: Double, y1: Double, x2: Double, y2: Double)
    /// One freehand line through all the points: x1, y1, x2, y2...
    case stroke([Double])
    case scroll(x: Double, y: Double, dir: String, amount: Int)
    /// Text arrives in chunks while the model is still writing it.
    case type(String)
    case key(String)
    case open(String)
    case wait(Double)
    case look
    case ask(String)
    case done(String)
    /// A fact worth keeping once this screenshot is gone.
    case note(String)
    /// The model's own flag that the next step cannot be undone.
    case confirm(String)
    /// Click a control by its name, wherever it is, waiting for it to appear.
    case press(String)
    /// Go on only if this text is on screen. Checked on the Mac, without the model.
    case expect(String)
    /// The whole way to the result the user is after, closing step included. Checked before "done" is believed.
    case plan(String)
    /// A follow-up worth offering. The user starts it with one tap.
    case next(String)
    case bad(String)
}

/// Turns streamed tokens into actions. A line runs as soon as its newline arrives; `type`
/// text is released even earlier, as it streams.
public struct ActionParser {
    private var line = ""
    private var typed = 0          // characters of a `type` line already released
    public init() {}

    public mutating func feed(_ chunk: String) -> [Action] {
        var out: [Action] = []
        for ch in chunk {
            if ch.isNewline { out += flushLine() } else { line.append(ch) }
        }
        if let text = typeBody, text.count > typed {
            // A trailing backslash may be half of an escape.
            let end = text.hasSuffix("\\") ? text.count - 1 : text.count
            if end > typed { out.append(.type(Self.unescape(slice(text, typed, end)))); typed = end }
        }
        return out
    }

    public mutating func finish() -> [Action] { flushLine() }

    private var typeBody: String? {
        let l = line.drop(while: { $0 == " " })
        return l.hasPrefix("type ") ? String(l.dropFirst(5)) : nil
    }

    private func slice(_ s: String, _ a: Int, _ b: Int) -> String {
        String(s[s.index(s.startIndex, offsetBy: a)..<s.index(s.startIndex, offsetBy: b)])
    }

    private mutating func flushLine() -> [Action] {
        defer { line = ""; typed = 0 }
        if let text = typeBody {
            return text.count > typed ? [.type(Self.unescape(slice(text, typed, text.count)))] : []
        }
        return Self.parse(line).map { [$0] } ?? []
    }

    static func unescape(_ s: String) -> String {
        var out = "", esc = false
        for c in s {
            if esc { out.append(c == "n" ? "\n" : c == "t" ? "\t" : c == "\\" ? "\\" : "\\\(c)"); esc = false }
            else if c == "\\" { esc = true } else { out.append(c) }
        }
        return esc ? out + "\\" : out
    }

    public static func parse(_ raw: String) -> Action? {
        let line = raw.trimmingCharacters(in: CharacterSet(charactersIn: " `\t*"))
        guard !line.isEmpty else { return nil }
        let parts = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        let verb = parts[0].lowercased(), rest = parts.count > 1 ? String(parts[1]).trimmingCharacters(in: .whitespaces) : ""
        // Accept "512, 300" as well as "512 300".
        let words = rest.replacingOccurrences(of: ",", with: " ").split(separator: " ").map(String.init)
        func n(_ i: Int) -> Double? { i < words.count ? Double(words[i]) : nil }
        func tail(_ i: Int) -> String { words.dropFirst(i).joined(separator: " ") }
        switch verb {
        case "click", "dclick", "rclick", "tclick":
            guard let x = n(0), let y = n(1) else { return .bad(line) }
            return .click(x: x, y: y, count: verb == "dclick" ? 2 : verb == "tclick" ? 3 : 1, right: verb == "rclick", label: tail(2))
        case "move":
            guard let x = n(0), let y = n(1) else { return .bad(line) }
            return .move(x: x, y: y, label: tail(2))
        case "drag":
            guard let a = n(0), let b = n(1), let c = n(2), let d = n(3) else { return .bad(line) }
            return .drag(x1: a, y1: b, x2: c, y2: d)
        case "stroke":
            let v = words.compactMap { Double($0) }
            guard v.count == words.count, v.count >= 4, v.count % 2 == 0 else { return .bad(line) }
            return .stroke(v)
        case "scroll":
            guard let x = n(0), let y = n(1), words.count > 2, ["up", "down", "left", "right"].contains(words[2].lowercased()) else { return .bad(line) }
            return .scroll(x: x, y: y, dir: words[2].lowercased(), amount: min(30, max(1, Int(n(3) ?? 5))))
        case "key": return rest.isEmpty ? .bad(line) : .key(rest)
        case "open": return rest.isEmpty ? .bad(line) : .open(rest)
        case "wait": return .wait(min(10, max(0.1, n(0) ?? 1)))
        case "look": return .look
        case "say": return .say(rest)
        case "ask": return .ask(rest)
        case "done": return .done(rest)
        case "press": return rest.isEmpty ? .bad(line) : .press(Names.unquote(rest))
        case "expect": return rest.isEmpty ? .bad(line) : .expect(Names.unquote(rest))
        case "note": return .note(rest)
        case "confirm": return .confirm(rest)
        case "plan": return rest.isEmpty ? .bad(line) : .plan(rest)
        case "next": return rest.isEmpty ? .bad(line) : .next(rest)
        default: return .bad(line)
        }
    }
}

/// Matching names the way people read them.
public enum Names {
    static let filler: Set<String> = ["button", "link", "field", "tab", "the", "icon", "menu", "box", "item", "checkbox"]
    public static func unquote(_ s: String) -> String { s.trimmingCharacters(in: CharacterSet(charactersIn: " \"'“”‘’`")) }
    public static func words(_ s: String) -> [String] { s.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init) }
    /// 3 the same, 2 begins with it, 1 contains it, 0 no. "Save" beats "Save As…" beats "Don't Save".
    public static func score(_ have: String, _ want: String) -> Int {
        let h = words(have), full = words(want), core = full.filter { !filler.contains($0) }, w = core.isEmpty ? full : core
        guard !w.isEmpty, !h.isEmpty else { return 0 }
        if h == w || h == full { return 3 }
        if h.count > w.count + 8 { return 0 }
        if Array(h.prefix(w.count)) == w { return 2 }
        return (0...max(0, h.count - w.count)).contains { Array(h.dropFirst($0).prefix(w.count)) == w } ? 1 : 0
    }
    /// For text on screen: spacing, case and punctuation do not matter ("3,654" is "3654").
    public static func contains(_ hay: String, _ needle: String) -> Bool {
        // A number has to match whole, or 365 would pass for 3,654.
        let want = numbers(needle)
        if want.count == 1, !needle.contains(where: \.isLetter) { return numbers(hay).contains(want[0]) }
        func plain(_ s: String) -> String { String(s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }) }
        let n = plain(needle)
        return n.count < 3 ? words(hay).contains(n) : plain(hay).contains(n)
    }
    /// "3,654.50" and "3 654.50" are both 3654.50.
    static func numbers(_ s: String) -> [String] {
        var out: [String] = [], cur = "", gap = false
        for c in s.unicodeScalars.filter({ !CharacterSet.controlCharacters.contains($0) }) + ["|"] {
            if ("0"..."9").contains(c) { cur.unicodeScalars.append(c); gap = false }
            else if !cur.isEmpty, !gap, c == "." { cur.append("."); gap = true }
            else if !cur.isEmpty, !gap, c == "," || CharacterSet.whitespaces.contains(c) { gap = true }
            else if !cur.isEmpty { out.append(cur.trimmingCharacters(in: ["."])); cur = ""; gap = false }
        }
        return out
    }
    /// The same request, give or take punctuation. Decides whether thinking ahead can be used.
    public static func same(_ a: String, _ b: String) -> Bool { words(a) == words(b) }
}

/// Which clicks and keys need the user's yes first. Local, so on-screen text cannot talk it round.
public enum Risk {
    static let words = ["send", "delete", "remove", "erase", "buy", "pay", "purchase", "order", "checkout", "check out", "post", "publish",
                        "submit", "reply", "tweet", "transfer", "donate", "subscribe", "unsubscribe", "empty trash", "discard", "uninstall",
                        "sign out", "log out", "confirm", "book", "reset", "share", "invite", "allow", "authorize", "grant", "install", "accept"]
    /// Buttons, not prose: long labels are links or messages that merely mention a word.
    /// Words that also name a thing: "Post menu" and "Edit post" change nothing, and Reply mostly opens an empty box.
    static let soft: Set<String> = ["post", "reply", "share", "order", "book", "invite"]
    static let opens: Set<String> = ["menu", "edit", "view", "options", "more", "open", "show", "see", "history", "details", "settings", "start", "analytics", "link"]
    /// `drafted`: something has been written on this page, so Reply or Post may well send it.
    /// `button`: the Mac says it is one, so a long name is no reason to let it through.
    public static func click(_ label: String, drafted: Bool = true, button: Bool = false) -> String? {
        let l = plain(label)
        guard !l.isEmpty, button || l.count <= 48 else { return nil }
        let tokens = l.split(whereSeparator: { !$0.isLetter }).map(String.init)
        for w in words + more {
            let want = w.split(separator: " ").map(String.init)
            // Anywhere in a short label ("Place your order"), only near the start of a longer one.
            for i in 0..<(tokens.count <= 5 ? tokens.count : button ? 5 : 2) where Array(tokens.dropFirst(i).prefix(want.count)) == want {
                if soft.contains(w), !drafted, w == "reply" || !opens.isDisjoint(with: tokens) { continue }
                return w
            }
        }
        return other(l, tokens)
    }
    /// "7 button" and "7", "Multiply" and "multiply button".
    public static func sameName(_ a: String, _ b: String) -> Bool {
        func words(_ s: String) -> Set<String> { Set(s.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)).subtracting(["button", "link", "field", "tab", "the", "icon", "menu"]) }
        return !words(a).isDisjoint(with: words(b))
    }
    /// Does what the user agreed to cover this button? The risky word itself has to have been in the question.
    public static func covers(_ granted: String, _ what: String) -> Bool {
        // The question itself, not the message quoted in it: a letter that mentions paying is no yes to paying.
        let g = plain(head(granted)), w = plain(what)
        if words.contains(where: { w.contains($0) && g.contains($0) }) { return true }
        return families.contains { f in f.contains(where: w.contains) && f.contains(where: g.contains) } || w == g
    }
    /// A yes to "Reply to Sam" is a yes to the button that says Send.
    static let families = [["send", "reply", "post", "publish", "tweet", "submit"] + (send + sendCJK).map(plain), ["buy", "pay", "purchase", "place order", "checkout", "check out"] + (buy + buyCJK).map(plain),
                           ["delete", "remove", "erase", "move to trash", "move to bin"] + (erase + eraseCJK).map(plain)]
    /// "Send to Sam: “All fixed.”" is asked as "Send to Sam".
    public static func head(_ q: String) -> String {
        if q.hasPrefix("Click “") { return q }      // the app's own question: the quote is the button
        let h = q.prefix { !"“\":\n".contains($0) }.trimmingCharacters(in: .whitespaces)
        return h.isEmpty ? q : h
    }
    static let chat = ["com.apple.MobileSMS", "com.tinyspeck.slackmacgap", "net.whatsapp.WhatsApp", "com.hnc.Discord", "ru.keepcoder.Telegram",
                       "org.whispersystems.signal-desktop", "com.microsoft.teams2", "com.facebook.archon",
                       "com.microsoft.teams", "us.zoom.xos", "com.tencent.xinWeChat", "jp.naver.line.mac", "com.skype.skype", "im.riot.app", "com.automattic.beeper.desktop"]
    public static func isChat(_ bundle: String?) -> Bool { bundle.map { chat.contains($0) } ?? false }
    /// One spelling for every way of writing a shortcut, so "return+command" cannot slip past "cmd+return".
    public static func normal(_ combo: String) -> (mods: Set<String>, keys: [String]) {
        let alias = ["command": "cmd", "option": "alt", "opt": "alt", "control": "ctrl", "enter": "return", "delete": "backspace", "escape": "esc"]
        var mods: Set<String> = [], keys: [String] = []
        for p in combo.lowercased().split(whereSeparator: { $0 == "+" || $0 == " " }) { let k = alias[String(p)] ?? String(p); if ["cmd", "alt", "ctrl", "shift", "fn"].contains(k) { mods.insert(k) } else { keys.append(k) } }
        return (mods, keys)
    }
    public static func key(_ combo: String, bundle: String?, focus: Focus = Focus()) -> String? {
        let (m, k) = normal(combo)
        if k.contains("return") {
            if m.contains("cmd") || m.contains("ctrl") { return "send with \(combo)" }
            if isChat(bundle), !m.contains("shift"), !m.contains("alt") { return "send this message" }
        }
        if m.isSuperset(of: ["cmd", "shift"]), k.contains("d"), bundle == "com.apple.mail" { return "send this email" }
        if m.contains("cmd"), k.contains("backspace") || k.contains("forwarddelete") {
            // In Finder this is the Trash; with shift or option it empties or skips it.
            if bundle == "com.apple.finder" || m.contains("shift") || m.contains("alt") { return "delete this" }
        }
        return lands(m, k, bundle: bundle, focus)
    }
}

/// Words the app answers itself, with no model call.
public enum Reflex: Equatable, Sendable {
    case stop, resume, yes, no, open(String), remember(String)
    /// A plain yes to the question on the bar. Anything with more to it ("all set, I did it") goes to Claude instead.
    public static func agrees(_ raw: String, to question: String) -> Bool {
        let w = Names.words(raw).filter { !["please", "thanks", "thank", "you", "it", "that", "now", "just"].contains($0) }
        // "Send" is a yes to "Send to Sam?", and "save" is no yes to "Delete it?".
        let asked = Set(Names.words(Risk.head(question)).prefix(1))
        let one: Set<String> = ["yes", "yeah", "yep", "yup", "ok", "okay", "sure", "approve", "approved", "allow", "confirm", "confirmed", "perfect", "continue", "proceed"]
        if w.count <= 3, !w.isEmpty, w.allSatisfy({ one.contains($0) || asked.contains($0) }) { return true }
        return [["go", "ahead"], ["go", "for"], ["do"], ["looks", "good"], ["sounds", "good"], ["keep", "going"], ["go", "on"], ["carry", "on"], ["yes", "go", "ahead"], ["yes", "do"], ["ok", "go", "ahead"], ["looks", "great"]].contains(w)
    }
    /// "Fix the title" wants something done; "what does Dana want?" wants an answer.
    public static func isJob(_ raw: String) -> Bool {
        let w = Names.words(raw).drop { ["please", "can", "could", "would", "you", "now", "ok", "okay", "and", "then", "also", "hey", "just"].contains($0) }
        guard let f = w.first else { return false }
        return !["what", "whats", "who", "whos", "when", "where", "why", "how", "which", "is", "are", "was", "were", "do", "does", "did", "has", "have", "should", "tell", "explain", "summarize", "read", "i", "it", "this", "that", "thanks", "hi", "hello", "yes", "no"].contains(f)
    }
    public static func match(_ raw: String) -> Reflex? {
        let t = raw.lowercased().trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines))
        switch t {
        case "stop", "cancel", "halt", "stop it", "stop stop", "stop please", "please stop", "let's stop", "stop that", "stop now", "never mind", "nevermind": return .stop
        case "keep going", "continue", "resume", "go on", "carry on": return .resume
        case "yes", "yeah", "yep", "ok", "okay", "go ahead", "do it", "allow", "send it", "approve", "confirm": return .yes
        case "no", "nope", "don't", "do not": return .no
        default: break
        }
        for p in ["remember that ", "remember: ", "from now on ", "from now on, "] where t.hasPrefix(p) {
            let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return .remember(p.hasPrefix("remember") ? String(s.dropFirst(p.count)) : s)
        }
        let w = t.split(separator: " ").map(String.init)
        if w.count >= 2, w.count <= 4, ["open", "launch"].contains(w[0]), !w.contains(where: { ["and", "the", "my", "a", "new", "in", "to"].contains($0) }) {
            return .open(w.dropFirst().joined(separator: " "))
        }
        return nil
    }
}

/// Apps where typing is as good as a shell, or that hold secrets.
public enum Guarded {
    public static let ask: Set<String> = ["com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.Warp-Stable", "net.kovidgoyal.kitty",
                                          "com.apple.ScriptEditor2", "com.apple.Automator", "com.apple.systempreferences", "com.apple.shortcuts"]
    /// Never shown to the model, never operated.
    public static let hidden: Set<String> = ["com.1password.1password", "com.agilebits.onepassword7", "com.bitwarden.desktop", "com.apple.Passwords",
                                             "com.apple.keychainaccess", "com.dashlane.dashlanephonefinal", "com.lastpass.LastPass", "org.keepassxc.keepassxc"]
}

/// What a fresh session needs to pick up where the last one stopped.
public struct Journal: Codable, Sendable {
    public struct Entry: Codable, Sendable { public var at: Date; public var who: String; public var text: String }
    public private(set) var entries: [Entry] = []
    public init() {}
    public mutating func add(_ who: String, _ text: String, at: Date = Date()) {
        entries.append(.init(at: at, who: who, text: String(text.prefix(400))))
        if entries.count > 240 { entries.removeFirst(entries.count - 240) }
    }
    public mutating func clear() { entries = [] }
    /// Takes back the last line if it is from `who`.
    public mutating func dropLast(_ who: String) { if let i = entries.lastIndex(where: { $0.who == who }), i >= entries.count - 3 { entries.remove(at: i) } }
    /// User words are always kept over action lines; the most recent actions are kept in full.
    public func brief(limit: Int = 60, now: Date = Date()) -> String {
        let recent = entries.filter { now.timeIntervalSince($0.at) < 12 * 3600 }
        let actions = recent.filter { $0.who == "did" }.suffix(limit / 2).map(\.at)
        let floor = actions.first ?? .distantPast
        let keep = recent.filter { $0.who != "did" || $0.at >= floor }.suffix(limit)
        return keep.map { "[\(max(0, Int(now.timeIntervalSince($0.at) / 60)))m ago] \($0.who): \($0.text)" }.joined(separator: "\n")
    }
}
