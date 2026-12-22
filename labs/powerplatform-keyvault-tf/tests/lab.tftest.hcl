mock_provider "azurerm" {
  mock_data "azurerm_client_config" {
    defaults = {
      subscription_id = "00000000-0000-0000-0000-000000000001"
      tenant_id       = "00000000-0000-0000-0000-000000000002"
    }
  }

  mock_resource "azurerm_key_vault" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-test/providers/Microsoft.KeyVault/vaults/kv-test"
    }
  }

  mock_resource "azurerm_log_analytics_workspace" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-test/providers/Microsoft.OperationalInsights/workspaces/law-test"
    }
  }

  override_resource {
    target = azurerm_subnet.private_endpoints
    values = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-test/providers/Microsoft.Network/virtualNetworks/vnet-test/subnets/private-endpoints"
    }
  }

  override_resource {
    target = azurerm_subnet.powerplatform
    values = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-test/providers/Microsoft.Network/virtualNetworks/vnet-test/subnets/powerplatform"
    }
  }

  override_resource {
    target = azurerm_subnet.secondary_private_endpoints
    values = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-test/providers/Microsoft.Network/virtualNetworks/vnet-secondary/subnets/private-endpoints"
    }
  }

  override_resource {
    target = azurerm_subnet.secondary_powerplatform
    values = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-test/providers/Microsoft.Network/virtualNetworks/vnet-secondary/subnets/powerplatform"
    }
  }

  override_resource {
    target = azurerm_network_security_group.subnet["primary_private_endpoints"]
    values = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-test/providers/Microsoft.Network/networkSecurityGroups/primary-private-endpoints"
    }
  }

  override_resource {
    target = azurerm_network_security_group.subnet["primary_powerplatform"]
    values = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-test/providers/Microsoft.Network/networkSecurityGroups/primary-powerplatform"
    }
  }

  override_resource {
    target = azurerm_network_security_group.subnet["secondary_private_endpoints"]
    values = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-test/providers/Microsoft.Network/networkSecurityGroups/secondary-private-endpoints"
    }
  }

  override_resource {
    target = azurerm_network_security_group.subnet["secondary_powerplatform"]
    values = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-test/providers/Microsoft.Network/networkSecurityGroups/secondary-powerplatform"
    }
  }

  mock_resource "azurerm_private_dns_zone" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-test/providers/Microsoft.Network/privateDnsZones/privatelink.vaultcore.azure.net"
    }
  }
}

override_resource {
  target = azurerm_virtual_network.lab
  values = {
    id = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-test/providers/Microsoft.Network/virtualNetworks/vnet-test"
  }
}

override_resource {
  target = azurerm_virtual_network.secondary
  values = {
    id = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-test/providers/Microsoft.Network/virtualNetworks/vnet-secondary"
  }
}

