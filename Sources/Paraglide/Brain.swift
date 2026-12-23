import Foundation
import os

/// One long-lived `claude` process: your own install, your own login. Nothing here reads a token.
final class Brain {
    enum Event { case text(String), turnEnd(error: String?, context: Int), usage(Double), died(String) }

    var onEvent: ((Event) -> Void)?          // main queue
    private(set) var context = 0              // tokens in the last request
    private(set) var images = 0
    private(set) var isDead = false
    private(set) var model: String
    private let process = Process(), input = Pipe(), output = Pipe(), errors = Pipe()
    private var buffer = Data(), current = "", accepting = false, warming = false
    private var stderrTail = ""
    private let writer = DispatchQueue(label: "paraglide.brain.write")

    /// Only what Claude Code needs. Whoever starts the app sets the rest, and some of it (NODE_OPTIONS, DYLD_…) loads their code.
    /// The shell's folder stays out too: if Claude Code looks into Documents or Downloads, macOS asks the user about Paraglide.
    /// That is also why skills are off: they can be links to there.
    static let environment: [String: String] = {
        let keep: Set<String> = ["HOME", "USER", "LOGNAME", "SHELL", "TMPDIR", "LANG", "TZ", "HTTPS_PROXY", "HTTP_PROXY", "NO_PROXY", "https_proxy", "http_proxy", "no_proxy"]
        var env = ProcessInfo.processInfo.environment.filter { keep.contains($0.key) || $0.key.hasPrefix("LC_") }
        env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:\(NSHomeDirectory())/.local/bin"
        return env
    }()

    static func findClaude() -> String? {
        if let stand = Dev.value("--claude") { return stand }      // a scripted one, to test what a tricked Claude could do
        let home = NSHomeDirectory()
        return ["\(home)/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude", "\(home)/.claude/local/claude", "\(home)/.bun/bin/claude"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    init(model: String, prompt: String) throws {
        self.model = model
        guard let path = Self.findClaude() else { throw Oops("Claude Code isn't installed. Get it from claude.com/claude-code, then run `claude` once to log in.") }
        let home = Paths.support.appendingPathComponent("brain", isDirectory: true)
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        process.executableURL = URL(fileURLWithPath: path)
        process.currentDirectoryURL = home
        process.arguments = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--include-partial-messages",
                             "--replay-user-messages", "--model", model, "--effort", "low", "--tools", "", "--strict-mcp-config",
                             "--mcp-config", #"{"mcpServers":{}}"#, "--setting-sources", "", "--disable-slash-commands", "--no-session-persistence", "--system-prompt", prompt]
        var env = Self.environment
        env["MAX_THINKING_TOKENS"] = "0"
        process.environment = env
        process.standardInput = input; process.standardOutput = output; process.standardError = errors
        output.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            DispatchQueue.main.async { self?.received(d) }
        }
        errors.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            DispatchQueue.main.async { self.map { $0.stderrTail = String(($0.stderrTail + String(decoding: d, as: UTF8.self)).suffix(500)) } }
        }
        process.terminationHandler = { [weak self] p in
            DispatchQueue.main.async {
                guard let self, !self.isDead else { return }
                self.isDead = true
                self.onEvent?(.died(self.stderrTail.isEmpty ? "claude exited (\(p.terminationStatus))" : self.stderrTail))
            }
        }
        signal(SIGPIPE, SIG_IGN)
        try process.run()
    }

    /// Gets the login check, connection and prompt cache out of the way before the user needs them.
    func warm() { warming = true; send(text: "Warm-up. Reply with exactly: look", jpeg: nil); warming = true }

