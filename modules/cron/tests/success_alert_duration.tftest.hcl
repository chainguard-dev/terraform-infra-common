# Copyright 2026 Chainguard, Inc.
# SPDX-License-Identifier: Apache-2.0
#
# Run in CI by .chainguard/ci/tf-module-tests.yaml.
#
# Cloud Monitoring refuses an absence condition shorter than 2 minutes ("a
# minimum duration of 2min is required for metric absence conditions"). The
# mock providers accept any duration, so only the module's validation can
# stop a shorter one before apply.

mock_provider "google" {
  mock_data "google_project" {
    defaults = {
      number = "123456789"
    }
  }
}
mock_provider "google-beta" {}
mock_provider "ko" {}
mock_provider "cosign" {}

variables {
  project_id                             = "fixture-project"
  name                                   = "fixture"
  schedule                               = "*/5 * * * *"
  service_account                        = "fixture@fixture-project.iam.gserviceaccount.com"
  working_dir                            = "."
  importpath                             = "example.com/fixture/cmd/app"
  team                                   = "fixture"
  notification_channels                  = []
  success_alert_alignment_period_seconds = 1800
}

run "zero_uses_the_alignment_period" {
  command = plan

  variables {
    success_alert_duration_seconds = 0
  }
}

run "two_minutes_plans_cleanly" {
  command = plan

  variables {
    success_alert_duration_seconds = 120
  }
}

run "one_minute_is_rejected" {
  command = plan

  variables {
    success_alert_duration_seconds = 60
  }

  expect_failures = [var.success_alert_duration_seconds]
}

run "just_under_two_minutes_is_rejected" {
  command = plan

  variables {
    success_alert_duration_seconds = 119
  }

  expect_failures = [var.success_alert_duration_seconds]
}

run "over_23_5_hours_is_rejected" {
  command = plan

  variables {
    success_alert_duration_seconds = 84601
  }

  expect_failures = [var.success_alert_duration_seconds]
}

run "short_alignment_with_zero_duration_is_rejected" {
  command = plan

  variables {
    success_alert_alignment_period_seconds = 60
    success_alert_duration_seconds         = 0
  }

  expect_failures = [var.success_alert_duration_seconds]
}

run "short_alignment_with_explicit_duration_plans_cleanly" {
  command = plan

  variables {
    success_alert_alignment_period_seconds = 60
    success_alert_duration_seconds         = 120
  }
}

run "no_alert_with_zero_duration_plans_cleanly" {
  command = plan

  variables {
    success_alert_alignment_period_seconds = 0
    success_alert_duration_seconds         = 0
  }
}
