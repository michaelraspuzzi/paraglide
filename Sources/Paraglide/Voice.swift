@preconcurrency import AVFoundation
@preconcurrency import Speech
import ParaglideCore

/// On-device speech to text. Audio never leaves the Mac; Claude gets the words.
///
/// Two of Apple's recognizers listen to the same sound. One is good with everyday words, the other can be told which
/// names to expect. Where they disagree, Claude gets both and settles it with what it knows and sees.
@MainActor
final class Voice {
    var onPartial: ((String) -> Void)?
    /// What was said, and what the second recognizer made of it.
    var onFinal: ((String, String) -> Void)?
    var onProblem: ((String) -> Void)?
    var onLevel: ((Double) -> Void)?
    /// Names to listen for: people, apps, places.
    var names: () -> [String] = { [] }
    private(set) var listening = false
    var handsFree = false
    private let engine = AVAudioEngine(), feed = Feed()
    private var analyzer: SpeechAnalyzer?, results: [Task<Void, Never>] = [], ear: Task<Void, Never>?
    private var ready: Task<Bool, Never>?, build = 0
    private struct Heard { var done = "", live = ""; var text: String { (done + " " + live).trimmingCharacters(in: .whitespacesAndNewlines) }
        mutating func add(_ s: String, final: Bool) { if final { done = (done + " " + s).trimmingCharacters(in: .whitespaces); live = "" } else { live = s } } }
    private var main = Heard(), second = Heard()
    /// When there was last a voice, by loudness, and when the words last changed.
    private var voiceAt = 0.0, wordsAt = 0.0, floor = 0.25
    private var now: Double { ProcessInfo.processInfo.systemUptime }

    /// Loads the models ahead of time so the first word is not lost.
    func prepare() { if ready == nil { ready = Task { await self.make() } } }

    private func make() async -> Bool {
        do {
            var found = await SpeechTranscriber.supportedLocale(equivalentTo: .current)
            if found == nil { found = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US")) }
            guard let locale = found else { return false }
            let a = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
            // The second opinion is a bonus: without it, voice still works.
            var b: DictationTranscriber? = await DictationTranscriber.supportedLocale(equivalentTo: locale).map { DictationTranscriber(locale: $0, preset: .progressiveShortDictation) }
            if let r = try await AssetInventory.assetInstallationRequest(supporting: [a]) { try await r.downloadAndInstall() }
            if let d = b { do { if let r = try await AssetInventory.assetInstallationRequest(supporting: [d]) { try await r.downloadAndInstall() } } catch { b = nil } }
            let modules: [any SpeechModule] = b.map { [a, $0] } ?? [a]
            guard let f = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: modules) else { return false }
            let z = SpeechAnalyzer(modules: modules, options: .init(priority: .userInitiated, modelRetention: .processLifetime))
            try await z.setContext(hints())
            try await z.prepareToAnalyze(in: f)
            let (stream, cont) = AsyncStream<AnalyzerInput>.makeStream()
            build += 1; let mine = build
            results = [Task { [weak self] in
                do { for try await r in a.results { guard let self, !Task.isCancelled, self.build == mine else { return }; self.take(String(r.text.characters), r.isFinal, second: false) } }
                catch { if !Task.isCancelled { self?.onProblem?("Speech: \(error.localizedDescription)") } }
            }]
            if let b { results.append(Task { [weak self] in
                do { for try await r in b.results { guard let self, !Task.isCancelled, self.build == mine else { return }; self.take(String(r.text.characters), r.isFinal, second: true) } } catch {}
            }) }
            try await z.start(inputSequence: stream)
            analyzer = z
            feed.set(cont, f)
            return true
        } catch { onProblem?("Speech: \(error.localizedDescription)"); return false }
    }

    private func hints() -> AnalysisContext { let c = AnalysisContext(); c.contextualStrings[.general] = names(); return c }

    private func take(_ raw: String, _ final: Bool, second other: Bool) {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if other { second.add(s, final: final); return }
        let before = main.text
        main.add(s, final: final)
        if main.text != before { wordsAt = now; if !main.text.isEmpty { onPartial?(main.text) } }
    }

