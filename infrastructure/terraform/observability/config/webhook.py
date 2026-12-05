import json
from http.server import BaseHTTPRequestHandler, HTTPServer


class LabWebhook(BaseHTTPRequestHandler):
    def setup(self):
        super().setup()
        self.connection.settimeout(5)

    def log_message(self, *_args):
        # Do not persist arbitrary request paths or headers from the lab network.
        pass

    def do_GET(self):
        self.send_response(204 if self.path == "/healthz" else 404)
        self.end_headers()

    def do_POST(self):
        if self.path != "/alerts":
            self.send_error(404)
            return

        try:
            length = int(self.headers.get("Content-Length", "0"))
            if not 0 < length <= 65_536:
                self.send_error(413)
                return
            payload = json.loads(self.rfile.read(length))
            alerts = payload["alerts"]
            status = payload["status"]
            if not isinstance(alerts, list) or status not in ("firing", "resolved"):
                raise ValueError
        except (KeyError, TypeError, ValueError, TimeoutError):
            self.send_error(400)
            return

        print(json.dumps({"event": "simulated_notification", "status": status, "count": len(alerts)}))
        self.send_response(204)
        self.end_headers()


if __name__ == "__main__":
    HTTPServer(("0.0.0.0", 8080), LabWebhook).serve_forever()
