data "aws_availability_zones" "available" {
  state = "available"
}

data "aws_ami" "ubuntu" {
  owners      = ["099720109477"] # Canonical
  most_recent = true

  filter {
    name   = "name"
    values = ["ubuntu/images/hvm-ssd/ubuntu-jammy-22.04-amd64-server-*"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }

  filter {
    name   = "state"
    values = ["available"]
  }
}

locals {
  name = var.name_prefix
  az   = data.aws_availability_zones.available.names[0]
  tags = merge(var.tags, { ManagedBy = "Terraform" })
}

################################################################################
# VPC + Networking
################################################################################

resource "aws_vpc" "this" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = merge(local.tags, { Name = "${local.name}-vpc" })
}

resource "aws_internet_gateway" "this" {
  vpc_id = aws_vpc.this.id
  tags   = merge(local.tags, { Name = "${local.name}-igw" })
}

resource "aws_subnet" "public" {
  vpc_id                  = aws_vpc.this.id
  cidr_block              = var.public_subnet_cidr
  availability_zone       = local.az
  map_public_ip_on_launch = false

  tags = merge(local.tags, { Name = "${local.name}-public" })
}

resource "aws_subnet" "private" {
  count = var.create_demo_target ? 1 : 0

  vpc_id            = aws_vpc.this.id
  cidr_block        = var.private_subnet_cidr
  availability_zone = local.az

  tags = merge(local.tags, { Name = "${local.name}-private" })
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.this.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.this.id
  }

  tags = merge(local.tags, { Name = "${local.name}-public-rt" })
}

resource "aws_route_table_association" "public" {
  subnet_id      = aws_subnet.public.id
  route_table_id = aws_route_table.public.id
}

# NAT only when the demo target exists (it needs outbound internet for apt-get).
resource "aws_eip" "nat" {
  count  = var.create_demo_target ? 1 : 0
  domain = "vpc"
  tags   = merge(local.tags, { Name = "${local.name}-nat-eip" })
}

resource "aws_nat_gateway" "this" {
  count         = var.create_demo_target ? 1 : 0
  allocation_id = aws_eip.nat[0].id
  subnet_id     = aws_subnet.public.id

  tags       = merge(local.tags, { Name = "${local.name}-nat" })
  depends_on = [aws_internet_gateway.this]
}

resource "aws_route_table" "private" {
  count  = var.create_demo_target ? 1 : 0
  vpc_id = aws_vpc.this.id

  route {
    cidr_block     = "0.0.0.0/0"
    nat_gateway_id = aws_nat_gateway.this[0].id
  }

  tags = merge(local.tags, { Name = "${local.name}-private-rt" })
}

resource "aws_route_table_association" "private" {
  count          = var.create_demo_target ? 1 : 0
  subnet_id      = aws_subnet.private[0].id
  route_table_id = aws_route_table.private[0].id
}

################################################################################
# Pritunl VPN server
################################################################################

resource "aws_security_group" "vpn" {
  name        = "${local.name}-vpn-sg"
  description = "Pritunl VPN server"
  vpc_id      = aws_vpc.this.id

  tags = merge(local.tags, { Name = "${local.name}-vpn-sg" })
}

resource "aws_vpc_security_group_ingress_rule" "vpn_admin_https" {
  security_group_id = aws_security_group.vpn.id
  description       = "Pritunl admin web UI"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = var.admin_ingress_cidr
}

resource "aws_vpc_security_group_ingress_rule" "vpn_openvpn" {
  security_group_id = aws_security_group.vpn.id
  description       = "OpenVPN UDP listener"
  ip_protocol       = "udp"
  from_port         = 1194
  to_port           = 1194
  cidr_ipv4         = var.admin_ingress_cidr
}

resource "aws_vpc_security_group_ingress_rule" "vpn_wireguard" {
  security_group_id = aws_security_group.vpn.id
  description       = "WireGuard UDP listener (optional)"
  ip_protocol       = "udp"
  from_port         = 51820
  to_port           = 51820
  cidr_ipv4         = var.admin_ingress_cidr
}

resource "aws_vpc_security_group_egress_rule" "vpn_egress_all" {
  security_group_id = aws_security_group.vpn.id
  description       = "All outbound"
  ip_protocol       = "-1"
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_iam_role" "vpn" {
  name = "${local.name}-vpn-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })

  tags = local.tags
}

resource "aws_iam_role_policy_attachment" "vpn_ssm" {
  role       = aws_iam_role.vpn.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_role_policy_attachment" "vpn_cw_agent" {
  role       = aws_iam_role.vpn.name
  policy_arn = "arn:aws:iam::aws:policy/CloudWatchAgentServerPolicy"
}

resource "aws_iam_role_policy" "vpn_secrets_write" {
  name = "${local.name}-vpn-secrets-write"
  role = aws_iam_role.vpn.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = [
        "secretsmanager:PutSecretValue",
        "secretsmanager:UpdateSecret",
        "secretsmanager:DescribeSecret"
      ]
      Resource = aws_secretsmanager_secret.bootstrap.arn
    }]
  })
}