    func send(text: String, jpeg: Data?) {
        warming = false
        current = UUID().uuidString.lowercased(); accepting = false
        var content: [[String: Any]] = []
        if let jpeg {
            images += 1
            content.append(["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": jpeg.base64EncodedString()]])
        }
        content.append(["type": "text", "text": text])
        write(["type": "user", "uuid": current, "message": ["role": "user", "content": content]])
    }

    /// Stops the running turn; the process and its context live on.
    func interrupt() {
        accepting = false; current = ""
        write(["type": "control_request", "request_id": UUID().uuidString, "request": ["subtype": "interrupt"]])
    }

    func close() {
        isDead = true; onEvent = nil
        output.fileHandleForReading.readabilityHandler = nil
        errors.fileHandleForReading.readabilityHandler = nil
        // In line behind any write still queued: writing to a closed handle takes the whole app down.
        let h = input.fileHandleForWriting
        writer.async { try? h.close() }
        if process.isRunning { process.terminate() }
    }

    private func write(_ object: [String: Any]) {
        guard !isDead, var data = try? JSONSerialization.data(withJSONObject: object) else { return }
        data.append(10)
        let h = input.fileHandleForWriting
        writer.async { try? h.write(contentsOf: data) }
    }

    private func received(_ data: Data) {
        buffer.append(data)
        while let nl = buffer.firstIndex(of: 10) {
            let line = buffer[buffer.startIndex..<nl]
            if let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any] { handle(o) }
            buffer.removeSubrange(buffer.startIndex...nl)
        }
    }

    private func handle(_ o: [String: Any]) {
        switch o["type"] as? String {
        case "user":
            // Our own message, echoed when the turn that contains it starts. Text before this
            // belongs to an interrupted turn.
            if let id = o["uuid"] as? String, id == current { accepting = true }
        case "stream_event":
            guard accepting, !warming, let e = o["event"] as? [String: Any], e["type"] as? String == "content_block_delta",
                  let t = (e["delta"] as? [String: Any])?["text"] as? String else { return }
            onEvent?(.text(t))
        case "result":
            if let u = o["usage"] as? [String: Any] {
                let sum = ["input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"].reduce(0) { $0 + (u[$1] as? Int ?? 0) }
                if sum > 0 { context = sum }
            }
            guard accepting else { return }
            accepting = false
            let failed = o["is_error"] as? Bool ?? false
            if warming { warming = false; if failed { onEvent?(.turnEnd(error: o["result"] as? String ?? "Claude could not start", context: 0)) }; return }
            onEvent?(.turnEnd(error: failed ? (o["result"] as? String ?? o["subtype"] as? String ?? "error") : nil, context: context))
        case "rate_limit_event":
            if let i = o["rate_limit_info"] as? [String: Any], let w = i["unifiedWindows"] as? [String: Any],
               let f = w["five_hour"] as? [String: Any], let u = f["utilization"] as? Double { onEvent?(.usage(u)) }
        default: break
        }
    }
}

struct Oops: LocalizedError { let errorDescription: String?; init(_ s: String) { errorDescription = s } }

enum Paths {
    static let support: URL = {
        // Tests keep their history and settings apart from the user's.
        let test = Dev.value("--support").map { URL(fileURLWithPath: $0, isDirectory: true) }
        let u = test ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Paraglide", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return u
    }()
}

/// Timings only by default: which step, how long. Never screenshots.
enum Log {
    static let echo = Dev.has("--stdin")
    static let url = Paths.support.appendingPathComponent("timings.jsonl")
    private static let q = DispatchQueue(label: "paraglide.log")
    /// Also in Console.app, under com.local.paraglide.
    private static let console = Logger(subsystem: "com.local.paraglide", category: "steps")
    static func tail(_ n: Int, since: Double) -> String {
        q.sync { ((try? String(contentsOf: url, encoding: .utf8)) ?? "").split(separator: "\n").suffix(400).filter { l in
            since == 0 || ((try? JSONSerialization.jsonObject(with: Data(l.utf8)) as? [String: Any])?["t"] as? Double ?? 0) >= since - 1 }.suffix(n).joined(separator: "\n") }
    }
    /// The last line before leaving has to reach the disk.
    static func flush() { q.sync {} }
    static func write(_ event: String, _ fields: [String: Any] = [:]) {
        console.log("\(event, privacy: .public)")
        var o = fields; o["event"] = event; o["t"] = (Date().timeIntervalSince1970 * 1000).rounded() / 1000
        q.async {
            guard var d = try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys]) else { return }
            d.append(10)
            if echo { FileHandle.standardOutput.write(d) }
            if let s = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int, s > 5_000_000 { try? FileManager.default.removeItem(at: url) }
            if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(d); try? h.close() } else { try? d.write(to: url) }
        }
    }
}
