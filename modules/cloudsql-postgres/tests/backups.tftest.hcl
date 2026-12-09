# Copyright 2026 Chainguard, Inc.
# SPDX-License-Identifier: Apache-2.0
#
# The recovery inputs default to null, and a null input leaves its argument
# or block out of the instance, so callers that set none of them plan the
# same instance they did without them.

mock_provider "google" {}

variables {
  name    = "fixture"
  project = "fixture-project"
  region  = "us-central1"
  network = "projects/fixture-project/global/networks/fixture"
  team    = "fixture"
  edition = "ENTERPRISE"
}

run "recovery_inputs_default_to_unset" {
  command = plan

  assert {
    condition     = google_sql_database_instance.this.settings[0].deletion_protection_enabled == null
    error_message = "api_deletion_protection at null must leave deletion_protection_enabled unset."
  }
  assert {
    condition     = google_sql_database_instance.this.settings[0].retain_backups_on_delete == null
    error_message = "retain_backups_on_delete at null must leave the setting unset."
  }
  assert {
    condition     = length(google_sql_database_instance.this.settings[0].final_backup_config) == 0
    error_message = "final_backup_retention_days at null must render no final_backup_config block."
  }
  assert {
    condition     = length(google_sql_database_instance.this.settings[0].backup_configuration[0].backup_retention_settings) == 0
    error_message = "backup_retained_count at null must render no backup_retention_settings block."
  }
  # transaction_log_retention_days is not asserted here: the provider reads
  # it back from Cloud SQL, so the plan cannot show it as null. The input is
  # passed straight through, and a null argument is the same as an omitted one.
}

run "recovery_inputs_render_when_set" {
  command = plan

  variables {
    edition                        = "ENTERPRISE_PLUS"
    backup_retained_count          = 36
    transaction_log_retention_days = 35
    api_deletion_protection        = true
    retain_backups_on_delete       = true
    final_backup_retention_days    = 30
  }

  assert {
    condition     = google_sql_database_instance.this.settings[0].deletion_protection_enabled == true
    error_message = "api_deletion_protection must set deletion_protection_enabled."
  }
  assert {
    condition     = google_sql_database_instance.this.settings[0].retain_backups_on_delete == true
    error_message = "retain_backups_on_delete must reach the instance settings."
  }
  assert {
    condition = (
      length(google_sql_database_instance.this.settings[0].final_backup_config) == 1 &&
      google_sql_database_instance.this.settings[0].final_backup_config[0].enabled == true &&
      google_sql_database_instance.this.settings[0].final_backup_config[0].retention_days == 30
    )
    error_message = "final_backup_retention_days must enable a final backup kept that many days."
  }
  assert {
    condition = (
      length(google_sql_database_instance.this.settings[0].backup_configuration[0].backup_retention_settings) == 1 &&
      google_sql_database_instance.this.settings[0].backup_configuration[0].backup_retention_settings[0].retained_backups == 36 &&
      google_sql_database_instance.this.settings[0].backup_configuration[0].backup_retention_settings[0].retention_unit == "COUNT"
    )
    error_message = "backup_retained_count must keep that many backups, counted as COUNT."
  }
  assert {
    condition     = google_sql_database_instance.this.settings[0].backup_configuration[0].transaction_log_retention_days == 35
    error_message = "transaction_log_retention_days must reach the backup configuration."
  }
}

run "rejects_zero_retained_backups" {
  command = plan
  variables {
    backup_retained_count = 0
  }
  expect_failures = [var.backup_retained_count]
}

run "rejects_more_than_365_retained_backups" {
  command = plan
  variables {
    backup_retained_count = 366
  }
  expect_failures = [var.backup_retained_count]
}

run "rejects_a_fractional_retained_backup_count" {
  command = plan
  variables {
    backup_retained_count = 1.5
  }
  expect_failures = [var.backup_retained_count]
}

run "rejects_zero_log_retention_days" {
  command = plan
  variables {
    transaction_log_retention_days = 0
  }
  expect_failures = [var.transaction_log_retention_days]
}

run "rejects_more_than_7_log_retention_days_on_enterprise" {
  command = plan
  variables {
    transaction_log_retention_days = 8
  }
  expect_failures = [var.transaction_log_retention_days]
}

run "rejects_more_than_35_log_retention_days_on_enterprise_plus" {
  command = plan
  variables {
    edition                        = "ENTERPRISE_PLUS"
    transaction_log_retention_days = 36
  }
  expect_failures = [var.transaction_log_retention_days]
}

run "rejects_zero_final_backup_retention_days" {
  command = plan
  variables {
    final_backup_retention_days = 0
  }
  expect_failures = [var.final_backup_retention_days]
}

run "rejects_more_than_365_final_backup_retention_days" {
  command = plan
  variables {
    final_backup_retention_days = 366
  }
  expect_failures = [var.final_backup_retention_days]
}

run "rejects_log_retention_not_below_retained_backups" {
  command = plan
  variables {
    edition                        = "ENTERPRISE_PLUS"
    backup_retained_count          = 30
    transaction_log_retention_days = 30
  }
  expect_failures = [google_sql_database_instance.this]
}

run "rejects_log_retention_without_retained_backups" {
  command = plan
  variables {
    edition                        = "ENTERPRISE_PLUS"
    transaction_log_retention_days = 14
  }
  expect_failures = [google_sql_database_instance.this]
}

run "rejects_retained_backups_without_log_retention" {
  command = plan
  variables {
    edition               = "ENTERPRISE_PLUS"
    backup_retained_count = 15
  }
  expect_failures = [google_sql_database_instance.this]
}

run "accepts_retained_backups_above_log_retention" {
  command = plan
  variables {
    backup_retained_count          = 8
    transaction_log_retention_days = 7
  }
  assert {
    condition     = google_sql_database_instance.this.settings[0].backup_configuration[0].backup_retention_settings[0].retained_backups == 8
    error_message = "8 retained backups with 7 log days must be accepted."
  }
  assert {
    condition     = google_sql_database_instance.this.settings[0].backup_configuration[0].transaction_log_retention_days == 7
    error_message = "8 retained backups with 7 log days must be accepted."
  }
}
