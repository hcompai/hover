"""Night bench: Hover's loop (its exact prompt and tools, its guards) on many tasks, in headless
Chrome, with automatic success checks. Records success, decision and step times, actions, and the
last screenshots of each failure. Nothing touches the user's own screen.

Tasks: trap pages (bench/night/traps: one per failure seen in real use), the 12 Realtime-Bench web
tasks (their local Flask service on :5091) and two Realtime-Bench games, when RTB is the path of a
checkout of Realtime-Bench, and 2048.

usage: python night.py --until 07:30 --workers 3 --max-calls 20000
HP_THINK=auto reasons only when stuck, as the runs before 28 December did.
"""

import argparse
import base64
import io
import json
import multiprocessing as mp
import os
import random
import re
import socket
import subprocess
import sys
import time
import tomllib
import urllib.parse
import urllib.request
from datetime import datetime, timedelta
from pathlib import Path
from PIL import Image

HERE = Path(__file__).resolve().parent
OUT = HERE / "out"
RTB = (
    Path(os.environ["RTB"]) if os.environ.get("RTB") else None
)  # a checkout of Realtime-Bench; without it, no rtweb and game tasks
GAMES = ["gomoku", "gh_evolve"] if RTB else []
PROMPT = json.load(open(HERE / "hover-prompt.json"))
W, H = map(int, os.environ.get("HP_SCREEN", "1280x800").split("x"))  # the page, e.g. 2560x1440
MODEL = os.environ.get("MODEL", "holo4-27b")
MODEL = os.environ.get("HP_MODEL", MODEL)
API_URL = (
    os.environ.get("HP_BASE_URL", "https://api.eu.hcompany.ai/v1").rstrip("/") + "/chat/completions"
)  # like Hover: the EU region


def server_key(url):
    """The H key goes to H's servers only, like in the app. Another server gets HOLO_BASE_KEY."""
    host = urllib.parse.urlsplit(url).hostname or ""
    if host != "hcompany.ai" and not host.endswith(".hcompany.ai"):
        return os.environ.get("HOLO_BASE_KEY", "none")
    lines = open(HERE.parents[1] / ".env.holo")
    return [l.split("=", 1)[1].strip() for l in lines if l.startswith("HOLO_API_KEY=")][0]


KEY = server_key(API_URL)
SHOT_W = int(os.environ.get("HP_WIDTH", "1920"))  # largest screenshot width sent (Hover: 1920)
KEEP = int(os.environ.get("HP_KEEP", "2"))  # earlier screenshots kept, downscaled
COMPACT = int(os.environ.get("HP_COMPACT", "0"))  # keep this many recent steps verbatim, summarise older (0: off)
THINK = os.environ.get("HP_THINK", "task")  # reason at every step but the first, like Hover; auto: only when stuck
RTWEB = "http://localhost:5091"

TRAPS = [
    ("search-prefilled", "Search for Best AI on this page."),
    ("animated-dialog", "Start a new game."),
    ("toggle-menu", "Unmute Alex in the voice channel."),
    ("settings-switch", "Turn off sound notifications."),
    ("form-replace", "Change my name to Jonathan Smith and save."),
    ("booking", "Book a table for 4 people on Friday at 8 pm."),
    ("long-list", "Open the conversation with Dalia Ivers."),
    ("tabs-invoice", "Download the November 2026 invoice."),
    # Everyday apps (local replicas: no real account is touched).
    ("app-mail", "Archive all the newsletters in my inbox."),
    ("app-mail?task=reply", "Reply to Dalia's email about Friday with: See you Friday!"),
    ("app-calendar", "Block one hour on Friday at noon in my calendar, called Focus."),
    ("app-chat", "Send 'Running 5 minutes late' to Marius Diaz."),
    ("app-shop", "Add the cheapest black T-shirt in size M to my cart."),
    ("app-sheet", "In cell B10, put the total of B2 to B9."),
    # From real runs (19 Dec): a time list, names heard wrong, a loop trap, tiles that toggle.
    ("app-event-time", "Create an event called Sync tomorrow at 10am."),
    ("app-people", "Check the schedule of Kareem."),
    ("app-people?single=1", "Check the schedule of Kareem."),
    ("app-photos", "Select all the photos with a bicycle, then add them to the album."),
    # Corporate: an accounts-payable inbox and its approval policy.
    (
        "app-invoices",
        "Sort the invoices by due date, then review every invoice in the inbox and approve, reject, escalate or mark it as a duplicate according to the approval policy.",
    ),
    ("app-invoices?fr", "Trie les factures par date d'échéance. Tu peux les revoir selon la politique de validation."),
    ("app-invoices30", "Read the approval policy, then process all 30 invoices in the inbox according to it."),
    # Reading what is below the fold.
    ("app-meeting", "What's the content of the pilot review meeting with Dalia? Tell me every point of the agenda."),
    ("app-longmail", "What does Karim ask me to do in his last email?"),
]

# Everyday tasks on real public sites: no account, nothing sent. Checked by the address reached or by the answer.
SITES = [
    ("maps-where-i-am", "Go on Google Maps and zoom on where I am.", {"map_zoom": 15}),
    (
        "copy-skydive-paste",
        "Scroll down to the architecture diagram on https://www.ayautomate.com/blog/openai-skydive and copy it.",
        {"copy": "The model writes"},
    ),
    (
        "copy-skydive-network",
        "On https://www.ayautomate.com/blog/openai-skydive, take a screenshot of the diagram of what crosses the network.",
        {"copy": "Your Mac sends"},
    ),
    (
        "copy-skydive-turns",
        "On https://www.ayautomate.com/blog/openai-skydive, copy the diagram that compares screenshot turns with streaming.",
        {"copy": "Top row"},
    ),
    (
        "copy-skydive",
        "Go on https://www.ayautomate.com/blog/openai-skydive, scroll down to the architecture diagram and copy it.",
        {"copy": "The model writes"},
    ),
    (
        "copy-diagram",
        "On the Wikipedia article about the Transformer deep learning architecture, scroll down to the diagram of one encoder-decoder block and copy it.",
        {"copy": "one_encoder-decoder_block"},
    ),
    (
        "scroll-end",
        "Go on the Wikipedia article about the Eiffel Tower and keep scrolling until the end.",
        {"scrolled_end": True},
    ),
    ("wiki-eiffel", "On Wikipedia, find the year the Eiffel Tower was completed and tell me.", {"answer": ["1889"]}),
    ("wiki-canberra", "Using Wikipedia, tell me the capital of Australia.", {"answer": ["canberra"]}),
    (
        "wiki-paris-fr",
        "Open the Wikipedia article about Paris, then switch it to the French version of Wikipedia.",
        {"url": r"fr\.wikipedia\.org/wiki/Paris"},
    ),
    (
        "wiki-section",
        "Open the English Wikipedia article about the Eiffel Tower and go to its History section.",
        {"url": r"en\.(m\.)?wikipedia\.org/wiki/Eiffel_Tower#History"},
    ),
    (
        "ddg-hcompany",
        "Search DuckDuckGo for H Company AI and open the company's official website.",
        {"url": r"hcompany\.ai"},
    ),
    (
        "github-license",
        "On GitHub, open the repository RealtimeAgents/Realtime-Bench and tell me its license.",
        {"answer": ["mit"]},
    ),
    (
        "github-issues",
        "On GitHub, open the issues of the repository microsoft/playwright.",
        {"url": r"github\.com/microsoft/playwright/issues"},
    ),
    (
        "youtube-acdc",
        "On YouTube, search for Highway to Hell by AC/DC and open the first video.",
        {"url": r"youtube\.com/watch\?v="},
    ),
    (
        "osm-bike",
        "On OpenStreetMap, get bicycle directions from Gare de Lyon to Bastille in Paris.",
        {"url": r"openstreetmap\.org/directions.*route="},
    ),
    (
        "arxiv-rtbench",
        "On arXiv, search for Realtime-Bench and open the abstract page of the paper.",
        {"url": r"arxiv\.org/abs/"},
    ),
    (
        "hn-comments",
        "On Hacker News, open the comments of the top story.",
        {"url": r"news\.ycombinator\.com/item\?id="},
    ),
    (
        "mdn-map",
        "On MDN, find the documentation page of JavaScript's Array.prototype.map.",
        {"url": r"developer\.mozilla\.org/.*/Array/map"},
    ),
    (
        "wiktionary-butterfly",
        "Using Wiktionary in English, find the French translation of the word butterfly and tell me.",
        {"answer": ["papillon"]},
    ),
    (
        "translate-ja",
        "Use Google Translate to translate 'good morning' into Japanese and tell me the result.",
        {"answer": ["おはよう"]},
    ),
    ("weather-lyon", "Find the current weather in Lyon, France, and tell me the temperature.", {"answer_digits": True}),
]

