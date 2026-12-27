# S3 bucket that stores Terraform state for every folder in this repo.
# Azure equivalent: storage account + blob container for the azurerm backend.

# Looks up who you are logged in as. A "data" block READS something; it creates nothing.
data "aws_caller_identity" "current" {}

resource "aws_s3_bucket" "tf_state" {
  # Bucket names are global across ALL AWS accounts, so add the account ID to make it unique.
  bucket = "uptime-monitor-tfstate-${data.aws_caller_identity.current.account_id}"

  # Safety: Terraform refuses to destroy this bucket. Losing it = losing all state.
  lifecycle {
    prevent_destroy = true
  }
}

# Keep every old version of each state file. Undo button for a corrupted or bad state.
resource "aws_s3_bucket_versioning" "tf_state" {
  bucket = aws_s3_bucket.tf_state.id
  versioning_configuration {
    status = "Enabled"
  }
}

# Encrypt objects at rest with S3-managed keys (free). State can contain secrets.
resource "aws_s3_bucket_server_side_encryption_configuration" "tf_state" {
  bucket = aws_s3_bucket.tf_state.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

# Block every way the bucket could become public, even by mistake later.
resource "aws_s3_bucket_public_access_block" "tf_state" {
  bucket                  = aws_s3_bucket.tf_state.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# Policy document written in HCL; Terraform turns it into IAM JSON.
# Rule: deny any request not using HTTPS.
data "aws_iam_policy_document" "tf_state" {
  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.tf_state.arn, "${aws_s3_bucket.tf_state.arn}/*"]

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "tf_state" {
  bucket = aws_s3_bucket.tf_state.id
  policy = data.aws_iam_policy_document.tf_state.json
}

# Printed after apply. Needed for the backend block in every folder.
output "state_bucket_name" {
  value = aws_s3_bucket.tf_state.bucket
}
