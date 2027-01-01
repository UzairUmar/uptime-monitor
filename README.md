# Uptime Monitor on AWS

An uptime monitor built with Terraform and Python. It checks a list of websites every 5 minutes and records whether each one is up and how fast it responds. Results are available through an HTTP API and a status dashboard, and it sends an email when a site goes down.

**Status:** the checker, API and email alerts run all the time. The dashboard is built and tested, but deployed only when needed because its servers bill by the hour, so there is no permanent link.

![Status dashboard showing one site up and one site down](docs/images/dashboard.png)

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

    checker -->|up or down| alarms[CloudWatch alarms]
    alarms --> sns[SNS] --> email([Email])

    visitor([Visitor]) --> alb[Load balancer]
    subgraph vpc [VPC, two availability zones]
        alb --> servers[EC2 servers in an Auto Scaling group]
    end
    servers -->|read only| monitors
    servers -->|read only| checks
```

| Part | AWS services | Status |
|---|---|---|
| Account setup: budget alerts, remote Terraform state | Budgets, S3 | Done |
| Scheduled checker | Lambda, EventBridge Scheduler, DynamoDB | Done |
| HTTP API | API Gateway, Lambda, DynamoDB | Done |
| Status dashboard | VPC, ALB, EC2 Auto Scaling | Done, deployed on demand |
| Email alerts | CloudWatch, SNS | Done |

## API

| Request | Result |
|---|---|
| `GET /monitors` | List all monitors |
| `POST /monitors` | Add a monitor. Body: `{"name": "...", "url": "https://..."}` |
| `GET /monitors/{id}` | Get one monitor |
| `DELETE /monitors/{id}` | Delete a monitor |
| `GET /monitors/{id}/checks` | Results from the last 24 hours, newest first |

## Alerts

| Alarm | Sends an email when |
|---|---|
| `uptime-monitor-site-down` | A site fails two checks in a row |
| `uptime-monitor-checker-stopped` | The checker has had no successful run for 15 minutes |

## Failover test

To test high availability, I terminated one of the two dashboard servers while sending a request about every 2 seconds.

| Time | Event |
|---|---|
| 18:14:34 | First failed request |
| 18:14:43 | Last failed request, 3 in total. The remaining server handles all traffic from here |
| 18:14:46 | Auto Scaling starts a replacement server |
| 18:15:56 | The replacement serves its first request, 82 seconds after the first failure |

The server in zone 2b is lost, and the one in 2a takes over:

![Terminal output: three failed requests, then every request is served from zone 2a](docs/images/failover-1-server-lost.png)

About a minute later, a new server joins in 2b:

![Terminal output: requests alternate between zone 2a and a new server in zone 2b](docs/images/failover-2-server-replaced.png)

Auto Scaling's own record of the replacement:

![Auto Scaling activity history: one server terminated, a new one launched](docs/images/auto-scaling-activity.png)

## Design decisions

- **Two DynamoDB tables, with keys chosen from the queries.** `checks` uses `monitor_id` as partition key and `checked_at` as sort key, so reading one site's recent history is a single query instead of a table scan.
- **Least-privilege IAM.** Each function has its own role. The checker can only read monitors and add results. The API can manage monitors but only read results.
- **Every API route requires AWS-signed requests.** Otherwise, anyone who found the URL could change which sites are monitored. Requests are also throttled.
- **Separate Terraform state per folder.** Parts can be deployed or destroyed independently, so the dashboard's hourly-billed resources can be removed while the checker and API keep running.
- **One alarm for all sites.** Sites are added through the API, so Terraform can't create an alarm for each one in advance. The alarm groups the metric by site and tracks each site separately, so new sites are covered automatically.
- **An alarm for the checker itself.** If the checker stopped, no site would ever be reported down, and silence would look like good news.
- **Private servers without a NAT gateway.** The dashboard servers have no public address and no route to the internet. They reach DynamoDB and the Amazon Linux packages in S3 through gateway endpoints, which are free. A NAT gateway would bill by the hour even when idle.
- **Firewall rules follow the traffic path.** The servers accept connections only from the load balancer's security group, and there is no SSH access.
- **The health check doesn't test the database.** It only confirms that the app is running. Otherwise, a DynamoDB problem would make Auto Scaling replace healthy servers over and over.
- **Old data removes itself.** Check results expire after 30 days through DynamoDB TTL, and logs after 14 days.

## Cost

The checker and API are billed by use, with no hourly charges. At a handful of sites checked every 5 minutes, they are expected to cost a few cents a month. Alerts add an estimated $1 a month or less for two sites. Each extra site adds a metric.

The dashboard's load balancer and two servers cost an estimated $0.06 to $0.08 an hour, or $45 to $60 a month if left on. That is why it is deployed on demand.

A budget emails an alert at 80% of $5 of actual spend, or when the month is forecast to go over $5.

## Repository layout

```
infra/account/     Budget alerts and the S3 bucket for Terraform state
infra/api/         Tables, checker, schedule and API
infra/dashboard/   Network, load balancer and servers
infra/monitoring/  Alarms and email alerts
src/checker/       Checker function
src/api/           API function
src/dashboard/     Dashboard web app
docs/images/       Screenshots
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

**4. Email alerts.**

```bash
cd ../monitoring
cp ../account/backend.hcl .
cp terraform.tfvars.example terraform.tfvars   # set your alert email
terraform init -backend-config=backend.hcl
terraform apply
```

AWS sends a confirmation email. No alerts are delivered until you click the link in it.

**5. Dashboard (bills by the hour).** It reads the tables from step 2, so deploy that first.

```bash
cd ../dashboard
cp ../account/backend.hcl .
terraform init -backend-config=backend.hcl
terraform apply
```

Open the `dashboard_url` it prints. The servers need a few minutes to start, and the page returns an error until then.

If this is the first Auto Scaling group in your AWS account, `apply` can fail with "Access denied when attempting to assume role". AWS is still activating a role it has just created. Wait a minute and run `terraform apply` again.

## Remove

Remove the dashboard when you finish with it, to stop the hourly charges:

```bash
cd infra/dashboard
terraform destroy
```

To remove the rest, run `terraform destroy` in `infra/monitoring`, then in `infra/api`. The second one also deletes the stored monitors and results.
