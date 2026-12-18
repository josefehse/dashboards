variable "resource_group_name" {
  description = "Name of the resource group created for this lab."
  type        = string
  default     = "rg-ampls-terraform"
}

variable "location" {
  description = "Azure region."
  type        = string
  default     = "canadaeast"
}

variable "hub_address_prefix" {
  description = "Hub VNet IPv4 /16 address space."
  type        = string
  default     = "10.50.0.0/16"

  validation {
    condition     = can(cidrnetmask(var.hub_address_prefix)) && try(tonumber(split("/", var.hub_address_prefix)[1]) == 16, false)
    error_message = "Use a /16 IPv4 CIDR."
  }
}

variable "spoke_address_prefix" {
  description = "Spoke VNet IPv4 /16 address space; must not overlap the hub."
  type        = string
  default     = "10.51.0.0/16"

  validation {
    condition     = can(cidrnetmask(var.spoke_address_prefix)) && try(tonumber(split("/", var.spoke_address_prefix)[1]) == 16, false)
    error_message = "Use a /16 IPv4 CIDR."
  }

  validation {
    condition     = try(cidrhost(var.spoke_address_prefix, 0) != cidrhost(var.hub_address_prefix, 0), false)
    error_message = "Hub and spoke /16 address spaces must not overlap."
  }
}

variable "windows_vm_size" {
  description = "Dsv5 or later VM size, with at least two vCPUs."
  type        = string
  default     = "Standard_D2s_v5"

  validation {
    condition = try(
      tonumber(regex("^Standard_D([0-9]+)s_v([0-9]+)$", var.windows_vm_size)[0]) >= 2 &&
      tonumber(regex("^Standard_D([0-9]+)s_v([0-9]+)$", var.windows_vm_size)[1]) >= 5,
      false
    )
    error_message = "Use a Dsv5 or later SKU with at least two vCPUs, for example Standard_D2s_v5 or Standard_D2s_v6."
  }
}

variable "admin_password" {
  description = "Windows administrator password; set via TF_VAR_admin_password."
  type        = string
  sensitive   = true

  validation {
    condition     = length(var.admin_password) >= 12 && length(var.admin_password) <= 123
    error_message = "The Windows administrator password must be 12 to 123 characters."
  }
}
