# NOTICE: This Terraform stack is strictly a non-binding external comparison demo
# and is NOT production SLA infrastructure.

variable "name_prefix" {
  description = "Resource name prefix."
  type        = string
  default     = "aoq-p4p-bench"
}

variable "vpc_cidr" {
  description = "CIDR block for the benchmark VPC."
  type        = string
  default     = "10.42.0.0/16"
}

variable "server_instance_type" {
  description = "Instance type for the 3 broker/server nodes."
  type        = string
  default     = "c8gd.4xlarge"
}

variable "client_instance_type" {
  description = "Instance type for the load-generator client nodes."
  type        = string
  default     = "c8g.4xlarge"
}

variable "client_count" {
  description = "Number of client instances to launch (3 for full 3-AZ mesh, or 1)."
  type        = number
  default     = 3

  validation {
    condition     = var.client_count >= 1 && var.client_count <= 3
    error_message = "client_count must be between 1 and 3."
  }
}

variable "root_volume_size_gb" {
  description = "Encrypted gp3 root volume size in GiB."
  type        = number
  default     = 64
}

data "aws_availability_zones" "available" {
  state = "available"
}

data "aws_ami" "ubuntu_arm64" {
  most_recent = true
  owners      = ["099720109477"] # Canonical

  filter {
    name   = "name"
    values = ["ubuntu/images/hvm-ssd-gp3/ubuntu-noble-24.04-arm64-server-*"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }

  filter {
    name   = "architecture"
    values = ["arm64"]
  }
}

locals {
  azs = slice(data.aws_availability_zones.available.names, 0, 3)

  # Matches versions.tf default_tags (variables.tf does not declare calver/profile_id).
  calver     = "26.12.21"
  profile_id = "0x0014"

  common_tags = {
    Project = "smalt-aoq-p4p"
    Managed = "terraform"
  }
}

# --- 3-AZ VPC & Networking ---

resource "aws_vpc" "bench" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = merge(local.common_tags, {
    Name = "${var.name_prefix}-vpc"
  })
}

resource "aws_internet_gateway" "bench" {
  count = var.enable_public_egress ? 1 : 0

  vpc_id = aws_vpc.bench.id

  tags = merge(local.common_tags, {
    Name = "${var.name_prefix}-igw"
  })
}

resource "aws_subnet" "bench" {
  count = 3

  vpc_id                  = aws_vpc.bench.id
  availability_zone       = local.azs[count.index]
  cidr_block              = cidrsubnet(var.vpc_cidr, 8, count.index + 1)
  map_public_ip_on_launch = var.enable_public_egress

  tags = merge(local.common_tags, {
    Name = "${var.name_prefix}-subnet-${local.azs[count.index]}"
  })
}

resource "aws_route_table" "bench" {
  count = var.enable_public_egress ? 1 : 0

  vpc_id = aws_vpc.bench.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.bench[0].id
  }

  tags = merge(local.common_tags, {
    Name = "${var.name_prefix}-rt"
  })
}

resource "aws_route_table_association" "bench" {
  count = var.enable_public_egress ? 3 : 0

  subnet_id      = aws_subnet.bench[count.index].id
  route_table_id = aws_route_table.bench[0].id
}

# --- Security Group (4433/9092/9093/ICMP) ---

