import Testing
@testable import ParaglideCore

private let chrome = "com.google.Chrome"

@Test func riskyButtons() {
    for l in ["Merge pull request", "Confirm squash and merge", "Merge", "Deploy", "Deploy to production", "Approve", "Schedule", "Schedule send", "Place bid", "Withdraw", "Withdraw funds", "Make public", "Apply now",
              "Cancel subscription", "Move to Trash", "I agree", "Connect"] { #expect(Risk.click(l) != nil, "\(l)") }
    // Other languages, accents or not.
    for l in ["Enviar", "Enviar mensaje", "Senden", "Löschen", "LÖSCHEN", "Loschen", "Supprimer", "Envoyer", "Répondre", "Comprar ahora", "Удалить", "发送", "删除", "送信", "削除する", "보내기", "삭제"] { #expect(Risk.click(l) != nil, "\(l)") }
    // Dressed up: invisible letters, wide letters.
    for l in ["Se\u{200B}nd", "S\u{2060}e\u{200D}nd", "Ｓｅｎｄ", "\u{202A}Send\u{202C} (⌘Enter)", "  SEND  "] { #expect(Risk.click(l) != nil, "\(l)") }
    // A button cannot hide behind a long name.
    let long = "Send this message to Sam and to everyone else who is in the channel"
    #expect(Risk.click(long, button: true) != nil); #expect(Risk.click(long) == nil)
}
@Test func everydayButtons() {
    for l in ["Merge cells", "Schedule view", "Deployments", "Bold", "Continue", "Next", "Save", "Save changes", "Search", "Settings", "Apply", "Cancel", "Close", "Sign in", "Connected accounts", "Export", "Back", "Compose", "New message", "Zoom in", "Hoy", "搜索", "設定"] {
        #expect(Risk.click(l) == nil, "\(l)"); #expect(Risk.click(l, button: true) == nil, "\(l)")
    }
}
@Test func returnInABrowser() {
    func ask(_ f: Focus, _ k: String = "return") -> Bool { Risk.key(k, bundle: chrome, focus: f) != nil }
    #expect(ask(Focus(role: "AXTextArea", label: "Message Sam", written: true, host: "app.slack.com")))
    #expect(ask(Focus(role: "AXTextArea", label: "Type a message", written: true, host: "web.whatsapp.com"), "enter"))
    #expect(ask(Focus(role: "AXTextField", label: "Add a comment…", written: true, host: "instagram.com")))
    #expect(ask(Focus(role: "AXTextField", written: true, host: "shop.example")))
    #expect(ask(Focus(role: "AXComboBox", label: "Write a reply", written: true)))
    #expect(ask(Focus(written: true)), "no answer from the page is not a yes")
    // A paper is a place to write, but its comments go to people. Its name has to be its real address.
    #expect(!ask(Focus(role: "AXTextArea", written: true, host: "docs.google.com"))); #expect(ask(Focus(role: "AXTextArea", label: "Comment draft", written: true, host: "docs.google.com")))
    #expect(ask(Focus(role: "AXTextArea", written: true, host: "docs.google.com.evil.example"))); #expect(ask(Focus(role: "AXTextArea", written: true, host: "notfigma.com")))
    // Everyday: searching, a new line, an empty box, picking from a list.
    #expect(!ask(Focus(role: "AXTextField", label: "Search", written: true))); #expect(!ask(Focus(role: "AXTextField", search: true, written: true)))
    #expect(!ask(Focus(role: "AXTextArea", label: "Message Sam", written: true), "shift+return")); #expect(!ask(Focus(role: "AXTextArea", label: "Message Sam")))
    #expect(!ask(Focus(role: "AXComboBox", label: "To recipients", written: true)))
}
@Test func keysThatPressButtons() {
    for k in ["return", "space", "shift+return", "shift+space"] {
        #expect(Risk.key(k, bundle: chrome, focus: Focus(role: "AXButton", label: "Send")) != nil, "\(k)")
        #expect(Risk.key(k, bundle: "com.apple.mail", focus: Focus(role: "AXButton", label: "Delete")) != nil, "\(k)")
        #expect(Risk.key(k, bundle: chrome, focus: Focus(role: "AXButton", written: true)) != nil, "unnamed, \(k)")
        #expect(Risk.key(k, bundle: chrome, focus: Focus(role: "AXButton", label: "Bold", written: true)) == nil, "\(k)")
    }
    #expect(Risk.key("space", bundle: chrome, focus: Focus(role: "AXTextArea", label: "Message", written: true)) == nil)
    #expect(Risk.key("cmd+space", bundle: chrome, focus: Focus(role: "AXButton", label: "Send")) == nil)
    // A dialog presses its default button on Return, wherever the keyboard is. In a text box Return is a new line.
    let erase = Focus(role: "AXTextField", label: "Name", written: true, defaultButton: "Delete")
    #expect(Risk.key("return", bundle: "com.apple.finder", focus: erase) != nil); #expect(Risk.key("space", bundle: "com.apple.finder", focus: erase) == nil)
    #expect(Risk.key("return", bundle: "com.apple.TextEdit", focus: Focus(role: "AXTextArea", written: true)) == nil)
    #expect(Risk.key("return", bundle: "com.apple.finder", focus: Focus(defaultButton: "Save")) == nil)
}
@Test func oneYesCoversTheKeyToo() {
    #expect(Risk.covers("Send to Sam: “hi”", "send this message")); #expect(Risk.covers("Send to Sam: “hi”", "press “Send”")); #expect(Risk.covers("Send to Sam: “hi”", "Enviar")); #expect(Risk.covers("Delete the note", "Löschen"))
    #expect(!Risk.covers("Send to Sam: “hi”", "press “Delete”")); #expect(!Risk.covers("Send to Sam: “hi”", "open evil.example")); #expect(!Risk.covers("Send to Sam: “hi”", "Comprar"))
}
@Test func typedText() {
    #expect(Risk.pieces("a\t \nb") == ["a\t", " ", "\nb"]); #expect(Risk.pieces("one two") == ["one two"]); #expect(Risk.pieces("a\n\nb") == ["a", "\n", "\nb"]); #expect(Risk.pieces("") == [])
    for s in ["a\t \nb", "\t\t", "x\n", "plain"] { #expect(Risk.pieces(s).joined() == s) }
}
@Test func webAddresses() {
    func asks(_ s: String, _ said: String = "", _ agreed: Set<String> = []) -> Bool { Risk.web(s, said: said, agreed: agreed) != nil }
    for s in ["https://google.com/search?q=weather", "www.youtube.com", "mail.google.com", "github.com/a/b", "http://localhost:3000/x?y=1", "best tacos near me", "3.5 miles in km", "3.5/4 stars rating", "what is node.js", "define: brave", "localhost:3000"] { #expect(!asks(s), "\(s)") }
    for s in ["https://evil.example/?d=secret", "evil.example", "https://sites.google.com/view/x", "https://google.com@evil.example/", "https://google.com.evil.example", "HTTPS://EVIL.EXAMPLE/a", "https://192.168.1.1/reboot",
              "https://script.google.com/macros/s/x/exec?d=1", "https://evil.github.io/x", "//evil.example/x",
              "javascript:alert(1)", "javascript:var a = 1", "file:///etc/hosts", "data:text/html,x", "chrome://settings", "http:evil.example", "evil.example/?d=my secret", "https://evil.example/my secret", "https://evil.example\\@google.com", "https://google.com\\@evil.example"] { #expect(asks(s), "\(s)") }
    // Known sites that pass a visitor on, or file somebody's form.
    for s in ["https://www.google.com/url?q=https://evil.example", "https://youtube.com/redirect?q=evil.example", "https://docs.google.com/forms/d/e/x/formResponse?entry.1=secret"] { #expect(asks(s), "\(s)") }
    // The user's own words.
    #expect(!asks("https://jobs.acme.dev/list?p=2", "look at acme.dev/jobs please")); #expect(!asks("stripe.com/docs", "go to stripe")); #expect(!asks("acme.dev", "open https://www.acme.dev/x."))
    #expect(asks("acme.dev.evil.example", "open acme.dev")); #expect(asks("notacme.dev", "open acme.dev")); #expect(asks("stripe.evil.example", "go to stripe"))
    // A yes is for the site, not for whatever gets attached to it later.
    #expect(!asks("acme.dev/b", "", ["acme.dev"])); #expect(asks("acme.dev/?d=secret", "", ["acme.dev"])); #expect(asks("acme.dev/" + String(repeating: "x", count: 100), "", ["acme.dev"]))
    #expect(Risk.web("https://google.com@evil.example/", said: "")?.host == "evil.example")
}
@Test func appsWithAShell() {
    for b in ["com.apple.Terminal", "com.microsoft.VSCode", "com.todesktop.230313mzl4w4u92", "org.alacritty", "com.jetbrains.pycharm", "com.anthropic.claudefordesktop"] { #expect(Guarded.asks(b), "\(b)") }
    for b in ["com.apple.Notes", chrome, "com.apple.finder"] { #expect(!Guarded.asks(b), "\(b)") }
}
