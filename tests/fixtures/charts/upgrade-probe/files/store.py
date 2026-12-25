"""The upgrade probe's store: a record is confirmed once it is on the volume and in the bucket.

PUT /<n> appends n with its checksum to the volume (fsync), puts an object, and
only then answers 200. GET /verify reads everything back and answers with the
numbers found intact in each place.
"""

import datetime
import hashlib
import hmac
import http.server
import json
import os
import re
import socket
import urllib.error
import urllib.request

HOST, PORT, BUCKET = os.environ["BUCKET_HOST"], os.environ["BUCKET_PORT"], os.environ["BUCKET_NAME"]
KEY, SECRET = os.environ["AWS_ACCESS_KEY_ID"], os.environ["AWS_SECRET_ACCESS_KEY"]
LOG = "/data/records"


def content(number):
    return hashlib.sha256(f"k8s-lab {number}".encode()).hexdigest() * 64


def sign(key, text):
    return hmac.new(key, text.encode(), hashlib.sha256).digest()


def s3(method, path, body=b"", query=""):
    now = datetime.datetime.now(datetime.timezone.utc)
    stamp, day, digest = now.strftime("%Y%m%dT%H%M%SZ"), now.strftime("%Y%m%d"), hashlib.sha256(body).hexdigest()
    headers = {"host": f"{HOST}:{PORT}", "x-amz-content-sha256": digest, "x-amz-date": stamp}
    if method == "PUT":
        # Signed too: the gateway refuses a content type that is not.
        headers["content-type"] = "application/octet-stream"
    names = ";".join(sorted(headers))
    canonical = "\n".join([method, path, query, *(f"{n}:{headers[n]}" for n in sorted(headers)), "", names, digest])
    scope = f"{day}/us-east-1/s3/aws4_request"
    text = "\n".join(["AWS4-HMAC-SHA256", stamp, scope, hashlib.sha256(canonical.encode()).hexdigest()])
    key = sign(sign(sign(sign(f"AWS4{SECRET}".encode(), day), "us-east-1"), "s3"), "aws4_request")
    headers["Authorization"] = f"AWS4-HMAC-SHA256 Credential={KEY}/{scope}, SignedHeaders={names}, Signature={sign(key, text).hex()}"
    request = urllib.request.Request(f"http://{HOST}:{PORT}{path}{'?' + query if query else ''}", data=body if method == "PUT" else None, method=method, headers=headers)
    with urllib.request.urlopen(request, timeout=8) as response:
        return response.read()


class Handler(http.server.BaseHTTPRequestHandler):
    def answer(self, status, body):
        self.send_response(status)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_PUT(self):
        number = int(self.path.strip("/"))
        try:
            with open(LOG, "a", encoding="ascii") as log:
                log.write(f"{number} {content(number)}\n")
                log.flush()
                os.fsync(log.fileno())
            s3("PUT", f"/{BUCKET}/{number}", content(number).encode())
        except OSError as error:
            self.answer(503, str(error).encode())
            return
        self.answer(200, b"stored")

    def do_GET(self):
        if self.path != "/verify":
            self.answer(200, b"ok")
            return
        volume, wanted = set(), json.loads(self.headers["X-Numbers"]) if "X-Numbers" in self.headers else None
        with open(LOG, encoding="ascii") as log:
            for line in log:
                match = re.fullmatch(r"(\d+) (\w+)\n", line)
                if match and match[2] == content(match[1]):
                    volume.add(int(match[1]))
        bucket = []
        for number in wanted if wanted is not None else sorted(volume):
            try:
                if s3("GET", f"/{BUCKET}/{number}") == content(number).encode():
                    bucket.append(number)
            except urllib.error.HTTPError:
                pass
        self.answer(200, json.dumps({"volume": sorted(volume), "bucket": bucket}).encode())

    def log_message(self, *_):
        pass


class Server(http.server.ThreadingHTTPServer):
    address_family = socket.AF_INET6


if __name__ == "__main__":
    Server(("::", 8080), Handler).serve_forever()
