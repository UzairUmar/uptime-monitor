# Runs the checker every 5 minutes.
# Azure equivalent: a timer trigger, but here it is a separate resource.

data "aws_caller_identity" "current" {}

# --- Identity: the scheduler needs its own role to call the function ---

data "aws_iam_policy_document" "scheduler_trust" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["scheduler.amazonaws.com"]
    }

    # Only schedules in this AWS account may use the role.
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }
  }
}

resource "aws_iam_role" "scheduler" {
  name               = "uptime-monitor-scheduler"
  assume_role_policy = data.aws_iam_policy_document.scheduler_trust.json
}

data "aws_iam_policy_document" "scheduler_permissions" {
  statement {
    sid       = "InvokeChecker"
    actions   = ["lambda:InvokeFunction"]
    resources = [aws_lambda_function.checker.arn]
  }
}

resource "aws_iam_role_policy" "scheduler" {
  name   = "invoke-checker"
  role   = aws_iam_role.scheduler.id
  policy = data.aws_iam_policy_document.scheduler_permissions.json
}

# --- Schedule ---

resource "aws_scheduler_schedule" "checker" {
  name = "uptime-monitor-checker"
  # Minutes 2, 7, 12 and so on. CloudWatch groups data into 5-minute blocks that
  # start at 0, 5, 10. Running mid-block puts exactly one check in each block.
  schedule_expression = "cron(2/5 * * * ? *)"
  state               = "ENABLED" # set to DISABLED to pause checks

  # OFF = run on time. Otherwise AWS may spread runs across a time window.
  flexible_time_window {
    mode = "OFF"
  }

  target {
    arn      = aws_lambda_function.checker.arn
    role_arn = aws_iam_role.scheduler.arn

    # If the call fails, give up after 5 minutes: the next run is due by then.
    # The default keeps retrying for 24 hours.
    retry_policy {
      maximum_event_age_in_seconds = 300
      maximum_retry_attempts       = 2
    }
  }

  # The role needs its permission before the first run.
  depends_on = [aws_iam_role_policy.scheduler]
}
