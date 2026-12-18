terraform {
  required_version = ">= 1.9.0"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 5.16.0"
    }
  }
}

provider "azurerm" {
  features {}
}

data "azurerm_client_config" "current" {}

resource "azurerm_resource_group" "lab" {
  name     = var.resource_group_name
  location = var.location
  tags     = local.tags
}

locals {
  suffix = substr(sha256("${data.azurerm_client_config.current.subscription_id}/${var.resource_group_name}"), 0, 8)
  tags = {
    environment = "lab"
    workload    = "ampls"
    deployment  = "terraform"
  }
  dns_zones = toset([
    "privatelink.monitor.azure.com",
    "privatelink.oms.opinsights.azure.com",
    "privatelink.ods.opinsights.azure.com",
    "privatelink.agentsvc.azure-automation.net",
    "privatelink.blob.core.windows.net"
  ])
}

resource "azurerm_virtual_network" "hub" {
  name                = "vnet-ampls-hub"
  location            = azurerm_resource_group.lab.location
  resource_group_name = azurerm_resource_group.lab.name
  address_space       = [var.hub_address_prefix]
  tags                = local.tags
}

resource "azurerm_virtual_network" "spoke" {
  name                = "vnet-ampls-spoke"
  location            = azurerm_resource_group.lab.location
  resource_group_name = azurerm_resource_group.lab.name
  address_space       = [var.spoke_address_prefix]
  tags                = local.tags
}

resource "azurerm_virtual_network_peering" "hub_to_spoke" {
  name                         = "hub-to-spoke"
  resource_group_name          = azurerm_resource_group.lab.name
  virtual_network_name         = azurerm_virtual_network.hub.name
  remote_virtual_network_id    = azurerm_virtual_network.spoke.id
  allow_virtual_network_access = true
}

resource "azurerm_virtual_network_peering" "spoke_to_hub" {
  name                         = "spoke-to-hub"
  resource_group_name          = azurerm_resource_group.lab.name
  virtual_network_name         = azurerm_virtual_network.spoke.name
  remote_virtual_network_id    = azurerm_virtual_network.hub.id
  allow_virtual_network_access = true
}

resource "azurerm_private_dns_resolver" "hub" {
  name                = "dnspr-ampls-hub"
  location            = azurerm_resource_group.lab.location
  resource_group_name = azurerm_resource_group.lab.name
  virtual_network_id  = azurerm_virtual_network.hub.id
  tags                = local.tags
}

resource "azurerm_subnet" "clients" {
  name                 = "Clients"
  resource_group_name  = azurerm_resource_group.lab.name
  virtual_network_name = azurerm_virtual_network.spoke.name
  address_prefixes     = [cidrsubnet(var.spoke_address_prefix, 8, 1)]
}

resource "azurerm_subnet" "private_endpoints" {
  name                              = "PrivateEndpoints"
  resource_group_name               = azurerm_resource_group.lab.name
  virtual_network_name              = azurerm_virtual_network.hub.name
  address_prefixes                  = [cidrsubnet(var.hub_address_prefix, 8, 2)]
  private_endpoint_network_policies = "Disabled"
}

resource "azurerm_subnet" "resolver_inbound" {
  name                 = "ResolverInbound"
  resource_group_name  = azurerm_resource_group.lab.name
  virtual_network_name = azurerm_virtual_network.hub.name
  address_prefixes     = [cidrsubnet(var.hub_address_prefix, 12, 48)]

  delegation {
    name = "dns-resolver"
    service_delegation {
      name    = "Microsoft.Network/dnsResolvers"
      actions = ["Microsoft.Network/virtualNetworks/subnets/join/action"]
    }
  }
}

resource "azurerm_private_dns_resolver_inbound_endpoint" "hub" {
  name                    = "dns-inbound-ampls"
  location                = azurerm_resource_group.lab.location
  private_dns_resolver_id = azurerm_private_dns_resolver.hub.id
  tags                    = local.tags

  ip_configurations {
    private_ip_allocation_method = "Static"
    private_ip_address           = cidrhost(azurerm_subnet.resolver_inbound.address_prefixes[0], 4)
    subnet_id                    = azurerm_subnet.resolver_inbound.id
  }
}

