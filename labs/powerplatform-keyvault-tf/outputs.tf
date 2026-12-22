output "resource_group_name" {
  value = azurerm_resource_group.lab.name
}

output "virtual_network_id" {
  value = azurerm_virtual_network.lab.id
}

output "secondary_virtual_network_id" {
  value = azurerm_virtual_network.secondary.id
}

output "powerplatform_subnet_name" {
  value = azurerm_subnet.powerplatform.name
}

output "powerplatform_subnet_id" {
  value = azurerm_subnet.powerplatform.id
}

output "secondary_powerplatform_subnet_name" {
  value = azurerm_subnet.secondary_powerplatform.name
}

output "secondary_powerplatform_subnet_id" {
  value = azurerm_subnet.secondary_powerplatform.id
}

output "secondary_private_endpoint_subnet_id" {
  value = azurerm_subnet.secondary_private_endpoints.id
}

output "private_endpoint_subnet_id" {
  value = azurerm_subnet.private_endpoints.id
}

output "key_vault_id" {
  value = azurerm_key_vault.lab.id
}

output "key_vault_name" {
  value = azurerm_key_vault.lab.name
}

output "key_vault_uri" {
  value = azurerm_key_vault.lab.vault_uri
}

output "log_analytics_workspace_name" {
  value = azurerm_log_analytics_workspace.lab.name
}

output "log_analytics_workspace_id" {
  value = azurerm_log_analytics_workspace.lab.id
}

output "private_endpoint_ip" {
  value = azurerm_private_endpoint.key_vault.private_service_connection[0].private_ip_address
}

output "private_dns_zone_name" {
  value = azurerm_private_dns_zone.key_vault.name
}
