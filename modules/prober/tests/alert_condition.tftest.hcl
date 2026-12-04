# Copyright 2026 Chainguard, Inc.
# SPDX-License-Identifier: Apache-2.0
#
# The alert's condition: by default, more than 2 checker locations failing at
# once for uptime_alert_duration; with uptime_alert_failed_share, the share of
# failed checks over a window.

mock_provider "google" {}
mock_provider "google-beta" {}
mock_provider "ko" {}
mock_provider "cosign" {}
mock_provider "random" {}

variables {
  project_id      = "fixture-project"
  name            = "fixture"
  service_account = "fixture@fixture-project.iam.gserviceaccount.com"
  importpath      = "example.com/fixture/cmd/prober"
  working_dir     = "."
  team            = "fixture"
  regions = {
    "us-central1" = {
      network = "projects/fixture-project/global/networks/fixture"
      subnet  = "projects/fixture-project/regions/us-central1/subnetworks/fixture"
    }
  }
  notification_channels = []
  enable_alert          = true
}

run "default_counts_failing_locations" {
  command = plan

  variables {
    uptime_alert_duration = "1200s"
  }

  assert {
    condition = (
      google_monitoring_alert_policy.uptime_alert[0].conditions[0].condition_threshold[0].aggregations[0].per_series_aligner == "ALIGN_NEXT_OLDER" &&
      google_monitoring_alert_policy.uptime_alert[0].conditions[0].condition_threshold[0].aggregations[0].cross_series_reducer == "REDUCE_COUNT_FALSE" &&
      google_monitoring_alert_policy.uptime_alert[0].conditions[0].condition_threshold[0].aggregations[0].alignment_period == "300s" &&
      google_monitoring_alert_policy.uptime_alert[0].conditions[0].condition_threshold[0].comparison == "COMPARISON_GT" &&
      google_monitoring_alert_policy.uptime_alert[0].conditions[0].condition_threshold[0].threshold_value == 2 &&
      google_monitoring_alert_policy.uptime_alert[0].conditions[0].condition_threshold[0].duration == "1200s"
    )
    error_message = "without uptime_alert_failed_share the alert keeps its condition: more than 2 failing locations for uptime_alert_duration."
  }
}

run "failed_share_averages_passed_checks_over_the_window" {
  command = plan

  variables {
    uptime_alert_duration     = "1200s"
    uptime_alert_failed_share = { threshold = 0.2 }
  }

  assert {
    condition = (
      google_monitoring_alert_policy.uptime_alert[0].conditions[0].condition_threshold[0].aggregations[0].per_series_aligner == "ALIGN_FRACTION_TRUE" &&
      google_monitoring_alert_policy.uptime_alert[0].conditions[0].condition_threshold[0].aggregations[0].cross_series_reducer == "REDUCE_MEAN" &&
      google_monitoring_alert_policy.uptime_alert[0].conditions[0].condition_threshold[0].aggregations[0].alignment_period == "900s" &&
      google_monitoring_alert_policy.uptime_alert[0].conditions[0].condition_threshold[0].comparison == "COMPARISON_LT" &&
      google_monitoring_alert_policy.uptime_alert[0].conditions[0].condition_threshold[0].duration == "0s"
    )
    error_message = "with uptime_alert_failed_share the alert averages the passed share across locations over the default 15-minute window."
  }

  assert {
    condition     = abs(google_monitoring_alert_policy.uptime_alert[0].conditions[0].condition_threshold[0].threshold_value - 0.8) < 0.000001
    error_message = "a 20% failed share fires below an 80% passed share."
  }
}

run "failed_share_window_is_configurable" {
  command = plan

  variables {
    uptime_alert_failed_share = { threshold = 0.5, window = "1200s" }
  }

  assert {
    condition     = google_monitoring_alert_policy.uptime_alert[0].conditions[0].condition_threshold[0].aggregations[0].alignment_period == "1200s"
    error_message = "the window sets the alignment period."
  }
}

run "threshold_of_zero_is_rejected" {
  command = plan

  variables {
    uptime_alert_failed_share = { threshold = 0 }
  }

  expect_failures = [var.uptime_alert_failed_share]
}

run "threshold_of_one_is_rejected" {
  command = plan

  variables {
    uptime_alert_failed_share = { threshold = 1 }
  }

  expect_failures = [var.uptime_alert_failed_share]
}

run "window_not_in_seconds_is_rejected" {
  command = plan

  variables {
    uptime_alert_failed_share = { threshold = 0.2, window = "15m" }
  }

  expect_failures = [var.uptime_alert_failed_share]
}

run "window_under_three_periods_is_rejected" {
  command = plan

  variables {
    period                    = "900s"
    uptime_alert_failed_share = { threshold = 0.2 }
  }

  expect_failures = [var.uptime_alert_failed_share]
}

run "window_of_three_periods_is_accepted" {
  command = plan

  variables {
    period                    = "60s"
    uptime_alert_failed_share = { threshold = 0.2, window = "180s" }
  }

  assert {
    condition     = google_monitoring_alert_policy.uptime_alert[0].conditions[0].condition_threshold[0].aggregations[0].alignment_period == "180s"
    error_message = "a window of exactly 3 periods is allowed."
  }
}
