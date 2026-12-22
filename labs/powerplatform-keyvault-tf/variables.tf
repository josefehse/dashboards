variable "resource_group_name" {
  description = "Name of the resource group created for this lab."
  type        = string
  default     = "rg-powerplatform-keyvault-lab"
}

variable "location" {
  description = "Azure region for the VNet and Key Vault; choose a supported region for your Power Platform environment."
  type        = string
  default     = "westus"
}

variable "secondary_location" {
  description = "Azure region for the second VNet; choose the paired region for your Power Platform environment."
  type        = string
  default     = "eastus"

  validation {
    condition     = lower(replace(var.secondary_location, " ", "")) != lower(replace(var.location, " ", ""))
    error_message = "The two VNets must be in different Azure regions."
  }
}

variable "vnet_address_prefix" {
  description = "IPv4 /16 VNet address space; two /24 subnets are derived from it."
  type        = string
  default     = "10.60.0.0/16"

  validation {
    condition     = can(cidrnetmask(var.vnet_address_prefix)) && try(tonumber(split("/", var.vnet_address_prefix)[1]) == 16, false)
    error_message = "Use an IPv4 /16 CIDR."
  }
}

variable "secondary_vnet_address_prefix" {
  description = "IPv4 /16 address space for the second VNet; must not overlap the first VNet."
  type        = string
  default     = "10.61.0.0/16"

  validation {
    condition     = can(cidrnetmask(var.secondary_vnet_address_prefix)) && try(tonumber(split("/", var.secondary_vnet_address_prefix)[1]) == 16, false)
    error_message = "Use an IPv4 /16 CIDR."
  }

  validation {
    condition     = try(cidrhost(var.secondary_vnet_address_prefix, 0) != cidrhost(var.vnet_address_prefix, 0), false)
    error_message = "The two VNet /16 address spaces must not overlap."
  }
}
