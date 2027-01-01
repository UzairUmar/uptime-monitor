# App servers in an Auto Scaling group. BILLS BY THE HOUR.
# Azure equivalent: a Virtual Machine Scale Set.

# The tables belong to infra/api. Look them up by name instead of creating them.
data "aws_dynamodb_table" "monitors" {
  name = "uptime-monitor-monitors"
}

data "aws_dynamodb_table" "checks" {
  name = "uptime-monitor-checks"
}

# --- Identity: read-only access to the two tables ---

data "aws_iam_policy_document" "app_trust" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "app" {
  name               = local.name
  assume_role_policy = data.aws_iam_policy_document.app_trust.json
}

data "aws_iam_policy_document" "app_permissions" {
  statement {
    sid       = "ReadMonitors"
    actions   = ["dynamodb:Scan"]
    resources = [data.aws_dynamodb_table.monitors.arn]
  }

  statement {
    sid       = "ReadChecks"
    actions   = ["dynamodb:Query"]
    resources = [data.aws_dynamodb_table.checks.arn]
  }
}

resource "aws_iam_role_policy" "app" {
  name   = "read-tables"
  role   = aws_iam_role.app.id
  policy = data.aws_iam_policy_document.app_permissions.json
}

# EC2 cannot take a role directly. An instance profile is the wrapper it needs.
resource "aws_iam_instance_profile" "app" {
  name = local.name
  role = aws_iam_role.app.name
}

# --- Launch template: the recipe for one server ---

# AWS publishes the newest Amazon Linux 2023 image ID at this address.
data "aws_ssm_parameter" "amazon_linux" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-arm64"
}

data "aws_default_tags" "current" {}

resource "aws_launch_template" "app" {
  name                   = local.name
  image_id               = data.aws_ssm_parameter.amazon_linux.insecure_value # a public value, not a secret
  instance_type          = "t4g.micro"                                        # ARM processor: cheaper than the Intel version
  vpc_security_group_ids = [aws_security_group.app.id]

  iam_instance_profile {
    arn = aws_iam_instance_profile.app.arn
  }

  user_data = base64encode(templatefile("${path.module}/user-data.sh.tftpl", {
    app_code       = filebase64("${path.module}/../../src/dashboard/app.py")
    region         = data.aws_region.current.region
    monitors_table = data.aws_dynamodb_table.monitors.name
    checks_table   = data.aws_dynamodb_table.checks.name
    port           = local.app_port
  }))

  # Require the newer, safer version of the metadata service.
  metadata_options {
    http_endpoint = "enabled"
    http_tokens   = "required"
  }

  # Slow down when CPU credits run out, instead of charging extra.
  credit_specification {
    cpu_credits = "standard"
  }

  block_device_mappings {
    device_name = "/dev/xvda"

    ebs {
      volume_type = "gp3"
      encrypted   = true
    }
  }

  # Default tags do not reach servers started by Auto Scaling, so pass them on.
  dynamic "tag_specifications" {
    for_each = toset(["instance", "volume"])

    content {
      resource_type = tag_specifications.value
      tags          = merge(data.aws_default_tags.current.tags, { Name = local.name })
    }
  }
}

# --- Auto Scaling group: keeps the right number of servers running ---

resource "aws_autoscaling_group" "app" {
  name                = local.name
  min_size            = 2 # one per zone
  max_size            = 3
  vpc_zone_identifier = aws_subnet.private[*].id
  target_group_arns   = [aws_lb_target_group.app.arn]

  # Replace a server when the load balancer says the app is down,
  # not only when the machine itself has failed.
  health_check_type         = "ELB"
  health_check_grace_period = 180 # seconds for a new server to install and start

  launch_template {
    id      = aws_launch_template.app.id
    version = aws_launch_template.app.latest_version
  }

  # When the recipe changes, replace servers gradually.
  instance_refresh {
    strategy = "Rolling"

    preferences {
      min_healthy_percentage = 50
    }
  }

  # Servers need all of this during first boot.
  depends_on = [
    aws_iam_role_policy.app,
    aws_lb_listener.http,
    aws_route_table_association.private,
    aws_vpc_endpoint.gateway,
    aws_vpc_security_group_egress_rule.app_to_services,
    aws_vpc_security_group_ingress_rule.app_from_alb,
  ]
}

# Add a server when average CPU goes above 50%, remove it when it drops.
resource "aws_autoscaling_policy" "cpu" {
  name                   = "cpu-50"
  autoscaling_group_name = aws_autoscaling_group.app.name
  policy_type            = "TargetTrackingScaling"

  target_tracking_configuration {
    target_value = 50

    predefined_metric_specification {
      predefined_metric_type = "ASGAverageCPUUtilization"
    }
  }
}
