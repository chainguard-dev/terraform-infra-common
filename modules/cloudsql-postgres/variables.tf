variable "name" {
  description = "Cloud SQL instance name (lowercase letters, numbers, and hyphens; up to 98 characters)."
  type        = string
}

variable "project" {
  description = "GCP project ID hosting the Cloud SQL instance."
  type        = string
}

variable "labels" {
  description = "The resource labels to represent user-provided metadata."
  type        = map(string)
  default     = {}
}

variable "region" {
  description = "GCP region for the primary instance."
  type        = string
}

variable "network" {
  description = "Self‑link or name of the VPC network used for private IP connectivity."
  type        = string
}

variable "ssl_mode" {
  description = "SSL mode for the Cloud SQL instance. Default is TRUSTED_CLIENT_CERTIFICATE_REQUIRED."
  type        = string
  default     = "TRUSTED_CLIENT_CERTIFICATE_REQUIRED"

  validation {
    condition = contains([
      "TRUSTED_CLIENT_CERTIFICATE_REQUIRED",
      "ALLOW_UNENCRYPTED_AND_ENCRYPTED",
      "ENCRYPTED_ONLY"
    ], upper(var.ssl_mode))

    error_message = "ssl_mode must be one of: TRUSTED_CLIENT_CERTIFICATE_REQUIRED, ALLOW_UNENCRYPTED_AND_ENCRYPTED, ENCRYPTED_ONLY."
  }
}

variable "team" {
  description = "Team label to apply to resources (replaces deprecated 'squad')."
  type        = string
}

# Engine & Capacity

variable "database_version" {
  description = "Cloud SQL engine version."
  type        = string
  default     = "POSTGRES_17"

  validation {
    condition     = can(regex("^POSTGRES_", var.database_version))
    error_message = "database_version must begin with \"POSTGRES_\" (e.g. POSTGRES_17)."
  }
}

# For Cloud SQL Enterprise Plus edition instances, Cloud SQL offers predefined machine types.
# For Cloud SQL Enterprise edition instances, Cloud SQL offers predefined and custom machine types.
# see https://cloud.google.com/sql/docs/postgres/create-instance#machine-types
variable "edition" {
  description = <<EOT
    Cloud SQL edition for the instance. Accepted values:
      • "ENTERPRISE"
      • "ENTERPRISE_PLUS"
  EOT
  type        = string
  default     = null

  validation {
    condition = var.edition != null && contains([
      "ENTERPRISE",
      "ENTERPRISE_PLUS"
    ], upper(var.edition))

    error_message = "edition must be explicitly set to ENTERPRISE or ENTERPRISE_PLUS."
  }
}

# https://cloud.google.com/sql/docs/postgres/machine-series-overview
variable "tier" {
  description = "Machine tier for the Cloud SQL instance."
  type        = string
  default     = "db-perf-optimized-N-16" # 16 vCPUs, 128GB RAM
}

# C4A, C4 and N4 machine series require HYPERDISK_BALANCED.
variable "disk_type" {
  description = "Data disk type: PD_SSD, PD_HDD or HYPERDISK_BALANCED."
  type        = string
  default     = "PD_SSD"
}

variable "storage_gb" {
  description = "Initial SSD storage size in GB."
  type        = number
  default     = 256
}

variable "disk_autoresize_limit" {
  description = "Upper GB limit for automatic storage growth. Set to 0 for unlimited."
  type        = number
  default     = 4096
}

# Availability & Replication

variable "enable_high_availability" {
  description = "Enable regional high‑availability (REGIONAL availability_type)."
  type        = bool
  default     = false
}

variable "primary_zone" {
  description = "Optional zone for the primary instance."
  type        = string
  default     = null
}

variable "read_replica_regions" {
  description = "List of regions in which to create read replicas. Empty list for none."
  type        = list(string)
  default     = []
}

variable "replicas_deletion_protection" {
  description = "Enable deletion protection for read replicas."
  type        = bool
  default     = false
}

# Backup & Maintenance

variable "backup_enabled" {
  description = "Enable automated daily backups."
  type        = bool
  default     = true

  validation {
    condition = var.backup_enabled || (
      var.enable_high_availability == false && length(var.read_replica_regions) == 0
    )
    error_message = "backup_enabled must be true when high availability or read replicas are enabled."
  }
}

variable "enable_point_in_time_recovery" {
  description = "Enable point-in-time recovery (continuous WAL archiving)."
  type        = bool
  default     = true

  validation {
    condition = var.enable_point_in_time_recovery || (
      var.enable_high_availability == false && length(var.read_replica_regions) == 0
    )
    error_message = "enable_point_in_time_recovery must be true when high availability or read replicas are enabled."
  }
}

variable "backup_start_time" {
  description = "Start time for the backup window (UTC, HH:MM)."
  type        = string
  default     = "08:00"

  validation {
    condition     = can(regex("^([01][0-9]|2[0-3]):[0-5][0-9]$", var.backup_start_time))
    error_message = "backup_start_time must be in HH:MM 24‑hour format (UTC)."
  }
}

variable "backup_retained_count" {
  description = "Number of automated backups Cloud SQL keeps, 1 to 365. Set it together with transaction_log_retention_days, and above it. Null leaves the instance's current count, which Cloud SQL defaults to 7 on ENTERPRISE and 15 on ENTERPRISE_PLUS."
  type        = number
  default     = null

  validation {
    condition = var.backup_retained_count == null ? true : (
      floor(var.backup_retained_count) == var.backup_retained_count &&
      var.backup_retained_count >= 1 && var.backup_retained_count <= 365
    )
    error_message = "backup_retained_count must be a whole number from 1 to 365."
  }
}

