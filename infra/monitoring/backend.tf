# Where Terraform keeps its state (its "notebook" of what it built).
# Not on this laptop: in the S3 bucket created by state-bucket.tf.
terraform {
  backend "s3" {
    # bucket comes from backend.hcl (not committed: its name contains the AWS account ID).
    # Run: terraform init -backend-config=backend.hcl
    key    = "monitoring/terraform.tfstate" # path inside the bucket. Each folder gets its own key
    region = "ap-southeast-2"

    encrypt      = true # encrypt the state file in S3
    use_lockfile = true # lock while running, so two applies cannot clash (no DynamoDB needed)
  }
}
