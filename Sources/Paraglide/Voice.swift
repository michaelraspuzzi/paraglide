@preconcurrency import AVFoundation
@preconcurrency import Speech

/// On-device speech to text (Apple SpeechAnalyzer). Audio never leaves the Mac; Claude gets the words.
@MainActor
final class Voice {
    var onPartial: ((String) -> Void)?
    var onFinal: ((String) -> Void)?
    var onProblem: ((String) -> Void)?
    var onLevel: ((Double) -> Void)?
    private(set) var listening = false
    var handsFree = false
    private let engine = AVAudioEngine(), feed = Feed()
    private var analyzer: SpeechAnalyzer?, format: AVAudioFormat?, results: Task<Void, Never>?, silence: Task<Void, Never>?
    private var done = "", live = ""
    private var ready: Task<Bool, Never>?
    var text: String { (done + " " + live).trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Loads the model ahead of time so the first word is not lost.
    func prepare() { if ready == nil { ready = Task { await self.build() } } }

    private func build() async -> Bool {
        do {
            var found = await SpeechTranscriber.supportedLocale(equivalentTo: .current)
            if found == nil { found = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US")) }
            guard let locale = found else { return false }
            let t = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
            if let r = try await AssetInventory.assetInstallationRequest(supporting: [t]) { try await r.downloadAndInstall() }
            guard let f = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [t]) else { return false }
            let a = SpeechAnalyzer(modules: [t], options: .init(priority: .userInitiated, modelRetention: .processLifetime))
            try await a.prepareToAnalyze(in: f)
            let (stream, cont) = AsyncStream<AnalyzerInput>.makeStream()
            feed.set(cont, f)
            try await a.start(inputSequence: stream)
            analyzer = a; format = f
            results = Task { [weak self] in
                do {
                    for try await r in t.results {
                        guard let self, !Task.isCancelled else { return }
                        let s = String(r.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                        if r.isFinal { self.done = (self.done + " " + s).trimmingCharacters(in: .whitespaces); self.live = "" } else { self.live = s }
                        if !self.text.isEmpty { self.onPartial?(self.text); if self.handsFree { self.endAfterSilence() } }
                    }
                } catch { if !Task.isCancelled { self?.onProblem?("Speech: \(error.localizedDescription)") } }
            }
            return true
        } catch { onProblem?("Speech: \(error.localizedDescription)"); return false }
    }

    func start(handsFree: Bool) async {
        guard !listening else { self.handsFree = handsFree; return }
        guard await AVCaptureDevice.requestAccess(for: .audio) else { onProblem?("Turn on Microphone for Paraglide in System Settings > Privacy & Security."); return }
        Log.write("mic", ["on": true])
        listening = true; self.handsFree = handsFree; done = ""; live = ""
        feed.open = true
        let node = engine.inputNode
        node.removeTap(onBus: 0)
        node.installTap(onBus: 0, bufferSize: 1024, format: nil) { [feed, weak self] b, _ in
            feed.push(b)
            let l = Self.loudness(b); DispatchQueue.main.async { MainActor.assumeIsolated { if self?.listening == true { self?.onLevel?(l) } } }
        }
        engine.prepare()
        do { try engine.start() } catch { listening = false; onProblem?("Microphone: \(error.localizedDescription)"); return }
        prepare()
        if await ready?.value != true { stopMic(); onProblem?("Speech recognition isn't available for your language.") }
    }

    /// -50 dB is quiet room, -14 dB is close speech.
    nonisolated private static func loudness(_ b: AVAudioPCMBuffer) -> Double {
        guard let d = b.floatChannelData?[0], b.frameLength > 0 else { return 0 }
        var sum: Float = 0; for i in 0..<Int(b.frameLength) { sum += d[i] * d[i] }
        return min(1, max(0, (10 * log10(Double(sum) / Double(b.frameLength) + 1e-9) + 50) / 36))
    }

    private func endAfterSilence() {
        silence?.cancel()
        silence = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(750))
            guard !Task.isCancelled, let self, self.listening else { return }
            let said = self.text; self.done = ""; self.live = ""
            await self.recycle()
            if !said.isEmpty { self.onFinal?(said) }
        }
    }

    /// Release of push to talk. `keep: false` throws the words away.
    func stop(keep: Bool = true) async {
        guard listening else { return }
        stopMic(); silence?.cancel()
        if keep, let analyzer {
            // The last word is often still being worked on.
            let a = analyzer
            await withTaskGroup(of: Void.self) { g in
                g.addTask { try? await a.finalizeAndFinishThroughEndOfInput() }
                g.addTask { try? await Task.sleep(for: .milliseconds(450)) }
                feed.finish()
                await g.next(); g.cancelAll()
            }
        }
        let said = text; done = ""; live = ""
        await recycle()
        if keep { onFinal?(said) }
    }

    private func stopMic() { Log.write("mic", ["on": false]); listening = false; onLevel?(0); feed.open = false; engine.inputNode.removeTap(onBus: 0); engine.stop() }

    /// A fresh analyzer, so the tail of one sentence never shows up in the next.
    private func recycle() async {
        results?.cancel(); feed.finish()
        if let a = analyzer { analyzer = nil; Task.detached { await a.cancelAndFinishNow() } }
        ready = Task { await self.build() }
        if listening { _ = await ready?.value }
    }

    /// For tests: a sound file in place of the microphone.
    func transcribe(file: URL, deliver: Bool = false) async throws -> String {
        prepare(); guard await ready?.value == true else { throw Oops("speech unavailable") }
        feed.open = true; listening = true; done = ""; live = ""
        let f = try AVAudioFile(forReading: file)
        while f.framePosition < f.length {
            let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 4096)!
            try f.read(into: b); feed.push(b)
            try await Task.sleep(for: .seconds(Double(b.frameLength) / f.processingFormat.sampleRate))
        }
        var said = ""; let old = onFinal; onFinal = { said = $0; if deliver { old?($0) } }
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
        func push(_ b: AVAudioPCMBuffer) {
            lock.lock(); defer { lock.unlock() }
            guard isOpen, b.frameLength > 0 else { return }
            guard let cont, let target else { if early.count < 200, let c = b.copy() as? AVAudioPCMBuffer { early.append(c) }; return }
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
    private(set) var last = ""
    var talking: Bool { synth.isSpeaking }
    func say(_ s: String) { guard !s.isEmpty else { return }; last = s; let u = AVSpeechUtterance(string: s); u.rate = 0.54; synth.speak(u); quietAt = ProcessInfo.processInfo.systemUptime + Double(s.count) / 15 }
    /// Speaking now, or so recently that the recogniser is still catching up.
    var recently: Bool { if synth.isSpeaking { quietAt = ProcessInfo.processInfo.systemUptime }; return ProcessInfo.processInfo.systemUptime - quietAt < 1.8 }
    private var quietAt = -10.0
    func hush() { synth.stopSpeaking(at: .immediate) }
}
