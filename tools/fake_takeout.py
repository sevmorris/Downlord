#!/usr/bin/env python3
"""A local stand-in for Google Takeout, and for any other file server, that misbehaves on request.

`localhost` plays Takeout and the file host; `127.0.0.1` plays Google's sign-in.
`/files/<n>/<any name>` is a plain file of --size random bytes: no sign-in, ranges of
any shape (`bytes=a-b` too), and Accept-Ranges. Its faults are keyed "f<n>".
Usage: fake_takeout.py [--parts N] [--size BYTES] [--port P] [--rate BYTES_PER_SEC] [--faults JSON]

Faults are per part (from 0), e.g. {"1": {"drop_after": 400000, "drops": 3}}:
  drop_after/drops  hang up after that many bytes, that many times
  stall_after/stalls  go silent after that many bytes, that many times
  no_range          ignore Range and start from 0 every time
  busy              answer 503 that many times
  expire_after/expiries  end the sign-in session after that many bytes, that many times
  page              send a web page instead of the file
  damaged           flip a byte inside the archive
For plain files only:
  fake_ranges       say Accept-Ranges but send the whole file anyway
  disposition       send this name in Content-Disposition
"""
import argparse, io, json, random, re, secrets, socketserver, sys, threading, time, zipfile
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, quote, urlsplit

JOB = "11111111-2222-3333-4444-555555555555"
STAMP = "20260101T000000Z"
args = None
lock = threading.Lock()
sessions, tokens, log, counts = set(), set(), [], {}


def name(i):
    return f"takeout-{STAMP}-1-{i + 1:03d}.zip"


