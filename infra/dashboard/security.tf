# Security groups: firewalls attached to resources.
# Azure equivalent: NSGs, but with allow rules only. Anything not listed is blocked.
#
# Allowed path: internet -> load balancer (80) -> servers (8080) -> DynamoDB and S3 (443)

locals {
  app_port = 8080 # above 1024, so the app does not need to run as root
}

# --- Load balancer ---

resource "aws_security_group" "alb" {
  name        = "${local.name}-alb"
  description = "Load balancer: public HTTP in, app servers out"
  vpc_id      = aws_vpc.main.id

  tags = { Name = "${local.name}-alb" }
}

# HTTP only for now: HTTPS needs a domain name and a certificate.
resource "aws_vpc_security_group_ingress_rule" "alb_http" {
  security_group_id = aws_security_group.alb.id
  description       = "HTTP from anywhere"
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
}

resource "aws_vpc_security_group_egress_rule" "alb_to_app" {
  security_group_id            = aws_security_group.alb.id
  description                  = "To the app servers"
  referenced_security_group_id = aws_security_group.app.id
  ip_protocol                  = "tcp"
  from_port                    = local.app_port
  to_port                      = local.app_port
}

# --- App servers ---

resource "aws_security_group" "app" {
  name        = "${local.name}-app"
  description = "App servers: load balancer in, DynamoDB and S3 out"
  vpc_id      = aws_vpc.main.id

  tags = { Name = "${local.name}-app" }
}

# The source is a security group, not an IP range. It keeps working
# when the load balancer's IP addresses change.
resource "aws_vpc_security_group_ingress_rule" "app_from_alb" {
  security_group_id            = aws_security_group.app.id
  description                  = "From the load balancer"
  referenced_security_group_id = aws_security_group.alb.id
  ip_protocol                  = "tcp"
  from_port                    = local.app_port
  to_port                      = local.app_port
}

# A prefix list is a list of IP ranges that AWS maintains for a service.
resource "aws_vpc_security_group_egress_rule" "app_to_services" {
  for_each = aws_vpc_endpoint.gateway

  security_group_id = aws_security_group.app.id
  description       = "HTTPS to ${each.key}"
  prefix_list_id    = each.value.prefix_list_id
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
}
