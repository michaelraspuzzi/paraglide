import AppKit
import AVFoundation
import Carbon.HIToolbox
import SwiftUI
import ParaglideCore

extension Agent { func clearReply() { setReply("") } }

@MainActor
final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let agent = Agent()
    private var aboutWatch: Task<Void, Never>?
    let setup = Setup()
    var bar: BarController!, hotDown = 0.0, held = false

    func applicationDidFinishLaunching(_ n: Notification) {
        bar = BarController(agent: agent)
        Doctor.watchForFreezes()
        let trouble = Doctor.checkLastRun()
        Dock.watch(); menu(); hotkey(); watchUser()
        agent.needsSetup = { [weak self] in self?.permissions() }
        setup.claudeReady = { [weak self] in if let a = self?.agent, [.starting, .problem].contains(a.state) { a.start() } }
        setup.finished = { [weak self] in
            guard let self else { return }
            self.bar.held = false; self.bar.open()
            if self.agent.state == .idle, self.agent.reply.isEmpty { self.agent.setReply("You’re all set. Tell me what to do, or try “What’s on my screen?”") }
        }
        let fresh = Setup.needed && (Setup.pretend || CommandLine.arguments.contains("--setup") || !CommandLine.arguments.contains("--stdin"))
        if fresh { permissions() } else { agent.start() }
        if let trouble { agent.setReply(trouble + " Right-click the Dock icon > Last problem to see what happened.") }
        if CommandLine.arguments.contains("--stdin") { readStdin() }
        Log.write("launched", ["version": "0.23"])
        // Opened by hand: show it is here.
        if !Log.echo, !fresh { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in Dock.giveBack { self?.bar.open() } } }
    }

    // MARK: Hotkey: tap ⌃Space for the bar, hold to talk

    private func hotkey() {
        var ref: EventHotKeyRef?
        // Asked for exclusively, or macOS says yes and then sends the keys to the other app.
        let tries = [("⌃Space", controlKey), ("⌃⌥Space", controlKey | optionKey)]
        let got = tries.first { RegisterEventHotKey(UInt32(kVK_Space), UInt32($0.1), EventHotKeyID(signature: 0x474C4944, id: 1), GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &ref) == noErr }
        BarModel.shortcut = got?.0 ?? ""
        Log.write("shortcut", ["is": got?.0 ?? "none"])
        var specs = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)), EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
        InstallEventHandler(GetApplicationEventTarget(), { _, e, me in
            let down = GetEventKind(e) == UInt32(kEventHotKeyPressed), app = Unmanaged<App>.fromOpaque(me!).takeUnretainedValue()
            MainActor.assumeIsolated { app.hot(down) }
            return noErr
        }, 2, &specs, Unmanaged.passUnretained(self).toOpaque(), nil)
    }

    func hot(_ down: Bool) {
        if setup.running { if down { setup.start() }; return }
        if down {
            hotDown = Eyes.now; held = false
            // Start listening right away so the first word is not cut off; a quick tap throws it out.
            if AVCaptureDevice.authorizationStatus(for: .audio) == .authorized, !agent.micOn { agent.talk(true); held = true }
        } else {
            let long = Eyes.now - hotDown > 0.3
            if held { agent.talk(false, keep: long) } else if long, !agent.micOn { AVCaptureDevice.requestAccess(for: .audio) { _ in } }
            if !long { bar.toggle() }
            Log.write("hotkey", ["held": long, "open": bar.isOpen])
        }
    }

    // MARK: Notice the user

    private func watchUser() {
        Gate.shared.onVerdict = { [weak self] v in MainActor.assumeIsolated { switch v { case .stop: self?.agent.halt("Stopped"); case .pause(let why): self?.agent.giveWay(why) } } }
        // Until Accessibility is on.
        if !Gate.shared.start() { DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.watchUser() } }
    }

    // MARK: Menu

    private func menu() {
        NSApp.applicationIconImage = AppIcon.image(home: true)
        bar.icon = { Dock.spot() }
        bar.setHome = { NSApp.applicationIconImage = AppIcon.image(home: $0) }
        // The menus at the top of the screen, shown while Paraglide itself is in front. Edit makes ⌘C and ⌘V work in the bar.
        let main = NSMenu(), own = NSMenuItem(), edit = NSMenuItem(), e = NSMenu(title: "Edit")
        for (t, a, k) in [("Undo", "undo:", "z"), ("Cut", "cut:", "x"), ("Copy", "copy:", "c"), ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a")] { e.addItem(withTitle: t, action: Selector((a)), keyEquivalent: k) }
        let o = NSMenu(); o.delegate = self; o.autoenablesItems = false; own.submenu = o; edit.submenu = e
        main.addItem(own); main.addItem(edit); NSApp.mainMenu = main
    }

    /// Right-click on the Dock icon.
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? { let m = NSMenu(); m.autoenablesItems = false; menuNeedsUpdate(m); return m }

    /// Click on the Dock icon. The app that was in front stays in front, since that is what the user wants help with.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        // `open` in Terminal and Finder arrive here as well, and should never send it home.
        if setup.running { setup.start(); return false }
        let onIcon = Dock.spot().map { hypot($0.x - NSEvent.mouseLocation.x, $0.y - NSEvent.mouseLocation.y) < 70 } ?? false
        Dock.giveBack { [weak self] in onIcon ? self?.bar.tapIcon() : self?.bar.open() }; return false
    }

    func menuNeedsUpdate(_ m: NSMenu) {
        m.removeAllItems()
        func add(_ t: String, _ s: Selector?, on: Bool = false, rep: Any? = nil) { let i = NSMenuItem(title: t, action: s, keyEquivalent: ""); i.target = self; i.state = on ? .on : .off; i.representedObject = rep; m.addItem(i) }
        add("Claude plan: \(Int(agent.usage * 100))% of 5-hour limit used", nil)
        m.addItem(.separator())
        for (n, id) in [("Haiku 5.5: lightest on your limit", "claude-haiku-5-5"), ("Sonnet 5.6: default", "claude-sonnet-5-6"), ("Opus 5.6: hardest tasks", "claude-opus-5-6")] { add(n, #selector(pick(_:)), on: agent.model == id, rep: id) }
        m.addItem(.separator())
        add("Open bar" + (BarModel.shortcut.isEmpty ? "" : "   (\(BarModel.shortcut))"), #selector(openBar))
        m.addItem(.separator())
        add("Ask before sending, buying, deleting", #selector(toggleAsk), on: agent.askFirst)
        add("Start thinking while I type", #selector(toggleHeadStart), on: agent.headStart)
        add("Carry on after I step in", #selector(toggleCarryOn), on: agent.carryOn)
        add("Speak replies", #selector(toggleSpeak), on: agent.speak)
        add("About me…", #selector(aboutMe))
        add("Clear history", #selector(clear))
        add("Permissions…", #selector(permissions))
        if Doctor.newest != nil { add("Last problem…", #selector(problem)) }
        // The Dock adds its own Quit.
        if m === NSApp.mainMenu?.items.first?.submenu { m.addItem(.separator()); add("Quit Paraglide", #selector(quit)); m.items.last?.keyEquivalent = "q" }
    }
    @objc func pick(_ i: NSMenuItem) { agent.model = i.representedObject as! String }
    @objc func toggleAsk() { agent.askFirst.toggle() }
    @objc func toggleCarryOn() { agent.carryOn.toggle() }
    @objc func toggleHeadStart() { agent.headStart.toggle() }
    @objc func toggleSpeak() { agent.speak.toggle() }
    @objc func openBar() { bar.open() }
    @objc func clear() { agent.forget() }
    /// Opens the file in TextEdit and reads it again once it has been saved.
    @objc func aboutMe() {
        _ = About.text()
        NSWorkspace.shared.open([About.url], withApplicationAt: URL(fileURLWithPath: "/System/Applications/TextEdit.app"), configuration: NSWorkspace.OpenConfiguration())
        func saved() -> Date? { try? FileManager.default.attributesOfItem(atPath: About.url.path)[.modificationDate] as? Date }
        aboutWatch?.cancel(); var last = saved()
        aboutWatch = Task { [weak self] in for _ in 0..<900 { try? await Task.sleep(for: .seconds(2)); if Task.isCancelled { return }; let now = saved(); if now != last { last = now; self?.agent.reread() } } }
    }
    @objc func problem() { if let u = Doctor.newest { NSWorkspace.shared.open([u], withApplicationAt: URL(fileURLWithPath: "/System/Applications/TextEdit.app"), configuration: NSWorkspace.OpenConfiguration()) } }
    @objc func quit() { Doctor.leaving("its menu"); NSApp.terminate(nil) }
    @objc func permissions() {
        // Asked for from the menu with everything on: just say so.
        if !Setup.needed, AVCaptureDevice.authorizationStatus(for: .audio) == .authorized { bar.open(); return agent.setReply("Everything is on: clicking and typing, the microphone, and seeing the screen.") }
        if !Setup.needed { UserDefaults.standard.set(false, forKey: "voiceSkipped") }
        bar.goHome(); bar.held = true; setup.start()
    }

    func applicationWillTerminate(_ n: Notification) {
        // Who asked: the Dock, or macOS after a permission change.
        if let p = NSAppleEventManager.shared().currentAppleEvent?.attributeDescriptor(forKeyword: AEKeyword(keySenderPIDAttr))?.int32Value, p != getpid() { Doctor.leaving(NSRunningApplication(processIdentifier: p)?.localizedName ?? "process \(p)") }
        Doctor.ended()
        agent.shutDown()
    }

    /// Development only: one line in = one message from the user. `!stop`, `!yes`, `!no`, `!quit`, `!hear file`.
    private func readStdin() {
        Thread.detachNewThread {
            while let l = readLine() {
                DispatchQueue.main.async { MainActor.assumeIsolated {
                    switch l {
                    case "!yes": self.agent.answer(true)
                    case "!no": self.agent.answer(false)
                    case "!quit": NSApp.terminate(nil)
                    case "!pause": self.agent.pause("test")
                    case "!resume": self.agent.resume()
                    case _ where l.hasPrefix("!draft "): self.agent.thinkAhead(String(l.dropFirst(7)))
                    case "!where": Log.write("where", self.bar.facts)
                    case "!stick": self.agent.stick = true
                    case "!clear": self.agent.forget()
                    case "!key": self.bar.open()
                    case "!setup": Log.write("where", self.setup.facts)
                    case "!act": self.setup.act()
                    case _ where l.hasPrefix("!grant "): self.setup.grant(String(l.dropFirst(7)))
                    case "!next": self.agent.doNext()
                    case "!demo": self.agent.demo()
                    case "!x": self.bar.close()
                    case _ where l.hasPrefix("!look "): self.agent.pose(String(l.dropFirst(6)))
                    case "!crash": let a: [Int] = []; print(a[l.count])
                    case "!memory": print(UnsafePointer<Int>(bitPattern: 8 + l.count)!.pointee)
                    case "!throw": NSException(name: .init("Test"), reason: "on purpose").raise()
                    case "!freeze": sleep(7)
                    case "!open": self.bar.open()
                    case "!dock": Log.write("dock", ["icon": self.bar.icon().map { "\($0)" } ?? "none", "front": NSWorkspace.shared.frontmostApplication?.localizedName ?? ""])
                    case "!click": _ = self.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
                    case "!reveal": self.bar.reveal()
                    case "!home": self.bar.goHome()
                    case "!close": self.bar.dismiss()
                    case _ where l.hasPrefix("!hear "):
                        Task { let t0 = Eyes.now; let s = (try? await self.agent.voice.transcribe(file: URL(fileURLWithPath: String(l.dropFirst(6))))) ?? "?"; Log.write("transcript", ["text": s, "s": Eyes.now - t0]) }
                    case _ where l.hasPrefix("!hands "): Task { _ = try? await self.agent.voice.transcribe(file: URL(fileURLWithPath: String(l.dropFirst(7))), hands: true) }
                    case _ where l.hasPrefix("!say "): Task { _ = try? await self.agent.voice.transcribe(file: URL(fileURLWithPath: String(l.dropFirst(5))), deliver: true) }
                    default: self.agent.submit(l)
                    }
                } }
            }
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }
}

// A fresh copy, asked only whether it may see the screen. See `Probe`.
if CommandLine.arguments.contains(Probe.flag) { exit(CGPreflightScreenCaptureAccess() ? 10 : 11) }
if let i = CommandLine.arguments.firstIndex(of: "--setup-sheet") { MainActor.assumeIsolated { setupSheet(to: CommandLine.arguments[i + 1]) }; exit(0) }
if let i = CommandLine.arguments.firstIndex(of: "--iconset") { MainActor.assumeIsolated { AppIcon.iconset(to: CommandLine.arguments[i + 1]) }; exit(0) }
if let i = CommandLine.arguments.firstIndex(of: "--sheet") { MainActor.assumeIsolated { gliderSheet(to: CommandLine.arguments[i + 1]) }; exit(0) }
Doctor.start()
let app = NSApplication.shared
let delegate = MainActor.assumeIsolated { App() }
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
