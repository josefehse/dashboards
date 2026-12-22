terraform {
  required_version = ">= 1.9.0"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 5.16.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.9.0"
    }
  }
}

provider "azurerm" {
  features {
    key_vault {
      purge_soft_delete_on_destroy    = false
      recover_soft_deleted_key_vaults = false
    }
  }
}

data "azurerm_client_config" "current" {}

locals {
  tags = {
    environment = "lab"
    workload    = "powerplatform-keyvault"
    deployment  = "terraform"
  }
}

resource "random_id" "key_vault_name" {
  byte_length = 8
}

resource "random_id" "workspace_name" {
  byte_length = 8
}

resource "azurerm_resource_group" "lab" {
  name     = var.resource_group_name
  location = var.location
  tags     = local.tags
}

resource "azurerm_virtual_network" "lab" {
  name                = "vnet-powerplatform-kv"
  location            = azurerm_resource_group.lab.location
  resource_group_name = azurerm_resource_group.lab.name
  address_space       = [var.vnet_address_prefix]
  tags                = local.tags
}

resource "azurerm_virtual_network" "secondary" {
  name                = "vnet-powerplatform-kv-secondary"
  location            = var.secondary_location
  resource_group_name = azurerm_resource_group.lab.name
  address_space       = [var.secondary_vnet_address_prefix]
  tags                = local.tags
}

resource "azurerm_virtual_network_peering" "primary_to_secondary" {
  name                      = "primary-to-secondary"
  resource_group_name       = azurerm_resource_group.lab.name
  virtual_network_name      = azurerm_virtual_network.lab.name
  remote_virtual_network_id = azurerm_virtual_network.secondary.id
}

resource "azurerm_virtual_network_peering" "secondary_to_primary" {
  name                      = "secondary-to-primary"
  resource_group_name       = azurerm_resource_group.lab.name
  virtual_network_name      = azurerm_virtual_network.secondary.name
  remote_virtual_network_id = azurerm_virtual_network.lab.id

  depends_on = [azurerm_virtual_network_peering.primary_to_secondary]
}

resource "azurerm_subnet" "private_endpoints" {
  name                              = "PrivateEndpoints"
  resource_group_name               = azurerm_resource_group.lab.name
  virtual_network_name              = azurerm_virtual_network.lab.name
  address_prefixes                  = [cidrsubnet(var.vnet_address_prefix, 8, 1)]
  private_endpoint_network_policies = "NetworkSecurityGroupEnabled"
}

resource "azurerm_subnet" "secondary_private_endpoints" {
  name                              = "PrivateEndpoints"
  resource_group_name               = azurerm_resource_group.lab.name
  virtual_network_name              = azurerm_virtual_network.secondary.name
  address_prefixes                  = [cidrsubnet(var.secondary_vnet_address_prefix, 8, 1)]
  private_endpoint_network_policies = "NetworkSecurityGroupEnabled"
}

resource "azurerm_subnet" "powerplatform" {
  name                 = "PowerPlatform"
  resource_group_name  = azurerm_resource_group.lab.name
  virtual_network_name = azurerm_virtual_network.lab.name
  address_prefixes     = [cidrsubnet(var.vnet_address_prefix, 8, 2)]

  delegation {
    name = "powerplatform"

    service_delegation {
      name    = "Microsoft.PowerPlatform/enterprisePolicies"
      actions = ["Microsoft.Network/virtualNetworks/subnets/join/action"]
    }
  }
}

resource "azurerm_subnet" "secondary_powerplatform" {
  name                 = "PowerPlatform"
  resource_group_name  = azurerm_resource_group.lab.name
  virtual_network_name = azurerm_virtual_network.secondary.name
  address_prefixes     = [cidrsubnet(var.secondary_vnet_address_prefix, 8, 2)]

  delegation {
    name = "powerplatform"

    service_delegation {
      name    = "Microsoft.PowerPlatform/enterprisePolicies"
      actions = ["Microsoft.Network/virtualNetworks/subnets/join/action"]
    }
  }
}

