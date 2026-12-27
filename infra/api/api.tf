# HTTP API: API Gateway receives requests and passes them to a Lambda function.
# Azure equivalent: API Management in front of a Function App.

locals {
  api_name = "uptime-monitor-api"

  # Keep in step with ROUTES in src/api/handler.py.
  api_routes = toset([
    "GET /monitors",
    "POST /monitors",
    "GET /monitors/{id}",
    "DELETE /monitors/{id}",
    "GET /monitors/{id}/checks",
  ])
}

# --- Function: same pattern as checker.tf ---

data "archive_file" "api" {
  type        = "zip"
  source_file = "${path.module}/../../src/api/handler.py"
  output_path = "${path.module}/build/api.zip"
}

data "aws_iam_policy_document" "api_trust" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "api" {
  name               = local.api_name
  assume_role_policy = data.aws_iam_policy_document.api_trust.json
}

# The opposite of the checker: changes monitors, only reads checks.
data "aws_iam_policy_document" "api_permissions" {
  statement {
    sid = "ManageMonitors"
    actions = [
      "dynamodb:Scan",
      "dynamodb:GetItem",
      "dynamodb:PutItem",
      "dynamodb:DeleteItem",
    ]
    resources = [aws_dynamodb_table.monitors.arn]
  }

  statement {
    sid       = "ReadChecks"
    actions   = ["dynamodb:Query"]
    resources = [aws_dynamodb_table.checks.arn]
  }

  statement {
    sid       = "WriteOwnLogs"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.api.arn}:*"]
  }
}

resource "aws_iam_role_policy" "api" {
  name   = "api-permissions"
  role   = aws_iam_role.api.id
  policy = data.aws_iam_policy_document.api_permissions.json
}

resource "aws_cloudwatch_log_group" "api" {
  name              = "/aws/lambda/${local.api_name}"
  retention_in_days = 14
}

resource "aws_lambda_function" "api" {
  function_name = local.api_name
  role          = aws_iam_role.api.arn
  runtime       = "python3.13"
  handler       = "handler.lambda_handler"

  filename         = data.archive_file.api.output_path
  source_code_hash = data.archive_file.api.output_base64sha256

  memory_size = 256 # MB. More memory also means more CPU, so faster replies
  timeout     = 10

  environment {
    variables = {
      MONITORS_TABLE = aws_dynamodb_table.monitors.name
      CHECKS_TABLE   = aws_dynamodb_table.checks.name
    }
  }

  depends_on = [aws_iam_role_policy.api, aws_cloudwatch_log_group.api]
}

# --- API Gateway ---

resource "aws_apigatewayv2_api" "main" {
  name          = local.api_name
  protocol_type = "HTTP" # cheaper and simpler than the older REST type
}

# Integration: where requests go.
resource "aws_apigatewayv2_integration" "api" {
  api_id                 = aws_apigatewayv2_api.main.id
  integration_type       = "AWS_PROXY" # pass the whole request to Lambda
  integration_uri        = aws_lambda_function.api.invoke_arn
  payload_format_version = "2.0"
}

# Routes: which requests are accepted. for_each creates one route per entry.
resource "aws_apigatewayv2_route" "api" {
  for_each = local.api_routes

  api_id    = aws_apigatewayv2_api.main.id
  route_key = each.value
  target    = "integrations/${aws_apigatewayv2_integration.api.id}"

  # Requests must be signed with AWS credentials. Unsigned ones get 403.
  authorization_type = "AWS_IAM"
}

# Stage: a deployed version of the API. $default means no prefix in the URL.
resource "aws_apigatewayv2_stage" "default" {
  api_id      = aws_apigatewayv2_api.main.id
  name        = "$default"
  auto_deploy = true

  # Limits traffic, and so the bill.
  default_route_settings {
    throttling_rate_limit  = 5 # requests per second
    throttling_burst_limit = 10
  }
}

# Lets this API call the function. Set on the function itself, not on a role.
resource "aws_lambda_permission" "api" {
  statement_id  = "AllowApiGateway"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.api.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_apigatewayv2_api.main.execution_arn}/*/*"
}

output "api_url" {
  value = aws_apigatewayv2_api.main.api_endpoint
}
