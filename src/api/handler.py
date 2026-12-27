"""HTTP API to manage monitors and read their check results."""

import base64
import json
import os
import uuid
from datetime import datetime, timedelta, timezone
from decimal import Decimal
from urllib.parse import urlparse

import boto3
from boto3.dynamodb.conditions import Key

HISTORY_HOURS = 24

dynamodb = boto3.resource("dynamodb")
monitors_table = dynamodb.Table(os.environ["MONITORS_TABLE"])
checks_table = dynamodb.Table(os.environ["CHECKS_TABLE"])


def to_json_number(value):
    """DynamoDB returns numbers as Decimal, which json cannot write."""
    if isinstance(value, Decimal):
        return int(value) if value % 1 == 0 else float(value)
    raise TypeError(f"Cannot convert {type(value).__name__} to JSON")


def respond(status_code, body):
    return {
        "statusCode": status_code,
        "headers": {"content-type": "application/json"},
        "body": json.dumps(body, default=to_json_number),
    }


def list_monitors(event):
    page = monitors_table.scan()
    items = page["Items"]
    while "LastEvaluatedKey" in page:
        page = monitors_table.scan(ExclusiveStartKey=page["LastEvaluatedKey"])
        items.extend(page["Items"])
    return respond(200, items)


def create_monitor(event):
    body = event.get("body") or ""
    try:
        if event.get("isBase64Encoded"):
            body = base64.b64decode(body)
        data = json.loads(body)
    except ValueError:
        return respond(400, {"error": "body must be valid JSON"})
    if not isinstance(data, dict):
        return respond(400, {"error": "body must be a JSON object"})

    name, url = data.get("name"), data.get("url")
    if not isinstance(name, str) or not name.strip() or len(name) > 100:
        return respond(400, {"error": "name is required, up to 100 characters"})
    if not is_web_url(url):
        return respond(400, {"error": "url must be a valid http:// or https:// address"})

    # Save known fields only. Anything else in the body is ignored.
    monitor = {"monitor_id": str(uuid.uuid4()), "name": name.strip(), "url": url}
    monitors_table.put_item(Item=monitor)
    return respond(201, monitor)


def is_web_url(url):
    if not isinstance(url, str) or len(url) > 2000:
        return False
    try:
        parsed = urlparse(url)
        return parsed.scheme in ("http", "https") and bool(parsed.hostname)
    except ValueError:
        return False


def get_monitor(event):
    monitor_id = event["pathParameters"]["id"]
    monitor = monitors_table.get_item(Key={"monitor_id": monitor_id}).get("Item")
    if monitor is None:
        return respond(404, {"error": "monitor not found"})
    return respond(200, monitor)


def delete_monitor(event):
    monitor_id = event["pathParameters"]["id"]
    # ALL_OLD returns the deleted item, which shows whether it existed.
    result = monitors_table.delete_item(Key={"monitor_id": monitor_id}, ReturnValues="ALL_OLD")
    if "Attributes" not in result:
        return respond(404, {"error": "monitor not found"})
    return respond(200, {"deleted": monitor_id})


def list_checks(event):
    """Last 24 hours of results for one monitor, newest first."""
    monitor_id = event["pathParameters"]["id"]
    since = datetime.now(timezone.utc) - timedelta(hours=HISTORY_HOURS)
    # Query reads one partition from a start time. No table scan.
    result = checks_table.query(
        KeyConditionExpression=Key("monitor_id").eq(monitor_id)
        & Key("checked_at").gte(since.strftime("%Y-%m-%dT%H:%M:%SZ")),
        ScanIndexForward=False,  # newest first
    )
    return respond(200, result["Items"])


# API Gateway sends the matched route as routeKey. Keep in step with api.tf.
ROUTES = {
    "GET /monitors": list_monitors,
    "POST /monitors": create_monitor,
    "GET /monitors/{id}": get_monitor,
    "DELETE /monitors/{id}": delete_monitor,
    "GET /monitors/{id}/checks": list_checks,
}


def lambda_handler(event, context):
    route = ROUTES.get(event.get("routeKey"))
    if route is None:
        return respond(404, {"error": "route not found"})
    return route(event)
