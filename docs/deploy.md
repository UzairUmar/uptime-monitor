# Deploy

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
