"""Exercise the live-check logic with a local stand-in, without provisioning."""
from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from threading import Thread
import unittest
from urllib.error import HTTPError

from smoke import check_origin


@contextmanager
def fixture(wrong_app=False, missing_asset=False):
    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):
            parts = self.path.strip("/").split("/")
            app = parts[0]
            status = 200
            if self.path == "/":
                body = "".join(f'<a href="/app{n}/">App {n}</a>' for n in range(1, 4))
            elif app not in {"app1", "app2", "app3"}:
                status, body = 404, "Not found"
            elif parts[-1] == "health.html":
                body = f"OK {app}"
            elif parts[-1] == "style.css":
                status, body = (404, "Missing") if missing_asset else (200, "body{}")
            else:
                marker = "app1" if wrong_app else app
                body = f'<body data-migration-app="{marker}"><link href="style.css"></body>'
            self.send_response(status)
            self.end_headers()
            self.wfile.write(body.encode())

        def log_message(self, *args):
            pass

    server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    thread = Thread(target=server.serve_forever, daemon=True)
    thread.start()
    try:
        yield f"http://127.0.0.1:{server.server_port}"
    finally:
        server.shutdown()
        server.server_close()
        thread.join()


class SmokeTest(unittest.TestCase):
    def test_three_paths_and_assets(self):
        with fixture() as base:
            check_origin(base)

    def test_wrong_backend_is_rejected(self):
        with fixture(wrong_app=True) as base:
            with self.assertRaisesRegex(AssertionError, "Wrong application"):
                check_origin(base)

    def test_missing_asset_is_rejected(self):
        with fixture(missing_asset=True) as base:
            with self.assertRaises(HTTPError):
                check_origin(base)


if __name__ == "__main__":
    unittest.main()
