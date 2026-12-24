import json
import threading
import unittest
import urllib.error
import urllib.request
from http.server import ThreadingHTTPServer
from unittest import mock

import server


class JoiningServer(ThreadingHTTPServer):
    # Makes server_close() wait for running requests. The handler counts a request
    # after it replies, so a late count could otherwise land in the next test.
    daemon_threads = False


class ServerTest(unittest.TestCase):
    def setUp(self):
        self.httpd = JoiningServer(("127.0.0.1", 0), server.Handler)
        threading.Thread(target=self.httpd.serve_forever, args=(0.01,), daemon=True).start()
        self.base = f"http://127.0.0.1:{self.httpd.server_port}"
        self.addCleanup(self.stop)

    def stop(self):
        self.httpd.shutdown()
        self.httpd.server_close()

    def get(self, path):
        try:
            with urllib.request.urlopen(self.base + path) as response:
                return response.status, json.load(response)
        except urllib.error.HTTPError as error:
            with error:
                return error.code, json.load(error)

    def test_root_reports_version(self):
        self.assertEqual(self.get("/"), (200, {"service": "demo-api", "version": "dev"}))

    def test_fault_rate_one_always_fails(self):
        with mock.patch.object(server, "FAULT_RATE", 1.0):
            self.assertEqual(self.get("/")[0], 500)

    def test_unknown_path_is_404(self):
        self.assertEqual(self.get("/nope")[0], 404)

    def test_readiness_follows_the_ready_flag(self):
        server.ready.clear()
        self.assertEqual(self.get("/readyz")[0], 503)
        server.ready.set()
        self.assertEqual(self.get("/readyz")[0], 200)

    def test_probes_are_not_counted_as_requests(self):
        def total():
            return sum(
                sample.value
                for metric in server.REQUESTS.collect()
                for sample in metric.samples
                if sample.name.endswith("_total")
            )

        before = total()
        self.get("/healthz")
        self.get("/")
        self.stop()
        self.assertEqual(total(), before + 1)  # only the request to "/"


if __name__ == "__main__":
    unittest.main()