run "private_key_vault_and_delegation" {
  command = apply

  variables {
    location           = "canadaeast"
    secondary_location = "canadacentral"
  }

  assert {
    condition     = random_id.key_vault_name.byte_length == 8 && azurerm_key_vault.lab.name == "kv-pp-${random_id.key_vault_name.hex}" && can(regex("^kv-pp-[0-9a-f]{16}$", azurerm_key_vault.lab.name))
    error_message = "The vault name must contain the generated eight-byte hexadecimal suffix."
  }

  assert {
    condition = alltrue([
      for key, subnet_id in {
        primary_private_endpoints   = azurerm_subnet.private_endpoints.id
        primary_powerplatform       = azurerm_subnet.powerplatform.id
        secondary_private_endpoints = azurerm_subnet.secondary_private_endpoints.id
        secondary_powerplatform     = azurerm_subnet.secondary_powerplatform.id
      } : azurerm_subnet_network_security_group_association.subnet[key].subnet_id == subnet_id &&
      azurerm_subnet_network_security_group_association.subnet[key].network_security_group_id == azurerm_network_security_group.subnet[key].id
    ]) && length(azurerm_network_security_group.subnet) == 4 && length(azurerm_subnet_network_security_group_association.subnet) == 4
    error_message = "Each subnet must be associated with its own NSG."
  }

  assert {
    condition = alltrue([
      for key in ["primary_private_endpoints", "primary_powerplatform"] :
      azurerm_network_security_group.subnet[key].location == "canadaeast"
      ]) && alltrue([
      for key in ["secondary_private_endpoints", "secondary_powerplatform"] :
      azurerm_network_security_group.subnet[key].location == "canadacentral"
    ])
    error_message = "Each NSG must be in the same region as its subnet."
  }

  assert {
    condition     = alltrue([for nsg in values(azurerm_network_security_group.subnet) : length(nsg.security_rule) == 0])
    error_message = "NSGs must use Azure default rules without custom rules."
  }

  assert {
    condition     = azurerm_subnet.private_endpoints.private_endpoint_network_policies == "NetworkSecurityGroupEnabled" && azurerm_subnet.secondary_private_endpoints.private_endpoint_network_policies == "NetworkSecurityGroupEnabled"
    error_message = "NSG policies must apply to private endpoints in both subnets."
  }

  assert {
    condition     = azurerm_subnet.private_endpoints.address_prefixes == tolist(["10.60.1.0/24"]) && azurerm_subnet.powerplatform.address_prefixes == tolist(["10.60.2.0/24"])
    error_message = "The lab must create separate /24 private endpoint and Power Platform subnets."
  }

  assert {
    condition     = one(azurerm_subnet.powerplatform.delegation).service_delegation[0].name == "Microsoft.PowerPlatform/enterprisePolicies" && contains(one(azurerm_subnet.powerplatform.delegation).service_delegation[0].actions, "Microsoft.Network/virtualNetworks/subnets/join/action")
    error_message = "The Power Platform subnet must be delegated to enterprise policies."
  }

  assert {
    condition     = azurerm_virtual_network.secondary.location == "canadacentral" && azurerm_subnet.secondary_private_endpoints.address_prefixes == tolist(["10.61.1.0/24"]) && azurerm_subnet.secondary_powerplatform.address_prefixes == tolist(["10.61.2.0/24"])
    error_message = "The Canada Central VNet must have separate /24 private endpoint and Power Platform subnets."
  }

  assert {
    condition     = one(azurerm_subnet.secondary_powerplatform.delegation).service_delegation[0].name == "Microsoft.PowerPlatform/enterprisePolicies" && contains(one(azurerm_subnet.secondary_powerplatform.delegation).service_delegation[0].actions, "Microsoft.Network/virtualNetworks/subnets/join/action") && azurerm_subnet.secondary_powerplatform.virtual_network_name == azurerm_virtual_network.secondary.name
    error_message = "The secondary Power Platform subnet must be delegated in the secondary VNet."
  }

  assert {
    condition     = azurerm_virtual_network_peering.primary_to_secondary.virtual_network_name == azurerm_virtual_network.lab.name && azurerm_virtual_network_peering.primary_to_secondary.remote_virtual_network_id == azurerm_virtual_network.secondary.id && azurerm_virtual_network_peering.secondary_to_primary.virtual_network_name == azurerm_virtual_network.secondary.name && azurerm_virtual_network_peering.secondary_to_primary.remote_virtual_network_id == azurerm_virtual_network.lab.id
    error_message = "The two VNets must have reciprocal peerings."
  }

  assert {
    condition     = azurerm_private_dns_zone_virtual_network_link.secondary.virtual_network_id == azurerm_virtual_network.secondary.id && azurerm_private_dns_zone_virtual_network_link.secondary.private_dns_zone_id == azurerm_private_dns_zone.key_vault.id
    error_message = "The existing Key Vault private DNS zone must also be linked to the secondary VNet."
  }

  assert {
    condition     = !azurerm_key_vault.lab.public_network_access_enabled && azurerm_key_vault.lab.rbac_authorization_enabled
    error_message = "The vault must be private-only and use Azure RBAC."
  }

  assert {
    condition     = azurerm_monitor_diagnostic_setting.key_vault.target_resource_id == azurerm_key_vault.lab.id && azurerm_monitor_diagnostic_setting.key_vault.log_analytics_workspace_id == azurerm_log_analytics_workspace.lab.id && azurerm_monitor_diagnostic_setting.key_vault.log_analytics_destination_type == "AzureDiagnostics" && one(azurerm_monitor_diagnostic_setting.key_vault.enabled_log).category == "AuditEvent"
    error_message = "The vault must send AuditEvent logs to the lab Log Analytics workspace."
  }

  assert {
    condition     = one(azurerm_private_endpoint.key_vault.private_service_connection).subresource_names == tolist(["vault"]) && one(azurerm_private_endpoint.key_vault.private_dns_zone_group).private_dns_zone_ids == tolist([azurerm_private_dns_zone.key_vault.id])
    error_message = "The private endpoint must target the vault and use its private DNS zone."
  }

  assert {
    condition     = azurerm_private_endpoint.key_vault.subnet_id == azurerm_subnet.private_endpoints.id && one(azurerm_private_endpoint.key_vault.private_service_connection).private_connection_resource_id == azurerm_key_vault.lab.id
    error_message = "The endpoint must be in the private endpoint subnet and connect to the lab vault."
  }

  assert {
    condition     = azurerm_private_dns_zone.key_vault.name == "privatelink.vaultcore.azure.net" && azurerm_private_dns_zone_virtual_network_link.lab.virtual_network_id == azurerm_virtual_network.lab.id
    error_message = "The Key Vault private DNS zone must be linked to the lab VNet."
  }
}

run "custom_address_space" {
  command = plan

  variables {
    vnet_address_prefix           = "10.90.0.0/16"
    secondary_vnet_address_prefix = "10.91.0.0/16"
  }

  assert {
    condition     = azurerm_subnet.private_endpoints.address_prefixes == tolist(["10.90.1.0/24"]) && azurerm_subnet.powerplatform.address_prefixes == tolist(["10.90.2.0/24"]) && azurerm_subnet.secondary_private_endpoints.address_prefixes == tolist(["10.91.1.0/24"]) && azurerm_subnet.secondary_powerplatform.address_prefixes == tolist(["10.91.2.0/24"])
    error_message = "Subnet ranges must follow their configured VNet prefixes."
  }

  assert {
    condition     = azurerm_key_vault.lab.name == run.private_key_vault_and_delegation.key_vault_name
    error_message = "The vault suffix must remain stable across normal Terraform runs."
  }
}

run "reject_non_16_prefix" {
  command = plan

  variables {
    vnet_address_prefix = "10.60.0.0/24"
  }

  expect_failures = [var.vnet_address_prefix]
}

run "reject_overlapping_prefixes" {
  command = plan

  variables {
    secondary_vnet_address_prefix = "10.60.42.0/16"
  }

  expect_failures = [var.secondary_vnet_address_prefix]
}

run "reject_same_region" {
  command = plan

  variables {
    location           = "canadaeast"
    secondary_location = "Canada East"
  }

  expect_failures = [var.secondary_location]
}
