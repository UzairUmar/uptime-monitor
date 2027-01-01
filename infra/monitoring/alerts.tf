# Emails when a site goes down, or when the checker itself stops working.

# --- Who gets told ---

# SNS topic: a channel. Alarms publish to it, subscribers receive it.
# Azure equivalent: an action group.
resource "aws_sns_topic" "alerts" {
  name = "uptime-monitor-alerts"
}

# AWS emails a confirmation link first. Nothing is delivered until it is clicked.
resource "aws_sns_topic_subscription" "email" {
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = var.alert_email
}

# --- Alarm 1: a site is down ---

# One alarm covers every site. GROUP BY splits the metric per site, and each site
# is tracked on its own. Sites added through the API are picked up automatically.
# AWS requires ORDER BY here. DESC puts sites that are down first.
resource "aws_cloudwatch_metric_alarm" "site_down" {
  alarm_name        = "uptime-monitor-site-down"
  alarm_description = "A monitored site failed two checks in a row."

  comparison_operator = "GreaterThanOrEqualToThreshold"
  threshold           = 1 # the checker reports Down = 1 for a failed check, 0 for a good one
  evaluation_periods  = 2 # look at the last two 5-minute blocks
  datapoints_to_alarm = 2 # both must be down, so one network blip sends no email
  treat_missing_data  = "missing"

  metric_query {
    id          = "down"
    expression  = "SELECT MAX(Down) FROM SCHEMA(UptimeMonitor, MonitorId, MonitorName) GROUP BY MonitorName, MonitorId ORDER BY MAX() DESC"
    period      = 300
    return_data = true
  }

  alarm_actions = [aws_sns_topic.alerts.arn]
  ok_actions    = [aws_sns_topic.alerts.arn] # also email when it recovers
}

# --- Alarm 2: the checker has stopped ---

# If the checker breaks, no site is ever reported down. Silence would look like
# good news, so the checker needs an alarm of its own.
resource "aws_cloudwatch_metric_alarm" "checker_stopped" {
  alarm_name        = "uptime-monitor-checker-stopped"
  alarm_description = "The checker has had no successful run for 15 minutes."

  comparison_operator = "LessThanThreshold"
  threshold           = 1
  evaluation_periods  = 3
  datapoints_to_alarm = 3
  treat_missing_data  = "breaching" # no data means it did not run at all

  metric_query {
    id          = "successful"
    expression  = "runs - FILL(errors, 0)"
    label       = "Successful checker runs"
    return_data = true
  }

  metric_query {
    id = "runs"

    metric {
      namespace   = "AWS/Lambda"
      metric_name = "Invocations"
      period      = 300
      stat        = "Sum"
      dimensions  = { FunctionName = "uptime-monitor-checker" }
    }
  }

  metric_query {
    id = "errors"

    metric {
      namespace   = "AWS/Lambda"
      metric_name = "Errors"
      period      = 300
      stat        = "Sum"
      dimensions  = { FunctionName = "uptime-monitor-checker" }
    }
  }

  alarm_actions = [aws_sns_topic.alerts.arn]
  ok_actions    = [aws_sns_topic.alerts.arn]
}
