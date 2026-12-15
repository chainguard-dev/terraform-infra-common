/*
Copyright 2026 Chainguard, Inc.
SPDX-License-Identifier: Apache-2.0
*/

variable "project_id" {
  description = "The GCP project whose Personalized Service Health events are alerted on. Service Health is project-scoped: only incidents relevant to this project are reported."
  type        = string
}

variable "name" {
  description = "Optional environment name (e.g. prod.example.com) prefixed to the notification subject, so several environments can share a channel."
  type        = string
  default     = ""
  nullable    = false

  // Cloud Monitoring limits the display name to 512 Unicode characters.
  // Terraform's length() counts grapheme clusters, so count code points.
  validation {
    condition     = length(regexall("(?s).", "${var.name == "" ? "" : "[${var.name}] "}Google Cloud Service Health incident")) <= 512
    error_message = "name makes the alert policy display name longer than the 512 Unicode characters Cloud Monitoring accepts; shorten name."
  }
}

variable "notification_channels_slack" {
  description = "Slack notification channels to notify, as projects/<project>/notificationChannels/<id>. Slack channels cannot be created through Terraform, so create them in the console and look them up with the google_monitoring_notification_channel data source."
  type        = list(string)
  default     = []
  nullable    = false

  validation {
    condition     = alltrue([for c in var.notification_channels_slack : can(regex("^projects/[^/]+/notificationChannels/[^/]+$", c))])
    error_message = "notification_channels_slack entries must be projects/<project>/notificationChannels/<id>."
  }
}

variable "notification_channels_email" {
  description = "Email notification channels to notify, as projects/<project>/notificationChannels/<id>."
  type        = list(string)
  default     = []
  nullable    = false

  validation {
    condition     = alltrue([for c in var.notification_channels_email : can(regex("^projects/[^/]+/notificationChannels/[^/]+$", c))])
    error_message = "notification_channels_email entries must be projects/<project>/notificationChannels/<id>."
  }
}

variable "notification_channels_pubsub" {
  description = "Pub/Sub notification channels to notify, as projects/<project>/notificationChannels/<id>. Useful for routing incidents to a custom formatter or another system."
  type        = list(string)
  default     = []
  nullable    = false

  validation {
    condition     = alltrue([for c in var.notification_channels_pubsub : can(regex("^projects/[^/]+/notificationChannels/[^/]+$", c))])
    error_message = "notification_channels_pubsub entries must be projects/<project>/notificationChannels/<id>."
  }
}

variable "notification_channels" {
  description = "Any other notification channels (e.g. webhook, PagerDuty, incident.io), as projects/<project>/notificationChannels/<id>."
  type        = list(string)
  default     = []
  nullable    = false

  validation {
    condition     = alltrue([for c in var.notification_channels : can(regex("^projects/[^/]+/notificationChannels/[^/]+$", c))])
    error_message = "notification_channels entries must be projects/<project>/notificationChannels/<id>."
  }
}

variable "products" {
  description = "Only alert on incidents impacting at least one of these products, matched as a substring of the event's impacted products (e.g. \"Cloud Run\", \"Google Kubernetes Engine\"). Empty alerts on every product."
  type        = list(string)
  default     = []
  nullable    = false
}

variable "locations" {
  description = "Only alert on incidents impacting at least one of these locations, matched as a substring of the event's impacted locations (e.g. \"us-central1\", \"global\"). Empty alerts on every location."
  type        = list(string)
  default     = []
  nullable    = false
}

variable "notification_rate_limit" {
  description = "Minimum time between notifications for an open alert. The policy extracts labels from each Service Health log entry, and each combination of extracted label values is its own alert with its own limit, so an update that changes any extracted label, such as the incident's state, can notify sooner. Cloud Monitoring also caps a log-based policy at 20 notifications per day."
  type        = string
  default     = "300s"

  // Log-based policies notify at most once every 5 minutes per open alert
  // (https://cloud.google.com/monitoring/quotas). The period is a protobuf
  // Duration, whose seconds field is at most 315,576,000,000
  // (https://protobuf.dev/reference/protobuf/google.protobuf/#duration).
  validation {
    condition     = can(regex("^[0-9]+(\\.[0-9]{1,9})?s$", var.notification_rate_limit)) && try(tonumber(trimsuffix(var.notification_rate_limit, "s")) >= 300 && tonumber(trimsuffix(var.notification_rate_limit, "s")) < 315576000001, false)
    error_message = "notification_rate_limit must be a duration from 300s (5 minutes) to 315576000000.999999999s, such as \"300s\" or \"3600s\"."
  }
}

variable "auto_close" {
  description = "How long a Cloud Monitoring alert opened by the policy stays open without a matching log entry before it closes, independent of the incident's state, from 1800s (30 minutes) to 604800s (7 days). Set it to null or \"\" to omit it, and Cloud Monitoring closes the alert after 7 days. A matching update after the alert closes opens a new alert or re-opens the closed one, and can notify, even within notification_rate_limit."
  type        = string
  default     = "1800s"

  // Log-based alerts auto-close after at least 30 minutes
  // (https://cloud.google.com/logging/docs/alerting/log-based-alerts) and at
  // most 7 days (https://cloud.google.com/monitoring/quotas). The provider
  // omits autoClose for null and "", and Cloud Monitoring then closes the
  // alert after 7 days.
  validation {
    condition     = var.auto_close == null || var.auto_close == "" || (can(regex("^[0-9]+(\\.[0-9]{1,9})?s$", var.auto_close)) && try(tonumber(trimsuffix(var.auto_close, "s")) >= 1800 && tonumber(trimsuffix(var.auto_close, "s")) <= 604800, false))
    error_message = "auto_close must be null, \"\", or a duration from 1800s (30 minutes) to 604800s (7 days)."
  }
}

variable "severity" {
  description = "Severity of the alert policy: CRITICAL, ERROR, or WARNING."
  type        = string
  default     = "WARNING"

  validation {
    condition     = contains(["CRITICAL", "ERROR", "WARNING"], var.severity)
    error_message = "severity must be one of CRITICAL, ERROR, or WARNING."
  }
}

variable "enable_api" {
  description = "Whether to enable servicehealth.googleapis.com in the project. Set to false if the API is enabled elsewhere."
  type        = bool
  default     = true
}

variable "team" {
  description = "Unused: cost attribution comes from Resource Manager tags, not labels. Kept so existing callers still plan."
  type        = string
  default     = null
}
