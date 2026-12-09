terraform {
  required_version = ">= 1.9"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = ">= 8.7.0"
    }
  }
}

# Labels

locals {
  default_labels = {
    basename(abspath(path.module)) = var.name
    terraform-module               = basename(abspath(path.module))
  }

  squad_label = {
    squad = var.team
  }
  merged_labels = merge(local.default_labels, local.squad_label, var.labels)
}

# Primary Cloud SQL instance

resource "google_sql_database_instance" "this" {
  name    = var.name
  project = var.project
  region  = var.region

  database_version    = var.database_version
  deletion_protection = var.deletion_protection

  # Optional CMEK. When null Cloud SQL uses Google-managed encryption.
  encryption_key_name = var.encryption_key_name

  settings {
    tier                  = var.tier
    availability_type     = var.enable_high_availability ? "REGIONAL" : "ZONAL"
    disk_type             = var.disk_type
    disk_size             = var.storage_gb
    disk_autoresize       = true
    disk_autoresize_limit = var.disk_autoresize_limit

    # Optional edition (ENTERPRISE or ENTERPRISE_PLUS). Null lets provider use
    # its default based on database_version.
    edition = var.edition

    ip_configuration {
      ipv4_enabled                                  = false
      private_network                               = var.network
      ssl_mode                                      = var.ssl_mode
      enable_private_path_for_google_cloud_services = var.enable_private_path_for_google_cloud_services

      # Private Service Connect (PSC) configuration
      dynamic "psc_config" {
        for_each = var.psc_enabled ? [1] : []
        content {
          psc_enabled               = true
          allowed_consumer_projects = var.psc_allowed_consumer_projects
        }
      }
    }

    deletion_protection_enabled = var.api_deletion_protection
    retain_backups_on_delete    = var.retain_backups_on_delete

    backup_configuration {
      enabled                        = var.backup_enabled
      start_time                     = var.backup_start_time
      point_in_time_recovery_enabled = var.enable_point_in_time_recovery
      transaction_log_retention_days = var.transaction_log_retention_days

      dynamic "backup_retention_settings" {
        for_each = var.backup_retained_count == null ? [] : [var.backup_retained_count]
        content {
          retained_backups = backup_retention_settings.value
          retention_unit   = "COUNT"
        }
      }
    }

    dynamic "final_backup_config" {
      for_each = var.final_backup_retention_days == null ? [] : [var.final_backup_retention_days]
      content {
        enabled        = true
        retention_days = final_backup_config.value
      }
    }

    maintenance_window {
      day  = var.maintenance_window_day
      hour = var.maintenance_window_hour
    }

    dynamic "insights_config" {
      for_each = var.insights_config != null ? [var.insights_config] : []
      content {
        query_insights_enabled  = true
        query_string_length     = lookup(insights_config.value, "query_string_length", 1024)
        query_plans_per_minute  = lookup(insights_config.value, "query_plans_per_minute", 5)
        record_application_tags = lookup(insights_config.value, "record_application_tags", false)
        record_client_address   = lookup(insights_config.value, "record_client_address", false)
      }
    }

    dynamic "location_preference" {
      for_each = var.primary_zone == null ? [] : [var.primary_zone]
      content {
        zone = location_preference.value
      }
    }

    dynamic "database_flags" {
      for_each = merge({
        "cloudsql.iam_authentication" = "on"
      }, var.database_flags)
      content {
        name  = database_flags.key
        value = database_flags.value
      }
    }

    user_labels = local.merged_labels
  }

  lifecycle {
    # When disk_autoresize is enabled we let Cloud SQL grow storage automatically.
    # Ignore manual size changes in Terraform to prevent overriding autosizing.
    ignore_changes = [
      settings[0].disk_size
    ]

    # Cloud SQL rejects a retained-backup count that is not above the
    # transaction log retention. Both settings are computed, so a null input
    # keeps whatever the instance holds, which the plan cannot see. Requiring
    # the pair together lets the check compare the two values Cloud SQL will
    # apply.
    precondition {
      condition = (var.backup_retained_count == null) == (var.transaction_log_retention_days == null) && (
        coalesce(var.backup_retained_count, 1) > coalesce(var.transaction_log_retention_days, 0)
      )
      error_message = "Set backup_retained_count and transaction_log_retention_days together, or leave both null, and make backup_retained_count greater than transaction_log_retention_days."
    }
  }
}

# Optional read replicas

resource "google_sql_database_instance" "replicas" {
  for_each = toset(var.read_replica_regions)

  name                 = "${var.name}-${each.value}"
  project              = var.project
  region               = each.value
  database_version     = var.database_version
  master_instance_name = google_sql_database_instance.this.name
  deletion_protection  = var.replicas_deletion_protection

  # Optional CMEK. Replicas in a different region require a separate key in
  # that region; callers are responsible for supplying a region-matched key.
  encryption_key_name = var.encryption_key_name

  replica_configuration {
    failover_target = false
  }

  settings {
    tier                  = var.tier
    disk_autoresize_limit = var.disk_autoresize_limit

    # Ensure replicas use same edition as primary
    edition = var.edition

    # Apply same database flags to replicas as primary
    dynamic "database_flags" {
      for_each = merge({
        "cloudsql.iam_authentication" = "on"
      }, var.database_flags)
      content {
        name  = database_flags.key
        value = database_flags.value
      }
    }

    backup_configuration {
      enabled                        = false
      point_in_time_recovery_enabled = false
    }

    ip_configuration {
      ipv4_enabled                                  = false
      private_network                               = var.network
      ssl_mode                                      = var.ssl_mode
      enable_private_path_for_google_cloud_services = var.enable_private_path_for_google_cloud_services

      # Private Service Connect (PSC) configuration
      dynamic "psc_config" {
        for_each = var.psc_enabled ? [1] : []
        content {
          psc_enabled               = true
          allowed_consumer_projects = var.psc_allowed_consumer_projects
        }
      }
    }

    dynamic "insights_config" {
      for_each = var.insights_config != null ? [var.insights_config] : []
      content {
        query_insights_enabled  = true
        query_string_length     = lookup(insights_config.value, "query_string_length", 1024)
        query_plans_per_minute  = lookup(insights_config.value, "query_plans_per_minute", 5)
        record_application_tags = lookup(insights_config.value, "record_application_tags", false)
        record_client_address   = lookup(insights_config.value, "record_client_address", false)
      }
    }

    user_labels = merge(local.merged_labels, {
      replica = "true"
      region  = each.value
    })
  }

  lifecycle {
    # When disk_autoresize is enabled we let Cloud SQL grow storage automatically.
    # Ignore manual size changes in Terraform to prevent overriding autosizing.
    ignore_changes = [
      settings[0].disk_size
    ]
  }

  depends_on = [google_sql_database_instance.this]
}

# Data‑plane IAM for authorized GSAs

resource "google_project_iam_member" "client_sa" {
  for_each = toset(var.authorized_client_service_accounts)

  project = var.project
  role    = "roles/cloudsql.client"
  member  = "serviceAccount:${each.value}"
}