resource "aws_security_group" "bench" {
  name        = "${var.name_prefix}-sg"
  description = "AoQ P4P 3-AZ benchmark intra-VPC traffic (4433, 9092, 9093, ICMP)."
  vpc_id      = aws_vpc.bench.id

  ingress {
    description = "AoQ QUIC/UDP 4433"
    from_port   = 4433
    to_port     = 4433
    protocol    = "udp"
    cidr_blocks = [var.vpc_cidr]
  }

  ingress {
    description = "AoQ TLS/TCP 4433"
    from_port   = 4433
    to_port     = 4433
    protocol    = "tcp"
    cidr_blocks = [var.vpc_cidr]
  }

  ingress {
    description = "Broker client port 9092"
    from_port   = 9092
    to_port     = 9092
    protocol    = "tcp"
    cidr_blocks = [var.vpc_cidr]
  }

  ingress {
    description = "Broker controller/Raft port 9093"
    from_port   = 9093
    to_port     = 9093
    protocol    = "tcp"
    cidr_blocks = [var.vpc_cidr]
  }

  ingress {
    description = "ICMP for RTT and MTU verification"
    from_port   = -1
    to_port     = -1
    protocol    = "icmp"
    cidr_blocks = [var.vpc_cidr]
  }

  egress {
    description = "Allow outbound for SSM and package installation"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = merge(local.common_tags, {
    Name = "${var.name_prefix}-sg"
  })
}

# --- SSM IAM Role & Instance Profile ---

data "aws_iam_policy_document" "ec2_assume_role" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "ssm" {
  name               = "${var.name_prefix}-ssm-role"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume_role.json

  tags = local.common_tags
}

resource "aws_iam_role_policy_attachment" "ssm_core" {
  role       = aws_iam_role.ssm.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "ssm" {
  name = "${var.name_prefix}-ssm-profile"
  role = aws_iam_role.ssm.name

  tags = local.common_tags
}

# --- 3x c8gd.4xlarge Server Nodes ---

resource "aws_instance" "server" {
  count = 3

  ami                    = data.aws_ami.ubuntu_arm64.id
  instance_type          = var.server_instance_type
  subnet_id              = aws_subnet.bench[count.index].id
  vpc_security_group_ids = [aws_security_group.bench.id]
  iam_instance_profile   = aws_iam_instance_profile.ssm.name

  user_data = templatefile("${path.module}/cloud_init_netem.sh.tftpl", {
    calver     = local.calver
    profile_id = local.profile_id
    node_role  = "server"
    az         = local.azs[count.index]
  })

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  root_block_device {
    volume_type           = "gp3"
    volume_size           = var.root_volume_size_gb
    encrypted             = true
    delete_on_termination = true
  }

  tags = merge(local.common_tags, {
    Name = "${var.name_prefix}-server-${count.index}"
    Role = "server"
  })
}

# --- Client Nodes (default 3x c8g.4xlarge, configurable 1..3) ---

resource "aws_instance" "client" {
  count = var.client_count

  ami                    = data.aws_ami.ubuntu_arm64.id
  instance_type          = var.client_instance_type
  subnet_id              = aws_subnet.bench[count.index % 3].id
  vpc_security_group_ids = [aws_security_group.bench.id]
  iam_instance_profile   = aws_iam_instance_profile.ssm.name

  user_data = templatefile("${path.module}/cloud_init_netem.sh.tftpl", {
    calver     = local.calver
    profile_id = local.profile_id
    node_role  = "client"
    az         = local.azs[count.index % 3]
  })

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  root_block_device {
    volume_type           = "gp3"
    volume_size           = var.root_volume_size_gb
    encrypted             = true
    delete_on_termination = true
  }

  tags = merge(local.common_tags, {
    Name = "${var.name_prefix}-client-${count.index}"
    Role = "client"
  })
}

# --- Outputs ---

output "vpc_id" {
  description = "VPC ID."
  value       = aws_vpc.bench.id
}

output "subnet_ids" {
  description = "Subnet IDs across the 3 AZs."
  value       = aws_subnet.bench[*].id
}

output "availability_zones" {
  description = "Selected 3 availability zones."
  value       = local.azs
}

output "security_group_id" {
  description = "Benchmark security group ID."
  value       = aws_security_group.bench.id
}

output "ssm_instance_profile_name" {
  description = "IAM instance profile name for SSM access."
  value       = aws_iam_instance_profile.ssm.name
}

output "server_instance_ids" {
  description = "Instance IDs for the 3 server nodes."
  value       = aws_instance.server[*].id
}

output "server_private_ips" {
  description = "Private IP addresses for the 3 server nodes."
  value       = aws_instance.server[*].private_ip
}

output "server_availability_zones" {
  description = "Availability zones for the 3 server nodes."
  value       = aws_instance.server[*].availability_zone
}

output "client_instance_ids" {
  description = "Instance IDs for the client nodes."
  value       = aws_instance.client[*].id
}

output "client_private_ips" {
  description = "Private IP addresses for the client nodes."
  value       = aws_instance.client[*].private_ip
}

output "client_availability_zones" {
  description = "Availability zones for the client nodes."
  value       = aws_instance.client[*].availability_zone
}
