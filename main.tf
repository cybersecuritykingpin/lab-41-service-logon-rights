terraform {
  required_version = ">= 1.7.0"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }
}

provider "azurerm" {
  features {}

  subscription_id = var.subscription_id
}

locals {
  lab    = "lab41"
  dc_ip  = "10.20.0.4"
  app_ip = "10.20.0.5"
  # Azure's platform DNS. DC01 lists it second so it can resolve names before its own DNS role exists.
  azure_dns = "168.63.129.16"
}

resource "random_id" "lab" {
  byte_length = 3
}

resource "random_password" "bootstrap" {
  length      = 24
  min_lower   = 1
  min_upper   = 1
  min_numeric = 1
  min_special = 1
}

resource "random_password" "domain_admin" {
  length           = 24
  min_lower        = 1
  min_upper        = 1
  min_numeric      = 1
  min_special      = 1
  override_special = "_"
}

resource "random_password" "dsrm" {
  length           = 24
  min_lower        = 1
  min_upper        = 1
  min_numeric      = 1
  min_special      = 1
  override_special = "_"
}

resource "random_password" "sql_service" {
  length           = 24
  min_lower        = 1
  min_upper        = 1
  min_numeric      = 1
  min_special      = 1
  override_special = "_"
}

resource "azurerm_resource_group" "lab" {
  name     = "${local.lab}-service-logon-rights-${random_id.lab.hex}"
  location = var.location
  tags     = { project = "${local.lab}-service-logon-rights" }
}

resource "azurerm_virtual_network" "lab" {
  name                = "${local.lab}-vnet"
  address_space       = ["10.20.0.0/16"]
  location            = azurerm_resource_group.lab.location
  resource_group_name = azurerm_resource_group.lab.name
}

resource "azurerm_subnet" "lab" {
  name                            = "domain-services"
  resource_group_name             = azurerm_resource_group.lab.name
  virtual_network_name            = azurerm_virtual_network.lab.name
  address_prefixes                = ["10.20.0.0/24"]
  default_outbound_access_enabled = false
}

# One NSG on the subnet covers both VMs: RDP only from the learner, domain traffic between
# the VMs, and nothing else. No lab scenario changes these rules.
resource "azurerm_network_security_group" "lab" {
  name                = "${local.lab}-nsg"
  location            = azurerm_resource_group.lab.location
  resource_group_name = azurerm_resource_group.lab.name

  security_rule {
    name                       = "RDPFromLearner"
    priority                   = 100
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "3389"
    source_address_prefix      = var.allowed_rdp_cidr
    destination_address_prefix = "*"
  }

  security_rule {
    name                       = "DomainTrafficInsideVnet"
    priority                   = 105
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "*"
    source_port_range          = "*"
    destination_port_range     = "*"
    source_address_prefix      = "VirtualNetwork"
    destination_address_prefix = "VirtualNetwork"
  }

  security_rule {
    name                       = "DenyOtherInbound"
    priority                   = 110
    direction                  = "Inbound"
    access                     = "Deny"
    protocol                   = "*"
    source_port_range          = "*"
    destination_port_range     = "*"
    source_address_prefix      = "*"
    destination_address_prefix = "*"
  }
}

resource "azurerm_subnet_network_security_group_association" "lab" {
  subnet_id                 = azurerm_subnet.lab.id
  network_security_group_id = azurerm_network_security_group.lab.id
}

resource "azurerm_public_ip" "dc" {
  name                = "${local.lab}-dc-ip"
  location            = azurerm_resource_group.lab.location
  resource_group_name = azurerm_resource_group.lab.name
  allocation_method   = "Static"
  sku                 = "Standard"
}

resource "azurerm_public_ip" "app" {
  name                = "${local.lab}-app01-ip"
  location            = azurerm_resource_group.lab.location
  resource_group_name = azurerm_resource_group.lab.name
  allocation_method   = "Static"
  sku                 = "Standard"
}

resource "azurerm_network_interface" "dc" {
  name                = "${local.lab}-dc-nic"
  location            = azurerm_resource_group.lab.location
  resource_group_name = azurerm_resource_group.lab.name
  dns_servers         = [local.dc_ip, local.azure_dns]

  ip_configuration {
    name                          = "primary"
    subnet_id                     = azurerm_subnet.lab.id
    private_ip_address_allocation = "Static"
    private_ip_address            = local.dc_ip
    public_ip_address_id          = azurerm_public_ip.dc.id
  }
}

resource "azurerm_network_interface" "app" {
  name                = "${local.lab}-app01-nic"
  location            = azurerm_resource_group.lab.location
  resource_group_name = azurerm_resource_group.lab.name
  # A domain member must use the domain controller for DNS, or it can't find the domain.
  dns_servers = [local.dc_ip]

  ip_configuration {
    name                          = "primary"
    subnet_id                     = azurerm_subnet.lab.id
    private_ip_address_allocation = "Static"
    private_ip_address            = local.app_ip
    public_ip_address_id          = azurerm_public_ip.app.id
  }
}

resource "azurerm_windows_virtual_machine" "dc" {
  name                = "${local.lab}-dc"
  computer_name       = "DC01"
  location            = azurerm_resource_group.lab.location
  resource_group_name = azurerm_resource_group.lab.name
  size                = var.vm_size
  admin_username      = "labbootstrap"
  admin_password      = random_password.bootstrap.result
  network_interface_ids = [
    azurerm_network_interface.dc.id
  ]

  os_disk {
    caching              = "ReadWrite"
    storage_account_type = "StandardSSD_LRS"
  }

  source_image_reference {
    publisher = "MicrosoftWindowsServer"
    offer     = "WindowsServer"
    sku       = "2022-datacenter-g2"
    version   = "latest"
  }

  depends_on = [azurerm_subnet_network_security_group_association.lab]
}

