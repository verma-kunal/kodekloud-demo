
###############################################################################
# GCP NETWORKING
###############################################################################

# Create a dedicated VPC for the GCP K3s worker.
# We disable automatic subnet creation because we want explicit control
# over the network address ranges.

resource "google_compute_network" "worker" {
  name                    = "k3s-gcp-vpc-${var.run_id}"
  project                 = var.gcp_project_id
  auto_create_subnetworks = false
  description             = "VPC for the multi-cloud K3s GCP worker"
}


# Create a subnet inside our custom VPC.
# The 10.30.1.0/24 range is separate from our AWS and Azure networks.

resource "google_compute_subnetwork" "worker" {
  name          = "k3s-gcp-subnet-${var.run_id}"
  project       = var.gcp_project_id
  region        = var.gcp_region
  network       = google_compute_network.worker.id
  ip_cidr_range = "10.30.1.0/24"

  description = "Subnet for the GCP K3s worker"
}


###############################################################################
# GCP FIREWALL RULES
###############################################################################

# Allow SSH access to the GCP worker.
# Access is restricted to the administrator's public IP address.

resource "google_compute_firewall" "ssh" {
  name      = "k3s-gcp-allow-ssh-${var.run_id}"
  project   = var.gcp_project_id
  network   = google_compute_network.worker.id
  direction = "INGRESS"

  description = "Allow SSH access from the administrator"

  source_ranges = [var.allowed_ssh_cidr]
  target_tags   = ["gcp-worker"]

  allow {
    protocol = "tcp"
    ports    = ["22"]
  }
}

# Allow K3s API server to communicate with the GCP kubelet
resource "google_compute_firewall" "kubelet" {
  name      = "k3s-gcp-allow-kubelet-${var.run_id}"
  project   = var.gcp_project_id
  network   = google_compute_network.worker.id
  direction = "INGRESS"

  description = "Allow kubelet API access from KodeBox control plane"

  source_ranges = ["${var.kodebox_public_ip}/32"]
  target_tags   = ["gcp-worker"]

  allow {
    protocol = "tcp"
    ports    = ["10250"]
  }
}


# Allow inbound WireGuard traffic from all external cluster peers.
# WireGuard uses UDP port 51820.
#
# Peer public IPs are dynamically referenced from the
# KodeBox, AWS and Azure Terraform resources.

resource "google_compute_firewall" "wireguard" {
  name      = "k3s-gcp-allow-wireguard-${var.run_id}"
  project   = var.gcp_project_id
  network   = google_compute_network.worker.id
  direction = "INGRESS"

  description = "Allow WireGuard traffic from KodeBox, AWS and Azure"

  source_ranges = [
    "${var.kodebox_public_ip}/32",
    "${aws_instance.worker.public_ip}/32",
    "${azurerm_public_ip.worker.ip_address}/32"
  ]

  target_tags = ["gcp-worker"]

  allow {
    protocol = "udp"
    ports    = ["51820"]
  }
}


###############################################################################
# GCP STATIC PUBLIC IP
###############################################################################

# Reserve a regional static external IP for the GCP worker.
# This gives us a predictable public IP for SSH and WireGuard connectivity.

resource "google_compute_address" "worker" {
  name         = "k3s-gcp-worker-ip-${var.run_id}"
  project      = var.gcp_project_id
  region       = var.gcp_region
  address_type = "EXTERNAL"

  description = "Static public IP for the GCP K3s worker"
}


###############################################################################
# GCP COMPUTE ENGINE VM
###############################################################################

# Provision the GCP worker VM.
# The instance uses Ubuntu 24.04 LTS and an e2-medium machine type.
#
# Its external IP is the static address reserved above.
# Its SSH public key is read from the existing local Google Compute Engine key.

resource "google_compute_instance" "worker" {
  name         = "gcp-worker-${var.run_id}"
  project      = var.gcp_project_id
  machine_type = var.gcp_machine_type
  zone         = var.gcp_zone

  tags = ["gcp-worker"]

  boot_disk {
    initialize_params {
      image = "ubuntu-os-cloud/ubuntu-2404-lts-amd64"
      size  = var.gcp_boot_disk_size
      type  = "pd-balanced"
    }
  }

  network_interface {
    subnetwork = google_compute_subnetwork.worker.id

    access_config {
      nat_ip = google_compute_address.worker.address
    }
  }

  # Add the existing public SSH key to the VM's metadata.
  # The corresponding private key remains on the administrator's machine.

  metadata = {
    ssh-keys = "ubuntu:${trimspace(file(pathexpand(var.gcp_ssh_public_key_path)))}"
  }

  labels = {
    name  = "gcp-worker"
    cloud = "gcp"
    role  = "k3s-worker"
  }

  description = "GCP worker node for the multi-cloud K3s cluster"
}
