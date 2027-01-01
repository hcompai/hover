#!/usr/bin/env python3
"""Copies into DiveKit/ what Hover for Mac and Windows shares with the iPhone. Usage: sync.py [ref]"""

import re
import shutil
import subprocess
import sys
from pathlib import Path

here = Path(__file__).resolve().parent
clone = here.parents[1]
ref = sys.argv[1] if len(sys.argv) > 1 else (here / "BASE").read_text().strip()
git = lambda *a: subprocess.run(["git", "-C", str(clone), *a], check=True, capture_output=True, text=True).stdout

desktop = re.compile(
    r"^\s*(?:@preconcurrency )?import (?:AppKit|ApplicationServices|Carbon|ScreenCaptureKit|CoreAudio)\b", re.M
)
# Need the desktop through another file.
left_out = set((here / "left-out.txt").read_text().split())
# Files with a desktop part at their end: kept up to this line.
cut = {"Agent/ActionGate.swift": "// MARK: reading the focus"}
# Import the desktop without using it.
free = {"Agent/HumanCheck.swift", "Model/HSignIn.swift"}
# Said to Holo, and one call to the desktop.
words = {
    "the user's Mac": "the user's iPhone",
    "NSWorkspace.shared.open($0)": "Desk.open($0)",
    "fills in, saves, saves a draft,": "fills in, saves, keeps a reminder, note, alarm or event of the user's own that invites nobody, refuses an app an access or notifications, changes how the phone looks, sounds or moves, which one tap undoes (dark mode, text size, bold text, animations, brightness, volume, autocorrection), clears or corrects one field of a form or a contact card that is being edited, even a phone number, writes in a field that is empty or shows a placeholder, a title, a search or an address, saves a draft,",
    "account: a password or security setting changes,": "account: a password, passcode, security, privacy or location setting changes,",
    # A phone screen is small: the judge sees all of it, with who a message goes to.
    "share = ring ? 0.66 : 1": "share = 1.0",
    "naming what and who, as the screen shows it, e.g. Send this email to Camille?": "naming what and who. Take the who from the screen, never from the request: read the name or number at the top of the conversation or in the To field, and give it as it is written there, e.g. Send this message to +33 6 12 34 56 78?",
}

out = here / "DiveKit"
if out.exists():
    shutil.rmtree(out)
kept = 0
for path in git("ls-tree", "-r", "--name-only", ref, "Sources/DiveKit").split():
    name = path.removeprefix("Sources/DiveKit/")
    if not name.endswith(".swift") or name.startswith("Windows/") or name in left_out:
        continue
    text = git("show", f"{ref}:{path}")
    if name in cut:
        head, mark, _ = text.partition(cut[name])
        assert mark, f"{name}: the line to cut at is gone"
        text = desktop.sub("import Foundation", head, 1)
        text = "\n".join(l for l in text.split("\n") if not desktop.match(l))
    elif name in free:
        text = desktop.sub("", text)
    elif desktop.search(text):
        continue
    for old, new in words.items():
        text = text.replace(old, new)
    text = text.replace("FileManager.default.homeDirectoryForCurrentUser", "URL.homeDirectory")
    (out / name).parent.mkdir(parents=True, exist_ok=True)
    (out / name).write_text(text)
    kept += 1


def piece(file, start):
    """One declaration of a file, with its comment, up to the brace that closes it."""
    lines = git("show", f"{ref}:Sources/DiveKit/{file}").split("\n")
    at = next(i for i, l in enumerate(lines) if start in l)
    first, depth, end = at, 0, at
    while lines[first - 1].strip().startswith("///"):
        first -= 1
    for end in range(at, len(lines)):
        code = re.sub(r'"(?:\\.|[^"\\])*"', "", lines[end])
        depth += sum(code.count(c) for c in "{[(") - sum(code.count(c) for c in ")]}")
        if depth <= 0:
            break
    return "\n".join(lines[first : end + 1])


# What the shared files read in files that stay on the desktop.
agent = [
    "static func normalize(",
    "static func ownWords(",
    "static let earlierRequest",
    "static let resumed",
    "static func asksQuestion(",
    "static func intentKey(",
    "static func isNewTask(",
    "static func isCorrection(",
    "static func observation(",
    "public enum Phase",
]
parts = [
    "import CoreGraphics\nimport Foundation\nimport ImageIO\nimport NaturalLanguage\nimport UniformTypeIdentifiers\n",
    "public enum Agent {\n" + "\n\n".join(piece("Agent/Agent.swift", a) for a in agent) + "\n}\n",
    piece("Screen/ScreenCapture.swift", "public struct Frame") + "\n",
    "public enum ScreenCapture {\n" + piece("Screen/ScreenCapture.swift", "static func encodeJPEG(") + "\n}\n",
    "enum AXTarget {\n"
    + "\n\n".join(piece("Input/AXTarget.swift", a) for a in ["static func words(", "static let filler"])
    + "\n}\n",
    piece("Input/SoundOutput.swift", "public enum VolumeChange") + "\n",
    "enum ToolSandbox {\n" + piece("Tools/ToolSandbox.swift", "static func object(") + "\n}\n",
    "public enum HoloTools {\n"
    + "\n\n".join(
        piece("Model/HoloTools.swift", a) for a in ["static func tool(", "static func isRisky(", "public struct Step"]
    )
    + "\n}\n",
]
(out / "Pieces.swift").write_text("\n".join(parts))
print(f"{kept} files from {ref}")
