"""Steady request stream. A canary can only be judged if it receives traffic."""

import os
import time
import urllib.error
import urllib.request

TARGET = os.environ.get("TARGET_URL", "http://demo-api:8080/")
RATE = float(os.environ.get("REQUESTS_PER_SECOND", "20"))


def main():
    while True:
        try:
            # A new connection per request, so kube-proxy spreads load over pods.
            with urllib.request.urlopen(TARGET, timeout=2) as response:
                response.read()
        except (urllib.error.URLError, OSError):
            pass  # The server side counts errors.
        time.sleep(1 / RATE)


if __name__ == "__main__":
    main()