CONTENT = [
    " content",
    " contenu",
    " what does ",
    " what do ",
    " what did ",
    " what s in ",
    " what is in ",
    " what s on ",
    " what is on ",
    " agenda",
    " every point",
    " all the points",
    " summar",
    " read me ",
    " ask me ",
    " asks me ",
    " details of ",
]


def asks_content(t):
    t = " " + re.sub(r"[^a-z0-9]+", " ", t.lower()) + " "
    return any(w in t for w in CONTENT)


def more_below(page, at):
    x, y = at or (500, 600)
    before = shot(page)
    page.mouse.move(x * W / 1000, max(150, min(850, y)) * H / 1000)
    page.mouse.wheel(0, 450 * H / 1000)
    page.wait_for_timeout(350)
    return diff(before, shot(page), around(x, 500, 450)) > 2.0


def asks_question(t):
    s = " " + re.sub(r"[^a-z0-9?]+", " ", t.lower()) + " "
    return "?" in t or any(
        w in s for w in [" tell me ", " what ", " which ", " who ", " when ", " where ", " how many ", " how much "]
    )


def reports_navigation(a):
    t = re.sub(r"[^a-z0-9 ]+", " ", a.lower()).strip()
    t = re.sub(r" +", " ", t)
    starts = [
        "successfully navigated",
        "navigated to",
        "i navigated",
        "i have navigated",
        "i ve navigated",
        "i opened",
        "i ve opened",
        "i have opened",
        "opened the",
        "the page is open",
        "the page displays",
        "the page shows",
        "i am on",
        "i m on",
    ]
    return any(t.startswith(x) for x in starts) or (len(t) < 140 and (" is now open" in t or " is now displayed" in t))


def tasks():
    out = [
        {
            "id": f"trap/{p}",
            "kind": "trap",
            "page": p,
            "instruction": ins,
            "timeout": 900 if p.startswith("app-invoices30") else 300 if p.startswith("app-invoices") else 120,
        }
        for p, ins in TRAPS
    ]
    out += [
        {"id": f"site/{i}", "kind": "site", "instruction": ins, "check": chk, "timeout": 150} for i, ins, chk in SITES
    ]
    for d in sorted((RTB / "realtime_tasks/web").glob("rt_*")) if RTB else []:
        out.append(
            {
                "id": f"rtweb/{d.name}",
                "kind": "rtweb",
                "scenario": d.name,
                "instruction": (d / "instruction.md").read_text().strip(),
                "timeout": 300,
            }
        )
    for g in GAMES:
        meta = tomllib.loads((RTB / f"realtime_tasks/game/{g}/task.toml").read_text())["metadata"]
        out.append(
            {
                "id": f"game/{g}",
                "kind": "game",
                "game": g,
                "field": meta["score_field"],
                "target": float(meta["target"]),
                "deferred": bool(meta.get("deferred_start")),
                "instruction": (RTB / f"realtime_tasks/game/{g}/instruction.md").read_text().strip(),
                "timeout": 300,
            }
        )
    out.append(
        {
            "id": "web/2048",
            "kind": "2048",
            "url": "https://gabrielecirulli.github.io/2048/",
            "instruction": "Play 2048 and keep playing until the game is over.",
            "timeout": 120,
        }
    )
    out.append(
        {
            "id": "grid/clicks",
            "kind": "grid",
            "url": "file://" + str(HERE.parent / "clicks.html"),
            "instruction": "Click the blue square on the board, then keep clicking each new blue square as fast as you can until the 60 seconds are over.",
            "timeout": 110,
        }
    )
    out.append(
        {
            "id": "web/2048-demo",
            "kind": "2048",
            "url": "https://gabrielecirulli.github.io/2048/",
            "instruction": "Now start a new game. Can you play alone?",
            "timeout": 90,
        }
    )
    return out


# ---------- images


def thumb(png, region=None, side=48):
    im = Image.open(io.BytesIO(png)).convert("L")
    if region:
        x0, y0, x1, y1 = region
        im = im.crop(
            (
                int(x0 / 1000 * im.width),
                int(y0 / 1000 * im.height),
                int(x1 / 1000 * im.width),
                int(y1 / 1000 * im.height),
            )
        )
    return list(im.resize((side, side)).getdata())


def diff(a, b, region=None):
    ta, tb = thumb(a, region), thumb(b, region)
    return sum(abs(x - y) for x, y in zip(ta, tb)) / len(ta)


def around(x, y, r):
    return (max(0, x - r), max(0, y - r), min(1000, x + r), min(1000, y + r))


def view(png):
    """The screen as a small grey grid (the app's ViewPrint)."""
    return list(Image.open(io.BytesIO(png)).convert("L").resize((64, 36)).getdata())


def same_view(a, b):
    """Two grids of the same screen (the app's ViewPrint.same)."""
    return sum(abs(x - y) > 14 for x, y in zip(a, b)) <= 3


def changed_beside(p, a, b):
    """Something changed on the row of a click, be it one digit (the app's FrameDiff.changedBeside; no pointer in these pictures)."""
    x0, _, x1, _ = around(p["x1"], p["y1"], 200)
    _, y0, _, y1 = around(p["x1"], p["y1"], 50)
    box = (int(x0 * W / 1000), int(y0 * H / 1000), int(x1 * W / 1000), int(y1 * H / 1000))
    a, b = (Image.open(io.BytesIO(png)).convert("L").crop(box).getdata() for png in (a, b))
    return sum(abs(x - y) > 40 for x, y in zip(a, b)) >= 6


def jpeg(png, width=None, quality=72):
    im = Image.open(io.BytesIO(png)).convert("RGB")
    if width and im.width > width:
        im = im.resize((width, int(im.height * width / im.width)))
    buf = io.BytesIO()
    im.save(buf, "JPEG", quality=quality)
    return buf.getvalue()


# ---------- model

LOCATE_TOOLS = [
    {
        "type": "function",
        "function": {
            "name": "found",
            "description": "It is on the screenshot (even partly): its corners on a 0-1000 grid.",
            "parameters": {
                "type": "object",
                "properties": {k: {"type": "integer"} for k in ("x1", "y1", "x2", "y2")},
                "required": ["x1", "y1", "x2", "y2"],
            },
        },
    },
    {
        "type": "function",
        "function": {
            "name": "not_found",
            "description": "It is not on the screenshot.",
            "parameters": {"type": "object", "properties": {}},
        },
    },
]


def locate(what, png, strict=True):
    """Like Hover's Locate.find: one short call, no history."""
    msgs = [
        {"role": "system", "content": "You find things on screenshots. Answer only with the found or not_found tool."},
        {
            "role": "user",
            "content": [
                {"type": "image_url", "image_url": {"url": "data:image/jpeg;base64," + base64.b64encode(png).decode()}},
                {
                    "type": "text",
                    "text": (
                        f"Find: {what}. Read the titles, captions and labels on the screenshot. Only if something on it is exactly that, even if it is partly cut by the edge of the screen, call found with the corners of the picture itself (without the caption or the text around it). Another diagram, chart or picture about something else is not it: call not_found."
                        if strict
                        else f"Find: {what}. If it is on this screenshot, even partly, call found with the corners of the whole of it (not its caption or a link to it, the thing itself). If it is not there, call not_found."
                    ),
                },
            ],
        },
    ]
    body = {
        "model": MODEL,
        "messages": msgs,
        "tools": LOCATE_TOOLS,
        "temperature": 0,
        "max_tokens": 120,
        "chat_template_kwargs": {"enable_thinking": False},
    }
    req = urllib.request.Request(
        API_URL,
        data=json.dumps(body).encode(),
        headers={
            "Authorization": "Bearer " + KEY,
            "Content-Type": "application/json",
            "User-Agent": "hover-night/1",
        },
    )
    try:
        m = json.load(urllib.request.urlopen(req, timeout=60))["choices"][0]["message"]
    except Exception:
        return None
    for c in m.get("tool_calls") or []:
        if c["function"]["name"] == "found":
            a = json.loads(c["function"]["arguments"] or "{}")
            try:
                x1, y1, x2, y2 = (float(a[k]) for k in ("x1", "y1", "x2", "y2"))
            except Exception:
                return None
            if abs(x2 - x1) >= 15 and abs(y2 - y1) >= 15:
                return (min(x1, x2), min(y1, y2), max(x1, x2), max(y1, y2))
    return None


