"""Serve fixture objects and record range transfers without serving directory listings."""

import re
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import unquote, urlsplit


root = Path(sys.argv[1]).resolve()
log = root / "http.log"


class Origin(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def record(self, count):
        requested = self.headers.get("Range", "")
        with log.open("a", encoding="utf-8") as messages:
            messages.write(f"{self.command}|{self.path}|{count}|{requested}\n")

    def serve(self, body):
        path = (root / unquote(urlsplit(self.path).path).lstrip("/")).resolve()
        if not path.is_relative_to(root) or not path.is_file():
            self.record(0)
            self.send_error(404)
            return
        size = path.stat().st_size
        start, end = 0, size - 1
        requested = self.headers.get("Range", "")
        if requested:
            match = re.fullmatch(r"bytes=(\d+)-(\d*)", requested)
            if not match:
                self.record(0)
                self.send_error(416)
                return
            start = int(match[1])
            end = min(end, int(match[2])) if match[2] else end
            if start > end:
                self.record(0)
                self.send_error(416)
                return
        count = end - start + 1
        self.record(count if body else 0)
        self.send_response(206 if requested else 200)
        if requested:
            self.send_header("Content-Range", f"bytes {start}-{end}/{size}")
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Content-Length", str(count))
        self.end_headers()
        if body:
            try:
                with path.open("rb") as source:
                    source.seek(start)
                    self.wfile.write(source.read(count))
            except (BrokenPipeError, ConnectionResetError):
                pass

    def do_GET(self):
        self.serve(True)

    def do_HEAD(self):
        self.serve(False)


with ThreadingHTTPServer(("127.0.0.1", 0), Origin) as server:
    print(server.server_address[1], flush=True)
    server.serve_forever()
