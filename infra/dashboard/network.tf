# Network for the dashboard: 1 VPC, 2 public subnets, 2 private subnets.
# Azure equivalent: a VNet with subnets.
#
# Public subnets hold the load balancer. Private subnets hold the servers.
# There is no NAT gateway: it bills by the hour, and the servers do not need one.

data "aws_region" "current" {}

# Availability zones (separate data centre groups) in this region.
data "aws_availability_zones" "available" {
  state = "available"

  # Skip Local Zones, which must be opted in to.
  filter {
    name   = "opt-in-status"
    values = ["opt-in-not-required"]
  }
}

locals {
  name = "uptime-monitor-dashboard"

  # Two zones, so the dashboard survives losing one. The load balancer needs two anyway.
  zones = slice(data.aws_availability_zones.available.names, 0, 2)
}

resource "aws_vpc" "main" {
  cidr_block           = "10.20.0.0/16"
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = { Name = local.name }
}

# --- Subnets ---

# An AWS subnet lives in ONE zone (an Azure subnet spans all zones),
# so high availability means one subnet per zone.
resource "aws_subnet" "public" {
  count = length(local.zones)

  vpc_id            = aws_vpc.main.id
  availability_zone = local.zones[count.index]
  cidr_block        = cidrsubnet(aws_vpc.main.cidr_block, 8, count.index) # 10.20.0.0/24, 10.20.1.0/24

  tags = { Name = "${local.name}-public-${count.index + 1}" }
}

resource "aws_subnet" "private" {
  count = length(local.zones)

  vpc_id            = aws_vpc.main.id
  availability_zone = local.zones[count.index]
  cidr_block        = cidrsubnet(aws_vpc.main.cidr_block, 8, count.index + 10) # 10.20.10.0/24, 10.20.11.0/24

  tags = { Name = "${local.name}-private-${count.index + 1}" }
}

# --- Routing: this is what makes a subnet public or private ---

# The VPC's door to the internet.
resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id

  tags = { Name = local.name }
}

# Public: anything outside the VPC goes to the internet gateway.
resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.main.id
  }

  tags = { Name = "${local.name}-public" }
}

# Private: no internet route. Only the endpoints below are added.
resource "aws_route_table" "private" {
  vpc_id = aws_vpc.main.id

  tags = { Name = "${local.name}-private" }
}

resource "aws_route_table_association" "public" {
  count = length(local.zones)

  subnet_id      = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public.id
}

resource "aws_route_table_association" "private" {
  count = length(local.zones)

  subnet_id      = aws_subnet.private[count.index].id
  route_table_id = aws_route_table.private.id
}

# --- Gateway endpoints: private, free paths to two AWS services ---

# dynamodb: the dashboard reads monitors and checks.
# s3: Amazon Linux downloads its packages from S3.
resource "aws_vpc_endpoint" "gateway" {
  for_each = toset(["dynamodb", "s3"])

  vpc_id            = aws_vpc.main.id
  vpc_endpoint_type = "Gateway"
  service_name      = "com.amazonaws.${data.aws_region.current.region}.${each.key}"
  route_table_ids   = [aws_route_table.private.id]

  tags = { Name = "${local.name}-${each.key}" }
}