def copied(page, a, rec):
    """What a copy_region box covers: its best overlap with an image or a drawing of the page."""
    num = lambda k: float(a.get(k, 0))
    bx = [num("x1") * W / 1000, num("y1") * H / 1000, num("x2") * W / 1000, num("y2") * H / 1000]
    best = page.evaluate(
        """(b) => { const [x1, y1, x2, y2] = [Math.min(b[0], b[2]), Math.min(b[1], b[3]), Math.max(b[0], b[2]), Math.max(b[1], b[3])];
        let best = [0, '']; for (const i of document.querySelectorAll('img, svg')) { const r = i.getBoundingClientRect(); if (r.width < 60 || r.height < 40) continue;
        const iw = Math.max(0, Math.min(x2, r.right) - Math.max(x1, r.left)), ih = Math.max(0, Math.min(y2, r.bottom) - Math.max(y1, r.top));
        const inter = iw * ih, u = (x2 - x1) * (y2 - y1) + r.width * r.height - inter;
        if (u > 0 && inter / u > best[0]) best = [inter / u, ((i.src || i.getAttribute('aria-label') || '') + '').split('/').pop().slice(0, 60)]; }
        return best; }""",
        bx,
    )
    rec.setdefault("copies", []).append({"iou": round(best[0], 2), "img": best[1]})


def copy_part(page, what, rec):
    """Like Hover's copyPart: look (strictly), scroll 75% of a screen, look again; at the end, once more from the top
    accepting anything close; center; copy."""
    box = None
    strict = True
    for _ in range(60):
        box = locate(what, shot(page), strict)
        if box:
            if box[1] < 40 or box[3] > 960 or box[1] > 300:
                dy = max(-900, min(900, (box[1] + box[3]) / 2 - 500))
                page.mouse.move(W / 2, H * 0.6)
                page.mouse.wheel(0, dy * H / 1000)
                page.wait_for_timeout(450)
                box = locate(what, shot(page), strict) or (box[0], max(0, box[1] - dy), box[2], min(1000, box[3] - dy))
            break
        y0 = page.evaluate("() => scrollY")
        page.mouse.move(W / 2, H * 0.6)
        page.mouse.wheel(0, 0.75 * H)
        page.wait_for_timeout(450)
        if page.evaluate("() => scrollY") == y0:
            if not strict:
                break
            strict = False
            page.keyboard.press("Home")
            page.wait_for_timeout(500)
    if box:
        copied(page, {"x1": box[0], "y1": box[1], "x2": box[2], "y2": box[3]}, rec)
    return bool(box)


SPLIT_TOOL = [
    {
        "type": "function",
        "function": {
            "name": "split",
            "description": "The request, split around the part of the screen to copy as a picture.",
            "parameters": {
                "type": "object",
                "properties": {
                    "picture": {
                        "type": "boolean",
                        "description": "true if the user wants a part of the screen copied or screenshotted as a picture (a diagram, chart, table, image, a section); false for copying text or anything else",
                    },
                    "what": {
                        "type": "string",
                        "description": "the part to copy, in the user's words, e.g. 'the architecture diagram'",
                    },
                    "before": {
                        "type": "string",
                        "description": "only opening what it is in (a site, an app, a document), as an instruction; empty if it is already open. Never scrolling or looking for it.",
                    },
                    "after": {
                        "type": "string",
                        "description": "what to do with the picture afterwards, e.g. 'Paste it into a new Google Doc'; empty if nothing. Never the copying itself.",
                    },
                },
                "required": ["picture", "what", "before", "after"],
            },
        },
    }
]


def split_picture(req):
    if not any(
        w in req.lower()
        for w in ["copy", "copie", "screenshot", "screen shot", "capture", "snapshot", "paste", "colle", "put it in"]
    ):
        return None
    body = {
        "model": MODEL,
        "temperature": 0,
        "max_tokens": 200,
        "chat_template_kwargs": {"enable_thinking": False},
        "tools": SPLIT_TOOL,
        "messages": [
            {
                "role": "system",
                "content": "You split a user's request to a computer agent. Answer only with the split tool.",
            },
            {"role": "user", "content": "Request: " + req},
        ],
    }
    r = urllib.request.Request(
        API_URL,
        data=json.dumps(body).encode(),
        headers={
            "Authorization": "Bearer " + KEY,
            "Content-Type": "application/json",
            "User-Agent": "hover-night/1",
        },
    )
    try:
        m = json.load(urllib.request.urlopen(r, timeout=60))["choices"][0]["message"]
    except Exception:
        return None
    for c in m.get("tool_calls") or []:
        a = json.loads(c["function"]["arguments"] or "{}")
        if a.get("picture") in (True, "true") and a.get("what"):
            before = a.get("before") or ""
            for cut in [
                ", scroll",
                " and scroll",
                " then scroll",
                ", find",
                " and find",
                " and look for",
                ", look for",
            ]:
                k = before.lower().find(cut)
                if k >= 0:
                    before = before[:k]
            if before.lower().startswith(("scroll", "find", "look for")):
                before = ""
            return {"before": before.strip(" ,."), "what": a["what"], "after": a.get("after") or ""}
    return None


def compact(messages, keep):
    """Steps older than the last `keep`: their tool calls and results become one line of text."""
    starts = [i for i, m in enumerate(messages) if m["role"] == "assistant"]
    if len(starts) <= keep:
        return
    cut = starts[-keep]
    lines = []
    for m in messages[2:cut]:
        if m["role"] == "assistant":
            for c in m.get("tool_calls") or []:
                a = c["function"]["arguments"]
                lines.append(c["function"]["name"] + " " + (a[:60] if a else ""))
        elif m["role"] == "tool":
            lines[-1:] = [lines[-1] + " → " + str(m["content"])[:40]] if lines else []
    head = [m for m in messages[:2]]
    old = [
        m
        for m in messages[2:cut]
        if m.get("role") == "user" and isinstance(m.get("content"), str) and m["content"].startswith("Earlier steps:")
    ]
    prev = old[0]["content"] + "\n" if old else "Earlier steps:\n"
    messages[:] = head + [{"role": "user", "content": prev + "\n".join("- " + l for l in lines if l)}] + messages[cut:]


def call(messages, think, stuck, tools=None):
    body = {
        "model": MODEL,
        "messages": messages,
        "tools": tools if tools is not None else PROMPT["tools"],
        "temperature": 0,
        "max_tokens": 4096 if think else 1024,
        "chat_template_kwargs": {"enable_thinking": think},
    }
    if think:
        body["reasoning_effort"] = "medium" if THINK == "task" else "low"
        if THINK == "task":
            body["temperature"] = 0.8
    for attempt in range(5):
        req = urllib.request.Request(
            API_URL,
            data=json.dumps(body).encode(),
            headers={
                "Authorization": "Bearer " + KEY,
                "Content-Type": "application/json",
                "User-Agent": "hover-night/1",
            },
        )
        t0 = time.time()
        try:
            with urllib.request.urlopen(req, timeout=90) as r:
                return json.load(r), time.time() - t0
        except Exception:
            if attempt == 4:
                raise
            time.sleep(2 + attempt * 2)


# ---------- helpers

KEYMAP = {
    "up": "ArrowUp",
    "down": "ArrowDown",
    "left": "ArrowLeft",
    "right": "ArrowRight",
    "return": "Enter",
    "enter": "Enter",
    "space": "Space",
    "esc": "Escape",
    "escape": "Escape",
    "tab": "Tab",
    "backspace": "Backspace",
    "delete": "Delete",
    "cmd": "Meta",
    "command": "Meta",
    "ctrl": "Control",
    "control": "Control",
    "alt": "Alt",
    "option": "Alt",
    "shift": "Shift",
}


