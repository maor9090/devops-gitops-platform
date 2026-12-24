"""Small HTTP service used to exercise the delivery platform.

The service is deliberately simple. FAULT_RATE makes a build misbehave on
purpose, so a release can pass every build-time check and still be a bad release.
"""

import json
import os
import random
import signal
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

from prometheus_client import Counter, Gauge, Histogram, start_http_server

VERSION = os.environ.get("APP_VERSION", "dev")
FAULT_RATE = float(os.environ.get("FAULT_RATE", "0"))

REQUESTS = Counter("http_requests_total", "HTTP requests served", ["code"])
LATENCY = Histogram(
    "http_request_duration_seconds",
    "HTTP request latency",
    buckets=(0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2.5),
)
INFO = Gauge("app_build_info", "Build metadata, always 1", ["version"])

ready = threading.Event()


class Handler(BaseHTTPRequestHandler):
    server_version = "demo-api"
    sys_version = ""

    def do_GET(self):
        # Probes stay out of the request metrics so they cannot dilute the SLI.
        if self.path == "/healthz":
            return self._reply(200, {"status": "ok"})
        if self.path == "/readyz":
            is_ready = ready.is_set()
            return self._reply(200 if is_ready else 503, {"ready": is_ready})

        start = time.perf_counter()
        if self.path != "/":
            code, body = 404, {"error": "not found"}
        elif random.random() < FAULT_RATE:
            code, body = 500, {"error": "injected fault", "version": VERSION}
        else:
            code, body = 200, {"service": "demo-api", "version": VERSION}
        self._reply(code, body)
        LATENCY.observe(time.perf_counter() - start)
        REQUESTS.labels(str(code)).inc()

    def _reply(self, code, body):
        payload = json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def log_message(self, *args):
        pass


def main():
    INFO.labels(VERSION).set(1)
    start_http_server(int(os.environ.get("METRICS_PORT", "9102")))
    server = ThreadingHTTPServer(("", int(os.environ.get("PORT", "8080"))), Handler)

    def shutdown(*_):
        # Fail readiness first so endpoints drain before the listener closes.
        ready.clear()
        threading.Timer(5, server.shutdown).start()

    signal.signal(signal.SIGTERM, shutdown)
    ready.set()
    print(json.dumps({"msg": "listening", "version": VERSION}), flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
