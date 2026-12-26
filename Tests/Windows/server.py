"""A server that misbehaves on demand, for CompatCheck network. Standard library only: python3 server.py [port] [address]"""

import base64
import gzip
import hashlib
import struct
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

BLOB = bytes(i * 7 % 251 for i in range(3_000_000))
dropped = set()


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def reply(self, status=200, body=b"", **headers):
        self.send_response(status)
        for name, value in headers.items():
            self.send_header(name.replace("_", "-"), value)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        body = self.rfile.read(int(self.headers.get("Content-Length", 0)))
        if self.path == "/digest":
            return self.reply(body=hashlib.sha256(body).hexdigest().encode())
        if self.path == "/see-other":
            return self.reply(302, Location="/echo")
        self.reply(404)

    def do_GET(self):
        path = self.path.split("?")[0]
        if path == "/echo":
            lines = [self.command + " " + self.path] + [f"{k.lower()}: {v}" for k, v in self.headers.items()]
            return self.reply(body="\n".join(lines).encode(), Content_Type="text/plain; charset=utf-8")
        if path == "/zip":
            return self.reply(
                body=gzip.compress("plié — 你好".encode()), Content_Encoding="gzip", Content_Type="text/plain"
            )
        if path == "/elsewhere":
            host, port = self.headers["Host"].rsplit(":", 1)
            return self.reply(302, Location=f"http://{host}:{int(port) + 1}/echo")
        if path == "/loop":
            return self.reply(302, Location="/loop")
        if path == "/events":
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.send_header("Transfer-Encoding", "chunked")
            self.end_headers()
            for i in range(1000):
                part = f"data: événement {i}\r\n\r\n".encode()
                # Cut anywhere, even in the middle of a letter.
                for piece in (part[:9], part[9:]):
                    self.wfile.write(b"%x\r\n%s\r\n" % (len(piece), piece))
                self.wfile.flush()
                if i < 5:
                    time.sleep(0.1)
            return self.wfile.write(b"0\r\n\r\n")
        if path == "/slow":
            time.sleep(6)
            return self.reply(body=b"late")
        if path == "/cut":
            self.send_response(200)
            self.send_header("Content-Length", "100")
            self.end_headers()
            self.wfile.write(b"half")
            self.close_connection = True
            return None
        if path == "/cut-chunks":
            self.send_response(200)
            self.send_header("Transfer-Encoding", "chunked")
            self.end_headers()
            self.wfile.write(b"4\r\nhalf\r\n")
            self.close_connection = True
            return None
        if path == "/blob":
            start = 0
            given = self.headers.get("Range")
            if given and self.headers.get("If-Range") == '"v1"':
                start = int(given.split("=")[1].split("-")[0])
            self.send_response(206 if start else 200)
            self.send_header("ETag", '"v1"')
            self.send_header("Content-Length", str(len(BLOB) - start))
            self.end_headers()
            if self.path not in dropped:
                dropped.add(self.path)
                self.wfile.write(BLOB[start : start + 1_000_000])
                self.close_connection = True
                return None
            return self.wfile.write(BLOB[start:])
        if path in ("/socket", "/refused"):
            return self.socket(path)
        self.reply(404)

    def socket(self, path):
        if path == "/refused":
            return self.reply(401)
        key = self.headers["Sec-WebSocket-Key"] + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
        self.send_response(101)
        self.send_header("Upgrade", "websocket")
        self.send_header("Connection", "Upgrade")
        self.send_header("Sec-WebSocket-Accept", base64.b64encode(hashlib.sha1(key.encode()).digest()).decode())
        self.end_headers()
        self.close_connection = True
        while True:
            head = self.rfile.read(2)
            if len(head) < 2:
                return
            size = head[1] & 127
            if size == 126:
                size = struct.unpack(">H", self.rfile.read(2))[0]
            elif size == 127:
                size = struct.unpack(">Q", self.rfile.read(8))[0]
            mask = self.rfile.read(4)
            data = bytes(b ^ mask[i % 4] for i, b in enumerate(self.rfile.read(size)))
            kind = head[0] & 15
            if kind == 8:
                return
            if kind in (9, 10):
                continue
            if data == b"close":
                return self.frame(0x88, struct.pack(">H", 1008) + b"no")
            if data == b"vanish":
                return
            # In two fragments.
            self.frame(kind, data[: size // 2])
            self.frame(0x80, data[size // 2 :])

    def frame(self, first, data):
        n = len(data)
        size = (
            bytes([n]) if n < 126 else b"\x7e" + struct.pack(">H", n) if n < 65536 else b"\x7f" + struct.pack(">Q", n)
        )
        self.wfile.write(bytes([first]) + size + data)
        self.wfile.flush()


if __name__ == "__main__":
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 8765
    address = sys.argv[2] if len(sys.argv) > 2 else "127.0.0.1"
    # The next port is another site.
    threading.Thread(target=ThreadingHTTPServer((address, port + 1), Handler).serve_forever, daemon=True).start()
    ThreadingHTTPServer((address, port), Handler).serve_forever()