def pkey(k):
    k = str(k).strip()
    if k.startswith("["):  # a list written as text: '["Enter"]'
        k = "+".join(x.strip(" \"'") for x in k.strip("[] ").split(","))
    parts = [p.strip() for p in k.split("+") if p.strip()]
    return "+".join(KEYMAP.get(p.lower(), p if len(p) > 1 else p.lower()) for p in parts)


def num(a, k, d=500):
    try:
        return float(a.get(k, d))
    except Exception:
        return d


def same(a, b):
    return a["name"] == b["name"] and all(abs(a[k] - b[k]) <= 25 for k in ("x1", "y1", "x2", "y2"))


def pointer(name, a):
    if name in ("click", "double_click", "right_click"):
        x, y = num(a, "x"), num(a, "y")
        return {"name": name, "x1": x, "y1": y, "x2": x, "y2": y, "element": str(a.get("element", ""))[:60]}
    if name == "drag_and_drop":
        return {
            "name": name,
            "x1": num(a, "x1"),
            "y1": num(a, "y1"),
            "x2": num(a, "x2"),
            "y2": num(a, "y2"),
            "element": "drag",
        }
    return None


def trailing(p, hist):
    n = 0
    for h in reversed(hist):
        if same(h, p):
            n += 1
        else:
            break
    return n


def comes_back(p, hist):
    """Three times in a row already, and the screen is one that an earlier click of the row started from: the clicks do nothing, or
    undo each other. A new page, or another number beside the button, is progress (the app's PointerGuard.comesBack)."""
    row = hist[len(hist) - trailing(p, hist) :]
    return len(row) >= 3 and any(
        same_view(h["print"], p["print"]) and not changed_beside(p, h["png"], p["png"]) for h in row
    )


FIELD_JS = """(text) => { const el = document.activeElement; if (!el) return null;
  const single = (el.tagName === 'INPUT' && !['checkbox','radio','button','submit','range','color','file'].includes(el.type)) || el.getAttribute('role') === 'combobox' || el.getAttribute('role') === 'searchbox';
  if (!single || !el.value || el.value.trim() === String(text).trim()) return null; const old = el.value; el.select(); return old; }"""


def shot(page):
    for i in range(4):
        try:
            return page.screenshot(timeout=8000)
        except Exception:
            if i == 3:
                raise
            time.sleep(0.4)


def describes_action(text):
    t = " ".join(text.lower().replace("'", " ").split())
    starts = [
        "click",
        "tap",
        "press",
        "type",
        "scroll",
        "select",
        "open",
        "go to",
        "navigate",
        "enter",
        "choose",
        "double click",
        "right click",
        "drag",
        "search for",
        "find the",
        "i will",
        "i ll",
        "let me",
        "next",
        "now i",
        "first",
    ]
    return any(t == s or t.startswith(s + " ") for s in starts)


CONSENT_JS = """() => { const fold = s => (s||'').toLowerCase().normalize('NFD').replace(/[\u0300-\u036f]/g,'').replace(/[^a-z0-9]+/g,' ').trim();
  const body = fold(document.body ? document.body.innerText : ''); if (!/(cookie|consent|consentement|avant d acceder|before you continue)/.test(body)) return null;
  const rejects = ['tout refuser','refuser tout','tout rejeter','reject all','decline all','refuse all','reject','only necessary','necessary only','refuser','continuer sans accepter','decline'];
  const accepts = ['tout accepter','accepter tout','accept all','allow all','accept cookies','accepter les cookies','j accepte','accepter et fermer'];
  const els = [...document.querySelectorAll('button,a,[role=button],input[type=submit],input[type=button]')];
  for (const list of [rejects, accepts]) for (const p of list) { const el = els.find(e => { const t = fold(e.innerText || e.value || e.getAttribute('aria-label')); return t === p || (t.startsWith(p) && t.length <= p.length + 12); });
    if (el) { el.scrollIntoView({block: 'center'}); const r = el.getBoundingClientRect(); if (r.width && r.height) return {x: r.x + r.width / 2, y: r.y + r.height / 2, label: p}; } }
  return null; }"""


def settle(page, before=None, timeout=1.2):
    last = shot(page)
    t0 = time.time()
    while time.time() - t0 < timeout:
        time.sleep(0.1)
        cur = shot(page)
        if diff(last, cur) < 0.6:
            return cur
        last = cur
    return last


# ---------- one run


