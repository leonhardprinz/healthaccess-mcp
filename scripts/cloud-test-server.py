#!/usr/bin/env python3
"""Throwaway servers on 127.0.0.1 for `TwoDrivesTests`: synthetic data only, nothing is stored.
8766 accepts connections and never answers. 8767 is an S3 storage that takes 0.4 s per file.
8768 answers a WebDAV client with the status in the path: /401 /403 /404 /405 /500 /html /readonly /ok"""
import socket, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


class Base(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def say(self, code, body=b""):
        self.send_response(code)
        self.send_header("ETag", '"x"')
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def read(self):
        self.rfile.read(int(self.headers.get("Content-Length", 0)))

    def log_message(self, *a):
        pass


class S3(Base):
    def do_PUT(self):
        self.read(); time.sleep(0.4); self.say(200)

    def do_GET(self):
        self.say(200, b'<?xml version="1.0"?><ListBucketResult><IsTruncated>false</IsTruncated></ListBucketResult>')


class Dav(Base):
    OK = b'<?xml version="1.0"?><d:multistatus xmlns:d="DAV:"><d:response><d:href>/</d:href></d:response></d:multistatus>'

    def do_PROPFIND(self):
        self.read()
        case = self.path.strip("/").split("/")[0]
        if case in ("ok", "readonly"):
            self.say(207, self.OK)
        elif case == "html":
            self.say(200, b"<html>hello</html>")
        else:
            self.say(int(case) if case.isdigit() else 404)

    def do_MKCOL(self):
        self.say(403 if self.path.startswith("/readonly") else 201)


def silent():
    s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    s.bind(("127.0.0.1", 8766)); s.listen(50)
    keep = []
    while True:
        keep.append(s.accept())


threading.Thread(target=silent, daemon=True).start()
threading.Thread(target=ThreadingHTTPServer(("127.0.0.1", 8768), Dav).serve_forever, daemon=True).start()
ThreadingHTTPServer(("127.0.0.1", 8767), S3).serve_forever()