resource "azurerm_log_analytics_workspace" "lab" {
  name                            = "law-ampls-${local.suffix}"
  location                        = azurerm_resource_group.lab.location
  resource_group_name             = azurerm_resource_group.lab.name
  sku                             = "PerGB2018"
  retention_in_days               = 30
  allow_resource_only_permissions = true
  internet_ingestion_access_type  = "Enabled"
  internet_query_access_type      = "Enabled"
  tags                            = local.tags
}

resource "azurerm_log_analytics_workspace" "unlinked" {
  name                            = "law-unlinked-${local.suffix}"
  location                        = azurerm_resource_group.lab.location
  resource_group_name             = azurerm_resource_group.lab.name
  sku                             = "PerGB2018"
  retention_in_days               = 30
  allow_resource_only_permissions = true
  internet_ingestion_access_type  = "Enabled"
  internet_query_access_type      = "Enabled"
  tags                            = local.tags
}

resource "azurerm_monitor_private_link_scope" "lab" {
  name                  = "ampls-${local.suffix}"
  resource_group_name   = azurerm_resource_group.lab.name
  ingestion_access_mode = "Open"
  query_access_mode     = "Open"
  tags                  = local.tags
}

resource "azurerm_monitor_private_link_scoped_service" "lab" {
  name                = azurerm_log_analytics_workspace.lab.name
  resource_group_name = azurerm_resource_group.lab.name
  scope_name          = azurerm_monitor_private_link_scope.lab.name
  linked_resource_id  = azurerm_log_analytics_workspace.lab.id
}

resource "azurerm_private_dns_zone" "lab" {
  for_each = local.dns_zones

  name                = each.value
  resource_group_name = azurerm_resource_group.lab.name
  tags                = local.tags
}

resource "azurerm_private_dns_zone_virtual_network_link" "lab" {
  for_each = local.dns_zones

  name                 = "vnet-ampls-hub-link"
  private_dns_zone_id  = azurerm_private_dns_zone.lab[each.key].id
  virtual_network_id   = azurerm_virtual_network.hub.id
  registration_enabled = false
}

resource "azurerm_private_endpoint" "monitor" {
  name                = "pep-ampls"
  location            = azurerm_resource_group.lab.location
  resource_group_name = azurerm_resource_group.lab.name
  subnet_id           = azurerm_subnet.private_endpoints.id
  tags                = local.tags

  private_service_connection {
    name                           = "ampls"
    private_connection_resource_id = azurerm_monitor_private_link_scope.lab.id
    subresource_names              = ["azuremonitor"]
    is_manual_connection           = false
  }

  private_dns_zone_group {
    name                 = "default"
    private_dns_zone_ids = [for zone in sort(tolist(local.dns_zones)) : azurerm_private_dns_zone.lab[zone].id]
  }

  depends_on = [azurerm_monitor_private_link_scoped_service.lab]
}

resource "azurerm_bastion_host" "lab" {
  name                = "bas-ampls"
  location            = azurerm_resource_group.lab.location
  resource_group_name = azurerm_resource_group.lab.name
  sku                 = "Developer"
  virtual_network_id  = azurerm_virtual_network.spoke.id
  tags                = local.tags
}

resource "azurerm_network_interface" "client" {
  name                = "nic-ampls-client"
  location            = azurerm_resource_group.lab.location
  resource_group_name = azurerm_resource_group.lab.name
  tags                = local.tags

  ip_configuration {
    name                          = "primary"
    subnet_id                     = azurerm_subnet.clients.id
    private_ip_address_allocation = "Dynamic"
  }
}

resource "azurerm_windows_virtual_machine" "client" {
  name                  = "vm-ampls-client"
  computer_name         = "ampls-client"
  location              = azurerm_resource_group.lab.location
  resource_group_name   = azurerm_resource_group.lab.name
  size                  = var.windows_vm_size
  admin_username        = "azureadmin"
  admin_password        = var.admin_password
  network_interface_ids = [azurerm_network_interface.client.id]
  tags                  = local.tags

  os_disk {
    caching              = "ReadWrite"
    storage_account_type = "StandardSSD_LRS"
  }

  source_image_reference {
    publisher = "MicrosoftWindowsServer"
    offer     = "WindowsServer"
    sku       = "2022-datacenter-azure-edition"
    version   = "latest"
  }
}