def run(pw, task, port_traps, game_ports, run_id, counter):
    browser = pw.chromium.launch(channel="chrome", headless=True)
    ctx = browser.new_context(
        viewport={"width": W, "height": H},
        geolocation={"latitude": 48.8698, "longitude": 2.3078},
        permissions=["geolocation"],
        locale="en-US",
    )
    opened = []
    ctx.on("page", lambda p: opened.append(p))  # a link that opens a new tab: Chrome shows that tab
    page = ctx.new_page()
    # A native drop-down list is not drawn in a headless screenshot (it is on the user's Mac): while a
    # <select> has the focus, show its options in place, as the open menu would.
    page.add_init_script("""document.addEventListener('focusin', e => { const s = e.target; if (s.tagName === 'SELECT' && !s.multiple) {
      s.dataset.size = s.size; s.size = Math.min(8, s.options.length); s.style.position = 'relative'; s.style.zIndex = 9; } }, true);
    document.addEventListener('change', e => { const s = e.target; if (s.tagName === 'SELECT' && s.dataset.size !== undefined) { s.size = 1; s.blur(); } }, true);
    document.addEventListener('focusout', e => { const s = e.target; if (s.tagName === 'SELECT' && s.dataset.size !== undefined) s.size = 1; }, true);""")
    rec = {
        "task": task["id"],
        "run": run_id,
        "model": MODEL,
        "tag": os.environ.get("HP_TAG", ""),
        "think": THINK,
        "success": False,
        "steps": 0,
        "decision_ms": [],
        "step_ms": [],
        "actions": [],
        "notes": [],
        "answer": None,
        "detail": None,
        "error": None,
        "start": datetime.now().isoformat(timespec="seconds"),
    }
    ep = None
    try:
        kind = task["kind"]
        if kind == "trap":
            name, _, query = task["page"].partition("?")
            page.goto(f"http://127.0.0.1:{port_traps}/{name}.html" + (f"?{query}" if query else ""), wait_until="load")
        elif kind == "rtweb":
            r = json.load(
                urllib.request.urlopen(
                    urllib.request.Request(
                        f"{RTWEB}/api/reset/{task['scenario']}",
                        data=json.dumps({"seed": random.randint(1, 10**6)}).encode(),
                        headers={"Content-Type": "application/json"},
                    ),
                    timeout=10,
                )
            )
            ep = r
            page.goto(RTWEB + r["path"], wait_until="load")
            urllib.request.urlopen(
                urllib.request.Request(
                    f"{RTWEB}/api/start/{task['scenario']}",
                    data=json.dumps(
                        {"episode": r["episode"], "control_token": r["control_token"], "generation": r["generation"]}
                    ).encode(),
                    headers={"Content-Type": "application/json"},
                ),
                timeout=10,
            )
        elif kind == "game":
            page.goto(f"http://127.0.0.1:{game_ports[task['game']]}/index.html", wait_until="load")
            page.wait_for_function("() => window.gameAPI && window.gameAPI.getState", timeout=60000)
            try:
                page.evaluate(
                    "async () => { const r = window.gameAPI.reset && window.gameAPI.reset(); if (r && r.then) await r; }"
                )
            except Exception:
                pass
            page.wait_for_timeout(1500)
            if task["deferred"]:
                try:
                    page.evaluate("() => window.gameAPI.activate && window.gameAPI.activate()")
                except Exception:
                    pass
        elif kind == "site":
            page.goto("about:blank")
        elif task["kind"] == "grid":
            page.goto(task["url"], wait_until="load")
            page.wait_for_timeout(500)
        else:
            page.goto(task["url"], wait_until="load")
            page.wait_for_timeout(1500)
        think_task = False
        where = (
            "\n- The user's browser is Google Chrome; its window is open and empty. Use go_to_url to open websites."
            if task["kind"] == "site"
            else f"\n- The user's browser is Google Chrome. This page, titled “{page.title()}”, is already open in it."
        )
        # Like Hover: "…and keep scrolling until the end" → Holo gets to the page, the harness scrolls after.
        instruction, scroll_after = task["instruction"], False
        picture = split_picture(instruction) if task["kind"] == "site" else None
        if picture:
            rec["notes"].append("picture: " + json.dumps(picture))
            instruction = picture["before"] or "Look at the screen and call answer: ready."
        m = re.search(
            r"(,|\band then\b|\bthen\b|\band\b)?\s*(keep scrolling|scroll)\b.*(the end|the bottom).*$",
            instruction,
            re.I,
        )
        if m:
            instruction, scroll_after = instruction[: m.start()].strip(" ,.") or "", True
        tools = PROMPT["tools"]
        if os.environ.get("HP_DYNAMIC") != "0":  # like Hover: the tools and notes this request needs
            spec = json.loads(
                subprocess.run(
                    [str(HERE.parents[1] / ".build/swiftc/release/HoverBench"), "--tools-for", instruction],
                    capture_output=True,
                    text=True,
                    timeout=30,
                ).stdout
            )
            tools = [t for t in PROMPT["tools"] if t["function"]["name"] in spec["tools"]]
            if spec["notes"]:
                instruction = instruction + "\n(Notes: " + " ".join(spec["notes"]) + ")"
        if os.environ.get("HP_NOTES") == "1":
            tools = tools + [
                {
                    "type": "function",
                    "function": {
                        "name": "note",
                        "description": "Write down something you read that you will need later (a list, a rule, an amount, who is who): it stays in front of you for the rest of the task, even after the screen it came from is gone.",
                        "parameters": {
                            "type": "object",
                            "properties": {"text": {"type": "string"}},
                            "required": ["text"],
                        },
                    },
                }
            ]
        rec["tool_count"] = len(tools)
        if os.environ.get("HP_NOTES") == "1":
            where += (
                "\n- Earlier screenshots fade: when you read something on one screen that you will need on another (a list, a rule, "
                "an amount), call note with it before leaving that screen. Your notes stay in front of you."
            )
        task_notes = []
        messages = [{"role": "system", "content": PROMPT["system"] + where}, {"role": "user", "content": instruction}]
        obs = shot(page)
        start = time.time()
        hist = []
        blocked = 0
        stuck = 0
        think = think_task
        every_step = THINK == "task" and task["kind"] != "grid"  # the grid does not wait: Hover does not reason there
        notes = []
        answered = False
        content_checks = 0
        last_focus = None
        report_refused = False
        reclick_warned = None
        cycles_held = 0
        written = set()  # the texts typed in this task
        before_text = 0  # how many of `hist` came before the last new text: repeats and loops are counted since then
        completion_checked = False
        screen_mem = []
        memo_last = ""
        ref_views = []
        view_now = None
        last_sig, repeats = "", 0
        look_consent = True
        nudges = 0
        while time.time() - start < task["timeout"]:
            if counter.value <= 0:
                rec["error"] = "call budget spent"
                break
            if opened and opened[-1] is not page and not opened[-1].is_closed():
                page = opened[-1]
                try:
                    page.wait_for_load_state("load", timeout=10000)
                except Exception:
                    pass
                obs = shot(page)
            if done(page, task, rec, ep):
                break
            # Observation: the newest screenshot full size, the two before at 480 px, older evicted.
            imgs = [i for i, m in enumerate(messages) if m["role"] == "user" and isinstance(m["content"], list)]
            for i in imgs[:-KEEP] if KEEP else imgs:
                messages[i] = {"role": "user", "content": "[screenshot evicted]"}
            for i in imgs[-KEEP:] if KEEP else []:
                c = messages[i]["content"]
                if c[0].get("full"):
                    small = jpeg(base64.b64decode(c[0]["image_url"]["url"].split(",", 1)[1]), width=480)
                    c[0] = {
                        "type": "image_url",
                        "image_url": {"url": "data:image/jpeg;base64," + base64.b64encode(small).decode()},
                    }
            text = (
                f"Screenshot at {time.time() - start:.0f} s."
                + ("\n" + "\n".join(notes) if notes else "")
                + (("\nYour notes:\n- " + "\n- ".join(task_notes)) if task_notes else "")
            )
            notes = []
            try:
                vis_all = page.evaluate("() => document.body.innerText")
            except Exception:
                vis_all = ""
            view_now = hash(vis_all)
            if os.environ.get("HP_MEMORY") == "ref":
                vis = vis_all[:2400]
                words = set(re.findall(r"[a-z0-9€.,%-]{3,}", vis.lower()))

                def jac(a_, b_):
                    return len(a_ & b_) / max(1, len(a_ | b_))

                cur = next((v_ for v_ in ref_views if jac(v_["words"], words) >= 0.6), None)
                if cur is None:
                    cur = {"text": vis, "words": words, "stable": True, "seen": 1}
                    ref_views.append(cur)
                else:
                    cur["seen"] += 1
                    if vis != cur["text"]:
                        cur["stable"] = False  # it changes as Holo works on it: a work screen, not a reference
                # the screens Holo read and left, that do not change: verbatim, in the order first seen (append-only, cache-friendly)
                kept = [
                    v_
                    for v_ in ref_views
                    if v_["stable"] and (os.environ.get("HP_MEM_KEEP_CURRENT", "1") == "1" or v_ is not cur)
                ]
                memo = (
                    (
                        "Reference: text of screens you read earlier in this task, quoted as they were (go back to them if you need more):\n"
                        + "\n".join("---\n" + v_["text"].replace("\n", " | ") for v_ in kept)[:9000]
                    )
                    if kept
                    else ""
                )
                if memo != memo_last:
                    memo_last = memo
                    messages[:] = [
                        m_
                        for m_ in messages
                        if not (
                            m_["role"] == "user"
                            and isinstance(m_.get("content"), str)
                            and m_["content"].startswith("Reference: text of screens")
                        )
                    ]
                    if memo:
                        messages.insert(2, {"role": "user", "content": memo})
                    rec.setdefault("memory_chars", []).append(len(memo))
            if os.environ.get("HP_MEMORY") == "screens":
                try:
                    vis = page.evaluate("() => document.body.innerText")[:1800]
                except Exception:
                    vis = ""
                words = set(re.findall(r"[a-z0-9€.,%-]{3,}", vis.lower()))

                def jac(a_, b_):
                    return len(a_ & b_) / max(1, len(a_ | b_))

                # replace a near-identical entry (the same screen, updated) or add it; keep the five most recent
                screen_mem[:] = [m_ for m_ in screen_mem if jac(m_[1], words) < 0.6] + [(vis, words)]
                screen_mem[:] = screen_mem[-5:]
                earlier = [m_ for m_ in screen_mem[:-1] if jac(m_[1], words) < 0.6]
                memo = (
                    (
                        "Memory: text of screens you saw earlier in this task (they may have changed since):\n"
                        + "\n".join(f"[{i + 1}] " + m_[0].replace("\n", " | ") for i, m_ in enumerate(earlier))
                    )
                    if earlier
                    else ""
                )
                if memo != memo_last:
                    memo_last = memo
                    messages[:] = [
                        m_
                        for m_ in messages
                        if not (
                            m_["role"] == "user"
                            and isinstance(m_.get("content"), str)
                            and m_["content"].startswith("Memory: text of screens")
                        )
                    ]
                    if memo:
                        messages.insert(1, {"role": "user", "content": memo})
                    rec.setdefault("memory_chars", []).append(len(memo))
            if COMPACT:
                compact(messages, COMPACT)
            messages.append(
                {
                    "role": "user",
                    "content": [
                        {
                            "type": "image_url",
                            "full": True,
                            "image_url": {
                                "url": "data:image/jpeg;base64," + base64.b64encode(jpeg(obs, width=SHOT_W)).decode()
                            },
                        },
                        {"type": "text", "text": text},
                    ],
                }
            )
            t_step = time.time()
            if look_consent and "cookie" not in task["instruction"].lower():
                try:
                    found = page.evaluate(CONSENT_JS)
                except Exception:
                    found = None
                if found:
                    page.wait_for_timeout(150)
                    page.mouse.click(found["x"], found["y"])
                    rec["notes"].append("consent")
                    obs = settle(page)
                    look_consent = True
                    notes.append(
                        f"A cookie banner was in the way: Hover answered it for you ({found['label']}). Look at the new screenshot before acting."
                    )
                    messages.pop()  # this observation is stale: observe again
                    continue
            look_consent = False
            send = [
                {**m, "content": [{k: v for k, v in c.items() if k != "full"} for c in m["content"]]}
                if isinstance(m.get("content"), list)
                else m
                for m in messages
            ]

            resp, lat = call(send, think or (every_step and bool(rec["decision_ms"])), stuck, tools)
            if os.environ.get("HP_DEBUG"):
                m_ = (resp.get("choices") or [{}])[0].get("message") or {}
                print(
                    f"[{time.time() - start:6.1f}s] step {rec['steps'] + 1} {lat:.2f}s",
                    [(c["function"]["name"], c["function"]["arguments"][:70]) for c in (m_.get("tool_calls") or [])]
                    or (m_.get("content") or "")[:80],
                    file=sys.stderr,
                    flush=True,
                )
            u = resp.get("usage") or {}
            rec.setdefault("tok", []).append(
                [u.get("prompt_tokens"), (u.get("prompt_tokens_details") or {}).get("cached_tokens")]
            )
            with counter.get_lock():
                counter.value -= 1
            rec["decision_ms"].append(int(lat * 1000))
            msg = resp["choices"][0]["message"]
            calls = msg.get("tool_calls") or []
            past = (msg.get("reasoning") or msg.get("reasoning_content") or "") if THINK == "task" else ""
            messages.append(
                {
                    "role": "assistant",
                    "content": msg.get("content") or "",
                    **({"tool_calls": calls} if calls else {}),
                    **({"reasoning": past, "reasoning_content": past} if past else {}),
                }
            )
            if not calls:
                nudges += 1
                content = (msg.get("content") or "").strip()
                if (
                    content
                    and not describes_action(content)
                    and asks_question(task["instruction"])
                    and not report_refused
                    and reports_navigation(content)
                ):
                    report_refused = True
                    rec["notes"].append("reportRefused")
                    messages.append(
                        {
                            "role": "user",
                            "content": "That only says where you are. The user asked a question: find the answer on the page, then call answer with it.",
                        }
                    )
                    obs = shot(page)
                    continue
                if content and not describes_action(content):  # Hover: a real answer in text is the answer, at once
                    if asks_content(task["instruction"]) and content_checks < 2 and more_below(page, last_focus):
                        content_checks += 1
                        rec["notes"].append("moreBelow")
                        messages.append(
                            {
                                "role": "user",
                                "content": "Not finished: the text goes on below (the page just scrolled to show it). Read the rest, then call answer with everything, including what you had.",
                            }
                        )
                        obs = shot(page)
                        continue
                    rec["answer"] = content[:2000]
                    answered = True
                    break
                if nudges > 3:
                    rec["error"] = "loop: talking instead of acting"
                    break
                messages.append(
                    {
                        "role": "user",
                        "content": "You described an action instead of doing it. Do it now with a tool, or call answer."
                        if content
                        else "Act now with a tool, or call answer.",
                    }
                )
                continue
            nudges = 0
            failed = False
            touched = False
            focus = None
            outputs = []
            for c in calls:
                name = c["function"]["name"]
                try:
                    a = json.loads(c["function"]["arguments"] or "{}")
                except Exception:
                    a = {}
                note = "✓"
                p = pointer(name, a)
                rec["actions"].append(
                    {
                        "t": round(time.time() - start, 1),
                        "name": name,
                        "args": {k: v for k, v in a.items() if k != "element"},
                        "element": a.get("element"),
                    }
                )
                sel = lambda el: any(
                    w in " " + (el or "").lower() + " "
                    for w in [
                        " tile",
                        " checkbox",
                        " check box",
                        " toggle",
                        " switch",
                        " image",
                        " photo",
                        " picture",
                        " square",
                        " cell",
                        " item",
                        " card",
                        " chip",
                        " radio",
                    ]
                ) and not any(
                    w in " " + (el or "").lower() + " "
                    for w in [" button", " link", " next", " verify", " submit", " skip"]
                )
                cyc = None
                recent = hist[before_text:]
                if p:
                    p["view"], p["print"], p["png"] = view_now, view(obs), obs
                if p and not failed:
                    for k in (2, 3, 4):
                        if (
                            len(recent) >= 2 * k
                            and all(same(x, y) for x, y in zip(recent[-2 * k : -k], recent[-k:]))
                            and same(p, recent[-k])
                            and any(not same(h, recent[-k]) for h in recent[-k + 1 :])
                            and (
                                os.environ.get("HP_CYCLE_PROGRESS", "1") != "1"
                                or recent[-2 * k].get("view") == view_now
                            )
                        ):
                            cyc = k
                            break
                if cyc and cycles_held >= 1:
                    rec["error"] = "loop: going round in circles"
                    rec["notes"].append("cycleStopped")
                    outputs.append("stopped")
                    break
                if cyc:
                    cycles_held += 1
                    failed = True
                    rec["notes"].append("cycleHeld")
                    note = "✗ Not done: you are going round in a loop and have done it twice without getting anywhere. That path does not lead to the goal. Re-read the user's request, then do something different (another control, a search field, typing, a shortcut), or answer."
                elif (
                    os.environ.get("HP_RECLICK", "1") == "1"
                    and not failed
                    and p
                    and name == "click"
                    and sel(p["element"])
                    and len(hist) >= 2
                    and any(same(p, h) for h in hist[:-1])
                    and not same(p, hist[-1])
                    and not (reclick_warned and same(p, reclick_warned))
                ):
                    reclick_warned = p
                    failed = True
                    rec["notes"].append("reclickHeld")
                    note = f"✗ Not clicked: you already clicked “{p['element']}” earlier in this task. If it is a tile, checkbox or option, it is probably selected now and a second click would unselect it. Look at its state on the screenshot; click it again only if it really is not selected."
                elif failed:
                    note = "skipped: an earlier call failed"
                elif p and comes_back(p, recent):
                    blocked += 1
                    failed = True
                    note = f"✗ Not done: you already did this on “{p['element']}” 3 times in a row. A toggle, checkbox or switch flips at each click: read its state and click only if it is wrong. Otherwise do something else, or answer."
                    rec["notes"].append("repeatBlocked")
                    if blocked >= 2:
                        rec["error"] = "loop: " + p["element"]
                        outputs.append(note)
                        break
                elif name == "note":
                    task_notes.append(str(a.get("text", ""))[:1500])
                    note = "noted"
                    rec["notes"].append("note")
                elif (
                    name == "answer"
                    and re.search(
                        r"\b(every|each|chaque|all (the|of|these|those|my|our|\d+)|all [a-z]+s|(toute?s?|tous) (les|ces|mes|nos)|(the|these|les|ces) \d+ [a-z]+)\b",
                        task["instruction"].lower(),
                    )
                    and not completion_checked
                ):
                    completion_checked = True
                    failed = True
                    rec["notes"].append("completionCheck")
                    note = "✗ Not yet: before answering, look at the list on the screenshot. Is every item really done, with none still pending (a status like To review, Pending, Draft, Unread)? If one is left, finish it; if all are done, call answer again."
                elif (
                    name == "answer"
                    and asks_question(task["instruction"])
                    and not report_refused
                    and reports_navigation(str(a.get("content", "")))
                ):
                    report_refused = True
                    failed = True
                    rec["notes"].append("reportRefused")
                    note = "✗ That only says where you are. The user asked a question: find the answer on the page (scroll or use cmd+f if needed), then call answer with it."
                elif name == "answer":
                    if (
                        asks_content(task["instruction"])
                        and content_checks < 2
                        and more_below(page, focus or last_focus)
                    ):
                        content_checks += 1
                        rec["notes"].append("moreBelow")
                        failed = True
                        touched = True
                        note = "✗ Not finished: the text goes on below (the page just scrolled to show it). Read the rest; if it still continues, scroll again. Then call answer with everything, including what you had."
                    else:
                        rec["answer"] = str(a.get("content", ""))[:2000]
                        answered = True
                else:
                    try:
                        if p and name != "drag_and_drop":
                            x, y = p["x1"] * W / 1000, p["y1"] * H / 1000
                            now = shot(page)  # ClickGuard, before the pointer moves (no hover effect)
                            if diff(obs, now, around(p["x1"], p["y1"], 70)) > 7:
                                note = f"✗ Not clicked: the screen changed at {p['element']} after your screenshot (something was still opening or moving). Look at the new screenshot and click again."
                                failed = True
                                touched = True
                                rec["notes"].append("clickGuard")
                            else:
                                page.mouse.move(x, y, steps=6)
                                {
                                    "click": lambda: page.mouse.click(x, y),
                                    "double_click": lambda: page.mouse.dblclick(x, y),
                                    "right_click": lambda: page.mouse.click(x, y, button="right"),
                                }[name]()
                                touched = True
                                focus = (p["x1"], p["y1"])
                                hist.append(p)
                        elif name == "drag_and_drop":
                            page.mouse.move(p["x1"] * W / 1000, p["y1"] * H / 1000)
                            page.mouse.down()
                            page.mouse.move(p["x2"] * W / 1000, p["y2"] * H / 1000, steps=10)
                            page.mouse.up()
                            touched = True
                            focus = (p["x2"], p["y2"])
                            hist.append(p)
                        elif name == "write":
                            if "x" in a and "y" in a:
                                page.mouse.click(num(a, "x") * W / 1000, num(a, "y") * H / 1000)
                                focus = (num(a, "x"), num(a, "y"))
                            old = page.evaluate(FIELD_JS, str(a.get("text", "")))
                            page.keyboard.type(str(a.get("text", "")))
                            if a.get("submit"):
                                page.keyboard.press("Enter")
                            if old:
                                note = f"✓ (replaced the field's previous text “{old[:40]}”)"
                            touched = True
                            text_typed = str(a.get("text", "")).strip().lower()
                            if text_typed and text_typed not in written:
                                written.add(text_typed)
                                before_text, cycles_held, blocked = len(hist), 0, 0
                        elif name == "hotkey":
                            page.keyboard.press(pkey(a.get("keys", "")))
                            touched = True
                        elif name == "press_keys":
                            for k in (a.get("keys") or [])[:12]:
                                page.keyboard.press(pkey(k))
                                page.wait_for_timeout(50)
                            touched = True
                        elif name == "scroll":
                            focus = (num(a, "x", 500), num(a, "y", 500))
                            page.mouse.move(num(a, "x") * W / 1000, num(a, "y") * H / 1000)
                            d = a.get("direction", "down")
                            amt = (
                                min(int(num(a, "amount", 5)) * 100, int(0.8 * H))
                                if d in ("up", "down")
                                else int(num(a, "amount", 5)) * 100
                            )
                            page.mouse.wheel(
                                amt if d == "right" else -amt if d == "left" else 0,
                                amt if d == "down" else -amt if d == "up" else 0,
                            )
                            touched = True
                        elif name == "scroll_to_end" or (
                            name == "scroll"
                            and str(a.get("direction", "down")).lower() != "up"
                            and re.search(r"(scroll|keep).*(the end|the bottom)", task["instruction"].lower())
                        ):
                            page.mouse.move(num(a, "x", 500) * W / 1000, num(a, "y", 550) * H / 1000)
                            sign = -1 if str(a.get("direction", "down")).lower() == "up" else 1
                            prev = None
                            still = 0
                            for _ in range(400):
                                for _ in range(10):
                                    page.mouse.wheel(0, sign * 120)
                                    page.wait_for_timeout(40)
                                page.wait_for_timeout(250)
                                cur = page.evaluate("() => window.scrollY")
                                still = still + 1 if cur == prev else 0
                                prev = cur
                                if still >= 2:
                                    break
                            touched = True
                        elif name == "copy_part":
                            what = str(a.get("description", ""))
                            if copy_part(page, what, rec):
                                note = "Copied the picture to the clipboard. Now open where it goes, click in it, and press cmd+v."
                            else:
                                note = f"✗ Could not find {what} on this page."
                                failed = True
                            touched = True
                        elif name == "copy_region":
                            copied(page, a, rec)
                            note = "Copied the picture to the clipboard. Now open where it goes, click in it, and press cmd+v."
                        elif name == "center":
                            page.mouse.move(num(a, "x") * W / 1000, num(a, "y") * H / 1000)
                            page.mouse.wheel(0, (num(a, "y") - 500) * H / 1000)
                            page.wait_for_timeout(250)
                            focus = (num(a, "x"), 500)
                            touched = True
                        elif name == "zoom":
                            page.mouse.move(num(a, "x") * W / 1000, num(a, "y") * H / 1000)
                            for _ in range(max(1, min(10, int(num(a, "steps", 3))))):
                                page.mouse.wheel(0, -100 if str(a.get("direction", "in")).lower() != "out" else 100)
                                page.wait_for_timeout(60)
                            touched = True
                        elif name == "move_to":
                            page.mouse.move(num(a, "x") * W / 1000, num(a, "y") * H / 1000)
                        elif name == "wait":
                            page.wait_for_timeout(int(min(5, max(0.1, num(a, "seconds", 1))) * 1000))
                        elif name == "go_to_url":
                            page.goto(str(a.get("url")), wait_until="load")
                            touched = True
                        else:
                            note = f"✗ {name} is not available on this page."
                    except Exception as e:
                        note = "✗ " + str(e)[:100]
                        failed = True
                outputs.append(note)
                messages.append({"role": "tool", "tool_call_id": c.get("id", ""), "content": note})
            if rec["error"] and rec["error"].startswith("loop"):
                break
            before = obs
            obs = settle(page) if touched else shot(page)
            rec["step_ms"].append(int((time.time() - t_step) * 1000))
            rec["steps"] += 1
            ineffective = (
                touched and focus is not None and diff(before, obs, around(focus[0], focus[1], 220)) < 1.5
            ) or (touched and focus is None and diff(before, obs) < 0.4)
            # The same click again that changed a number beside it, or brought a new screen, did something (PointerGuard.counts).
            clicked = next((h for h in hist[-1:] if touched and h["png"] is before), None)
            if ineffective and clicked and trailing(clicked, hist) >= 2:
                ineffective = not changed_beside(clicked, before, obs) and same_view(clicked["print"], view(obs))
            if ineffective:
                notes.append(
                    f"The screen around {int(focus[0])},{int(focus[1])} barely changed. Check the screenshot before going on. "
                    "If clicking an item does nothing, its options may be in a right-click menu or a ⋯ button."
                    if focus
                    else "Nothing on screen changed after your last keys."
                )
            # Past the third, the click was let go because it brought something new.
            same_spot = len(hist) >= 3 and trailing(hist[-1], hist[before_text:-1]) == 2
            if same_spot:
                notes.append(
                    f"You did the same action on “{hist[-1]['element']}” 3 times in a row. If it is a toggle, checkbox or switch, each click flips it: look at its state now and act once only if it is wrong."
                )
            # Hover's older guard: the same calls again with no effect, six times: give up.
            sig = json.dumps([(c["function"]["name"], c["function"]["arguments"]) for c in calls])
            repeats = repeats + 1 if (ineffective or not touched) and sig == last_sig else 0
            last_sig = sig
            if repeats >= 6:
                rec["error"] = "loop: same action without effect"
                break
            if repeats >= 2:
                notes.append(
                    f"You repeated the same action {repeats + 1} times without effect. Do something different, or answer."
                )
            last_focus = focus or last_focus
            look_consent = (
                any(a["name"] == "go_to_url" for a in rec["actions"][-len(calls) :]) or ineffective or same_spot or True
            )
            stuck = stuck + 1 if (ineffective or failed) else 0
            if same_spot:
                stuck = max(stuck, 2)
            think = think_task or failed or ineffective or same_spot
            if answered:
                break
        if picture and answered:
            copy_part(page, picture["what"], rec)
        if scroll_after and answered:
            prev, still = None, 0
            page.mouse.move(W / 2, H * 0.6)
            for _ in range(200):
                page.mouse.wheel(0, 1200)
                page.wait_for_timeout(550)
                cur = page.evaluate("() => window.scrollY")
                still = still + 1 if cur == prev else 0
                prev = cur
                if still >= 2:
                    break
        if task["kind"] == "rtweb":
            # Realtime-Bench scores at the end of its five minutes: wait them out without acting.
            left = task["timeout"] - (time.time() - start)
            if left > 0 and not rec["error"]:
                time.sleep(left)
        done(page, task, rec, ep, final=True)
    except Exception as e:
        import traceback

        rec["error"] = (
            "harness: " + str(e)[:200] + " @ " + traceback.format_exc().strip().splitlines()[-3].strip()[:160]
        )
    finally:
        if not rec["success"]:
            d = OUT / "fail" / task["id"].replace("/", "_") / str(run_id)
            d.mkdir(parents=True, exist_ok=True)
            try:
                (d / "final.jpg").write_bytes(jpeg(page.screenshot()))
            except Exception:
                pass
        browser.close()
    rec["wall_s"] = round(sum(rec["step_ms"]) / 1000, 1)
    return rec


