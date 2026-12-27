# Sites to check. One item per site.
resource "aws_dynamodb_table" "monitors" {
  name         = "uptime-monitor-monitors"
  billing_mode = "PAY_PER_REQUEST" # pay per read/write, no idle compute cost
  hash_key     = "monitor_id"      # partition key

  # Declare key attributes only. Other fields (url, name) need no schema.
  attribute {
    name = "monitor_id"
    type = "S" # S = string
  }
}

# Check results. Many items per site.
resource "aws_dynamodb_table" "checks" {
  name         = "uptime-monitor-checks"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "monitor_id" # groups all results for one site
  range_key    = "checked_at" # sort key: keeps those results in time order

  attribute {
    name = "monitor_id"
    type = "S"
  }

  attribute {
    name = "checked_at"
    type = "S" # UTC ISO 8601, e.g. 2026-12-27T10:00:00Z. Sorts correctly as text
  }

  # Deletes old results automatically, for free.
  # expires_at must be a number: Unix time in seconds.
  ttl {
    attribute_name = "expires_at"
    enabled        = true
  }
}
