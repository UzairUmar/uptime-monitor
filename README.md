# Uptime Monitor on AWS

A serverless uptime monitor, built with Terraform and Python. It checks a list of websites every 5 minutes, records whether each one is up and how fast it responds, and provides the results through an HTTP API.

**Status:** the checker, schedule and API are deployed and working. The dashboard and email alerts are next.

## Architecture

```mermaid
flowchart LR
    user([API client]) -->|signed request| gw[API Gateway]
    gw --> api[API Lambda]
    api -->|manage| monitors[(monitors table)]
    api -->|read history| checks[(checks table)]

    schedule[EventBridge Scheduler] -->|every 5 minutes| checker[Checker Lambda]
    checker -->|read sites| monitors
    checker -->|save results| checks
    checker -->|HTTP request| sites([Monitored websites])
```

| Part | AWS services | Status |
|---|---|---|
| Account setup: budget alerts, remote Terraform state | Budgets, S3 | Done |
| Scheduled checker | Lambda, EventBridge Scheduler, DynamoDB | Done |
| HTTP API | API Gateway, Lambda, DynamoDB | Done |
| Status dashboard | VPC, ALB, EC2 Auto Scaling | Planned |
| Alerting | CloudWatch, SNS | Planned |

## API

| Request | Result |
|---|---|
| `GET /monitors` | List all monitors |
| `POST /monitors` | Add a monitor. Body: `{"name": "...", "url": "https://..."}` |
| `GET /monitors/{id}` | Get one monitor |
| `DELETE /monitors/{id}` | Delete a monitor |
| `GET /monitors/{id}/checks` | Results from the last 24 hours, newest first |

## Design decisions

- **Two DynamoDB tables, with keys chosen from the queries.** `checks` uses `monitor_id` as partition key and `checked_at` as sort key, so reading one site's recent history is a single query instead of a table scan.
- **Least-privilege IAM.** Each function has its own role. The checker can only read monitors and add results. The API can manage monitors but only read results.
- **Every API route requires AWS-signed requests.** Otherwise, anyone who found the URL could change which sites are monitored. Requests are also throttled.
- **Separate Terraform state per folder.** Parts can be deployed or destroyed independently, so the dashboard's hourly-billed resources won't have to stay running.
- **Old data removes itself.** Check results expire after 30 days through DynamoDB TTL, and logs after 14 days.

## Cost

The parts deployed so far are billed by use, with no hourly charges. At a handful of sites checked every 5 minutes, they are expected to cost a few cents a month. A budget emails an alert at 80% of $5 of actual spend, or when the month is forecast to go over $5.

## Repository layout

```
infra/account/     Budget alerts and the S3 bucket for Terraform state
infra/api/         Tables, checker, schedule and API
infra/dashboard/   Planned
infra/monitoring/  Planned
src/checker/       Checker function
src/api/           API function
```

## Deploy

You need Terraform 1.10 or later, and AWS CLI credentials for your account. The region is `ap-southeast-2` (Sydney). To use another, change it in each `providers.tf` and `backend.tf`.

**1. Account setup.** The first run keeps state on your machine, because the state bucket doesn't exist yet.

```bash
cd infra/account
cp terraform.tfvars.example terraform.tfvars   # set your alert email
cp backend.hcl.example backend.hcl             # set your account ID
mv backend.tf backend.tf.off
terraform init
terraform apply
```

Then move the state into the new bucket:

```bash
mv backend.tf.off backend.tf
terraform init -migrate-state -backend-config=backend.hcl
```

**2. Checker and API.**

```bash
cd ../api
cp ../account/backend.hcl .
terraform init -backend-config=backend.hcl
terraform apply
```

**3. Try the API.** From `infra/api`, with curl 7.75 or later:

```bash
eval "$(aws configure export-credentials --format env)"

curl "$(terraform output -raw api_url)/monitors" \
  --aws-sigv4 "aws:amz:ap-southeast-2:execute-api" \
  --user "$AWS_ACCESS_KEY_ID:$AWS_SECRET_ACCESS_KEY" \
  -H "x-amz-security-token: $AWS_SESSION_TOKEN"
```

**Remove the checker and API:** run `terraform destroy` in `infra/api`. This also deletes the stored monitors and results.