resource "aws_iam_instance_profile" "vpn" {
  name = "${local.name}-vpn-profile"
  role = aws_iam_role.vpn.name
}

resource "aws_secretsmanager_secret" "bootstrap" {
  name                    = "${local.name}-vpn-bootstrap"
  description             = "Pritunl initial admin credentials and setup token; populated by EC2 user_data on first boot."
  recovery_window_in_days = 0

  tags = local.tags
}

resource "aws_cloudwatch_log_group" "vpn" {
  name              = "/${local.name}/vpn"
  retention_in_days = var.log_retention_days

  tags = local.tags
}

resource "aws_eip" "vpn" {
  domain = "vpc"
  tags   = merge(local.tags, { Name = "${local.name}-vpn-eip" })
}

resource "aws_instance" "vpn" {
  ami                         = data.aws_ami.ubuntu.id
  instance_type               = var.instance_type
  subnet_id                   = aws_subnet.public.id
  vpc_security_group_ids      = [aws_security_group.vpn.id]
  iam_instance_profile        = aws_iam_instance_profile.vpn.name
  associate_public_ip_address = false
  source_dest_check           = false # Required so the VM can forward VPN client packets into the VPC.
  monitoring                  = true

  metadata_options {
    http_endpoint               = "enabled"
    http_put_response_hop_limit = 2
    http_tokens                 = "required"
  }

  root_block_device {
    encrypted   = true
    volume_type = "gp3"
    volume_size = 20
  }

  user_data = base64encode(templatefile("${path.module}/user_data.sh", {
    region    = var.region
    secret_id = aws_secretsmanager_secret.bootstrap.id
    log_group = aws_cloudwatch_log_group.vpn.name
  }))

  user_data_replace_on_change = true

  tags = merge(local.tags, { Name = "${local.name}-vpn" })

  depends_on = [aws_internet_gateway.this]
}

resource "aws_eip_association" "vpn" {
  instance_id   = aws_instance.vpn.id
  allocation_id = aws_eip.vpn.id
}

################################################################################
# Demo private target (optional)
################################################################################

resource "aws_security_group" "target" {
  count = var.create_demo_target ? 1 : 0

  name        = "${local.name}-target-sg"
  description = "Demo private nginx target reachable only via the Pritunl VPN."
  vpc_id      = aws_vpc.this.id

  tags = merge(local.tags, { Name = "${local.name}-target-sg" })
}

# Pritunl NATs VPN client traffic to the VPN VM's IP by default, so the source
# the target sees is the VPN VM (referenced by SG, not CIDR).
resource "aws_vpc_security_group_ingress_rule" "target_icmp" {
  count = var.create_demo_target ? 1 : 0

  security_group_id            = aws_security_group.target[0].id
  description                  = "Ping from VPN-connected clients (NATd by VPN VM)"
  ip_protocol                  = "icmp"
  from_port                    = -1
  to_port                      = -1
  referenced_security_group_id = aws_security_group.vpn.id
}

resource "aws_vpc_security_group_ingress_rule" "target_http" {
  count = var.create_demo_target ? 1 : 0

  security_group_id            = aws_security_group.target[0].id
  description                  = "HTTP from VPN-connected clients"
  ip_protocol                  = "tcp"
  from_port                    = 80
  to_port                      = 80
  referenced_security_group_id = aws_security_group.vpn.id
}

resource "aws_vpc_security_group_egress_rule" "target_egress" {
  count = var.create_demo_target ? 1 : 0

  security_group_id = aws_security_group.target[0].id
  description       = "All outbound"
  ip_protocol       = "-1"
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_iam_role" "target" {
  count = var.create_demo_target ? 1 : 0

  name = "${local.name}-target-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })

  tags = local.tags
}

resource "aws_iam_role_policy_attachment" "target_ssm" {
  count      = var.create_demo_target ? 1 : 0
  role       = aws_iam_role.target[0].name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "target" {
  count = var.create_demo_target ? 1 : 0
  name  = "${local.name}-target-profile"
  role  = aws_iam_role.target[0].name
}

resource "aws_instance" "target" {
  count = var.create_demo_target ? 1 : 0

  ami                         = data.aws_ami.ubuntu.id
  instance_type               = "t3.micro"
  subnet_id                   = aws_subnet.private[0].id
  vpc_security_group_ids      = [aws_security_group.target[0].id]
  iam_instance_profile        = aws_iam_instance_profile.target[0].name
  associate_public_ip_address = false

  metadata_options {
    http_endpoint               = "enabled"
    http_put_response_hop_limit = 2
    http_tokens                 = "required"
  }

  root_block_device {
    encrypted   = true
    volume_type = "gp3"
    volume_size = 8
  }

  user_data = <<-EOF
    #!/bin/bash
    set -e
    export DEBIAN_FRONTEND=noninteractive
    apt-get update
    apt-get install -y nginx
    echo "<h1>POC target reached via VPN!</h1><p>Hostname: $(hostname)</p>" > /var/www/html/index.html
    systemctl enable nginx
    systemctl restart nginx
  EOF

  tags = merge(local.tags, { Name = "${local.name}-target" })

  depends_on = [aws_nat_gateway.this]
}
