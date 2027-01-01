# Application Load Balancer: the only public part. BILLS BY THE HOUR.
# Azure equivalent: Application Gateway.

resource "aws_lb" "main" {
  name               = local.name
  load_balancer_type = "application"
  subnets            = aws_subnet.public[*].id
  security_groups    = [aws_security_group.alb.id]

  drop_invalid_header_fields = true

  # Its public addresses need the internet gateway.
  depends_on = [aws_internet_gateway.main]
}

# Target group: the servers that can receive traffic, and how to test them.
# Azure equivalent: backend pool plus health probe.
resource "aws_lb_target_group" "app" {
  name     = local.name
  vpc_id   = aws_vpc.main.id
  port     = local.app_port
  protocol = "HTTP"

  deregistration_delay = 30 # seconds to finish open requests before a server is removed

  health_check {
    path                = "/health"
    interval            = 15 # seconds between checks
    timeout             = 5
    healthy_threshold   = 2 # passes in a row before it gets traffic
    unhealthy_threshold = 2 # failures in a row before traffic stops
  }
}

# Listener: accepts visitors on port 80 and forwards them to the target group.
resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.main.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.app.arn
  }
}

output "dashboard_url" {
  value = "http://${aws_lb.main.dns_name}"
}