resource "azurerm_windows_virtual_machine" "app" {
  name                = "${local.lab}-app01"
  computer_name       = "APP01"
  location            = azurerm_resource_group.lab.location
  resource_group_name = azurerm_resource_group.lab.name
  size                = var.member_vm_size
  admin_username      = "labbootstrap"
  admin_password      = random_password.bootstrap.result
  network_interface_ids = [
    azurerm_network_interface.app.id
  ]

  os_disk {
    caching              = "ReadWrite"
    storage_account_type = "StandardSSD_LRS"
  }

  source_image_reference {
    publisher = "MicrosoftWindowsServer"
    offer     = "WindowsServer"
    sku       = "2022-datacenter-g2"
    version   = "latest"
  }

  depends_on = [azurerm_subnet_network_security_group_association.lab]
}

# Step 1: promote DC01 to a new forest. The script schedules its own restart.
resource "azurerm_virtual_machine_run_command" "initialize_forest" {
  name               = "initialize-forest"
  location           = azurerm_windows_virtual_machine.dc.location
  virtual_machine_id = azurerm_windows_virtual_machine.dc.id

  source {
    script = file("${path.module}/scripts/Initialize-Forest.ps1")
  }

  protected_parameter {
    name  = "DomainAdministratorPassword"
    value = random_password.domain_admin.result
  }

  protected_parameter {
    name  = "RestoreModePassword"
    value = random_password.dsrm.result
  }

  timeouts {
    create = "60m"
  }
}

# Step 2: APP01 waits for the domain, joins it, and schedules its own restart.
resource "azurerm_virtual_machine_run_command" "join_domain" {
  name               = "join-domain"
  location           = azurerm_windows_virtual_machine.app.location
  virtual_machine_id = azurerm_windows_virtual_machine.app.id

  source {
    script = file("${path.module}/scripts/Join-Domain.ps1")
  }

  protected_parameter {
    name  = "DomainAdministratorPassword"
    value = random_password.domain_admin.result
  }

  timeouts {
    create = "60m"
  }

  depends_on = [azurerm_virtual_machine_run_command.initialize_forest]
}

# Step 3: create the svc_sql domain account that SQL Server runs as.
resource "azurerm_virtual_machine_run_command" "create_service_account" {
  name               = "create-service-account"
  location           = azurerm_windows_virtual_machine.dc.location
  virtual_machine_id = azurerm_windows_virtual_machine.dc.id
  run_as_user        = "CORP\\Administrator"
  run_as_password    = random_password.domain_admin.result

  source {
    script = file("${path.module}/scripts/New-ServiceAccount.ps1")
  }

  protected_parameter {
    name  = "ServicePassword"
    value = random_password.sql_service.result
  }

  timeouts {
    create = "30m"
  }

  depends_on = [azurerm_virtual_machine_run_command.join_domain]
}

# Step 4: download and install SQL Server Express on APP01, running as CORP\svc_sql.
resource "azurerm_virtual_machine_run_command" "install_sql" {
  name               = "install-sql"
  location           = azurerm_windows_virtual_machine.app.location
  virtual_machine_id = azurerm_windows_virtual_machine.app.id
  run_as_user        = "CORP\\Administrator"
  run_as_password    = random_password.domain_admin.result

  source {
    script = file("${path.module}/scripts/Install-Sql.ps1")
  }

  protected_parameter {
    name  = "ServicePassword"
    value = random_password.sql_service.result
  }

  timeouts {
    create = "75m"
  }

  depends_on = [azurerm_virtual_machine_run_command.create_service_account]
}

# Step 5: as the domain administrator, install the lab script on DC01 and build the healthy state.
resource "azurerm_virtual_machine_run_command" "initialize_lab" {
  name               = "initialize-lab"
  location           = azurerm_windows_virtual_machine.dc.location
  virtual_machine_id = azurerm_windows_virtual_machine.dc.id
  run_as_user        = "CORP\\Administrator"
  run_as_password    = random_password.domain_admin.result

  source {
    script = file("${path.module}/scripts/Initialize-Lab.ps1")
  }

  parameter {
    name  = "LabScriptBase64"
    value = filebase64("${path.module}/scripts/Invoke-Lab.ps1")
  }

  timeouts {
    create = "60m"
  }

  depends_on = [azurerm_virtual_machine_run_command.install_sql]
}

output "resource_group_name" {
  description = "Resource group that contains this deployment."
  value       = azurerm_resource_group.lab.name
}

output "dc_rdp_address" {
  description = "Public IPv4 address for Remote Desktop to DC01."
  value       = azurerm_public_ip.dc.ip_address
}

output "app01_rdp_address" {
  description = "Public IPv4 address for Remote Desktop to APP01."
  value       = azurerm_public_ip.app.ip_address
}

output "dc_vm_id" {
  description = "DC01 VM resource ID."
  value       = azurerm_windows_virtual_machine.dc.id
}

output "app01_vm_id" {
  description = "APP01 VM resource ID."
  value       = azurerm_windows_virtual_machine.app.id
}

output "domain_admin_password" {
  description = "Generated password for CORP\\Administrator."
  value       = random_password.domain_admin.result
  sensitive   = true
}

output "bootstrap_password" {
  description = "Password for the local labbootstrap account on both VMs. Use it on APP01 if domain logon fails."
  value       = random_password.bootstrap.result
  sensitive   = true
}
