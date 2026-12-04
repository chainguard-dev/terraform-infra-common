/*
Copyright 2022 Chainguard, Inc.
SPDX-License-Identifier: Apache-2.0
*/

variable "name" {
  type        = string
  description = "Name to prefix to created resources."
}

variable "project_id" {
  type        = string
  description = "The project that will host the prober."
}

variable "service_account" {
  type        = string
  description = "The email address of the service account to run the service as."
}

variable "base_image" {
  type        = string
  description = "The base image to use for the prober."
  default     = null
}

variable "importpath" {
  type        = string
  description = "The import path that contains the prober application."
}

variable "working_dir" {
  type        = string
  description = "The working directory that contains the importpath."
}

variable "egress" {
  type        = string
  description = "The level of egress the prober requires."
  default     = "ALL_TRAFFIC"
}

variable "regions" {
  description = "A map from region names to a network and subnetwork.  A prober service will be created in each region."
  type = map(object({
    network = string
    subnet  = string
  }))
}

variable "dns_zone" {
  type        = string
  default     = ""
  description = "The managed DNS zone in which to create prober record sets (required for multiple locations)."
}

variable "domain" {
  type        = string
  default     = ""
  description = "The domain of the environment to probe (required for multiple locations)."
}

variable "env" {
  type        = map(string)
  default     = {}
  description = "A map of custom environment variables (e.g. key=value)"
}

variable "regional-env" {
  default     = []
  description = "A list of object that provides a map env per region."
  type = list(object({
    name  = string
    value = map(string)
  }))
}

variable "cpu_idle" {
  default     = {}
  description = "A map of region names to cpu_idle settings. When true, CPU is throttled when no requests are being processed."
  type        = map(bool)
}

variable "secret_env" {
  type        = map(string)
  default     = {}
  description = "A map of secrets to mount as environment variables from Google Secrets Manager (e.g. secret_key=secret_name)"
}

variable "timeout" {
  type        = string
  default     = "60s"
  description = "The timeout for the prober in seconds. Supported values 1-60s"
}

variable "period" {
  type        = string
  default     = "300s"
  description = "The period for the prober in seconds. Supported values: 60s (1 minute), 300s (5 minutes), 600s (10 minutes), and 900s (15 minutes)"
}

variable "cpu" {
  type        = string
  default     = "1000m"
  description = "The CPU limit for the prober."
}

variable "memory" {
  type        = string
  default     = "512Mi"
  description = "The memory limit for the prober."
}

variable "enable_alert" {
  type        = bool
  default     = false
  description = "If true, alert on failures. Outputs will return the alert ID for notification and dashboards."
}

variable "alert_description" {
  type        = string
  default     = "An uptime check has failed."
  description = "Alert documentation. Use this to link to playbooks or give additional context."

  validation {
    condition     = length(var.alert_description) <= 8192
    error_message = "alert_description may not exceed 8192 characters; Cloud Monitoring rejects longer alert documentation."
  }
}

variable "alert_links" {
  type = list(object({
    display_name = string
    url          = string
  }))
  default     = []
  description = "Links to troubleshooting resources in the alert documentation."

  validation {
    condition     = length(var.alert_links) <= 3
    error_message = "Cloud Monitoring allows at most 3 documentation links per alert policy."
  }

  validation {
    condition     = alltrue([for l in var.alert_links : length(l.display_name) >= 1 && length(l.display_name) <= 63])
    error_message = "Each alert_links display_name must be 1 to 63 characters."
  }

  validation {
    condition     = alltrue([for l in var.alert_links : length(l.url) <= 2083])
    error_message = "Each alert_links url may not exceed 2083 characters."
  }
}

