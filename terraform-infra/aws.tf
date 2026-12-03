/*

- Find your default VPC.
- Find the subnets in that VPC.
- Create a security group.
- Allow SSH from your IP.
- Allow WireGuard UDP traffic from configured peers.
- Allow outbound traffic.
- Create the EC2 instance.

*/

# Find the existing default VPC
data "aws_vpc" "default" {
  default = true
}

# Find subnets belonging to the default VPC
data "aws_subnets" "default" {
  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.default.id]
  }
}

# Create the worker security group
resource "aws_security_group" "worker" {
  name        = "aws-worker-sg-${var.run_id}"
  description = "Security group for the multi-cloud K3s AWS worker"
  vpc_id      = data.aws_vpc.default.id

  tags = {
    Name = "aws-worker-sg-${var.run_id}"
  }
}

# Allow SSH from your public IP
resource "aws_vpc_security_group_ingress_rule" "ssh" {
  security_group_id = aws_security_group.worker.id

  description = "SSH access from administrator"
  cidr_ipv4   = var.allowed_ssh_cidr
  from_port   = 22
  to_port     = 22
  ip_protocol = "tcp"
}

# Allow K3s API server to communicate with the AWS kubelet
resource "aws_vpc_security_group_ingress_rule" "kubelet" {
  security_group_id = aws_security_group.worker.id

  description = "Kubelet API access from KodeBox control plane"
  cidr_ipv4   = "${var.kodebox_public_ip}/32"
  from_port   = 10250
  to_port     = 10250
  ip_protocol = "tcp"
}


# Allow WireGuard traffic from the KodeBox control plane
resource "aws_vpc_security_group_ingress_rule" "wireguard_kodebox" {
  security_group_id = aws_security_group.worker.id

  description = "WireGuard traffic from KodeBox control plane"
  cidr_ipv4   = "${var.kodebox_public_ip}/32"
  from_port   = 51820
  to_port     = 51820
  ip_protocol = "udp"
}

# Allow WireGuard traffic from the Azure worker
resource "aws_vpc_security_group_ingress_rule" "wireguard_azure" {
  security_group_id = aws_security_group.worker.id

  description = "WireGuard traffic from Azure worker"
  cidr_ipv4   = "${azurerm_public_ip.worker.ip_address}/32"
  from_port   = 51820
  to_port     = 51820
  ip_protocol = "udp"
}

# Allow WireGuard traffic from the GCP worker
resource "aws_vpc_security_group_ingress_rule" "wireguard_gcp" {
  security_group_id = aws_security_group.worker.id

  description = "WireGuard traffic from GCP worker"
  cidr_ipv4   = "${google_compute_address.worker.address}/32"
  from_port   = 51820
  to_port     = 51820
  ip_protocol = "udp"
}


# Allow outbound traffic to all destinations
resource "aws_vpc_security_group_egress_rule" "all" {
  security_group_id = aws_security_group.worker.id

  description = "Allow all outbound traffic"
  cidr_ipv4   = "0.0.0.0/0"
  ip_protocol = "-1"
}

# Create the SSH key pair
resource "aws_key_pair" "worker" {
  key_name   = "aws-worker-key-${var.run_id}"
  public_key = file(pathexpand(var.ssh_public_key_path))

  tags = {
    Name = "aws-worker-key-${var.run_id}"
  }
}

# Create the EC2 worker
resource "aws_instance" "worker" {
  ami                         = var.ami_id
  instance_type               = var.instance_type
  key_name                    = aws_key_pair.worker.key_name
  subnet_id                   = sort(data.aws_subnets.default.ids)[0]
  associate_public_ip_address = true

  vpc_security_group_ids = [
    aws_security_group.worker.id
  ]

  tags = {
    Name  = "aws-worker-${var.run_id}"
    Cloud = "aws"
    Role  = "k3s-worker"
  }
}