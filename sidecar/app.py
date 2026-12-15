"""HTTP sidecar for Kittygram.

Sends Kittygram's requests to Instagram with a browser's TLS and HTTP/2
fingerprint (curl_cffi / curl-impersonate) instead of lua-resty-http's
OpenSSL defaults. Kittygram keeps choosing every header; the sidecar only
changes how the connection looks.

Protocol (lib/http.lua): POST /fetch, form-encoded fields request_url,
method, body, headers (JSON list of [name, value] pairs) and proxy.
Answer: JSON {"status", "headers", "body"}, or {"error"} with HTTP 502.
"""

import json
import os
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit

from curl_cffi import requests

IMPERSONATE = os.environ.get("IMPERSONATE", "firefox160")
ALLOWED_HOSTS = [
    host.strip().lower()
    for host in os.environ.get("ALLOWED_HOSTS", "instagram.com").split(",")
    if host.strip()
]
TIMEOUT = float(os.environ.get("TIMEOUT", "30"))
PORT = int(os.environ.get("PORT", "35358"))

# The body is returned already decoded, so these no longer describe it.
DROPPED_RESPONSE_HEADERS = {"content-encoding", "content-length", "transfer-encoding"}


def url_allowed(url):
    """Only HTTPS to Instagram: the sidecar must not work as an open proxy."""
    parts = urlsplit(url)
    host = (parts.hostname or "").lower()
    return parts.scheme == "https" and any(
        host == allowed or host.endswith("." + allowed) for allowed in ALLOWED_HOSTS
    )


def fetch(fields):
    url = fields.get("request_url", "")
    if not url_allowed(url):
        raise ValueError("host not allowed")

    headers = json.loads(fields.get("headers") or "[]")
    # Kittygram chooses every header, in its order. accept-encoding goes
    # through curl so that it can decode what it asks for.
    accept_encoding = None
    request_headers = []
    for name, value in headers:
        if name.lower() == "accept-encoding":
            accept_encoding = value
        else:
            request_headers.append((name, value))

    response = requests.request(
        fields.get("method") or "GET",
        url,
        headers=request_headers,
        data=fields.get("body") or None,
        impersonate=IMPERSONATE,
        default_headers=False,
        accept_encoding=accept_encoding,
        allow_redirects=False,  # Kittygram reads Instagram's redirects itself.
        proxy=fields.get("proxy") or None,
        timeout=TIMEOUT,
    )

    response_headers = {}
    for name, value in response.headers.multi_items():
        name = name.lower()
        if name in DROPPED_RESPONSE_HEADERS:
            continue
        if name in response_headers:
            response_headers[name] += ", " + value
        else:
            response_headers[name] = value

    return {
        "status": response.status_code,
        "headers": response_headers,
        "body": response.content.decode("utf-8", "replace"),
    }


class Handler(BaseHTTPRequestHandler):
    def do_POST(self):
        if self.path != "/fetch":
            return self.answer(404, {"error": "not found"})
        length = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(length).decode("utf-8", "replace")
        fields = {key: values[0] for key, values in parse_qs(raw, keep_blank_values=True).items()}
        try:
            result = fetch(fields)
        except Exception as error:  # noqa: BLE001 - reported to Kittygram as a failed request
            return self.answer(502, {"error": f"{type(error).__name__}: {error}"})
        return self.answer(200, result)

    def do_GET(self):
        if self.path == "/health":
            return self.answer(200, {"ok": True, "impersonate": IMPERSONATE})
        return self.answer(404, {"error": "not found"})

    def answer(self, status, payload):
        data = json.dumps(payload).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, format, *args):
        # Request lines carry Instagram URLs, cookies never: keep only errors.
        pass


if __name__ == "__main__":
    print(f"kittygram-sidecar on :{PORT}, impersonating {IMPERSONATE}, hosts {ALLOWED_HOSTS}", flush=True)
    ThreadingHTTPServer(("0.0.0.0", PORT), Handler).serve_forever()