variable "transaction_log_retention_days" {
  description = "Days of transaction logs kept for point-in-time recovery: 1 to 7 on ENTERPRISE, 1 to 35 on ENTERPRISE_PLUS. Set it together with backup_retained_count, and below it. Null leaves the instance's current value, which Cloud SQL defaults to 7 on ENTERPRISE and 14 on ENTERPRISE_PLUS."
  type        = number
  default     = null

  validation {
    condition = var.transaction_log_retention_days == null ? true : (
      floor(var.transaction_log_retention_days) == var.transaction_log_retention_days &&
      var.transaction_log_retention_days >= 1 &&
      var.transaction_log_retention_days <= (upper(coalesce(var.edition, "ENTERPRISE")) == "ENTERPRISE_PLUS" ? 35 : 7)
    )
    error_message = "transaction_log_retention_days must be a whole number from 1 to 7, or to 35 when edition is ENTERPRISE_PLUS."
  }
}

variable "retain_backups_on_delete" {
  description = "When true, Cloud SQL keeps the instance's backups after the instance is deleted. Null leaves it off, and a plan turns off retention enabled outside Terraform."
  type        = bool
  default     = null
}

variable "final_backup_retention_days" {
  description = "When set, Cloud SQL takes a final backup when the instance is deleted and keeps it this many days, 1 to 365. Null omits the final backup configuration."
  type        = number
  default     = null

  validation {
    condition = var.final_backup_retention_days == null ? true : (
      floor(var.final_backup_retention_days) == var.final_backup_retention_days &&
      var.final_backup_retention_days >= 1 && var.final_backup_retention_days <= 365
    )
    error_message = "final_backup_retention_days must be a whole number from 1 to 365."
  }
}

variable "maintenance_window_day" {
  description = "Day of week for maintenance window (1=Mon … 7=Sun, 0 for unspecified)."
  type        = number
  default     = 7

  validation {
    condition     = var.maintenance_window_day >= 0 && var.maintenance_window_day <= 7
    error_message = "maintenance_window_day must be between 0 and 7."
  }
}

variable "maintenance_window_hour" {
  description = "Hour (0‑23 UTC) for the maintenance window."
  type        = number
  default     = 5

  validation {
    condition     = var.maintenance_window_hour >= 0 && var.maintenance_window_hour <= 23
    error_message = "maintenance_window_hour must be between 0 and 23."
  }
}

# Advanced Configuration

variable "database_flags" {
  description = "Additional database flags to set on the instance."
  type        = map(string)
  default     = {}
}

variable "authorized_client_service_accounts" {
  description = "List of Google service account emails that require `roles/cloudsql.client`."
  type        = list(string)
  default     = []
}

# Encryption

variable "encryption_key_name" {
  description = <<EOT
    Optional fully-qualified Cloud KMS key resource name used to encrypt the
    instance (and any read replicas) with a customer-managed encryption key
    (CMEK). When null (default), Cloud SQL uses Google-managed encryption.
    Format: projects/<proj>/locations/<region>/keyRings/<ring>/cryptoKeys/<key>.
    The Cloud SQL service agent for the instance's project must hold
    roles/cloudkms.cryptoKeyEncrypterDecrypter on the key before the instance
    can be created. Replicas in other regions require a key in their own region.
  EOT
  type        = string
  default     = null
}

# Lifecycle & Protection

variable "deletion_protection" {
  description = "Terraform deletion protection for the primary instance. When true, Terraform refuses to destroy it. It does not stop a delete through the Cloud SQL API or console; see api_deletion_protection."
  type        = bool
  default     = true
}

variable "api_deletion_protection" {
  description = "Cloud SQL deletion protection for the primary instance. When true, Cloud SQL refuses every delete, from any client, until it is turned off. Null leaves it off, and a plan turns off protection enabled outside Terraform."
  type        = bool
  default     = null
}

variable "product" {
  description = "Unused: cost attribution comes from Resource Manager tags, not labels. Kept so existing callers still plan."
  type        = string
  default     = null
}

variable "enable_private_path_for_google_cloud_services" {
  description = "Enable access from Google Cloud services (e.g. BigQuery)."
  type        = bool
  default     = false
}

# Private Service Connect (PSC) configuration

variable "psc_enabled" {
  description = "Enable Private Service Connect (PSC) for cross-project access to the Cloud SQL instance."
  type        = bool
  default     = false
}

variable "psc_allowed_consumer_projects" {
  description = "List of project IDs allowed to connect to this Cloud SQL instance via PSC. Only used when psc_enabled is true."
  type        = list(string)
  default     = []
}

# Query Insights configuration

variable "insights_config" {
  description = <<EOT
    Query Insights configuration for monitoring and troubleshooting database performance.
    When set, enables Query Insights with the specified configuration:
      • query_string_length: Maximum query length stored in bytes (256-4500 for ENTERPRISE, 1024-100000 for ENTERPRISE_PLUS; default: 1024)
      • query_plans_per_minute: Number of query execution plans captured per minute (0-20 for ENTERPRISE, 0-200 for ENTERPRISE_PLUS; default: 5)
      • record_application_tags: Record application tags from queries (default: false)
      • record_client_address: Record client IP addresses (default: false)
    Set to null to disable Query Insights (default).
  EOT
  type = object({
    query_string_length     = optional(number)
    query_plans_per_minute  = optional(number)
    record_application_tags = optional(bool)
    record_client_address   = optional(bool)
  })
  default = null
}

variable "resource_manager_tags" {
  description = "Resource Manager tags to bind to the instance and its read replicas, as tagKeys/<id> => tagValues/<id>."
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