variable "uptime_alert_failed_share" {
  type = object({
    threshold = number
    window    = optional(string, "900s")
  })
  default     = null
  description = <<-EOT
    When set, the alert fires while the share of failed uptime checks across all
    checker locations, over window, is above threshold (between 0 and 1). It
    replaces the default condition, more than 2 locations failing at once for
    uptime_alert_duration, which then does not apply. Use it for a prober whose
    every uptime request runs its check: each location then fails on its own,
    and a partial outage rarely fails three locations at the same moment.
    window is whole seconds ("900s") and at least 3 periods, so each location
    has several checks in it and one failure does not decide its share.
  EOT

  validation {
    // A conditional, not ||: logical operators short-circuit only from
    // Terraform 1.12, and the module supports 1.9.
    condition     = var.uptime_alert_failed_share == null ? true : (var.uptime_alert_failed_share.threshold > 0 && var.uptime_alert_failed_share.threshold < 1)
    error_message = "uptime_alert_failed_share.threshold must be between 0 and 1, exclusive."
  }

  validation {
    condition = var.uptime_alert_failed_share == null ? true : (
      can(regex("^[0-9]+s$", var.uptime_alert_failed_share.window)) && can(regex("^[0-9]+s$", var.period)) ? (
        tonumber(trimsuffix(var.uptime_alert_failed_share.window, "s")) >= 3 * tonumber(trimsuffix(var.period, "s"))
      ) : false
    )
    error_message = "uptime_alert_failed_share.window must be whole seconds, such as \"900s\", and at least 3 times period."
  }
}

variable "uptime_alert_duration" {
  type        = string
  default     = "600s"
  description = "duration for uptime alert policy."
}

variable "notification_channels" {
  description = "A list of notification channels to send alerts to."
  type        = list(string)
}

variable "enable_profiler" {
  type        = bool
  default     = false
  description = "Enable cloud profiler."
}

variable "scaling" {
  description = "The scaling configuration for the service."
  type = object({
    min_instances                    = optional(number, 0)
    max_instances                    = optional(number, 100)
    max_instance_request_concurrency = optional(number)
  })
  default = {}
}

variable "service_timeout_seconds" {
  description = "The timeout set on the cloud run service routing the uptime check request."
  type        = number
  default     = "300"
}

variable "selected_regions" {
  // https://cloud.google.com/monitoring/api/ref_v3/rest/v3/projects.uptimeCheckConfigs#UptimeCheckRegion
  description = "List of uptime check region, minimum 3. Valid [USA (has 3 regions), EUROPE, SOUTH_AMERICA, ASIA_PACIFIC, USA_OREGON, USA_IOWA, USA_VIRGINIA]"
  type        = list(string)
  default     = null
}

variable "security-policy" {
  description = "The security policy associated with the prober backend service."
  type        = string
  default     = null
}



variable "team" {
  description = "Team label to apply to resources (replaces deprecated 'squad')."
  type        = string
}

variable "deletion_protection" {
  type        = bool
  description = "Whether to enable delete protection for the service."
  default     = true
}

variable "product" {
  description = "Product label to apply to the service."
  type        = string
  default     = ""
}

variable "load_balancing" {
  type = object({
    external_managed_migration_state              = optional(string, null)
    external_managed_migration_testing_percentage = optional(number, null)
    load_balancing_scheme                         = optional(string, null)
  })
  default = {}
}

variable "launch_stage" {
  description = "The launch stage of the Cloud Run service (e.g. BETA to leverage features like disk volumes)."
  type        = string
  default     = "GA"
}
variable "observability_role" {
  type        = string
  default     = null
  description = "Fully-qualified id of a single role (e.g. from the observability-role module) to grant the service account in place of the three built-in observability roles (monitoring.metricWriter, cloudtrace.agent, cloudprofiler.agent). Collapsing to one role keeps large projects under the 1,500-member IAM policy limit."

  validation {
    condition     = var.observability_role == null || can(regex("^(projects|organizations)/[^/]+/roles/[^/]+$", var.observability_role))
    error_message = "observability_role must be a fully-qualified role id: projects/{project}/roles/{role_id} or organizations/{org}/roles/{role_id}."
  }
}

variable "resource_manager_tags" {
  description = "Resource Manager tags forwarded to this module's taggable resources, as tagKeys/<id> => tagValues/<id>."
  type        = map(string)
  default     = {}
  nullable    = false

  validation {
    condition = alltrue([
      for key, value in var.resource_manager_tags :
      can(regex("^tagKeys/[0-9]+$", key)) && can(regex("^tagValues/[0-9]+$", value))
    ])
    error_message = "resource_manager_tags keys must be tagKeys/<numeric-id> and values must be tagValues/<numeric-id>."
  }
}

variable "service_agent_auth" {
  type        = bool
  default     = false
  description = <<EOD
When true, no shared secret exists: the service accepts only
IAM-authenticated invocations (run.invoker is not granted to allUsers), the
uptime check authenticates with an OIDC token as the Cloud Monitoring
service agent, and that agent is granted run.invoker on the service. Only
supported for single-region probers — a GCLB terminates the check's
identity rather than forwarding it to the backing service.
EOD
}
