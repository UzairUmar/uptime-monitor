variable "alert_email" {
  type        = string
  description = "Email address that receives AWS budget alerts."
  # No default on purpose: Terraform must be told explicitly (via terraform.tfvars).
}
