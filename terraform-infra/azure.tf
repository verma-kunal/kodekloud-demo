/*

- Use existing resource group.
- Create VNet.
- Create subnet.
- Create public IP.
- Create network security group.
- Create network interface.
- Create virtual machine.

*/


# --------------------------------------------------
# AZURE: EXISTING RESOURCE GROUP
# --------------------------------------------------

# Reference the resource group created by KodeKloud.
# Terraform will use this resource group instead of
# creating a new one.

data "azurerm_resource_group" "main" {
  name = var.azure_resource_group_name
}


# --------------------------------------------------
# AZURE: VIRTUAL NETWORK
# --------------------------------------------------

# Create the Azure virtual network for the worker.

resource "azurerm_virtual_network" "worker" {
  name                = "k3s-azure-vnet-${var.run_id}"
  address_space       = ["10.20.0.0/16"]
  location            = data.azurerm_resource_group.main.location
  resource_group_name = data.azurerm_resource_group.main.name

  tags = {
    Name  = "k3s-azure-vnet-${var.run_id}"
    Cloud = "azure"
  }
}


# --------------------------------------------------
# AZURE: SUBNET
# --------------------------------------------------

# Create a subnet inside the virtual network.
# The Azure worker's private IP will be assigned
# from this address range.

resource "azurerm_subnet" "worker" {
  name                 = "k3s-azure-subnet-${var.run_id}"
  resource_group_name  = data.azurerm_resource_group.main.name
  virtual_network_name = azurerm_virtual_network.worker.name
  address_prefixes     = ["10.20.1.0/24"]
}


# --------------------------------------------------
# AZURE: NETWORK SECURITY GROUP
# --------------------------------------------------

# Create an NSG to control inbound network traffic
# to the Azure worker subnet.

resource "azurerm_network_security_group" "worker" {
  name                = "k3s-azure-nsg-${var.run_id}"
  location            = data.azurerm_resource_group.main.location
  resource_group_name = data.azurerm_resource_group.main.name

  tags = {
    Name  = "k3s-azure-nsg-${var.run_id}"
    Cloud = "azure"
  }
}


# Allow SSH access from the administrator's public IP.

resource "azurerm_network_security_rule" "ssh" {
  name                        = "allow-ssh"
  priority                    = 100
  direction                   = "Inbound"
  access                      = "Allow"
  protocol                    = "Tcp"
  source_port_range           = "*"
  destination_port_range      = "22"
  source_address_prefix       = var.allowed_ssh_cidr
  destination_address_prefix  = "*"
  resource_group_name         = data.azurerm_resource_group.main.name
  network_security_group_name = azurerm_network_security_group.worker.name
}

# Allow K3s API server to communicate with the Azure kubelet
resource "azurerm_network_security_rule" "kubelet" {
  name                        = "allow-kubelet"
  priority                    = 120
  direction                   = "Inbound"
  access                      = "Allow"
  protocol                    = "Tcp"
  source_port_range           = "*"
  destination_port_range      = "10250"
  source_address_prefix       = "${var.kodebox_public_ip}/32"
  destination_address_prefix  = "*"
  resource_group_name         = data.azurerm_resource_group.main.name
  network_security_group_name = azurerm_network_security_group.worker.name
}


# Allow WireGuard UDP traffic from:
# 1. KodeBox control plane (external infrastructure).
# 2. AWS worker (managed by this Terraform project).
#
# AWS public IP is referenced dynamically, so there
# is no need to manually copy its IP address.

resource "azurerm_network_security_rule" "wireguard" {
  name                   = "allow-wireguard"
  priority               = 110
  direction              = "Inbound"
  access                 = "Allow"
  protocol               = "Udp"
  source_port_range      = "*"
  destination_port_range = "51820"

  source_address_prefixes = [
    "${var.kodebox_public_ip}/32",
    "${aws_instance.worker.public_ip}/32",
    "${google_compute_address.worker.address}/32"
  ]

  destination_address_prefix  = "*"
  resource_group_name         = data.azurerm_resource_group.main.name
  network_security_group_name = azurerm_network_security_group.worker.name
}


# --------------------------------------------------
# AZURE: SUBNET AND NSG ASSOCIATION
# --------------------------------------------------

# Attach the NSG to the subnet.
# This makes the NSG rules apply to the worker subnet.

resource "azurerm_subnet_network_security_group_association" "worker" {
  subnet_id                 = azurerm_subnet.worker.id
  network_security_group_id = azurerm_network_security_group.worker.id
}


# --------------------------------------------------
# AZURE: PUBLIC IP
# --------------------------------------------------

# Allocate a static Standard SKU public IP.
# Static allocation keeps the IP stable during the
# lifetime of this resource.

resource "azurerm_public_ip" "worker" {
  name                = "k3s-azure-public-ip-${var.run_id}"
  location            = data.azurerm_resource_group.main.location
  resource_group_name = data.azurerm_resource_group.main.name

  allocation_method = "Static"
  sku               = "Standard"

  tags = {
    Name  = "k3s-azure-public-ip-${var.run_id}"
    Cloud = "azure"
  }
}


# --------------------------------------------------
# AZURE: NETWORK INTERFACE
# --------------------------------------------------

# Create the NIC and connect it to the subnet.
# Associate the previously created public IP.

resource "azurerm_network_interface" "worker" {
  name                = "k3s-azure-nic-${var.run_id}"
  location            = data.azurerm_resource_group.main.location
  resource_group_name = data.azurerm_resource_group.main.name

  ip_configuration {
    name                          = "internal"
    subnet_id                     = azurerm_subnet.worker.id
    private_ip_address_allocation = "Dynamic"
    public_ip_address_id          = azurerm_public_ip.worker.id
  }

  tags = {
    Name  = "k3s-azure-nic-${var.run_id}"
    Cloud = "azure"
  }
}


# --------------------------------------------------
# AZURE: LINUX VIRTUAL MACHINE
# --------------------------------------------------

# Provision the Ubuntu 24.04 worker VM.
# Use the existing Azure SSH public key.
# Password authentication is disabled.

resource "azurerm_linux_virtual_machine" "worker" {
  name                = "azure-worker-${var.run_id}"
  computer_name       = "azure-worker"
  location            = data.azurerm_resource_group.main.location
  resource_group_name = data.azurerm_resource_group.main.name

  # ensure the subnet's network security configuration is attached before the VM is created.
  depends_on = [
    azurerm_subnet_network_security_group_association.worker
  ]

  size           = var.azure_vm_size
  admin_username = "azureuser"

  network_interface_ids = [
    azurerm_network_interface.worker.id
  ]

  # SSH authentication using the existing local key pair.

  disable_password_authentication = true

  admin_ssh_key {
    username   = "azureuser"
    public_key = file(pathexpand(var.azure_ssh_public_key_path))
  }

  # Ubuntu 24.04 LTS image from Canonical.

  source_image_reference {
    publisher = "Canonical"
    offer     = "ubuntu-24_04-lts"
    sku       = "server"
    version   = "latest"
  }

  # Use Standard_LRS because the KodeKloud environment
  # previously rejected Premium_LRS.

  os_disk {
    name                 = "azure-worker-osdisk-${var.run_id}"
    caching              = "ReadWrite"
    storage_account_type = "Standard_LRS"
    disk_size_gb         = 30
  }

  tags = {
    Name  = "azure-worker-${var.run_id}"
    Cloud = "azure"
    Role  = "k3s-worker"
  }


}
