# Monthly cost guardrail for the whole account.
# Not a hard cap: AWS has no spending limit. This only emails you.
# Billing data refreshes a few times a day, so alerts can lag by hours.
resource "aws_budgets_budget" "monthly" {
  name         = "monthly-cost-budget" # name shown in the AWS console
  budget_type  = "COST"                # track dollars (other types: USAGE, RI_*, SAVINGS_PLANS_*)
  limit_amount = "5"                   # provider wants a string here, not a number
  limit_unit   = "USD"
  time_unit    = "MONTHLY" # resets on the 1st of each month

  # Alert 1: real spend so far has passed 80% ($4).
  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 80
    threshold_type             = "PERCENTAGE" # 80 = 80% of limit_amount
    notification_type          = "ACTUAL"
    subscriber_email_addresses = [var.alert_email] # a list, even with one email
  }

  # Alert 2: AWS predicts you will pass 100% by month end.
  # Earlier warning than ACTUAL: catches a forgotten resource mid-month.
  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 100
    threshold_type             = "PERCENTAGE"
    notification_type          = "FORECASTED"
    subscriber_email_addresses = [var.alert_email]
  }
}
