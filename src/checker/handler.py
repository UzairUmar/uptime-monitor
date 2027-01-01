"""Checks every site in the monitors table and saves the results."""

import json
import os
import time
import urllib.error
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone

import boto3

REQUEST_TIMEOUT_SECONDS = 10
RETENTION_DAYS = 30
METRIC_NAMESPACE = "UptimeMonitor"  # keep in step with infra/monitoring

# Created once per container, then reused by later runs. Faster than per run.
dynamodb = boto3.resource("dynamodb")
monitors_table = dynamodb.Table(os.environ["MONITORS_TABLE"])
checks_table = dynamodb.Table(os.environ["CHECKS_TABLE"])


def list_monitors():
    """Read all sites. Scan returns up to 1 MB per page, so follow the pages."""
    page = monitors_table.scan()
    items = page["Items"]
    while "LastEvaluatedKey" in page:
        page = monitors_table.scan(ExclusiveStartKey=page["LastEvaluatedKey"])
        items.extend(page["Items"])
    return items


def check_site(monitor):
    """Request one URL and return the item to save. Never raises."""
    now = datetime.now(timezone.utc)
    result = {
        "monitor_id": monitor["monitor_id"],  # links this check to its site
        "checked_at": now.strftime("%Y-%m-%dT%H:%M:%SZ"),
        "expires_at": int(now.timestamp()) + RETENTION_DAYS * 24 * 60 * 60,
        "status": "down",
    }

    start = time.perf_counter()
    try:
        url = monitor["url"]
        # urllib also opens file:// URLs. Allow web addresses only.
        if not url.lower().startswith(("http://", "https://")):
            raise ValueError("url must start with http:// or https://")

        request = urllib.request.Request(url, headers={"User-Agent": "uptime-monitor/1.0"})
        with urllib.request.urlopen(request, timeout=REQUEST_TIMEOUT_SECONDS) as response:
            result["status_code"] = response.status
            result["status"] = "up"
    except urllib.error.HTTPError as error:
        # Site answered, but with an error such as 404 or 500.
        result["status_code"] = error.code
        result["error"] = f"HTTP {error.code}"
    except Exception as error:
        # No usable answer: DNS failure, timeout, bad certificate, missing url.
        result["error"] = str(error)[:200] or type(error).__name__

    result["response_ms"] = round((time.perf_counter() - start) * 1000)
    return result


def record_metric(monitor, result):
    """Print a log line that CloudWatch turns into a metric: Down = 1 or 0.

    This is the Embedded Metric Format. It needs no extra permissions or API calls.
    """
    monitor_id = monitor["monitor_id"]
    # Metric dimensions accept ASCII text only, and cannot be empty.
    name = str(monitor.get("name", "")).encode("ascii", "replace").decode().strip()
    print(
        json.dumps(
            {
                "_aws": {
                    "Timestamp": int(time.time() * 1000),
                    "CloudWatchMetrics": [
                        {
                            "Namespace": METRIC_NAMESPACE,
                            "Dimensions": [["MonitorName", "MonitorId"]],
                            "Metrics": [{"Name": "Down"}],
                        }
                    ],
                },
                "MonitorName": name or monitor_id,
                "MonitorId": monitor_id,
                "Down": 1 if result["status"] == "down" else 0,
            }
        )
    )


def lambda_handler(event, context):
    """Entry point. AWS calls this function on every run."""
    monitors = list_monitors()

    # Check sites in parallel, so one slow site does not hold up the rest.
    with ThreadPoolExecutor(max_workers=10) as pool:
        results = list(pool.map(check_site, monitors))

    # Metrics first, so alerts still work if saving to the database fails.
    for monitor, result in zip(monitors, results):
        record_metric(monitor, result)

    for result in results:
        checks_table.put_item(Item=result)
        print(f"{result['monitor_id']} {result['status']} {result['response_ms']}ms")

    down = sum(result["status"] == "down" for result in results)
    return {"checked": len(results), "down": down}
