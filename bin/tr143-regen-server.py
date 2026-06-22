#!/usr/bin/env python3
"""Localhost-only helper: on any HTTP request, re-run the metrics generator
so the dashboard's Refresh button can force a fresh log parse on demand.
Exposed to the browser only via nginx at /dashboard/regen (rate-limited)."""
import json, subprocess, sys
from http.server import BaseHTTPRequestHandler, HTTPServer

GEN = "/usr/local/bin/tr143-metrics.py"
DATA = "/var/www/tr143/dashboard/data.json"


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        try:
            subprocess.run([sys.executable, GEN], check=True, timeout=30,
                           stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
            with open(DATA) as f:
                gen = json.load(f).get("generated_at")
            body = json.dumps({"status": "ok", "generated_at": gen}).encode()
            code = 200
        except Exception as e:
            body = json.dumps({"status": "error", "error": str(e)}).encode()
            code = 500
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass  # stay quiet; nginx already logs the proxied request


if __name__ == "__main__":
    HTTPServer(("127.0.0.1", 8089), Handler).serve_forever()
