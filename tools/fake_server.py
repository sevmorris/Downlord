#!/usr/bin/env python3
"""A local file server that misbehaves on request.

`/files/<n>/<any name>` is a file of --size random bytes, or a sound zip of about that size when the
name ends in .zip. It sends ranges of any shape (`bytes=a-b` too) and Accept-Ranges. `/log` lists
every request for a file.
Usage: fake_server.py [--size BYTES] [--port P] [--rate BYTES_PER_SEC] [--faults JSON]

Faults are per file number, e.g. {"1": {"drop_after": 400000, "drops": 3}}:
  drop_after/drops  hang up after that many bytes, that many times, once they have had time to arrive
  drop_at_once      hang up without that wait, so that some or all of those bytes may be lost
  drop_grows        each drop comes that much later than the one before
  stall_after/stalls  go silent after that many bytes, that many times
  no_range          ignore Range and start from 0 every time
  fake_ranges       say Accept-Ranges but send the whole file anyway
  busy              answer 503 that many times
  sign_in           answer 401
  page              send a web page instead of the file
  redirect          answer 302 first, to the same file on another host (127.0.0.1)
  damaged           flip a byte in the middle of the file
  disposition       send this name in Content-Disposition
"""
import argparse, io, json, random, re, socketserver, sys, threading, time, zipfile
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlsplit

args = None
lock = threading.Lock()
log, counts, cache = [], {}, {}


def content(n, zipped):
    with lock:
        if (n, zipped) not in cache:
            rnd = random.Random(1000 + n)
            if zipped:
                buffer = io.BytesIO()
                with zipfile.ZipFile(buffer, "w") as z:
                    for i in range(4):
                        z.writestr(zipfile.ZipInfo(f"folder/file{i}.bin"), rnd.randbytes(args.size // 4))
                data = bytearray(buffer.getvalue())
            else:
                data = bytearray(rnd.randbytes(args.size))
            if args.faults.get(str(n), {}).get("damaged"):
                data[len(data) // 2] ^= 0xFF
            cache[n, zipped] = bytes(data)
        return cache[n, zipped]


def use(n, what, limit):
    """Counts one use of a fault. Which use this is, from 1, or 0 when they have run out."""
    with lock:
        used = counts.get((n, what), 0)
        if used >= limit:
            return 0
        counts[n, what] = used + 1
        return used + 1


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

    def do_GET(self):
        path = urlsplit(self.path).path
        if path == "/log":
            return self.send(200, json.dumps(log).encode(), "application/json")
        file = re.match(r"/(files|moved)/(\d+)(/.*|$)", path)
        if not file:
            return self.send(404, b"<h1>Not found</h1>")
        n = int(file.group(2))
        if file.group(1) == "files" and args.faults.get(str(n), {}).get("redirect"):
            return self.send(302, Location=f"http://127.0.0.1:{self.server.server_port}/moved/{n}{file.group(3)}")
        self.serve(n, path.endswith(".zip"))

    def serve(self, n, zipped):
        fault = args.faults.get(str(n), {})
        entry = {"file": n, "range": self.headers.get("Range")}
        log.append(entry)
        if fault.get("sign_in"):
            entry["status"] = 401
            return self.send(401, b"<h1>Sign in</h1>", WWW_Authenticate='Bearer realm="files"')
        if fault.get("page"):
            entry["status"] = 200
            return self.send(200, b"<h1>Please click through to your download</h1>")
        if use(n, "busy", fault.get("busy", 0)):
            entry["status"] = 503
            return self.send(503, b"busy", "text/plain")

        data = content(n, zipped)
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
        self.body(n, fault, data, start, end, entry)

    def body(self, n, fault, data, start, end, entry):
        drop = use(n, "drops", fault.get("drops", 0))
        cut = fault["drop_after"] + (drop - 1) * fault.get("drop_grows", 0) if drop else None
        stall = fault["stall_after"] if use(n, "stalls", fault.get("stalls", 0)) else None
        sent = 0
        try:
            while start + sent < end:
                chunk = data[start + sent:min(end, start + sent + 65536)]
                for limit in (cut, stall):
                    if limit is not None:
                        chunk = chunk[:max(0, limit - sent)]
                if not chunk:
                    if stall is not None and sent >= stall:
                        time.sleep(30)
                    # When a connection ends, macOS can throw away bytes it has received and not
                    # yet handed to the app. On GitHub's Macs that was all of them, most times.
                    if cut is not None and sent >= cut and not fault.get("drop_at_once"):
                        self.wfile.flush()
                        time.sleep(0.25)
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
    p.add_argument("--size", type=int, default=2_000_000)
    p.add_argument("--port", type=int, default=0)
    p.add_argument("--rate", type=int, default=0)
    p.add_argument("--faults", type=json.loads, default={})
    args = p.parse_args()
    server = Server(("", args.port), Handler)
    print(server.server_port, flush=True)
    server.serve_forever()
