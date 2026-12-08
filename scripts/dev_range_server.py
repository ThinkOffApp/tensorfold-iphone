#!/usr/bin/env python3
"""A small file server with HTTP Range support, for testing the model download without the internet.

It answers the same URL shape the app asks for,

    http://127.0.0.1:<port>/<owner>/<name>/resolve/<revision>/<path>

with the file <root>/<path>, whatever owner, name and revision are. Python's own http.server cannot do Range;
this one can, and it can also misbehave on purpose:

    --ignore-range          always send the whole file with status 200
    --rate N                send at most N bytes per second per connection (so a test can stop in the middle)
    --corrupt PATH[:TIMES]  flip one byte in the first TIMES answers for PATH (default 1)
    --fail PATH:STATUS[:TIMES]  answer the first TIMES requests for PATH with STATUS (default 1)
    --redirect              answer /resolve/ URLs with a 302 to /cdn/<path>, like a file host that hands large
                            files to another server

Every request is appended to --log as one JSON line. Listens on 127.0.0.1 only. Prints "PORT <n>" when ready.
Standard library only.
"""
import argparse
import json
import os
import re
import signal
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import quote, unquote, urlsplit

ARGS = None
LOCK = threading.Lock()
COUNTS = {}


def take(kind, path, limit):
    """True for the first `limit` calls with this kind and path."""
    with LOCK:
        n = COUNTS.get((kind, path), 0)
        if n >= limit:
            return False
        COUNTS[(kind, path)] = n + 1
        return True


def log(entry):
    if not ARGS.log:
        return
    with LOCK:
        with open(ARGS.log, "a", encoding="utf-8") as f:
            f.write(json.dumps(entry) + "\n")


def parse_range(header, size):
    """(first, last) for a single byte range, None when there is no usable header, 'bad' when unsatisfiable."""
    if not header:
        return None
    m = re.fullmatch(r"\s*bytes\s*=\s*(\d*)\s*-\s*(\d*)\s*", header)
    if not m or (m.group(1) == "" and m.group(2) == ""):
        return None
    if m.group(1) == "":
        n = int(m.group(2))
        if n == 0:
            return "bad"
        return max(0, size - n), size - 1
    first = int(m.group(1))
    last = int(m.group(2)) if m.group(2) != "" else size - 1
    if first >= size or last < first:
        return "bad"
    return first, min(last, size - 1)


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server_version = "dev-range-server"

    def log_message(self, fmt, *args):
        pass

    def simple(self, status, extra=None):
        self.send_response(status)
        for k, v in (extra or {}).items():
            self.send_header(k, v)
        self.send_header("Content-Length", "0")
        self.end_headers()

    def do_HEAD(self):
        self.answer(head=True)

    def do_GET(self):
        self.answer(head=False)

    def answer(self, head):
        url = unquote(urlsplit(self.path).path)
        asked = self.headers.get("Range")
        entry = {"url": url, "range": asked, "method": self.command}
        m = re.fullmatch(r"/[^/]+/[^/]+/resolve/([^/]+)/(.+)", url)
        c = re.fullmatch(r"/cdn/(.+)", url)
        if m:
            rel = m.group(2)
            if ARGS.revision and m.group(1) != ARGS.revision:
                entry["status"] = 404
                log(entry)
                return self.simple(404)
            if ARGS.redirect:
                entry["status"] = 302
                log(entry)
                return self.simple(302, {"Location": "/cdn/" + quote(rel)})
        elif c:
            rel = c.group(1)
        else:
            entry["status"] = 404
            log(entry)
            return self.simple(404)
        entry["path"] = rel
        full = os.path.normpath(os.path.join(ARGS.root, rel))
        if not full.startswith(ARGS.root + os.sep) or not os.path.isfile(full):
            entry["status"] = 404
            log(entry)
            return self.simple(404)
        for spec in ARGS.fail:
            parts = spec.split(":")
            if parts[0] == rel and take("fail", rel, int(parts[2]) if len(parts) > 2 else 1):
                entry["status"] = int(parts[1])
                log(entry)
                return self.simple(int(parts[1]))
        size = os.path.getsize(full)
        rng = None if ARGS.ignore_range else parse_range(asked, size)
        if rng == "bad":
            entry["status"] = 416
            log(entry)
            return self.simple(416, {"Content-Range": "bytes */%d" % size})
        first, last = rng if rng else (0, size - 1)
        length = last - first + 1 if size else 0
        status = 206 if rng else 200
        self.send_response(status)
        self.send_header("Content-Type", "application/octet-stream")
        self.send_header("Accept-Ranges", "none" if ARGS.ignore_range else "bytes")
        self.send_header("Content-Length", str(length))
        if rng:
            self.send_header("Content-Range", "bytes %d-%d/%d" % (first, last, size))
        self.end_headers()
        entry.update(status=status, first=first, length=length, sent=0)
        if head:
            log(entry)
            return
        corrupt = False
        for spec in ARGS.corrupt:
            parts = spec.split(":")
            if parts[0] == rel and take("corrupt", rel, int(parts[1]) if len(parts) > 1 else 1):
                corrupt = True
        entry["corrupted"] = corrupt
        sent = 0
        block = 256 * 1024 if not ARGS.rate else max(1024, min(256 * 1024, ARGS.rate // 20))
        started = time.monotonic()
        try:
            with open(full, "rb") as f:
                f.seek(first)
                while sent < length:
                    chunk = f.read(min(block, length - sent))
                    if not chunk:
                        break
                    if corrupt and sent == 0:
                        chunk = bytes([chunk[0] ^ 0xFF]) + chunk[1:]
                    self.wfile.write(chunk)
                    sent += len(chunk)
                    if ARGS.rate:
                        ahead = sent / ARGS.rate - (time.monotonic() - started)
                        if ahead > 0:
                            time.sleep(ahead)
        except (BrokenPipeError, ConnectionResetError):
            self.close_connection = True
        entry["sent"] = sent
        log(entry)


def main():
    global ARGS
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--root", required=True)
    ap.add_argument("--port", type=int, default=0)
    ap.add_argument("--revision", help="answer 404 for any other revision in the URL")
    ap.add_argument("--ignore-range", action="store_true")
    ap.add_argument("--rate", type=int, default=0)
    ap.add_argument("--corrupt", action="append", default=[])
    ap.add_argument("--fail", action="append", default=[])
    ap.add_argument("--redirect", action="store_true")
    ap.add_argument("--log")
    ap.add_argument("--die-with-parent", action="store_true", help="exit when the starting process is gone")
    ARGS = ap.parse_args()
    ARGS.root = os.path.realpath(ARGS.root)
    server = ThreadingHTTPServer(("127.0.0.1", ARGS.port), Handler)
    server.daemon_threads = True
    signal.signal(signal.SIGTERM, lambda *_: os._exit(0))
    signal.signal(signal.SIGINT, lambda *_: os._exit(0))
    if ARGS.die_with_parent:
        parent = os.getppid()

        def watch():
            while os.getppid() == parent:
                time.sleep(0.5)
            os._exit(0)

        threading.Thread(target=watch, daemon=True).start()
    print("PORT %d" % server.server_address[1], flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
