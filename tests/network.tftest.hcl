mock_provider "azurerm" {}
mock_provider "random" {}

variables {
  subscription_id  = "00000000-0000-0000-0000-000000000000"
  allowed_rdp_cidr = "203.0.113.42/32"
}

run "only_the_learner_can_reach_rdp" {
  command = plan

  assert {
    condition = anytrue([
      for rule in azurerm_network_security_group.lab.security_rule :
      rule.direction == "Inbound" && rule.access == "Allow" &&
      rule.protocol == "Tcp" && rule.source_address_prefix == var.allowed_rdp_cidr &&
      rule.destination_port_range == "3389" && rule.priority == 100
    ])
    error_message = "Inbound RDP must be scoped to the learner's single IPv4 address."
  }

  assert {
    condition = length(azurerm_network_security_group.lab.security_rule) == 3 && anytrue([
      for rule in azurerm_network_security_group.lab.security_rule :
      rule.direction == "Inbound" && rule.access == "Deny" && rule.protocol == "*" &&
      rule.source_address_prefix == "*" && rule.destination_port_range == "*" &&
      rule.priority == 110
    ])
    error_message = "The rules must deny all other inbound traffic."
  }

  assert {
    condition = anytrue([
      for rule in azurerm_network_security_group.lab.security_rule :
      rule.access == "Allow" && rule.source_address_prefix == "VirtualNetwork" &&
      rule.destination_address_prefix == "VirtualNetwork" && rule.priority < 110
    ])
    error_message = "Domain traffic between the VMs must be allowed before the deny rule."
  }
}

run "member_server_uses_the_domain_controller_for_dns" {
  command = plan

  assert {
    condition     = azurerm_network_interface.app.dns_servers == tolist(["10.20.0.4"])
    error_message = "APP01 must use DC01 for DNS or it can't find the domain."
  }

  assert {
    condition     = azurerm_network_interface.dc.ip_configuration[0].private_ip_address == "10.20.0.4"
    error_message = "DC01 must keep the static address APP01 uses for DNS."
  }
}

run "rejects_internet_wide_rdp" {
  command = plan

  variables {
    allowed_rdp_cidr = "0.0.0.0/0"
  }

  expect_failures = [var.allowed_rdp_cidr]
}
