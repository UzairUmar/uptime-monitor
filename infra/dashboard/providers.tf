# Sydney: closest region, matches AWS CLI default.
provider "aws" {
  region = "ap-southeast-2"

  # Added to every resource this provider creates.
  # Filter on Project = uptime-monitor in Tag Editor / Resource Explorer
  # to see the whole project (AWS has no Azure-style resource groups).
  default_tags {
    tags = {
      Project   = "uptime-monitor"
      ManagedBy = "terraform"
    }
  }
}