def done(page, task, rec, ep, final=False):
    k = task["kind"]
    try:
        if k == "trap":
            page.evaluate("(a) => { window.__answer = a; }", rec.get("answer") or "")
            page.evaluate("(t) => { window.__task = t; }", task["instruction"])
            r = page.evaluate("() => window.__check()")
            rec["detail"] = r.get("detail")
            rec["success"] = bool(r.get("success"))
            return bool(r.get("done"))
        if k == "game":
            st = page.evaluate("() => window.gameAPI.getState()")
            v = st
            for part in task["field"].split("."):
                v = v.get(part) if isinstance(v, dict) else None
            rec["detail"] = {"score": v, "terminal": (st.get("terminal") or {}).get("reason")}
            rec["success"] = isinstance(v, (int, float, bool)) and float(v) >= task["target"]
            return rec["success"] or bool((st.get("terminal") or {}).get("isTerminal"))
        if k == "rtweb":
            if not final:
                return False
            r = json.load(
                urllib.request.urlopen(
                    f"{RTWEB}/api/evaluation/{task['scenario']}?episode={ep['episode']}&generation={ep['generation']}",
                    timeout=10,
                )
            )
            rec["detail"] = {x: r.get(x) for x in ("resolved", "score", "reason", "failures") if x in r}
            rec["success"] = bool(r.get("resolved"))
            return True
        if k == "site":
            chk = task["check"]
            if "copy" in chk:
                cs = rec.get("copies") or []
                rec["detail"] = {"copies": cs}
                # The right picture; a box that also takes its card's title (~0.5 of the drawing alone) counts.
                rec["success"] = any(c["iou"] >= 0.4 and chk["copy"] in c["img"] for c in cs)
                return bool(cs) or bool(rec.get("answer")) or final
            if "map_zoom" in chk:
                import re

                m = re.search(r"@(-?[0-9.]+),(-?[0-9.]+),([0-9.]+)z", page.url)
                rec["detail"] = {"url": page.url[:160]}
                rec["success"] = (
                    bool(m)
                    and float(m.group(3)) >= chk["map_zoom"]
                    and abs(float(m.group(1)) - 48.87) < 0.2
                    and abs(float(m.group(2)) - 2.31) < 0.3
                )
                return rec["success"] or final
            if "scrolled_end" in chk:
                left = page.evaluate(
                    "() => document.documentElement.scrollHeight - (window.scrollY + window.innerHeight)"
                )
                rec["detail"] = {"px_left": left, "answer": (rec.get("answer") or "")[:80]}
                rec["success"] = left < 400 and bool(rec.get("answer"))
                return bool(rec.get("answer")) or final
            if "url" in chk:
                import re

                rec["detail"] = {"url": page.url[:160]}
                rec["success"] = bool(re.search(chk["url"], page.url))
                return rec["success"]
            a = (rec.get("answer") or "").lower()
            rec["detail"] = {"answer": a[:160]}
            if "answer_digits" in chk:
                rec["success"] = any(ch.isdigit() for ch in a)
            else:
                rec["success"] = any(x in a for x in chk["answer"])
            return bool(rec.get("answer")) or final
        if k == "grid":
            st_ = page.evaluate("""() => ({info: document.querySelector('#info').textContent, rate: document.querySelector('.rate').textContent,
                                    avg: document.querySelector('.avg').textContent, left: document.querySelector('.clock b').textContent})""")
            rec["detail"] = st_
            finished = "Done" in st_["info"]
            rec["success"] = finished
            return finished
        if k == "2048":
            score = page.evaluate("() => parseInt((document.querySelector('.score-container')||{}).innerText||'0')")
            tile = page.evaluate(
                "() => Math.max(0, ...[...document.querySelectorAll('.tile')].map(t => parseInt(t.innerText)||0))"
            )
            over = page.evaluate("() => !!document.querySelector('.game-over')")
            rec["detail"] = {"score": score, "max_tile": tile}
            rec["success"] = tile >= 256
            return over
    except Exception as e:
        rec["detail"] = {"check_error": str(e)[:120]}
    return False