def archive(i, cache={}):
    with lock:
        if i not in cache:
            rnd = random.Random(i)
            buffer = io.BytesIO()
            with zipfile.ZipFile(buffer, "w") as z:
                for n in range(4):
                    z.writestr(zipfile.ZipInfo(f"Takeout/part{i}/file{n}.bin"), rnd.randbytes(args.size // 4))
            data = bytearray(buffer.getvalue())
            if args.faults.get(str(i), {}).get("damaged"):
                data[len(data) // 2] ^= 0xFF
            cache[i] = bytes(data)
        return cache[i]


def plain(n, cache={}):
    with lock:
        if n not in cache:
            cache[n] = random.Random(1000 + n).randbytes(args.size)
        return cache[n]


def use(i, what, limit):
    with lock:
        used = counts.get((i, what), 0)
        if used >= limit:
            return False
        counts[(i, what)] = used + 1
        return True


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def send(self, status, body=b"", kind="text/html; charset=utf-8", **headers):
        self.send_response(status)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(body)))
        for k, v in headers.items():
            self.send_header(k.replace("_", "-"), v)
        self.end_headers()
        self.wfile.write(body)

    def signed_in(self):
        found = re.search(r"sid=(\w+)", self.headers.get("Cookie") or "")
        return bool(found and found.group(1) in sessions)

    def to_sign_in(self):
        here = quote(f"http://localhost:{self.server.server_port}{self.path}", safe="")
        self.send(302, Location=f"http://127.0.0.1:{self.server.server_port}/signin?continue={here}")

    def do_GET(self):
        url = urlsplit(self.path)
        q = {k: v[0] for k, v in parse_qs(url.query).items()}
        if url.path == "/log":
            return self.send(200, json.dumps(log).encode(), "application/json")
        if url.path == "/signin":
            go = f"http://localhost:{self.server.server_port}/finish?continue={quote(q['continue'], safe='')}"
            return self.send(200, f"<h1>Fake Google sign-in</h1><p>Enter your password to continue.</p><a id=go href='{go}'>Sign in</a>".encode())
        if url.path == "/finish":
            sid = secrets.token_hex(8)
            sessions.add(sid)
            return self.send(302, Location=q["continue"], Set_Cookie=f"sid={sid}; Path=/")
        if url.path == "/manage":
            if not self.signed_in():
                return self.to_sign_in()
            rows = "".join(f"<li>Part {i + 1} of {args.parts} <a href='/takeout/download?j={JOB}&i={i}&user=1'>Download</a></li>"
                           for i in range(args.parts))
            return self.send(200, f"<h1>Fake Takeout</h1><p>Your export is ready.</p><ul>{rows}</ul>".encode())
        if url.path == "/takeout/download":
            if not self.signed_in():
                return self.to_sign_in()
            token = secrets.token_hex(8)
            tokens.add(token)
            return self.send(302, Location=f"http://localhost:{self.server.server_port}/download/{name(int(q['i']))}?j={q['j']}&i={q['i']}&t={token}")
        if url.path.startswith("/download/"):
            return self.serve(int(q["i"]), q.get("t"))
        files = re.match(r"/files/(\d+)(/|$)", url.path)
        if files:
            return self.serve_plain(int(files.group(1)))
        self.send(404, b"<h1>Not found</h1>")

    def serve(self, i, token):
        fault = args.faults.get(str(i), {})
        entry = {"part": i, "range": self.headers.get("Range")}
        log.append(entry)
        if token not in tokens:
            entry["status"] = 302
            return self.to_sign_in()
        if fault.get("page"):
            entry["status"] = 200
            return self.send(200, b"<h1>This archive has expired</h1>")
        if use(str(i), "busy", fault.get("busy", 0)):
            entry["status"] = 503
            return self.send(503, b"busy", "text/plain")

        data = archive(i)
        start = 0
        asked = re.match(r"bytes=(\d+)-$", self.headers.get("Range") or "")
        if asked and not fault.get("no_range"):
            start = int(asked.group(1))
        entry["status"] = 206 if start else 200
        self.send_response(entry["status"])
        self.send_header("Content-Type", "application/zip")
        self.send_header("Content-Disposition", f'attachment; filename="{name(i)}"')
        self.send_header("ETag", f'"part{i}"')
        self.send_header("Content-Length", str(len(data) - start))
        if start:
            self.send_header("Content-Range", f"bytes {start}-{len(data) - 1}/{len(data)}")
        self.end_headers()
        self.body(str(i), data, start, len(data), entry)

    def serve_plain(self, n):
        key = f"f{n}"
        fault = args.faults.get(key, {})
        entry = {"file": n, "range": self.headers.get("Range")}
        log.append(entry)
        if fault.get("page"):
            entry["status"] = 200
            return self.send(200, b"<h1>Please click through to your download</h1>")
        if use(key, "busy", fault.get("busy", 0)):
            entry["status"] = 503
            return self.send(503, b"busy", "text/plain")

        data = plain(n)
        start, end = 0, len(data)
        asked = re.match(r"bytes=(\d+)-(\d*)$", self.headers.get("Range") or "")
        honour = asked and not fault.get("no_range") and not fault.get("fake_ranges")
        if honour and self.headers.get("If-Range") not in (None, f'"file{n}"'):
            honour = False
        if honour:
            start = int(asked.group(1))
            end = min(len(data), int(asked.group(2)) + 1) if asked.group(2) else len(data)
        partial = honour and (start, end) != (0, len(data))
        entry["status"] = 206 if partial else 200
        self.send_response(entry["status"])
        self.send_header("Content-Type", "application/octet-stream")
        if fault.get("disposition"):
            self.send_header("Content-Disposition", f'attachment; filename="{fault["disposition"]}"')
        if not fault.get("no_range"):
            self.send_header("Accept-Ranges", "bytes")
        self.send_header("ETag", f'"file{n}"')
        self.send_header("Content-Length", str(end - start))
        if partial:
            self.send_header("Content-Range", f"bytes {start}-{end - 1}/{len(data)}")
        self.end_headers()
        self.body(key, data, start, end, entry)

    def body(self, key, data, start, end, entry):
        fault = args.faults.get(key, {})
        cut = fault.get("drop_after") if use(key, "drops", fault.get("drops", 0)) else None
        stall = fault.get("stall_after") if use(key, "stalls", fault.get("stalls", 0)) else None
        expire = fault.get("expire_after") if use(key, "expiries", fault.get("expiries", 0)) else None
        sent = 0
        try:
            while start + sent < end:
                chunk = data[start + sent:min(end, start + sent + 65536)]
                for limit in (cut, stall, expire):
                    if limit is not None:
                        chunk = chunk[:max(0, limit - sent)]
                if not chunk:
                    if stall is not None and sent >= stall:
                        time.sleep(30)
                    if expire is not None and sent >= expire:
                        sessions.clear()
                        tokens.clear()
                    break
                self.wfile.write(chunk)
                sent += len(chunk)
                if args.rate:
                    time.sleep(len(chunk) / args.rate)
            self.wfile.flush()
        except (BrokenPipeError, ConnectionResetError):
            pass
        entry["sent"] = sent
        self.close_connection = True


class Server(ThreadingHTTPServer):
    daemon_threads = True

    def server_bind(self):
        # HTTPServer looks up this machine's own name here, for a server_name nothing
        # reads. Where DNS is slow to answer, that holds up every start.
        socketserver.TCPServer.server_bind(self)
        self.server_name, self.server_port = "localhost", self.server_address[1]

    def handle_error(self, *a):
        pass


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("--parts", type=int, default=3)
    p.add_argument("--size", type=int, default=2_000_000)
    p.add_argument("--port", type=int, default=0)
    p.add_argument("--rate", type=int, default=0)
    p.add_argument("--faults", type=json.loads, default={})
    p.add_argument("--signed-in", action="store_true", help="accept the session cookie sid=test from the start")
    args = p.parse_args()
    if args.signed_in:
        sessions.add("test")
    server = Server(("", args.port), Handler)
    print(server.server_port, flush=True)
    server.serve_forever()
