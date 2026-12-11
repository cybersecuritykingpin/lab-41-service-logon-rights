variable "subscription_id" {
  description = "Your Azure subscription ID."
  type        = string
}

variable "location" {
  description = "Azure region for the lab."
  type        = string
  default     = "eastus2"
}

variable "vm_size" {
  description = "Azure VM size for the domain controller, DC01."
  type        = string
  default     = "Standard_D2as_v5"
}

variable "member_vm_size" {
  description = "Azure VM size for the member server, APP01."
  type        = string
  default     = "Standard_B2s"
}

variable "allowed_rdp_cidr" {
  description = "Your current public IPv4 address as a single-host /32."
  type        = string

  validation {
    condition     = endswith(var.allowed_rdp_cidr, "/32") && can(cidrnetmask(var.allowed_rdp_cidr))
    error_message = "Enter one IPv4 address in /32 notation."
  }
}
