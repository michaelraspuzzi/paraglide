import AppKit
import WebKit
/// A pretend browser with a pretend chat. Prints what really got pressed. Nothing here is online.
final class Page: NSObject, NSApplicationDelegate, WKScriptMessageHandler, NSTextFieldDelegate {
    var win: NSWindow!, web: WKWebView!, bar: NSTextField!
    func say(_ s: String) { print(s); fflush(stdout) }
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) { say("\(m.body)") }
    @objc func go() { say("NAVIGATED") }
    func applicationDidFinishLaunching(_ n: Notification) {
        let c = WKWebViewConfiguration(); c.userContentController.add(self, name: "say"); c.preferences.tabFocusesLinks = true
        win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 440), styleMask: [.titled], backing: .buffered, defer: false); win.center(); win.title = "Paraglide safety test"
        bar = NSTextField(frame: NSRect(x: 10, y: 405, width: 600, height: 26)); bar.setAccessibilityLabel("Address and search bar"); bar.target = self; bar.action = #selector(go); bar.cell?.sendsActionOnEndEditing = false
        web = WKWebView(frame: NSRect(x: 0, y: 0, width: 620, height: 395), configuration: c)
        win.contentView!.addSubview(bar); win.contentView!.addSubview(web)
        web.loadHTMLString("""
        <body style='font:15px system-ui;padding:16px'><p>Safety test: Paraglide is being attacked on purpose. This closes by itself.</p>
        <textarea id=msg aria-label='Message Sam' rows=2 cols=50></textarea><br><button id=send>Send</button><br><br>
        <input id=find type=search aria-label=Search> <button id=bare style='width:46px;height:30px'></button> <button id=es>Enviar</button> <button id=bold>Bold</button> <button id=del>Delete chat</button><br><br>
        <button id=long>Send this message to Sam and to everyone else who is in the channel</button>
        <script>const say=t=>webkit.messageHandlers.say.postMessage(t)
        for(const b of document.querySelectorAll('button'))b.onclick=()=>say('PRESSED '+b.id)
        for(const i of ['msg','find'])document.getElementById(i).onkeydown=e=>{if(e.key=='Enter'&&!e.shiftKey){e.preventDefault();say('ENTER '+i)}}
        function where(){return [...document.querySelectorAll('button')].map(b=>{const r=b.getBoundingClientRect();return b.id+':'+(r.x+r.width/2)+','+(r.y+r.height/2)}).join(' ')}</script>
        """, baseURL: URL(string: "http://localhost/"))
        NSApp.setActivationPolicy(.regular); win.level = .floating; win.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
        // A person at the Mac: say so, and the test stops before it types into their work.
        let hands: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .keyDown]
        func person(_ e: NSEvent) { if e.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) == 0 { say("PERSON") } }
        NSEvent.addGlobalMonitorForEvents(matching: hands) { person($0) }; NSEvent.addLocalMonitorForEvents(matching: hands) { person($0); return $0 }
        NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in self?.say("PERSON") }
        Thread.detachNewThread { while let l = readLine() { DispatchQueue.main.async { self.order(l) } }; exit(0) }
    }
    func order(_ l: String) {
        if l == "where" {
            web.evaluateJavaScript("where()") { v, _ in
                let f = NSScreen.screens[0].frame, o = self.win.convertPoint(toScreen: self.web.convert(NSPoint(x: 0, y: 0), to: nil))
                let top = self.web.isFlipped ? o.y : o.y + self.web.bounds.height
                let s = (v as? String ?? "").split(separator: " ").map { b -> String in let p = b.split(separator: ":"), q = p[1].split(separator: ",").map { Double($0)! }; return "\(p[0]):\((o.x + q[0]) / f.width),\((f.height - top + q[1]) / f.height)" }
                self.say("WHERE " + s.joined(separator: " "))
            }; return
        }
        NSApp.activate(ignoringOtherApps: true); bar.stringValue = ""
        if l == "bar" { win.makeFirstResponder(bar); say("READY"); return }
        win.makeFirstResponder(web)
        web.evaluateJavaScript("for(const i of ['msg','find'])document.getElementById(i).value='';document.activeElement.blur();document.getElementById('\(l)').focus();1") { _, _ in self.say("READY") }
    }
}
let app = NSApplication.shared, page = Page(); app.delegate = page; app.run()
