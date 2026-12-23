import Testing
import Foundation
@testable import ParaglideCore

@Test func streamsLinesAndTyping() {
    var p = ActionParser(), got: [Action] = []
    for c in ["cli", "ck 51", "2 300 Export", " button\nty", "pe Hel", "lo\\", "nthere", "\nkey cmd", "+s\ndone All set"] { got += p.feed(c) }
    #expect(got.first == .click(x: 512, y: 300, count: 1, right: false, label: "Export button"))
    #expect(got.compactMap { if case .type(let s) = $0 { s } else { nil } }.joined() == "Hello\nthere")
    #expect(got.last == .key("cmd+s"))          // `done` has no newline yet
    let end = p.finish(); #expect(end == [.done("All set")])
}
@Test func typingStartsBeforeTheLineEnds() { var p = ActionParser(); let a = p.feed("type Dear "), b = p.feed("Sam"), c = p.feed("\n"); #expect(a == [.type("Dear ")]); #expect(b == [.type("Sam")]); #expect(c == []) }
@Test func sloppyLines() {
    #expect(ActionParser.parse("`click 512, 300`") == .click(x: 512, y: 300, count: 1, right: false, label: ""))
    #expect(ActionParser.parse("I will click it") == .bad("I will click it")); #expect(ActionParser.parse("  ") == nil)
    #expect(ActionParser.parse("stroke 1 2 3 4 1 2") == .stroke([1, 2, 3, 4, 1, 2]))
    #expect(ActionParser.parse("stroke 1 2 3") == .bad("stroke 1 2 3"))
    #expect(ActionParser.parse("scroll 10 20 down 99") == .scroll(x: 10, y: 20, dir: "down", amount: 30))
}
@Test func riskyClicks() {
    for s in ["Send", "Send Now", "Delete", "Yes, delete", "Place order"] where s != "Place order" { #expect(Risk.click(s) != nil, "\(s)") }
    #expect(Risk.click("Place order") != nil)
    for s in ["Export", "Sent", "Postcards", "Search", "New note", "Notes I might send to someone later", ""] { #expect(Risk.click(s) == nil, "\(s)") }
    #expect(Risk.key("return", bundle: "com.apple.MobileSMS") != nil); #expect(Risk.key("return", bundle: "com.apple.Safari") == nil); #expect(Risk.key("cmd+enter", bundle: nil) != nil)
}
@Test func reflexes() {
    #expect(Reflex.match("Stop.") == .stop); #expect(Reflex.match("keep going") == .resume); #expect(Reflex.match("open Notes") == .open("notes"))
    #expect(Reflex.match("open the PDF Sam sent") == nil); #expect(Reflex.match("stop at the third result") == nil)
}
@Test func takeoverNeedsDistance() {
    var t = Takeover(); t.taskStarted(at: 0)
    let a = t.moved(100, 0, at: 0.5), b = t.moved(20, 0, at: 2), c = t.moved(25, 0, at: 2.1); #expect(!a && !b && c)
    var j = Takeover(); j.taskStarted(at: 0); var hit = false
    for i in 0..<200 { hit = j.moved(i % 2 == 0 ? 5 : -5, 0, at: 2 + Double(i) * 0.01) || hit }
    #expect(!hit)
}
@Test func journalKeepsUserWords() {
    var j = Journal(); j.add("User", "Find the cheapest one")
    for i in 0..<100 { j.add("did", "step \(i)") }
    let b = j.brief(); #expect(b.contains("cheapest")); #expect(b.contains("step 99")); #expect(!b.contains("step 10\n"))
}
@Test func names() { #expect(Risk.sameName("7", "7 button")); #expect(Risk.sameName("Multiply", "multiply key")); #expect(!Risk.sameName("Cancel button", "Save button")); #expect(!Risk.sameName("", "Save")) }
@Test func keySpellings() {
    for k in ["cmd+return", "command+return", "return+cmd", "Command + Enter", "ctrl+enter"] { #expect(Risk.key(k, bundle: nil) != nil, "\(k)") }
    #expect(Risk.key("return return", bundle: "com.tinyspeck.slackmacgap") != nil); #expect(Risk.key("shift+return", bundle: "com.tinyspeck.slackmacgap") == nil)
    #expect(Risk.key("shift+cmd+d", bundle: "com.apple.mail") != nil); #expect(Risk.key("command+delete", bundle: "com.apple.finder") != nil); #expect(Risk.key("cmd+a", bundle: "com.apple.mail") == nil)
    for l in ["Place your order", "Save and send", "Yes, permanently delete"] { #expect(Risk.click(l) != nil, "\(l)") }
}
@Test func grants() { #expect(Risk.covers("Send the lunch note to Sam?", "Send")); #expect(!Risk.covers("Send the lunch note to Sam?", "Delete note")); #expect(!Risk.covers("Continue?", "Delete everything")) }
@Test func finding() {
    #expect(Names.score("Save", "Save button") == 3); #expect(Names.score("Save As…", "Save") == 2); #expect(Names.score("Don't Save", "Save") == 1); #expect(Names.score("Saved", "Save") == 0)
    #expect(Names.contains("Total: 3 654", "3,654")); #expect(!Names.contains("365", "3654")); #expect(!Names.contains("anything", "—"))
    #expect(Names.same("Open Notes, please.", "open notes please")); #expect(!Names.same("delete the first", "delete the first two"))
    #expect(ActionParser.parse("press \"New Document\"") == .press("New Document")); #expect(ActionParser.parse("expect 3,654") == .expect("3,654"))
}

@Test func openersAreNotRisky() {
    for l in ["Post menu", "Edit post", "Reply button", "Reply", "Share options", "View order details"] { #expect(Risk.click(l, drafted: false) == nil, "\(l)") }
    // With something written on the page, the same words may send it.
    for l in ["Reply", "Post", "Edit post"] { #expect(Risk.click(l, drafted: true) != nil, "\(l)") }
    for l in ["Post", "Send", "Delete post", "Delete post menu", "Share", "Place order", "Reply and send"] { #expect(Risk.click(l, drafted: false) != nil, "\(l)") }
}
@Test func oneYesIsEnough() {
    #expect(Risk.covers("Reply to Sam: “Fixed.”", "Send")); #expect(Risk.head("Send to Dana: “Hi: there”") == "Send to Dana"); #expect(Risk.head("Click “Send”?") == "Click “Send”?")
    #expect(!Risk.covers("Send to Dana: “I will delete it and pay you”", "Delete")); #expect(!Risk.covers("Send to Dana: “I will delete it and pay you”", "Pay now"))
}
@Test func plainYes() {
    let q = "Send to Dana: “Fixed.”"
    for s in ["yes", "Yes please", "looks good", "go ahead", "send it", "ok go ahead", "perfect, thanks", "please continue", "do it"] { #expect(Reflex.agrees(s, to: q), "\(s)") }
    for s in ["all set, please continue", "no", "don't", "don't send", "wait", "yes but change the title", "send it tomorrow", "good question", "", "not yet", "save it"] { #expect(!Reflex.agrees(s, to: q), "\(s)") }
    #expect(!Reflex.agrees("send it", to: "Delete the draft"))
    #expect(Reflex.match("Remember that Dana prefers Slack") == .remember("Dana prefers Slack")); #expect(Reflex.match("remember to email Sam") == nil)
}
@Test func jobsAndQuestions() {
    for s in ["Fix the title", "please go to that post and update it", "can you send it to Dana", "draft reply"] { #expect(Reflex.isJob(s), "\(s)") }
    for s in ["what does Dana want?", "is it done?", "tell me the total", "can you explain this", ""] { #expect(!Reflex.isJob(s), "\(s)") }
}
@Test func planAndNext() { #expect(ActionParser.parse("plan read it; fix it; reply") == .plan("read it; fix it; reply")); #expect(ActionParser.parse("next Send it") == .next("Send it")) }

@Test func knowsWhenYouAreDone() {
    #expect(Spoken.pause(after: "stop") < 0.6); #expect(Spoken.pause(after: "Open up messages") > 1.5)
    #expect(Spoken.pause(after: "Open up messages and send a photo from") > 2); #expect(Spoken.pause(after: "Open up messages,") > 2)
    #expect(Spoken.pause(after: "What does Dana want in this email?") < 1.5); #expect(Spoken.pause(after: "") > 2)
}
@Test func namesToListenFor() {
    let n = Spoken.names(in: ["grab the photo and send it to Nina on Messages", "Reply to Priya Shah about LinkedIn. The post is fine."])
    #expect(n.contains("Nina")); #expect(n.contains("Priya Shah")); #expect(n.contains("LinkedIn")); #expect(!n.contains("The")); #expect(!n.contains("Reply"))
    #expect(Spoken.differ("send it to Neena", "send it to Nina")); #expect(!Spoken.differ("Send it.", "send it")); #expect(!Spoken.differ("send it", ""))
}

@Test func setupGoesOneStepAtATime() {
    var s = SetupState(), seen = [s.next]
    for g in ["claude", "hands", "skip", "sight", "live"] { s.grant(g); seen.append(s.next) }
    #expect(seen == [.claude, .hands, .voice, .sight, .restart, .done])
    // Coming back after a restart with everything on: nothing to do.
    var back = SetupState(); ["claude", "hands", "voice", "live"].forEach { back.grant($0) }; #expect(back.next == .done)
    // An update that lost only Accessibility asks only for that.
    var lost = back; lost.hands = false; #expect(lost.next == .hands)
}
