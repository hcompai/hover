"""The bench's direct app launcher, as the developer service on a phone. launcher.py <simulator>"""

import re
import socket
import subprocess
import sys

s = socket.socket()
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("127.0.0.1", 8766))
s.listen()
while True:
    c, _ = s.accept()
    with c:
        id = c.recv(2000).decode(errors="replace").strip()
        do = (
            "openurl"
            if re.match(r"(https?://|calshow:)", id)
            else "launch"
            if re.fullmatch(r"[A-Za-z0-9.-]+", id)
            else None
        )
        ok = (
            do
            and subprocess.run(
                ["xcrun", "simctl", do]
                + (["--terminate-running-process"] if id == "com.apple.Preferences" else [])
                + [sys.argv[1], id],
                capture_output=True,
            ).returncode
            == 0
        )
        c.sendall(b"ok" if ok else b"error: not installed")
