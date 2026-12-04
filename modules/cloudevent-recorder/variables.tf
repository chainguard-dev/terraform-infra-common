variable "project_id" {
  type = string
}

variable "name" {
  type = string
}

variable "service_account_id" {
  type        = string
  default     = ""
  description = "Optional account-id for the recorder's runtime service account. Defaults to var.name. Override only the SA name (e.g. to release the bare var.name account-id for another workload) without renaming the dataset, buckets, subscriptions, or service, which stay keyed on var.name."
}

variable "service_name" {
  type        = string
  default     = ""
  description = "Optional name for the recorder's Cloud Run service (and the trigger delivery target + dashboard). Defaults to var.name. Override to rename the service without renaming the dataset, buckets, or subscriptions, which stay keyed on var.name."
}

variable "location" {
  type        = string
  default     = "US"
  description = "The location to create the BigQuery dataset in, and in which to run the data transfer jobs from GCS."
}

variable "provisioner" {
  type        = string
  description = "The identity as which this module will be applied (so it may be granted permission to 'act as' the DTS service account).  This should be in the form expected by an IAM subject (e.g. user:sally@example.com)"
}

variable "retention-period" {
  type        = number
  description = "The number of days to retain data in BigQuery."
}

variable "deletion_protection" {
  type        = bool
  default     = true
  description = "Whether to enable deletion protection on data resources."
}

variable "regions" {
  description = "A map from region names to a network and subnetwork.  A recorder service and cloud storage bucket (into which the service writes events) will be created in each region."
  type = map(object({
    network = string
    subnet  = string
  }))
}

variable "broker" {
  type        = map(string)
  description = "A map from each of the input region names to the name of the Broker topic in that region."
}

variable "extra_brokers" {
  description = "Additional broker topics to also subscribe recorder triggers to, keyed by ce-type then region. Creates extra cloudevent-triggers (filtered to that type) on the given topics alongside the shared-broker triggers, so a type routed onto a dedicated topic keeps being recorded. Wire to the cloudevent-broker `dedicated` output. Requires method = \"trigger\"."
  type        = map(map(string))
  default     = {}
}

variable "drop_shared_types" {
  description = "ce-types to NOT subscribe to on the shared `broker`. Use after a type has been routed to a dedicated topic (and recorded via extra_brokers) to remove the now-idle shared-topic subscription, which otherwise keeps paying delivery fees on the residual firehose. Requires method = \"trigger\"."
  type        = set(string)
  default     = []
}

variable "notification_channels" {
  description = "List of notification channels to alert (for service-level issues)."
  type        = list(string)
}

variable "dts_alert_documentation" {
  description = "Markdown documentation attached to every BQ DTS Success alert (e.g. what to check and a Logs Explorer link). Empty (default) attaches none."
  type        = string
  default     = ""
}

variable "types" {
  description = "A map from cloudevent types to the BigQuery schema associated with them, as well as an alert threshold and a list of notification channels (for subscription-level issues)."

  type = map(object({
    schema = string
    // Per-type override for how many days of partitions the BigQuery table
    // keeps. When null (the default), the module-wide var.retention-period
    // applies. 0 means the partitions never expire: the table is created
    // with no partition expiration. Two caveats follow from how the google
    // provider models expiration_ms (Optional+Computed): a table that
    // already carries an expiration keeps it until an operator clears it
    // once (bq update --time_partitioning_expiration -1 <table>, or ALTER
    // TABLE ... SET OPTIONS (partition_expiration_days = NULL)), and a table
    // created new in a dataset whose default_partition_expiration_ms is set
    // (this module sets it from var.retention-period) inherits that default
    // at creation and needs the same one-time clear.
    retention_period_days = optional(number, null)
    alert_threshold       = optional(number, 50000)
    notification_channels = optional(list(string), [])
    // Markdown documentation for this type's unacked-messages alert. Empty
    // (the default) attaches none.
    alert_documentation = optional(string, "")
    // Per-type overrides for this type's BQ DTS Success alert. When null
    // (the default), var.notification_channels and var.dts_alert_documentation
    // apply.
    dts_notification_channels = optional(list(string), null)
    dts_alert_documentation   = optional(string, null)
    partition_field           = optional(string)
    clustering                = optional(list(string), null)
    // Per-type override for the BigQuery table's deletion_protection
    // terraform attribute. When null (the default), the module-wide
    // var.deletion_protection applies. Intended for tables whose shapes
    // aren't fully defined yet — event types that may still be renamed,
    // re-partitioned, or removed — so iterating on the schema doesn't
    // require the schema-deletion playbook dance.
    deletion_protection = optional(bool, null)
    // Swaps the import identity's roles/bigquery.admin for a role with only
    // bigquery.tables.get and bigquery.tables.updateData, and forces deletion
    // protection. The import identity can no longer drop the table or change
    // its schema, expiration or IAM, but updateData still lets a job run as
    // it truncate or DML-delete rows. Principals with BigQuery roles on the
    // project or dataset can still delete rows.
    // The role exists while any type sets append_only. Re-adding one within
    // 7 days of removing the last undeletes it; 7 to 37 days after, the role
    // ID is still reserved and creating it fails.
    append_only = optional(bool, false)
  }))

  validation {
    condition     = alltrue([for cfg in values(var.types) : !(cfg.append_only && cfg.deletion_protection == false)])
    error_message = "An append_only type cannot set deletion_protection = false."
  }
}