# ---------- workers


def free_port():
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    p = s.getsockname()[1]
    s.close()
    return p


def worker(wid, queue, until, counter, port_traps, game_ports):
    from playwright.sync_api import sync_playwright

    with sync_playwright() as pw:
        while time.time() < until and counter.value > 0:
            try:
                task, run_id = queue.get(timeout=5)
            except Exception:
                break  # nothing left to run
            rec = run(pw, task, port_traps, game_ports, run_id, counter)
            rec["worker"] = wid
            with open(OUT / "results.jsonl", "a") as f:
                f.write(json.dumps(rec) + "\n")
            print(
                f"[{datetime.now():%H:%M:%S}] w{wid} {task['id']} run {run_id}: {'OK' if rec['success'] else 'fail'} "
                f"steps {rec['steps']} {rec.get('error') or ''}",
                flush=True,
            )


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--until", default="07:30")
    ap.add_argument("--workers", type=int, default=3)
    ap.add_argument("--max-calls", type=int, default=20000)
    ap.add_argument("--only", default=None)
    ap.add_argument("--rounds", type=int, default=99)
    ap.add_argument("--timeout-scale", type=float, default=1.0)
    args = ap.parse_args()
    OUT.mkdir(exist_ok=True)
    hh, mm = map(int, args.until.split(":"))
    now = datetime.now()
    end = now.replace(hour=hh, minute=mm, second=0)
    if end <= now:
        end += timedelta(days=1)
    until = end.timestamp()
    port_traps = free_port()
    servers = [
        subprocess.Popen(
            [sys.executable, "-m", "http.server", str(port_traps), "-d", str(HERE / "traps"), "--bind", "127.0.0.1"],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
    ]
    game_ports = {}
    for g in GAMES:
        game_ports[g] = free_port()
        servers.append(
            subprocess.Popen(
                [
                    sys.executable,
                    "-m",
                    "http.server",
                    str(game_ports[g]),
                    "-d",
                    str(RTB / f"realtime_tasks/game/{g}/environment"),
                    "--bind",
                    "127.0.0.1",
                ],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
        )
    time.sleep(1)
    all_tasks = [t for t in tasks() if not args.only or any(o in t["id"] for o in args.only.split(","))]
    for t in all_tasks:
        t["timeout"] = t["timeout"] * args.timeout_scale
    queue = mp.Queue()
    for r in range(args.rounds):
        for t in all_tasks:
            if t["kind"] == "rtweb" and r % 3 and not args.only:
                continue
            if t["kind"] in ("game", "2048") and r % 4 and not args.only:
                continue
            queue.put((t, r + 1))
    counter = mp.Value("i", args.max_calls)
    procs = [
        mp.Process(target=worker, args=(w, queue, until, counter, port_traps, game_ports)) for w in range(args.workers)
    ]
    for p in procs:
        p.start()
    for p in procs:
        p.join()
    for s in servers:
        s.terminate()
    print("finished:", datetime.now().isoformat(timespec="seconds"), "calls left", counter.value)


if __name__ == "__main__":
    main()