    func start(handsFree: Bool) async {
        guard !listening else { self.handsFree = handsFree; if handsFree { listenForTheEnd() }; return }
        guard await AVCaptureDevice.requestAccess(for: .audio) else { onProblem?("Turn on Microphone for Paraglide in System Settings > Privacy & Security."); return }
        Log.write("mic", ["on": true])
        open(handsFree)
        let node = engine.inputNode
        node.removeTap(onBus: 0)
        node.installTap(onBus: 0, bufferSize: 1024, format: nil) { [feed, weak self] b, _ in
            feed.push(b)
            let l = Self.loudness(b); DispatchQueue.main.async { MainActor.assumeIsolated { self?.hear(l) } }
        }
        engine.prepare()
        do { try engine.start() } catch { listening = false; onProblem?("Microphone: \(error.localizedDescription)"); return }
        prepare()
        if await ready?.value != true { stopMic(); onProblem?("Speech recognition isn't available for your language."); return }
        // The names on screen and in the log have changed since the models were loaded.
        try? await analyzer?.setContext(hints())
    }

    private func open(_ hands: Bool) {
        listening = true; handsFree = hands; main = Heard(); second = Heard(); feed.open = true
        voiceAt = now; wordsAt = now; floor = 0.25
        if hands { listenForTheEnd() }
    }

    /// -50 dB is quiet room, -14 dB is close speech.
    nonisolated private static func loudness(_ b: AVAudioPCMBuffer) -> Double {
        guard let d = b.floatChannelData?[0], b.frameLength > 0 else { return 0 }
        var sum: Float = 0; for i in 0..<Int(b.frameLength) { sum += d[i] * d[i] }
        return min(1, max(0, (10 * log10(Double(sum) / Double(b.frameLength) + 1e-9) + 50) / 36))
    }

    /// The room's own noise is learned quickly when it is quiet and slowly when it is loud, so talking never counts as room.
    private func hear(_ l: Double) {
        guard listening else { return }
        onLevel?(l)
        floor += (l - floor) * (l < floor ? 0.25 : 0.004)
        if l > floor + 0.14 { voiceAt = now }
    }

