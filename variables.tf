variable "region" {
  description = "AWS region for the POC."
  type        = string
  default     = "ap-southeast-1"
}

variable "name_prefix" {
  description = "Prefix applied to every resource name."
  type        = string
  default     = "pritunl-poc"
}

variable "vpc_cidr" {
  description = "CIDR for the POC VPC. Must not overlap with vpn_client_cidr."
  type        = string
  default     = "10.50.0.0/16"
}

variable "public_subnet_cidr" {
  description = "Public subnet CIDR. Pritunl VM lives here."
  type        = string
  default     = "10.50.1.0/24"
}

variable "private_subnet_cidr" {
  description = "Private subnet CIDR. Demo target lives here (only created when create_demo_target = true)."
  type        = string
  default     = "10.50.10.0/24"
}

variable "vpn_client_cidr" {
  description = "Address pool Pritunl will hand to connected VPN clients. Configure this in the Pritunl UI as the server 'Virtual Network'. Must not overlap with vpc_cidr."
  type        = string
  default     = "192.168.220.0/24"
}

variable "admin_ingress_cidr" {
  description = "CIDR allowed to reach the Pritunl admin web UI (TCP 443) and the OpenVPN listener (UDP 1194). Tighten to your office IP/32 after the POC."
  type        = string
  default     = "0.0.0.0/0"
}

variable "instance_type" {
  description = "EC2 instance type for the Pritunl server."
  type        = string
  default     = "t3.small"
}

variable "create_demo_target" {
  description = "Create a small private EC2 (running nginx) to prove VPN routing works."
  type        = bool
  default     = true
}

variable "log_retention_days" {
  description = "CloudWatch Logs retention for Pritunl logs."
  type        = number
  default     = 365
}

variable "tags" {
  description = "Tags applied to every resource."
  type        = map(string)
  default = {
    Project = "pritunl-poc"
    Owner   = "infra"
  }
}
