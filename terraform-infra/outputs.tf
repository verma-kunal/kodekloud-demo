output "k3s_server_url" {
  description = "K3s control plane API endpoint"
  value       = "https://${var.kodebox_public_ip}:6443"
}

# --------------------------------------------------
# AWS WORKER OUTPUTS
# --------------------------------------------------

output "aws_worker_instance_id" {
  description = "EC2 instance ID"
  value       = aws_instance.worker.id
}

output "aws_worker_public_ip" {
  description = "Public IP of the AWS worker"
  value       = aws_instance.worker.public_ip
}

output "aws_worker_private_ip" {
  description = "Private IP of the AWS worker"
  value       = aws_instance.worker.private_ip
}

output "aws_worker_public_dns" {
  description = "Public DNS of the AWS worker"
  value       = aws_instance.worker.public_dns
}

output "aws_worker_ssh_command" {
  description = "SSH command for connecting to the AWS worker"
  value       = "ssh -i ~/.ssh/aws-worker-key ubuntu@${aws_instance.worker.public_ip}"
}

# --------------------------------------------------
# AZURE WORKER OUTPUTS
# --------------------------------------------------


output "azure_worker_vm_id" {
  value = azurerm_linux_virtual_machine.worker.id
}

output "azure_worker_public_ip" {
  value = azurerm_public_ip.worker.ip_address
}

output "azure_worker_private_ip" {
  value = azurerm_network_interface.worker.private_ip_address
}

output "azure_worker_ssh_command" {
  value = "ssh -i ~/.ssh/azure-worker azureuser@${azurerm_public_ip.worker.ip_address}"
}

# GCP worker outputs

output "gcp_worker_instance_id" {
  description = "GCP Compute Engine instance ID"
  value       = google_compute_instance.worker.instance_id
}

output "gcp_worker_public_ip" {
  description = "GCP worker public IP address"
  value       = google_compute_address.worker.address
}

output "gcp_worker_private_ip" {
  description = "GCP worker private IP address"
  value       = google_compute_instance.worker.network_interface[0].network_ip
}

output "gcp_worker_ssh_command" {
  description = "SSH command to connect to the GCP worker"
  value       = "ssh -i ~/.ssh/google_compute_engine ubuntu@${google_compute_address.worker.address}"
}