    /// Hands-free: a request ends with real quiet in the room, not with a gap in the recognizer's results.
    private func listenForTheEnd() {
        ear?.cancel()
        ear = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
                guard let self, self.listening, self.handsFree, !Task.isCancelled else { return }
                let t = self.main.text
                guard !t.isEmpty else { continue }
                let quiet = self.now - self.voiceAt, still = self.now - self.wordsAt, wait = Spoken.pause(after: t)
                // In a noisy room the quiet never comes; then it goes by the words.
                if (quiet > wait && still > 0.35) || still > wait + 1.8 { await self.endOfRequest() }
            }
        }
    }

    private func endOfRequest() async {
        await settle()
        let said = main.text, other = second.text
        main = Heard(); second = Heard(); wordsAt = now
        await recycle()
        if !said.isEmpty { onFinal?(said, other) }
    }

    /// Lets both recognizers finish the last word. A little silence at the end helps them close it.
    private func settle() async {
        guard let a = analyzer else { return }
        feed.quiet(0.5); feed.finish()
        await withTaskGroup(of: Void.self) { g in
            g.addTask { try? await a.finalizeAndFinishThroughEndOfInput() }
            g.addTask { try? await Task.sleep(for: .milliseconds(700)) }
            await g.next(); g.cancelAll()
        }
        // The results travel on their own tasks.
        try? await Task.sleep(for: .milliseconds(20))
    }

    /// Release of push to talk. `keep: false` throws the words away.
    func stop(keep: Bool = true) async {
        guard listening else { return }
        ear?.cancel()
        // Fingers let go before the last word is out.
        if keep, !handsFree, engine.isRunning { try? await Task.sleep(for: .milliseconds(220)) }
        stopMic()
        if keep { await settle() }
        let said = main.text, other = second.text; main = Heard(); second = Heard()
        await recycle()
        if keep { onFinal?(said, other) }
    }

    private func stopMic() { Log.write("mic", ["on": false]); listening = false; onLevel?(0); feed.open = false; engine.inputNode.removeTap(onBus: 0); engine.stop() }

    /// Fresh recognizers, so the tail of one sentence never shows up in the next. What is said meanwhile is kept for them.
    private func recycle() async {
        build += 1
        results.forEach { $0.cancel() }; results = []; feed.finish()
        if let a = analyzer { analyzer = nil; Task.detached { await a.cancelAndFinishNow() } }
        ready = Task { await self.make() }
        if listening { _ = await ready?.value }
    }

    /// For tests: a sound file in place of the microphone.
    func transcribe(file: URL, deliver: Bool = false, hands: Bool = false) async throws -> String {
        prepare(); guard await ready?.value == true else { throw Oops("speech unavailable") }
        try? await analyzer?.setContext(hints())
        open(hands)
        let f = try AVAudioFile(forReading: file), rate = f.processingFormat.sampleRate, t0 = now; var played = 0.0
        while f.framePosition < f.length {
            let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 1024)!
            try f.read(into: b); feed.push(b); hear(Self.loudness(b)); played += Double(b.frameLength) / rate
            let ahead = t0 + played - now; if ahead > 0 { try await Task.sleep(for: .seconds(ahead)) }
        }
        if hands { listening = false; ear?.cancel(); feed.open = false; return "" }
        var said = ""; let old = onFinal; onFinal = { said = $0 + ($1.isEmpty ? "" : " | " + $1); if deliver { old?($0, $1) } }
        await stop(); onFinal = old
        return said
    }

    private final class Feed: @unchecked Sendable {
        private let lock = NSLock()
        private var cont: AsyncStream<AnalyzerInput>.Continuation?, target: AVAudioFormat?, converter: AVAudioConverter?, early: [AVAudioPCMBuffer] = []
        private var isOpen = false
        var open: Bool { get { lock.withLock { isOpen } } set { lock.withLock { isOpen = newValue; if newValue { early = [] } } } }
        func set(_ c: AsyncStream<AnalyzerInput>.Continuation, _ f: AVAudioFormat) {
            let waiting = lock.withLock { () -> [AVAudioPCMBuffer] in cont = c; target = f; converter = nil; defer { early = [] }; return early }
            waiting.forEach(push)
        }
        func finish() { lock.withLock { cont?.finish(); cont = nil } }
        func quiet(_ seconds: Double) {
            lock.lock(); defer { lock.unlock() }
            guard let cont, let target, let b = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: AVAudioFrameCount(target.sampleRate * seconds)) else { return }
            b.frameLength = b.frameCapacity
            for m in UnsafeMutableAudioBufferListPointer(b.mutableAudioBufferList) { if let d = m.mData { memset(d, 0, Int(m.mDataByteSize)) } }
            cont.yield(AnalyzerInput(buffer: b))
        }
        func push(_ b: AVAudioPCMBuffer) {
            lock.lock(); defer { lock.unlock() }
            guard isOpen, b.frameLength > 0 else { return }
            guard let cont, let target else { if early.count < 400, let c = b.copy() as? AVAudioPCMBuffer { early.append(c) }; return }
            if converter?.inputFormat != b.format { converter = AVAudioConverter(from: b.format, to: target); converter?.primeMethod = .none }
            guard let converter, let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: AVAudioFrameCount(Double(b.frameLength) * target.sampleRate / b.format.sampleRate) + 32) else { return }
            var given = false
            converter.convert(to: out, error: nil) { _, s in
                if given { s.pointee = .noDataNow; return nil }
                given = true; s.pointee = .haveData; return b
            }
            if out.frameLength > 0 { cont.yield(AnalyzerInput(buffer: out)) }
        }
    }
}

/// Optional spoken replies, off by default.
@MainActor
final class Mouth {
    private let synth = AVSpeechSynthesizer()
    /// The most natural English voice on this Mac. Better ones are free under System Settings > Accessibility > Spoken Content.
    private static let best = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix("en") && !$0.voiceTraits.contains(.isNoveltyVoice) }.max { ($0.quality.rawValue, $0.language == "en-US" ? 1 : 0) < ($1.quality.rawValue, $1.language == "en-US" ? 1 : 0) }.flatMap { $0.quality == .default ? nil : $0 }
    private(set) var last = ""
    var talking: Bool { synth.isSpeaking }
    func say(_ s: String) { guard !s.isEmpty else { return }; last = s; let u = AVSpeechUtterance(string: s); u.rate = 0.52; u.voice = Self.best; synth.speak(u); quietAt = ProcessInfo.processInfo.systemUptime + Double(s.count) / 15 }
    /// Speaking now, or so recently that the recogniser is still catching up.
    var recently: Bool { if synth.isSpeaking { quietAt = ProcessInfo.processInfo.systemUptime }; return ProcessInfo.processInfo.systemUptime - quietAt < 1.8 }
    private var quietAt = -10.0
    func hush() { synth.stopSpeaking(at: .immediate) }
}
