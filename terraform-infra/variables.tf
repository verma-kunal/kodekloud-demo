# global vars

variable "run_id" {
  description = "Unique ID for each infrastructure run"
  type        = string
}

# Variables for the infrastructure in aws

variable "aws_region" {
  description = "AWS region for the worker"
  type        = string
  default     = "us-east-1"
}

variable "ami_id" {
  description = "Ubuntu AMI ID"
  type        = string
  default     = "ami-02fffd5f990bcc920"
}

variable "instance_type" {
  description = "EC2 instance type"
  type        = string
  default     = "t2.medium"
}

variable "ssh_public_key_path" {
  description = "Path to the local SSH public key"
  type        = string
  default     = "~/.ssh/aws-worker-key.pub"
}

variable "allowed_ssh_cidr" {
  description = "Public IP allowed to SSH into the worker"
  type        = string
}



# Azure variables

variable "azure_resource_group_name" {
  description = "Existing Azure resource group"
  type        = string
}

variable "azure_vm_size" {
  description = "Azure VM size"
  type        = string
  default     = "Standard_B2s"
}

variable "azure_ssh_public_key_path" {
  description = "Path to the Azure worker SSH public key"
  type        = string
  default     = "~/.ssh/azure-worker.pub"
}

variable "kodebox_public_ip" {
  description = "Public IP of the KodeBox control plane"
  type        = string
}

# GCP variables

variable "gcp_project_id" {
  description = "GCP project ID for the worker"
  type        = string
}

variable "gcp_region" {
  type    = string
  default = "us-east1"
}

variable "gcp_zone" {
  type    = string
  default = "us-east1-b"
}

variable "gcp_ssh_public_key_path" {
  description = "Path to the GCP worker SSH public key"
  type        = string
  default     = "~/.ssh/google_compute_engine.pub"
}

variable "gcp_machine_type" {
  description = "Machine type for the GCP worker"
  type        = string
  default     = "e2-medium"
}

variable "gcp_boot_disk_size" {
  description = "Boot disk size in GB"
  type        = number
  default     = 30
}