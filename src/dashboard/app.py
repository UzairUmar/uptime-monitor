"""Status dashboard: one web page showing every monitor and its latest result.

Uses Python's built-in web server, because the servers have no internet
access to download a web framework. The load balancer sits in front of it.
"""

import html
import os
import threading
import time
from datetime import datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import boto3

MONITORS_TABLE = os.environ["MONITORS_TABLE"]
CHECKS_TABLE = os.environ["CHECKS_TABLE"]
SERVER_NAME = os.environ.get("SERVER_NAME", "local")
PORT = int(os.environ.get("PORT", "8080"))
CACHE_SECONDS = 30

dynamodb = boto3.client("dynamodb")

# Shared by all visitors, so more page views do not mean more database reads.
cache = {"page": None, "expires": 0.0}
cache_lock = threading.Lock()

PAGE = """<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta http-equiv="refresh" content="60">
<title>Uptime Monitor</title>
<style>
  :root {{ color-scheme: light dark; }}
  body {{ font: 16px/1.5 system-ui, sans-serif; max-width: 56rem; margin: 2rem auto; padding: 0 1rem; }}
  .scroll {{ overflow-x: auto; }}
  table {{ width: 100%; border-collapse: collapse; }}
  th, td {{ text-align: left; padding: .6rem .75rem .6rem 0; border-bottom: 1px solid #8884; }}
  .up {{ color: light-dark(#17692f, #6fd58b); font-weight: 600; }}
  .down {{ color: light-dark(#b3261e, #ff9a92); font-weight: 600; }}
  small {{ opacity: .75; overflow-wrap: anywhere; }}
</style>
</head>
<body>
<h1>Uptime Monitor</h1>
<div class="scroll">
<table>
<thead><tr><th>Site</th><th>Status</th><th>Response</th><th>Uptime, 24 h</th><th>Last check (UTC)</th></tr></thead>
<tbody>
{rows}
</tbody>
</table>
</div>
<p><small>Updated {updated} UTC. Served by {server}.</small></p>
</body>
</html>
"""


def list_monitors():
    pages = dynamodb.get_paginator("scan").paginate(TableName=MONITORS_TABLE)
    return [item for page in pages for item in page["Items"]]


def recent_checks(monitor_id):
    """Last 24 hours of results for one monitor, newest first."""
    since = datetime.now(timezone.utc) - timedelta(hours=24)
    return dynamodb.query(
        TableName=CHECKS_TABLE,
        KeyConditionExpression="monitor_id = :id AND checked_at >= :since",
        ExpressionAttributeValues={
            ":id": {"S": monitor_id},
            ":since": {"S": since.strftime("%Y-%m-%dT%H:%M:%SZ")},
        },
        ScanIndexForward=False,
    )["Items"]


def text(item, field, default=""):
    """Read one field and escape it, so stored text cannot inject HTML."""
    value = item.get(field, {})
    return html.escape(value.get("S") or value.get("N") or default)


def build_row(monitor):
    checks = recent_checks(monitor["monitor_id"]["S"])
    name = f"{text(monitor, 'name', 'Unnamed')}<br><small>{text(monitor, 'url')}</small>"
    if not checks:
        return f"<tr><td>{name}</td><td>No data</td><td>-</td><td>-</td><td>-</td></tr>"

    latest = checks[0]
    is_up = latest["status"]["S"] == "up"
    status = '<span class="up">Up</span>' if is_up else '<span class="down">Down</span>'
    response = f"{text(latest, 'response_ms')} ms" if is_up else "-"
    uptime = 100 * sum(check["status"]["S"] == "up" for check in checks) / len(checks)
    checked_at = text(latest, "checked_at").replace("T", " ").rstrip("Z")
    return (
        f"<tr><td>{name}</td><td>{status}</td><td>{response}</td>"
        f"<td>{uptime:.1f}%</td><td>{checked_at}</td></tr>"
    )


def get_page():
    with cache_lock:
        if cache["page"] is None or time.monotonic() >= cache["expires"]:
            monitors = sorted(list_monitors(), key=lambda m: m.get("name", {}).get("S", "").lower())
            rows = [build_row(monitor) for monitor in monitors]
            cache["page"] = PAGE.format(
                rows="\n".join(rows) or '<tr><td colspan="5">No monitors yet.</td></tr>',
                updated=datetime.now(timezone.utc).strftime("%Y-%m-%d %H:%M:%S"),
                server=html.escape(SERVER_NAME),
            )
            cache["expires"] = time.monotonic() + CACHE_SECONDS
        return cache["page"]


class Handler(BaseHTTPRequestHandler):
    timeout = 60  # seconds before a silent connection is dropped

    def do_GET(self):
        path = self.path.split("?")[0]
        if path == "/health":
            # Says only "this server is running". It does not test DynamoDB: if it
            # did, a database problem would make AWS replace every healthy server.
            self.reply(200, "ok", "text/plain")
        elif path == "/":
            try:
                self.reply(200, get_page(), "text/html")
            except Exception as error:
                print(f"Could not build page: {error}", flush=True)
                self.reply(503, "Dashboard data is unavailable. Try again shortly.", "text/plain")
        else:
            self.reply(404, "Not found", "text/plain")

    def reply(self, status, body, content_type):
        data = body.encode()
        self.send_response(status)
        self.send_header("Content-Type", f"{content_type}; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, format, *args):
        pass  # health checks would flood the log


if __name__ == "__main__":
    print(f"Listening on port {PORT}", flush=True)
    ThreadingHTTPServer(("", PORT), Handler).serve_forever()
