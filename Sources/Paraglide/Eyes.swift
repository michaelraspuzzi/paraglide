import AppKit
import ScreenCaptureKit
import Vision
import ParaglideCore

/// A live capture stream, so the newest frame is already here when it is needed. ScreenCaptureKit
/// only delivers a frame when pixels change, which also tells us when the screen has settled.
final class Eyes: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    struct Shot { let jpeg: Data; let size: CGSize; let bounds: CGRect; let changeCount: Int }
    private let lock = NSLock(), queue = DispatchQueue(label: "paraglide.eyes", qos: .userInteractive)
    private let ci = CIContext(options: [.cacheIntermediates: false])
    private var stream: SCStream?
    private var pixels: CVPixelBuffer?
    private var bounds = CGRect.zero, size = CGSize.zero, display: CGDirectDisplayID = 0
    private var changes = 0, lastChange = 0.0, last: [UInt8] = [], base: [UInt8] = []
    private(set) var running = false

    static var now: Double { ProcessInfo.processInfo.systemUptime }

    /// The display the pointer is on.
    static func target() -> CGDirectDisplayID {
        var id = CGMainDisplayID(), n: UInt32 = 0
        CGGetDisplaysWithPoint(CGEvent(source: nil)?.location ?? .zero, 1, &id, &n)
        return n > 0 ? id : CGMainDisplayID()
    }

    func start() async throws {
        let id = Self.target()
        if running, id == display { return }
        await stop()
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let d = content.displays.first(where: { $0.displayID == id }) else { throw Oops("No display to look at") }
        let hide = content.applications.filter { $0.processID == getpid() || Guarded.hidden.contains($0.bundleIdentifier) }
        let filter = SCContentFilter(display: d, excludingApplications: hide, exceptingWindows: [])
        let b = CGDisplayBounds(id), k = min(1, (max(b.width, b.height) > 1800 ? 1568 : 1280) / max(b.width, b.height))
        let c = SCStreamConfiguration()
        c.width = Int(b.width * k); c.height = Int(b.height * k)
        c.minimumFrameInterval = CMTime(value: 1, timescale: 30); c.queueDepth = 4; c.showsCursor = false
        c.pixelFormat = kCVPixelFormatType_32BGRA
        lock.withLock { bounds = b; size = CGSize(width: c.width, height: c.height); display = id; pixels = nil; last = []; base = [] }
        let s = SCStream(filter: filter, configuration: c, delegate: self)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await s.startCapture()
        stream = s; running = true
        for _ in 0..<60 where lock.withLock({ pixels == nil }) { try await Task.sleep(for: .milliseconds(10)) }
    }

    func stop() async {
        running = false
        if let s = stream { stream = nil; try? await s.stopCapture() }
        lock.withLock { pixels = nil }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) { running = false; self.stream = nil; lock.withLock { pixels = nil; last = []; base = [] }; Log.write("stream_stopped", ["why": error.localizedDescription]) }

    func stream(_ stream: SCStream, didOutputSampleBuffer b: CMSampleBuffer, of type: SCStreamOutputType) {
        guard let info = (CMSampleBufferGetSampleAttachmentsArray(b, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              (info[.status] as? Int).flatMap(SCFrameStatus.init(rawValue:)) == .complete, let px = b.imageBuffer else { return }
        // Compare thumbnails, not the dirty rects: those also report Paraglide's own cursor, which is not in the picture.
        let g = Self.grid(px)
        lock.withLock {
            pixels = px
            if last.count == g.count, Self.diff(last, g) >= 3 { changes += 1; lastChange = Self.now }
            last = g
            if base.isEmpty { base = g }
        }
    }

    private static let cols = 64, rows = 40
    /// Average green per cell from a sparse sample: about 0.1 ms.
    private static func grid(_ px: CVPixelBuffer) -> [UInt8] {
        CVPixelBufferLockBaseAddress(px, .readOnly); defer { CVPixelBufferUnlockBaseAddress(px, .readOnly) }
        guard let raw = CVPixelBufferGetBaseAddress(px)?.assumingMemoryBound(to: UInt8.self) else { return [] }
        let w = CVPixelBufferGetWidth(px), h = CVPixelBufferGetHeight(px), stride = CVPixelBufferGetBytesPerRow(px)
        var out = [UInt8](repeating: 0, count: cols * rows)
        for r in 0..<rows { for c in 0..<cols {
            var sum = 0
            for j in 0..<6 { for i in 0..<6 { sum += Int(raw[(r * h / rows + j * h / rows / 6) * stride + (c * w / cols + i * w / cols / 6) * 4 + 1]) } }
            out[r * cols + c] = UInt8(sum / 36)
        } }
        return out
    }
    private static func diff(_ a: [UInt8], _ b: [UInt8]) -> Int { var n = 0; for i in 0..<min(a.count, b.count) where abs(Int(a[i]) - Int(b[i])) > 5 { n += 1 }; return n }

    /// Fraction of the screen that differs from when `mark()` was called.
    func mark() { lock.withLock { base = last; lastChange = 0 } }
    var redrawn: Double { lock.withLock { Double(Self.diff(base, last)) / Double(max(1, last.count)) } }
    private var stillFor: Double { lock.withLock { lastChange == 0 ? .infinity : Self.now - lastChange } }

    /// Waits for the screen to react and calm down, but never long: the model can ask to `wait`.
    func settle(react: Double, quiet: Double, limit: Double) async throws {
        let t0 = Self.now
        while true {
            let t = Self.now - t0, still = stillFor
            if t >= limit || (still.isFinite && still >= quiet) || (!still.isFinite && t >= react) { return }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    /// Text read off the newest frame, on this Mac. For apps and pages that tell Accessibility nothing.
    func read() async -> [(text: String, center: CGPoint)] {
        let (px, b) = lock.withLock { (pixels, bounds) }
        guard let px else { return [] }
        nonisolated(unsafe) let image = px
        return await Task.detached(priority: .userInitiated) {
            let r = VNRecognizeTextRequest(); r.recognitionLevel = .accurate; r.usesLanguageCorrection = false
            try? VNImageRequestHandler(cvPixelBuffer: image).perform([r])
            return (r.results ?? []).compactMap { o in o.topCandidates(1).first.map { ($0.string, CGPoint(x: b.minX + o.boundingBox.midX * b.width, y: b.minY + (1 - o.boundingBox.midY) * b.height)) } }
        }.value
    }

    func shot() -> Shot? {
        let (px, b, s, n) = lock.withLock { (pixels, bounds, size, changes) }
        guard let px, let data = ci.jpegRepresentation(of: CIImage(cvPixelBuffer: px), colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                      options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.72]) else { return nil }
        return Shot(jpeg: data, size: s, bounds: b, changeCount: n)
    }
}

/// What Accessibility knows. Pixels lead; this names, snaps and guards.
enum AX {
    struct Hit: Sendable { var role = "", label = "", frame = CGRect.zero, secure = false }
    struct Context: Sendable { var app = "", bundle: String?, window = "", focus = "", secure = false, value: String?, writing = false }
    private static let ready: Void = { _ = AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.15) }()

    private static func get<T>(_ e: AXUIElement, _ n: String) -> T? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, n as CFString, &v) == .success ? v as? T : nil
    }
    private static func text(_ e: AXUIElement) -> String {
        for n in [kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute, kAXHelpAttribute] {
            if let s: String = get(e, n), !s.trimmingCharacters(in: .whitespaces).isEmpty { return String(s.prefix(80)) }
        }
        if let r: String = get(e, kAXRoleAttribute), r == "AXStaticText", let s: String = get(e, kAXValueAttribute) { return String(s.prefix(80)) }
        return ""
    }
    private static func frame(_ e: AXUIElement) -> CGRect {
        var p = CGPoint.zero, s = CGSize.zero
        if let v: AXValue = get(e, kAXPositionAttribute) { AXValueGetValue(v, .cgPoint, &p) }
        if let v: AXValue = get(e, kAXSizeAttribute) { AXValueGetValue(v, .cgSize, &s) }
        return CGRect(origin: p, size: s)
    }

    static let buttons = Risk.buttons

    /// The control under a point. Asks the app that owns the topmost window there, not our overlay.
    static func hit(_ p: CGPoint) async -> Hit? {
        await Task.detached(priority: .userInitiated) {
            _ = ready
            guard let pid = owner(p) else { return nil }
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.12)
            wake(app, pid)
            var found: AXUIElement?
            guard AXUIElementCopyElementAtPosition(app, Float(p.x), Float(p.y), &found) == .success, var e = found else { return nil }
            var h = Hit(role: get(e, kAXRoleAttribute) ?? "", label: text(e), frame: frame(e), secure: (get(e, kAXSubroleAttribute) as String?) == "AXSecureTextField")
            // Text inside a button: the button is what gets pressed.
            for _ in 0..<3 where !buttons.contains(h.role) && !h.role.hasPrefix("AXText") {
                guard let up: AXUIElement = get(e, kAXParentAttribute), let r: String = get(up, kAXRoleAttribute), !["AXWindow", "AXWebArea", "AXGroup"].contains(r) else { break }
                e = up
                if buttons.contains(r) { h = Hit(role: r, label: text(up).isEmpty ? h.label : text(up), frame: frame(up)); break }
            }
            return h
        }.value
    }

    private static let woken = NSLock()
    nonisolated(unsafe) private static var awake: Set<pid_t> = []
    /// Chrome and Electron only build their accessibility tree when asked. Without it web buttons have no names.
    private static func wake(_ app: AXUIElement, _ pid: pid_t) {
        guard woken.withLock({ awake.insert(pid).inserted }) else { return }
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        if let id = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier, ["com.google.Chrome", "com.microsoft.edgemac", "com.brave.Browser", "company.thebrowser.Browser"].contains(id) {
            AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        }
    }

    /// Some app has a menu open.
    static func menuOpen() -> Bool {
        (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []).contains { $0[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(.popUpMenuWindow)) && $0[kCGWindowOwnerPID as String] as? pid_t != getpid() }
    }
    static func owner(_ p: CGPoint) -> pid_t? {
        var n: UInt32 = 0, ids = [CGDirectDisplayID](repeating: 0, count: 8); CGGetActiveDisplayList(8, &ids, &n)
        let screens = ids.prefix(Int(n)).map { CGDisplayBounds($0) }
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for w in list {
            guard let pid = w[kCGWindowOwnerPID as String] as? pid_t, pid != getpid(), (w[kCGWindowAlpha as String] as? Double ?? 1) > 0.05,
                  let b = w[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: b), r.contains(p) else { continue }
            if let o = w[kCGWindowOwnerName as String] as? String, o == "Window Server" { continue }
            // A see-through layer over the whole screen, like the ones other assistants and screen tools draw on. Clicks fall through it.
            if (w[kCGWindowLayer as String] as? Int ?? 0) > 0, screens.contains(where: { r.width >= $0.width * 0.95 && r.height >= $0.height * 0.9 }) { continue }
            return pid
        }
        return NSWorkspace.shared.frontmostApplication?.processIdentifier
    }

    struct Found: Sendable { var exact = false; var label = "", role = "", frame = CGRect.zero }
    /// Walks the front window, looking for a control by name (`press`) or for any text (`expect`).
    static func search(_ want: String, text: Bool) async -> Found? {
        guard let pid = await MainActor.run(body: { NSWorkspace.shared.frontmostApplication?.processIdentifier }) else { return nil }
        return await Task.detached(priority: .userInitiated) {
            _ = ready
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.12)
            wake(app, pid)
            guard let win: AXUIElement = get(app, kAXFocusedWindowAttribute) ?? get(app, kAXMainWindowAttribute) else { return nil }
            let area = frame(win).insetBy(dx: -4, dy: -4), names = [kAXRoleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute, kAXValueAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute, kAXSubroleAttribute] as CFArray
            var queue = [win], next = 0, best: (Int, Found)?, deadline = ProcessInfo.processInfo.systemUptime + 0.35
            while next < queue.count, next < 3000, ProcessInfo.processInfo.systemUptime < deadline {
                let e = queue[next]; next += 1
                var raw: CFArray?
                guard AXUIElementCopyMultipleAttributeValues(e, names, AXCopyMultipleAttributeOptions(), &raw) == .success, let v = raw as? [AnyObject], v.count == 9 else { continue }
                queue += (v[7] as? [AnyObject] ?? []).prefix(400).filter { CFGetTypeID($0) == AXUIElementGetTypeID() }.map { $0 as! AXUIElement }
                let role = v[0] as? String ?? "", secure = v[8] as? String == "AXSecureTextField"
                var labels = [v[1], v[2], v[3]].compactMap { $0 as? String }.filter { !$0.isEmpty }
                if text || role == "AXStaticText", !secure, let s = v[4] as? String { labels.append(String(s.suffix(4000))) }
                if text { if let hit = labels.first(where: { Names.contains($0, want) }) { return Found(label: hit, role: role) }; continue }
                guard buttons.contains(role) || role.hasPrefix("AXText") || role == "AXComboBox" || role == "AXSearchField" || role == "AXStaticText" || role == "AXCell" || role == "AXRow" else { continue }
                var p = CGPoint.zero, z = CGSize.zero
                guard CFGetTypeID(v[5]) == AXValueGetTypeID(), CFGetTypeID(v[6]) == AXValueGetTypeID() else { continue }
                AXValueGetValue(v[5] as! AXValue, .cgPoint, &p); AXValueGetValue(v[6] as! AXValue, .cgSize, &z)
                let f = CGRect(origin: p, size: z)
                guard z.width > 3, z.height > 3, area.contains(CGPoint(x: f.midX, y: f.midY)) else { continue }
                for l in labels {
                    let n = Names.score(l, want) * 2 - (buttons.contains(role) || role != "AXStaticText" ? 0 : 1)
                    if n > 2, n > best?.0 ?? 0 { best = (n, Found(exact: n > 4, label: String(l.prefix(80)), role: role, frame: f)); if n == 6 { return best!.1 }; deadline = min(deadline, ProcessInfo.processInfo.systemUptime + 0.15) }
                }
            }
            return best?.1
        }.value
    }

    /// Where the next key would land. `address`: what is in the browser's own address bar, if that has the keyboard.
    static func spot(web: Bool) async -> (focus: Focus, address: String?) {
        guard let pid = await MainActor.run(body: { NSWorkspace.shared.frontmostApplication?.processIdentifier }) else { return (Focus(), nil) }
        return await Task.detached(priority: .userInitiated) {
            _ = ready
            var f = Focus()
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.12)
            wake(app, pid)
            if let w: AXUIElement = get(app, kAXFocusedWindowAttribute) {
                let sheets = (get(w, kAXChildrenAttribute) as [AXUIElement]? ?? []).prefix(40).filter { (get($0, kAXRoleAttribute) as String?) == "AXSheet" }
                for e in sheets + [w] { if let b: AXUIElement = get(e, kAXDefaultButtonAttribute) { f.defaultButton = text(b); break } }
            }
            guard let e: AXUIElement = get(app, kAXFocusedUIElementAttribute) else { return (f, nil) }
            f.role = get(e, kAXRoleAttribute) ?? ""; f.label = text(e)
            f.search = (get(e, kAXSubroleAttribute) as String?) == "AXSearchField"
            let value: String? = (get(e, kAXSubroleAttribute) as String?) == "AXSecureTextField" ? nil : get(e, kAXValueAttribute)
            f.written = !(value ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            guard web else { return (f, nil) }
            // Up to the page it is in. The outermost one is the address the user sees; none at all means the browser's own bar.
            var up: AXUIElement? = e, inPage = false, top = false
            for _ in 0..<150 {
                guard let x = up, let r: String = get(x, kAXRoleAttribute) else { break }
                if r == "AXWebArea" { inPage = true; if let u: URL = get(x, kAXURLAttribute) { f.host = u.host?.lowercased() ?? "" } }
                if r == "AXWindow" { top = true; break }
                up = get(x, kAXParentAttribute)
            }
            if top, !inPage, f.role == "AXTextField" || f.role == "AXComboBox" { f.search = true; return (f, value ?? "") }
            return (f, nil)
        }.value
    }

    static func context() async -> Context {
        let front = await MainActor.run { NSWorkspace.shared.frontmostApplication }
        guard let front else { return Context() }
        let pid = front.processIdentifier, name = front.localizedName ?? "", bundle = front.bundleIdentifier
        return await Task.detached(priority: .userInitiated) {
            _ = ready
            var c = Context(app: name, bundle: bundle)
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.12)
            wake(app, pid)
            if let w: AXUIElement = get(app, kAXFocusedWindowAttribute) { c.window = String((get(w, kAXTitleAttribute) ?? "").prefix(90)) }
            if let f: AXUIElement = get(app, kAXFocusedUIElementAttribute) {
                let role: String = get(f, kAXRoleAttribute) ?? ""
                c.secure = (get(f, kAXSubroleAttribute) as String?) == "AXSecureTextField"
                c.focus = [role.replacingOccurrences(of: "AX", with: ""), text(f)].filter { !$0.isEmpty }.joined(separator: " ")
                if !c.secure, role.hasPrefix("AXText") || role == "AXComboBox", let v: String = get(f, kAXValueAttribute) { c.value = String(v.suffix(120)) }
                // Something written in a message box. An address or search field holds text too, but no letter.
                if role == "AXTextArea", let v = c.value, !v.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { c.writing = true }
            }
            return c
        }.value
    }
}
