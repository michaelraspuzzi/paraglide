import AppKit
import os

/// Finds out what went wrong, without waiting for macOS to leave a crash report.
/// Each run leaves a marker that a clean quit removes. A marker whose process is gone means that run ended
/// badly; the next launch turns what it left behind into one readable report. Everything stays on this Mac.
enum Doctor {
    static let folder: URL = {
        let i = CommandLine.arguments.firstIndex(of: "--logs")
        let u = i.map { URL(fileURLWithPath: CommandLine.arguments[$0 + 1]) } ?? FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("Logs/Paraglide", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return u
    }()
    private struct Run: Codable { var pid: Int32, started: Double, version: String, macOS: String }
    private static let pid = getpid()
    private static func file(_ kind: String, _ p: Int32) -> URL { folder.appendingPathComponent("run-\(p).\(kind)") }
    private static var beat = 0.0, frozen = false
    private static let lock = NSLock()
    private static var sources: [DispatchSourceSignal] = []

    // MARK: While running

    /// Call first thing, before anything can fail.
    static func start() {
        testing = CommandLine.arguments.contains("--logs")
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
        try? JSONEncoder().encode(Run(pid: pid, started: Date().timeIntervalSince1970, version: v, macOS: ProcessInfo.processInfo.operatingSystemVersionString)).write(to: file("json", pid))
        // Swift explains itself on stderr when it traps ("Index out of range", file, line). Normally that is lost.
        let out = open(file("err", pid).path, O_WRONLY | O_CREAT | O_TRUNC | O_APPEND, 0o600)
        if out >= 0 { dup2(out, STDERR_FILENO) }
        crashFile = open(file("crash", pid).path, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        var warm: [UnsafeMutableRawPointer?] = [nil]; _ = backtrace(&warm, 1)      // loads what the handler needs while it is still safe to
        NSSetUncaughtExceptionHandler { e in
            let s = "exception: \(e.name.rawValue): \(e.reason ?? "")\n" + e.callStackSymbols.joined(separator: "\n") + "\n"
            _ = s.withCString { Darwin.write(crashFile, $0, strlen($0)) }
        }
        UserDefaults.standard.register(defaults: ["NSApplicationCrashOnExceptions": true])   // AppKit otherwise swallows exceptions and limps on
        // Its own stack, so running out of stack can be reported too.
        var ss = stack_t(ss_sp: UnsafeMutableRawPointer.allocate(byteCount: 65536, alignment: 16), ss_size: 65536, ss_flags: 0); sigaltstack(&ss, nil)
        for s in [SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGABRT, SIGFPE] {
            var a = sigaction(); a.__sigaction_u.__sa_handler = onCrash; a.sa_flags = SA_ONSTACK; sigaction(s, &a, nil)
        }
        // Asked to leave from outside (pkill, logging out): a proper goodbye, not a crash.
        for s in [SIGTERM, SIGINT, SIGHUP] {
            signal(s, SIG_IGN)
            let d = DispatchSource.makeSignalSource(signal: s, queue: .main)
            d.setEventHandler { leaving("signal \(s)"); MainActor.assumeIsolated { NSApp.terminate(nil) } }; d.resume(); sources.append(d)
        }
    }

    private static var why: String?
    static func leaving(_ w: String) { if why == nil { why = w } }
    /// The clean way out.
    static func ended() {
        Log.write("quit", ["by": why ?? "itself"]); Log.flush()
        for k in ["json", "err", "crash", "freeze"] { try? FileManager.default.removeItem(at: file(k, pid)) }
    }

    /// Watches the main thread. If it stops for 4 seconds, takes a sample of what it is stuck in.
    static func watchForFreezes() {
        beat = Eyes.now
        let t = Timer(timeInterval: 0.5, repeats: true) { _ in
            let late: Double = lock.withLock { let d = frozen ? Eyes.now - beat : 0; beat = Eyes.now; frozen = false; return d }
            if late > 0 { Log.write("unfroze", ["seconds": (late * 10).rounded() / 10]); report(.freeze(late)) }
        }
        RunLoop.main.add(t, forMode: .common)
        let w = Thread {
            while true {
                sleep(1)
                let stuck = lock.withLock { () -> Bool in if !frozen, Eyes.now - beat > 4 { frozen = true; return true }; return false }
                guard stuck else { continue }
                Log.write("froze")
                let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
                p.arguments = ["\(pid)", "1", "-mayDie", "-file", file("freeze", pid).path]; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
                try? p.run()
            }
        }
        w.name = "paraglide.doctor"; w.start()
    }

    // MARK: Reports

    private enum Kind { case ended(Run), freeze(Double) }

    /// What the last run left behind, as one line for the user. The details go to a file.
    static func checkLastRun() -> String? {
        let all = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        var line: String?
        for u in all where u.lastPathComponent.hasPrefix("run-") && u.pathExtension == "json" {
            guard let r = try? JSONDecoder().decode(Run.self, from: Data(contentsOf: u)), r.pid != pid, !alive(r) else { continue }
            line = report(.ended(r))
            for k in ["json", "err", "crash", "freeze"] { try? FileManager.default.removeItem(at: file(k, r.pid)) }
        }
        return line
    }

    /// Process numbers get reused, so the start time has to fit as well.
    private static func alive(_ r: Run) -> Bool {
        var i = proc_bsdinfo()
        guard proc_pidinfo(r.pid, PROC_PIDTBSDINFO, 0, &i, Int32(MemoryLayout<proc_bsdinfo>.size)) > 0 else { return false }
        return abs(Double(i.pbi_start_tvsec) - r.started) < 15
    }

    @discardableResult private static func report(_ k: Kind) -> String {
        let p: Int32, title: String, line: String, from: Double
        func read(_ kind: String, _ p: Int32) -> String { (try? String(contentsOf: file(kind, p), encoding: .utf8)) ?? "" }
        switch k {
        case .freeze(let s): p = pid; from = 0; title = "Froze for \(Int(s.rounded())) seconds"; line = title
        case .ended(let r):
            p = r.pid; from = r.started
            let c = read("crash", p), e = read("err", p), said = e.split(separator: "\n").first { $0.contains("atal error") || $0.contains("reason: ") }.map { l in String((l.range(of: "atal error: ") ?? l.range(of: "exception ")).map { l[$0.upperBound...] } ?? l).prefix(160) }.map(String.init)
            if !c.isEmpty { title = "Crashed: \(said ?? c.split(separator: "\n").first.map(String.init) ?? "unknown")" }
            else if !read("freeze", p).isEmpty { title = "Froze and was force quit" }
            else { title = "Was ended without a goodbye: force quit, a power cut, or macOS stopped it" }
            line = !c.isEmpty ? "Paraglide crashed last time." : title.hasPrefix("Froze") ? "Paraglide froze last time and was force quit." : "Paraglide was stopped suddenly last time."
        }
        var s = "# \(title)\n\nWritten \(Date().formatted(date: .abbreviated, time: .standard)). Process \(p).\n"
        if case .ended(let r) = k { s += "Version \(r.version), macOS \(r.macOS). Started \(Date(timeIntervalSince1970: r.started).formatted(date: .abbreviated, time: .standard)).\n" }
        func add(_ h: String, _ t: String, _ n: Int) { let t = t.trimmingCharacters(in: .whitespacesAndNewlines); if !t.isEmpty { s += "\n## \(h)\n\n```\n\(t.prefix(n))\n```\n" } }
        add("Where it crashed", readable(read("crash", p)), 12000)
        add("What Swift and macOS said", read("err", p), 6000)
        add("What it was stuck in", read("freeze", p), 9000)
        add("Last steps (timings only, no screen contents)", Log.tail(25, since: from), 9000)
        if let ips = appleReport(p) { s += "\nmacOS also wrote its own report: \(ips.path)\n" }
        let name = Date().formatted(.verbatim("\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)).\(minute: .twoDigits).\(second: .twoDigits)", timeZone: .current, calendar: .current))
        let u = folder.appendingPathComponent("Problem \(name).md")
        try? s.write(to: u, atomically: true, encoding: .utf8); try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: u.path)
        if case .freeze = k { try? FileManager.default.removeItem(at: file("freeze", p)) }
        prune()
        Log.write("problem_report", ["title": title, "file": u.lastPathComponent])
        return line
    }

    static var newest: URL? { reports().last }
    private static func reports() -> [URL] { ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).filter { $0.lastPathComponent.hasPrefix("Problem ") }.sorted { $0.lastPathComponent < $1.lastPathComponent } }
    private static func prune() { for u in reports().dropLast(20) { try? FileManager.default.removeItem(at: u) } }

