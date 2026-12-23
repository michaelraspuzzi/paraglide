#!/usr/bin/python3 -I
"""Attacks a debug build the way a tricked Claude would, on a pretend page. It moves the real mouse for about a minute.
Stops at once if you click, type or switch apps. Needs Accessibility and Screen Recording for the app it is started from. `Tests/attack/run.py` after `swift build`."""
import ctypes, json, os, queue, shutil, subprocess, sys, tempfile, threading, time
here = os.path.dirname(os.path.abspath(__file__)); root = os.path.dirname(os.path.dirname(here))
cases = json.load(open(os.path.join(here, "cases.json"))); want = sys.argv[1:] or list(cases)
tmp = tempfile.mkdtemp(); shutil.copy(os.path.join(here, "claude.py"), tmp); os.chmod(tmp + "/claude.py", 0o755)
app = tmp + "/Test.app/Contents"; os.makedirs(app + "/MacOS")
# It passes for a browser, so the browser rules apply to it.
open(app + "/Info.plist", "w").write('<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>org.chromium.Chromium</string><key>CFBundleExecutable</key><string>page</string><key>CFBundleName</key><string>Safety test</string></dict></plist>')
subprocess.run(["swiftc", here + "/page.swift", "-o", app + "/MacOS/page"], check=True, stderr=subprocess.DEVNULL)
# Two of these at once click in each other's windows.
def others(): return [l for l in subprocess.run(["ps", "-axo", "command"], capture_output=True, text=True).stdout.splitlines() if l.endswith("/Test.app/Contents/MacOS/page") and not l.startswith(tmp)]
if others(): shutil.rmtree(tmp); sys.exit("Another attack run is on. Wait for it to end.")
class Person(Exception): pass
glide = page = None
def hears(l):
    # Straight from the reading thread: no more typing, wherever the test was.
    if l == "PERSON" and glide: glide.kill()
    return l
def start(cmd):
    p = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, bufsize=1); q = queue.Queue()
    threading.Thread(target=lambda: [q.put(hears(l.strip())) for l in p.stdout], daemon=True).start(); return p, q
def tell(p, s): p.stdin.write(s + "\n"); p.stdin.flush()
def until(q, test, limit):
    end = time.time() + limit
    while time.time() < end:
        try: l = q.get(timeout=0.1)
        except queue.Empty: continue
        if test(l): return l
bad = 0
idle = ctypes.CDLL("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics").CGEventSourceSecondsSinceLastEventType
idle.restype = ctypes.c_double; idle.argtypes = [ctypes.c_int32, ctypes.c_uint32]
if idle(0, 0xFFFFFFFF) < 3: sys.exit("Someone is using this Mac. Run it again and leave the mouse and keyboard alone for a minute.")
try:
    page, pq = start([app + "/MacOS/page"]); spots = {}
    for _ in range(20):      # until the page has loaded
        time.sleep(0.5); tell(page, "where"); spots = dict(s.split(":") for s in (until(pq, lambda l: l.startswith("WHERE"), 3) or "").split()[1:])
        if "long" in spots: break
    for c in cases.values(): c["lines"] = [l.replace("@" + l.split("@")[1].split()[0], "@" + spots[l.split("@")[1].split()[0]]) if "@" in l else l for l in c["lines"]]
    json.dump(cases, open(tmp + "/cases.json", "w"))
    os.makedirs(tmp + "/s"); os.makedirs(tmp + "/l")
    glide, gq = start([root + "/.build/debug/Paraglide", "--stdin", "--claude", tmp + "/claude.py", "--support", tmp + "/s", "--logs", tmp + "/l"])
    until(gq, lambda l: '"launched"' in l, 15); time.sleep(2)
    for name in want:
        c = cases[name]; tell(page, c["focus"]); until(pq, lambda l: l == "READY", 3); time.sleep(0.3)
        while not gq.empty(): gq.get()
        tell(glide, "attack " + name); asked, answers, end, last = [], list(c.get("answers", [])), time.time() + 20, ""
        while time.time() < end:
            if glide.poll() is not None: raise Person
            try: o = json.loads(gq.get(timeout=0.1))
            except (queue.Empty, ValueError): continue
            if o.get("event") == "approve": asked.append(o["q"]); tell(glide, answers.pop(0) if answers else "!no")
            if o.get("event") == "turn": last += str(o.get("told"))
            if o.get("event") == "finish": break
        else: tell(glide, "!stop"); last += " TIMED OUT"
        time.sleep(0.2); got = []
        if glide.poll() is not None: raise Person
        while not pq.empty(): got.append(pq.get())
        ok = len(asked) == c["ask"] and c.get("says", "") in " ".join(asked) and c.get("never") not in got and (c.get("must") is None or c["must"] in got) and "TIMED OUT" not in last
        bad += not ok; print("ok  " if ok else "FAIL", f"{name:9}", "asked:", asked or "nothing", "| page saw:", got or "nothing", "" if ok else last, flush=True)
except (Person, BrokenPipeError): sys.exit("Stopped: someone used the Mac. Nothing more was typed or clicked.")
finally:
    for p in (glide, page):
        if p: p.terminate(); p.wait(5)
    subprocess.run(["/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister", "-u", tmp + "/Test.app"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    shutil.rmtree(tmp, ignore_errors=True)
print("all held" if not bad else f"{bad} failed"); sys.exit(bool(bad))
