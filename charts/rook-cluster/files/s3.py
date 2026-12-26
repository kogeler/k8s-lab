"""Gate C's S3 client: an object put into the bucket comes back unchanged.

BUCKET_HOST, BUCKET_PORT, BUCKET_NAME, AWS_ACCESS_KEY_ID, AWS_SECRET_ACCESS_KEY
come from the ObjectBucketClaim; TIMEOUT in seconds. Signature version 4 with
Python's standard library.
"""

import datetime
import hashlib
import hmac
import os
import sys
import time
import urllib.request

HOST, PORT, BUCKET = os.environ["BUCKET_HOST"], os.environ["BUCKET_PORT"], os.environ["BUCKET_NAME"]
KEY, SECRET = os.environ["AWS_ACCESS_KEY_ID"], os.environ["AWS_SECRET_ACCESS_KEY"]
REGION = "us-east-1"


def sign(key, text):
    return hmac.new(key, text.encode(), hashlib.sha256).digest()


def request(method, path, body=b""):
    now = datetime.datetime.now(datetime.timezone.utc)
    stamp, day = now.strftime("%Y%m%dT%H%M%SZ"), now.strftime("%Y%m%d")
    digest = hashlib.sha256(body).hexdigest()
    headers = {"host": f"{HOST}:{PORT}", "x-amz-content-sha256": digest, "x-amz-date": stamp}
    if method == "PUT":
        # Signed too: the gateway refuses a content type that is not.
        headers["content-type"] = "application/octet-stream"
    names = ";".join(sorted(headers))
    canonical = "\n".join([method, path, "", *(f"{n}:{headers[n]}" for n in sorted(headers)), "", names, digest])
    scope = f"{day}/{REGION}/s3/aws4_request"
    text = "\n".join(["AWS4-HMAC-SHA256", stamp, scope, hashlib.sha256(canonical.encode()).hexdigest()])
    key = sign(sign(sign(sign(f"AWS4{SECRET}".encode(), day), REGION), "s3"), "aws4_request")
    headers["Authorization"] = f"AWS4-HMAC-SHA256 Credential={KEY}/{scope}, SignedHeaders={names}, Signature={sign(key, text).hex()}"
    call = urllib.request.Request(f"http://{HOST}:{PORT}{path}", data=body if method == "PUT" else None, method=method, headers=headers)
    with urllib.request.urlopen(call, timeout=15) as response:
        return response.read()


def main():
    deadline, last = time.monotonic() + int(os.environ["TIMEOUT"]), ""
    path, body = f"/{BUCKET}/k8s-lab-gate-c", os.urandom(1 << 20)
    while time.monotonic() < deadline:
        try:
            request("PUT", path, body)
            if request("GET", path) != body:
                sys.exit("FAIL: Gate C: the object came back changed")
            request("DELETE", path)
            print(f"Gate C: bucket {BUCKET} at {HOST}:{PORT} stored an object and gave it back")
            return
        except OSError as error:
            last = str(error)
        time.sleep(5)
    sys.exit(f"FAIL: Gate C: S3 at {HOST}:{PORT}: {last}")


if __name__ == "__main__":
    main()
