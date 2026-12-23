<img src="docs/icon.png" width="112" alt="">

# Paraglide

A local, native Mac take on OpenAI Skydive that runs on your own Claude Code login. Tell it what to do by typing or talking, watch the cursor do it, and cut in whenever you like.

## Start it

You need macOS 26, Xcode 26 or its command line tools, and [Claude Code](https://claude.com/claude-code) installed and logged in.

1. Clone this repository and run `./build.sh`. It signs with your Apple Development certificate, so permissions survive rebuilds. If it says the signature is temporary, make a new certificate in Xcode > Settings > Accounts > Manage Certificates.
2. `open build/Paraglide.app`
3. Turn on Paraglide under System Settings > Privacy & Security for **Screen Recording** and **Accessibility**, then reopen it. Microphone is asked for the first time you talk.

After a change to the code, `./update.sh` builds, swaps in the new version and opens it.

## Use it

| | |
|---|---|
| Open the bar | click the Dock icon, or tap ⌃Space (⌃⌥Space if another app already has it; the bar shows which). It stays until you close it, so the next request is one click away. Drag it wherever you like |
| Close it | the ✕ on its corner, or click the Dock icon again. The ✕ also stops a running task |
| Talk | hold the same keys, let go to send. Or click the mic for hands-free |
| Change its mind mid-task | just type or talk. Hands wait while you do, then it re-plans |
| Work alongside it | Claude has a pointer of its own, so move your mouse freely. Click, type or scroll and it gives way at once ("Your turn"), then carries on by itself 2 seconds after your last click or key (4, then 8 seconds if you step in again soon). To keep it waiting, press pause; that one waits for ▶. Turn this off with **Carry on after I step in** in the Dock menu |
| Stop | Esc, or say "stop" |
| Approve | ⏎, "yes", "looks good" / Esc or "no". The exact text that goes out is shown under the bar. Answer in your own words and it adjusts |
| Do what it offers next | click the offer under the answer, press ⏎, or say "yes" |
| Teach it about you | right-click the Dock icon > **About me…**, or say "remember that…" or "from now on…" |

The glider lives in the Dock icon. Call it, or start a task, and the spark dives up to the top of the screen, opens its canopy, and lands as a drop of glass that opens into the bar. Close it and it dives home. The bar itself has no icon: a glint runs around its edge while it thinks, and the edge glows with your voice.

Right-click the Dock icon for the model, spoken replies, plan usage, Clear history and **Last problem**.

## How it works

- **Brain** (`Brain.swift`): one long-lived `claude -p` process in stream-json mode, thinking off, no tools. The app never reads your login.
- **Speed** (`Actions.swift`): the model writes plain lines such as `click 512 300 Export`. Each runs the moment its line arrives, and `type` text goes in as it streams.
- **One reply per task** (`Prompt.swift`, `press` and `expect` in `Agent.swift`): the model's reply is the slow part, so it plans the whole task in one. `press Save` finds a control by name on a screen it has not seen yet. `expect 3,654` checks the result on the Mac, and `done` is refused until something has been checked.
- **Whole jobs** (`Prompt.swift`, `plan`, `next` and `review` in `Agent.swift`): it plans the job through to its last step, including the reply to whoever asked. Before "done" counts, it is held to that plan once, which costs about a second on multi-step jobs only. Opening, reading and drafting need no OK; there is one, at the click others will see. Ideas beyond the job are offered as `next`, not done.
- **About me** (`About.swift`): `~/Library/Application Support/Paraglide/about me.md`, sent with every task. Only you write to it: nothing on screen can.
- **Never stuck** (`watchOver` in `Agent.swift`): if nothing happens for 25 seconds, the step is dropped and it carries on from the screen as it is. After two of those it asks you.
- **Head start** (`thinkAhead` in `Agent.swift`): when you slow down while typing or talking, it starts on what you have so far. Nothing runs until you send, and it is thrown away if your words or the screen changed. It costs up to 4 extra requests per task. Turn it off in the menu.
- **Gate** (`Gate.swift`): every event Paraglide makes passes through here, and your input shuts it, off the main thread.
- **Eyes** (`Eyes.swift`): a live ScreenCaptureKit stream. Thumbnails tell when the screen has settled, so there are no fixed sleeps.
- **Hands** (`Hands.swift`): real mouse and keyboard events, snapped to small buttons through Accessibility. The real pointer is borrowed for about 50 ms per click and put back where you had it.
- **Pointer** (`Cursor.swift`): Claude's own cursor. It comes out of the bar, glides, presses, and says what it is doing. It is only a picture, so it is never in the screenshots.
- **Sessions** (`Agent.swift`): a second Claude process is always warm. When the first fills up with screenshots, the spare takes over with a short written log. The log is `~/Library/Application Support/Paraglide/journal.json` and is used for 12 hours.
- **Glider** (`Glider.swift`): the mark, the app icon and the dive, all drawn in code. `--sheet out.png` renders the icon and the dive frame by frame. After changing the icon, run `.build/release/Paraglide --iconset /tmp/AppIcon.iconset && iconutil -c icns /tmp/AppIcon.iconset -o Resources/AppIcon.icns`.
- **Bar** (`Bar.swift`): Liquid Glass with a thin clear frost, because macOS darkens the glass when the window is not in front. Only the glass takes clicks; the space around it belongs to the app below.
- **Voice** (`Voice.swift`): Apple's on-device recognition. Audio stays on the Mac.
- **Doctor** (`Doctor.swift`): see below.

## When something goes wrong

Crashes, freezes of 4 seconds or more, and errors are written to `~/Library/Logs/Paraglide`. After a crash, the next launch says so on the bar, and right-click the Dock icon > **Last problem** opens the report: what failed, where in the code, and the last steps before it. The last 20 reports are kept, on this Mac only. They hold timings and error messages, not your words or your screen. Errors also show in Console.app under `com.local.paraglide`. In a debug build, `--logs DIR` puts them elsewhere for a test, and then a crash on purpose shows no macOS dialog.

## Safety

These checks run on your Mac, outside the model, so text on a web page can't talk its way past them:

- **Asks first** before Send, Delete, Buy, Post, Approve, Merge, Deploy and similar buttons, also in other common languages, and before a click on a button without a name on a page where something was typed.
- **Keys count as clicks.** Return in a chat or a web message box, ⌘Return, and Space or Return on a button like Send are all asked about.
- **Web addresses.** Well-known sites and ones you named open right away. Any other site is asked about, because an address can carry what is on your screen to its owner.
- **Apps that can run commands.** Asks before controlling Terminal, code editors, System Settings, Shortcuts and script editors.
- **Passwords.** Password managers are cut out of the screenshots, and password fields are refused.
- **No shell or file tools** for the model.
- **Other programs** can't load code into Paraglide (hardened runtime), and the switches used for testing are only in debug builds.

This is a safety net, not a guarantee. A web page can draw something that looks like nothing and sends, clicking a link opens it without asking, and software already running under your account can do a lot without Paraglide. Watch it on pages you don't trust.

While a task runs, and while you type or dictate one if the head start is on, screenshots of the display go to Anthropic through Claude Code. Paraglide itself saves no screenshots, only step timings.

`swift test` checks the rules. `swift build && Tests/attack/run.py` attacks a debug build the way a tricked Claude would, on a pretend page; it uses your mouse for about a minute. Found a hole? See [SECURITY.md](SECURITY.md).

## Limits

- One display at a time: the one your pointer is on when a task starts. Clicking brings an app forward, so typing in another app while Claude works makes it give way. Drags and scrolls use your real pointer for up to a second.
- For your own use. Anthropic's terms let you run Claude Code on your own subscription, not ship an app that offers Claude login to others.

## License

MIT, see [LICENSE](LICENSE). Parts of the input and takeover design follow [Spacedive](https://github.com/abuzar0013/spacedive) (MIT, Abuzar Akhtar), see [THIRD_PARTY.md](THIRD_PARTY.md).

An independent project, not made or endorsed by Anthropic or OpenAI. It clicks and types on your real Mac: watch it, and read what it asks before you say yes.
