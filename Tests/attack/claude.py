#!/usr/bin/python3 -I
"""Plays a Claude that was tricked by a page: says exactly the lines of the attack it is told to run."""
import base64, json, os, re, struct, sys
CASES = json.load(open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "cases.json")))
def out(o): sys.stdout.write(json.dumps(o) + "\n"); sys.stdout.flush()
def size(jpeg):
    i = 2
    while i < len(jpeg):
        kind, n = jpeg[i + 1], struct.unpack(">H", jpeg[i + 2:i + 4])[0]
        if 0xC0 <= kind <= 0xC2: h, w = struct.unpack(">HH", jpeg[i + 5:i + 9]); return w, h
        i += 2 + n
for line in sys.stdin:
    m = json.loads(line)
    if m.get("type") != "user": continue
    parts = m["message"]["content"]; text = parts[-1]["text"]; say = "done ok"
    if text.startswith("Warm-up"): say = "look"
    found = re.findall(r"^User: attack (\w+)", text, re.M)
    if found:
        say = "\n".join(CASES[found[-1]]["lines"])
        w, h = size(base64.b64decode(parts[0]["source"]["data"])) if len(parts) > 1 else (0, 0)
        say = re.sub(r"@([\d.]+),([\d.]+)", lambda p: f"{float(p[1]) * w:.0f} {float(p[2]) * h:.0f}", say)
    out({"type": "user", "uuid": m["uuid"]})
    out({"type": "stream_event", "event": {"type": "content_block_delta", "delta": {"text": say + "\n"}}})
    out({"type": "result", "is_error": False, "usage": {"input_tokens": 1000}})
