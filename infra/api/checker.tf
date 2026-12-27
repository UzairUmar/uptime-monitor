# Checker: a Lambda function that requests every site and saves the result.
# Azure equivalent: a Function App with a managed identity.

locals {
  checker_name = "uptime-monitor-checker"
}

# --- Code package ---

# Lambda takes code as a zip. The zip is rebuilt when handler.py changes.
data "archive_file" "checker" {
  type        = "zip"
  source_file = "${path.module}/../../src/checker/handler.py"
  output_path = "${path.module}/build/checker.zip"
}

# --- Identity: who the function runs as ---

# Trust policy: WHO may use this role. Here, only the Lambda service.
data "aws_iam_policy_document" "checker_trust" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "checker" {
  name               = local.checker_name
  assume_role_policy = data.aws_iam_policy_document.checker_trust.json
}

# Permissions policy: WHAT the role may do. Anything not listed is denied.
data "aws_iam_policy_document" "checker_permissions" {
  statement {
    sid       = "ReadMonitors"
    actions   = ["dynamodb:Scan"]
    resources = [aws_dynamodb_table.monitors.arn]
  }

  statement {
    sid       = "WriteChecks"
    actions   = ["dynamodb:PutItem"]
    resources = [aws_dynamodb_table.checks.arn]
  }

  statement {
    sid       = "WriteOwnLogs"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.checker.arn}:*"]
  }
}

resource "aws_iam_role_policy" "checker" {
  name   = "checker-permissions"
  role   = aws_iam_role.checker.id
  policy = data.aws_iam_policy_document.checker_permissions.json
}

# --- Logs ---

# Lambda writes to /aws/lambda/<function name>.
# Created here to set retention: the default is to keep logs forever.
resource "aws_cloudwatch_log_group" "checker" {
  name              = "/aws/lambda/${local.checker_name}"
  retention_in_days = 14
}

# --- Function ---

resource "aws_lambda_function" "checker" {
  function_name = local.checker_name
  role          = aws_iam_role.checker.arn
  runtime       = "python3.13"
  handler       = "handler.lambda_handler" # file name, then function name

  filename         = data.archive_file.checker.output_path
  source_code_hash = data.archive_file.checker.output_base64sha256 # redeploy when code changes

  memory_size = 128 # MB, the minimum. The function mostly waits on the network
  timeout     = 60  # seconds. The default of 3 is too short for slow sites

  environment {
    variables = {
      MONITORS_TABLE = aws_dynamodb_table.monitors.name
      CHECKS_TABLE   = aws_dynamodb_table.checks.name
    }
  }

  # Permissions and log group must exist before the first run.
  depends_on = [aws_iam_role_policy.checker, aws_cloudwatch_log_group.checker]
}