variable "method" { # todo (jr) add bq method that writes events directly to bq https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/pubsub_subscription#example-usage---pubsub-subscription-push-bq
  type        = string
  description = "The method used to transfer events (e.g., trigger, gcs)."
  default     = "trigger"
  validation {
    condition     = contains(["trigger", "gcs"], var.method)
    error_message = "The environment must be one of: trigger or gcs."
  }
}

variable "max_delivery_attempts" {
  description = "The maximum number of delivery attempts for any event."
  type        = number
  default     = 5
}

variable "ack_deadline_seconds" {
  description = "The number of seconds to acknowledge a message before it is redelivered."
  type        = number
  default     = 300
}

variable "minimum_backoff" {
  description = "The minimum delay between consecutive deliveries of a given message."
  type        = number
  default     = 10
}

variable "maximum_backoff" {
  description = "The maximum delay between consecutive deliveries of a given message."
  type        = number
  default     = 600
}

variable "cloud_storage_config_max_bytes" {
  description = "The maximum bytes that can be written to a Cloud Storage file before a new file is created. Min 1 KB, max 10 GiB."
  type        = number
  default     = 1000000000 // default 1 GB
}

variable "cloud_storage_config_max_duration" {
  description = "The maximum duration that can elapse before a new Cloud Storage file is created. Min 1 minute, max 10 minutes, default 5 minutes."
  type        = number
  default     = 300 // default 5 minutes
}

variable "ignore_unknown_values" {
  description = "Whether to ignore unknown values in the data, when transferring data to BigQuery."
  type        = bool
  default     = false
}

variable "limits" {
  description = "Resource limits for the regional go service."
  type = object({
    cpu    = string
    memory = string
  })
  default = null
}

variable "cpu_idle" {
  default     = {}
  description = "A map of region names to cpu_idle settings. When true, CPU is throttled when no requests are being processed."
  type        = map(bool)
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

variable "enable_profiler" {
  type        = bool
  default     = false
  description = "Enable cloud profiler."
}

variable "split_triggers" {
  description = "Opt-in flag to split into per-trigger dashboards. Helpful when hitting widget limits"
  type        = bool
  default     = false
}

variable "flush_interval" {
  description = "Flush interval for logrotate, as a duration string."
  type        = string
  default     = ""
}

variable "team" {
  description = "Team label to apply to resources (replaces deprecated 'squad')."
  type        = string
}

variable "labels" {
  description = "Labels to apply to the BigQuery and storage resources."
  type        = map(string)
  default     = {}
}

variable "product" {
  description = "Product label to apply to the service."
  type        = string
  default     = ""
}

variable "local_disk_mount" {
  description = "Whether to use alpha local disk mount option."
  type        = bool
  default     = false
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
  description = "Resource Manager tags to bind to this module's taggable resources, as tagKeys/<id> => tagValues/<id>. A multi-region location requires tag_bigquery = false."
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

  # Every BigQuery binding here tests this same input, so guard it once.
  # (Referencing var.location requires Terraform >= 1.9; see .terraform-version.)
  validation {
    condition     = length(var.resource_manager_tags) == 0 || !var.tag_bigquery || can(regex("-", var.location))
    error_message = "resource_manager_tags cannot be applied to a multi-region BigQuery location (${var.location}) until hashicorp/terraform-provider-google#18254 is fixed. Use a single-region location, set tag_bigquery = false, or leave resource_manager_tags empty."
  }
}

variable "tag_bigquery" {
  description = "Whether to bind resource_manager_tags to the BigQuery dataset and tables. Set to false to tag only the other resources, which is required when location is a multi-region."
  type        = bool
  default     = true
  nullable    = false
}

variable "tag_triggers" {
  description = "Whether to bind resource_manager_tags to each event type's subscription, dead-letter topic and dead-letter subscription, under either method. That is three bindings per type, region and tag. Every plan reads each binding back against the project's Resource Manager tags read quota. Set to false when the project's tags name the same owner, since these resources inherit them."
  type        = bool
  default     = true
  nullable    = false
}
