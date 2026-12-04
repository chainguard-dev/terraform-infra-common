variable "name" {
  type = string

  // The node service account is <name>-gke-default, and service account IDs
  // are 6-30 characters: https://cloud.google.com/iam/docs/reference/rest/v1/projects.serviceAccounts/create
  validation {
    condition     = length("${var.name}-gke-default") <= 30 && can(regex("^[a-z]([-a-z0-9]*[a-z0-9])?$", "${var.name}-gke-default"))
    error_message = "name must be at most 18 lowercase letters, digits, and hyphens starting with a letter, because the node service account is named ${var.name}-gke-default and service account IDs are at most 30 characters."
  }
}

variable "project" {
  type = string
}

variable "network" {
  description = "The network to deploy the cluster in."
  type        = string
}

variable "region" {
  description = "Always create a regional cluster since GKE doesn't charge differently for regional/zonal clusters. Rather, we configure the node locations using `var.zones`"
  type        = string
}

variable "team" {
  description = "Team label to apply to resources (replaces deprecated 'squad')."
  type        = string
}

variable "zones" {
  default     = null
  description = "If specified, will spread nodes across these zones"
  type        = list(string)

  validation {
    condition     = var.zones == null || alltrue([for z in coalesce(var.zones, []) : startswith(z, "${var.region}-")])
    error_message = "Every entry in zones must be a zone of region ${var.region} (such as ${var.region}-a)."
  }
}

variable "subnetwork" {
  description = "The subnetwork to deploy the cluster in."
  type        = string
}

variable "extra_roles" {
  type        = map(string)
  default     = {}
  description = "Extra roles to add to the cluster's default service account. A key of gcr, acr, log-writer, metrics-writer, or monitoring-viewer replaces that default grant."

  // https://cloud.google.com/iam/docs/reference/rest/v1/roles
  validation {
    condition     = alltrue([for r in values(var.extra_roles) : can(regex("^(roles/[^/]+|(projects|organizations)/[^/]+/roles/[^/]+)$", r))])
    error_message = "extra_roles values must be role names: roles/<role>, projects/<project>/roles/<role>, or organizations/<org>/roles/<role>."
  }
}

variable "release_channel" {
  type        = string
  default     = "REGULAR"
  description = "GKE release channel"

  // https://cloud.google.com/kubernetes-engine/docs/concepts/release-channels
  validation {
    condition     = contains(["RAPID", "REGULAR", "STABLE"], var.release_channel)
    error_message = "Autopilot clusters need release_channel RAPID, REGULAR, or STABLE; they cannot leave the channel unspecified or use EXTENDED."
  }
}

variable "deletion_protection" {
  type        = bool
  default     = true
  description = "Toggle to prevent accidental deletion of resources."
}

variable "enable_private_nodes" {
  type        = bool
  default     = false
  description = "Enable private nodes by default"
}

variable "product" {
  description = "Unused: cost attribution comes from Resource Manager tags, not labels. Kept so existing callers still plan."
  type        = string
  default     = null
}

variable "resource_manager_tags" {
  description = "Resource Manager tags to bind to the GKE cluster, as tagKeys/<id> => tagValues/<id>."
  type        = map(string)
  default     = {}
  nullable    = false

  // https://cloud.google.com/resource-manager/docs/limits
  validation {
    condition = length(var.resource_manager_tags) <= 50 && alltrue([
      for key, value in var.resource_manager_tags :
      can(regex("^tagKeys/[0-9]+$", key)) && can(regex("^tagValues/[0-9]+$", value))
    ])
    error_message = "resource_manager_tags allows at most 50 entries; keys must be tagKeys/<numeric-id> and values tagValues/<numeric-id>."
  }
}
