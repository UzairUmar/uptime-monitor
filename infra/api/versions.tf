# The "terraform" block configures Terraform itself, not AWS.
terraform {
  # Refuse to run on a Terraform CLI older than this.
  # Protects against syntax a teammate's older CLI does not understand.
  required_version = ">= 1.10"

  # Which providers (plugins) this folder needs. Like azurerm, but for AWS.
  required_providers {
    aws = {
      source = "hashicorp/aws" # registry.terraform.io/hashicorp/aws
      # "~> 6.0" means: any 6.x, never 7.0.
      # Major versions can break things, so upgrade those on purpose.
      version = "~> 6.0"
    }
    # Zips the Lambda code during plan/apply.
    archive = {
      source  = "hashicorp/archive"
      version = "~> 2.0"
    }
  }
}