locals {
  subnet_security_groups = {
    primary_private_endpoints = {
      name      = "nsg-primary-private-endpoints"
      location  = var.location
      subnet_id = azurerm_subnet.private_endpoints.id
    }
    primary_powerplatform = {
      name      = "nsg-primary-powerplatform"
      location  = var.location
      subnet_id = azurerm_subnet.powerplatform.id
    }
    secondary_private_endpoints = {
      name      = "nsg-secondary-private-endpoints"
      location  = var.secondary_location
      subnet_id = azurerm_subnet.secondary_private_endpoints.id
    }
    secondary_powerplatform = {
      name      = "nsg-secondary-powerplatform"
      location  = var.secondary_location
      subnet_id = azurerm_subnet.secondary_powerplatform.id
    }
  }
}

resource "azurerm_network_security_group" "subnet" {
  for_each = local.subnet_security_groups

  name                = each.value.name
  location            = each.value.location
  resource_group_name = azurerm_resource_group.lab.name
  tags                = local.tags
}

resource "azurerm_subnet_network_security_group_association" "subnet" {
  for_each = local.subnet_security_groups

  subnet_id                 = each.value.subnet_id
  network_security_group_id = azurerm_network_security_group.subnet[each.key].id
}

resource "azurerm_key_vault" "lab" {
  name                          = "kv-pp-${random_id.key_vault_name.hex}"
  location                      = azurerm_resource_group.lab.location
  resource_group_name           = azurerm_resource_group.lab.name
  tenant_id                     = data.azurerm_client_config.current.tenant_id
  sku_name                      = "standard"
  rbac_authorization_enabled    = true
  public_network_access_enabled = false
  soft_delete_retention_days    = 7
  purge_protection_enabled      = false
  tags                          = local.tags
}

resource "azurerm_log_analytics_workspace" "lab" {
  name                = "law-pp-kv-${random_id.workspace_name.hex}"
  location            = azurerm_resource_group.lab.location
  resource_group_name = azurerm_resource_group.lab.name
  sku                 = "PerGB2018"
  retention_in_days   = 30
  tags                = local.tags
}

resource "azurerm_monitor_diagnostic_setting" "key_vault" {
  name                           = "kv-audit-to-workspace"
  target_resource_id             = azurerm_key_vault.lab.id
  log_analytics_workspace_id     = azurerm_log_analytics_workspace.lab.id
  log_analytics_destination_type = "AzureDiagnostics"

  enabled_log {
    category = "AuditEvent"
  }
}

resource "azurerm_private_dns_zone" "key_vault" {
  name                = "privatelink.vaultcore.azure.net"
  resource_group_name = azurerm_resource_group.lab.name
  tags                = local.tags
}

resource "azurerm_private_dns_zone_virtual_network_link" "lab" {
  name                 = "vnet-powerplatform-kv-link"
  private_dns_zone_id  = azurerm_private_dns_zone.key_vault.id
  virtual_network_id   = azurerm_virtual_network.lab.id
  registration_enabled = false
}

resource "azurerm_private_dns_zone_virtual_network_link" "secondary" {
  name                 = "vnet-powerplatform-kv-secondary-link"
  private_dns_zone_id  = azurerm_private_dns_zone.key_vault.id
  virtual_network_id   = azurerm_virtual_network.secondary.id
  registration_enabled = false
}

resource "azurerm_private_endpoint" "key_vault" {
  name                = "pep-powerplatform-kv"
  location            = azurerm_resource_group.lab.location
  resource_group_name = azurerm_resource_group.lab.name
  subnet_id           = azurerm_subnet.private_endpoints.id
  tags                = local.tags

  private_service_connection {
    name                           = "keyvault"
    private_connection_resource_id = azurerm_key_vault.lab.id
    subresource_names              = ["vault"]
    is_manual_connection           = false
  }

  private_dns_zone_group {
    name                 = "default"
    private_dns_zone_ids = [azurerm_private_dns_zone.key_vault.id]
  }
}
