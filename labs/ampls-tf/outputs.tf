output "resource_group_name" {
  value = azurerm_resource_group.lab.name
}

output "workspace_id" {
  description = "Resource ID of the workspace associated with AMPLS."
  value       = azurerm_log_analytics_workspace.lab.id
}

output "unlinked_workspace_id" {
  description = "Resource ID of the workspace not associated with AMPLS."
  value       = azurerm_log_analytics_workspace.unlinked.id
}

output "hub_vnet_id" {
  value = azurerm_virtual_network.hub.id
}

output "spoke_vnet_id" {
  value = azurerm_virtual_network.spoke.id
}

output "resolver_inbound_ip" {
  description = "Hub DNS resolver IP for explicit DNS tests; not configured as spoke DNS."
  value       = one(azurerm_private_dns_resolver_inbound_endpoint.hub.ip_configurations).private_ip_address
}

output "ampls_id" {
  value = azurerm_monitor_private_link_scope.lab.id
}

output "windows_client_name" {
  value = azurerm_windows_virtual_machine.client.name
}

output "windows_client_private_ip" {
  value = azurerm_network_interface.client.private_ip_address
}
