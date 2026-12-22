variable "aws_region" {
  description = "AWS region for the 3-AZ AoQ P4P benchmark deployment."
  type        = string
  default     = "us-east-1"

  validation {
    condition     = var.aws_region == "us-east-1"
    error_message = "AoQ P4P benchmark is pinned to us-east-1."
  }
}

variable "availability_zones" {
  description = "Exactly three availability zones in us-east-1 for 3-AZ fault-domain isolation."
  type        = list(string)
  default     = ["us-east-1a", "us-east-1b", "us-east-1c"]

  validation {
    condition     = length(var.availability_zones) == 3 && length(distinct(var.availability_zones)) == 3
    error_message = "Exactly 3 distinct availability zones are required."
  }

  validation {
    condition     = alltrue([for az in var.availability_zones : can(regex("^us-east-1[a-z]$", az))])
    error_message = "All availability zones must belong to us-east-1."
  }
}

variable "instance_type_broker" {
  description = "EC2 instance type for NVMe-backed broker/storage nodes (c8gd.4xlarge)."
  type        = string
  default     = "c8gd.4xlarge"

  validation {
    condition     = contains(["c8gd.4xlarge", "c8g.4xlarge"], var.instance_type_broker)
    error_message = "instance_type_broker must be c8gd.4xlarge or c8g.4xlarge."
  }
}

variable "instance_type_client" {
  description = "EC2 instance type for benchmark client/generator nodes (c8g.4xlarge)."
  type        = string
  default     = "c8g.4xlarge"

  validation {
    condition     = contains(["c8g.4xlarge", "c8gd.4xlarge"], var.instance_type_client)
    error_message = "instance_type_client must be c8g.4xlarge or c8gd.4xlarge."
  }
}

variable "smalt_artifact_sha512" {
  description = "ABI v2 SHA-512 digest of the smalt release artifact (128 lowercase hex chars, optional sha512: prefix rejected)."
  type        = string

  validation {
    condition     = can(regex("^[0-9a-f]{128}$", var.smalt_artifact_sha512))
    error_message = "0xE820: smalt_artifact_sha512 must be exactly 128 lowercase hexadecimal characters (full 64-byte SHA-512)."
  }
}

variable "aoq_golden_sha512" {
  description = "ABI v2 SHA-512 digest of the AoQ golden vector artifact (128 lowercase hex chars)."
  type        = string

  validation {
    condition     = can(regex("^[0-9a-f]{128}$", var.aoq_golden_sha512))
    error_message = "0xE820: aoq_golden_sha512 must be exactly 128 lowercase hexadecimal characters (full 64-byte SHA-512)."
  }
}

variable "aoq_port" {
  description = "AoQ transport port (UDP/QUIC)."
  type        = number
  default     = 4433

  validation {
    condition     = var.aoq_port == 4433
    error_message = "aoq_port must be 4433."
  }
}

variable "broker_client_port" {
  description = "SASL PLAIN + TCP broker client port."
  type        = number
  default     = 9092

  validation {
    condition     = var.broker_client_port == 9092
    error_message = "broker_client_port must be 9092."
  }
}

variable "broker_controller_port" {
  description = "Broker controller / replication port."
  type        = number
  default     = 9093

  validation {
    condition     = var.broker_controller_port == 9093
    error_message = "broker_controller_port must be 9093."
  }
}

variable "initial_netem_profile" {
  description = "Initial Linux tc/netem fault-injection profile applied across AZ links."
  type        = string
  default     = "baseline"

  validation {
    condition     = contains(["baseline", "az_delay_5ms", "az_loss_1pct", "az_jitter_10ms", "az_partition"], var.initial_netem_profile)
    error_message = "initial_netem_profile must be one of: baseline, az_delay_5ms, az_loss_1pct, az_jitter_10ms, az_partition."
  }
}

variable "enable_public_egress" {
  description = "When true, attaches an Internet Gateway, default 0.0.0.0/0 egress route, and public IP on launch so dnf/package installation and SSM Session Manager work on boot. Does not add any public ingress on 4433/9092/9093 (all ingress remains restricted to the VPC CIDR)."
  type        = bool
  default     = true
}

variable "tags" {
  description = "Common tags applied to all Terraform-managed resources."
  type        = map(string)
  default = {
    project     = "smalt"
    suite       = "aoq_p4p"
    ga_eligible = "false"
  }
}