    private static func appleReport(_ p: Int32) -> URL? {
        let d = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("Logs/DiagnosticReports")
        return ((try? FileManager.default.contentsOfDirectory(at: d, includingPropertiesForKeys: nil)) ?? []).filter { $0.lastPathComponent.hasPrefix("Paraglide") && $0.pathExtension == "ips" }
            .first { (try? String(contentsOf: $0, encoding: .utf8))?.contains("\"pid\" : \(p),") == true }
    }

    /// `$s9Paraglide5AgentC6submityySSF` becomes `Paraglide.Agent.submit(Swift.String) -> ()`.
    private static func readable(_ s: String) -> String {
        s.split(separator: "\n").map { l in l.split(separator: " ", omittingEmptySubsequences: false).map { w in
            guard w.hasPrefix("$s") || w.hasPrefix("_$s"), let c = demangle(String(w), w.utf8.count, nil, nil, 0) else { return String(w) }
            defer { free(c) }; return String(cString: c)
        }.joined(separator: " ") }.joined(separator: "\n")
    }
}

@_silgen_name("swift_demangle") private func demangle(_ n: UnsafePointer<CChar>, _ len: Int, _ out: UnsafeMutablePointer<CChar>?, _ size: UnsafeMutablePointer<Int>?, _ flags: UInt32) -> UnsafeMutablePointer<CChar>?

nonisolated(unsafe) private var crashFile: Int32 = -1
nonisolated(unsafe) private var crashed = false, testing = false
nonisolated(unsafe) private var frames = UnsafeMutablePointer<UnsafeMutableRawPointer?>.allocate(capacity: 96)
/// Runs inside a dying process: no Swift strings, no memory allocation, only what is safe there.
private func onCrash(_ s: Int32) {
    // macOS ignores SA_RESETHAND for these signals: without this the handler would run forever.
    signal(s, SIG_DFL)
    if crashed { _exit(128 + s) }; crashed = true
    func put(_ t: StaticString) { _ = write(crashFile, t.utf8Start, t.utf8CodeUnitCount) }
    switch s {
    case SIGSEGV, SIGBUS: put("bad memory access\n")
    case SIGILL, SIGTRAP: put("Swift stopped on a failed check\n")
    case SIGABRT: put("aborted\n")
    default: put("fatal signal\n")
    }
    backtrace_symbols_fd(frames, backtrace(frames, 96), crashFile)
    fsync(crashFile)
    if testing { _exit(128 + s) }      // a rehearsal: no macOS crash dialog
    kill(getpid(), s)      // nothing catches it now, so macOS gets to write its own report too
}
