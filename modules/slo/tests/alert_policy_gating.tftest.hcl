# Copyright 2026 Chainguard, Inc.
# SPDX-License-Identifier: Apache-2.0

# Offline tests of the slo module: the alerting knobs' for_each gating, input
# validation and the display-name limits. The defaults must keep producing the
# full policy set for every existing consumer, and the opt-outs
# (per_region_alerts = false, rolling_periods = ["07"]) must produce exactly
# one policy. The google provider is mocked, so every run, the one apply
# included, needs no credentials and makes no API calls.

mock_provider "google" {}

variables {
  project_id            = "fixture-project"
  service_name          = "fixture-svc"
  regions               = ["us-central1", "us-west1", "us-east1"]
  notification_channels = []
}

# Defaults: every rolling period alerts, multi-region and per-region — the
# pre-knob policy set (2 multi-region + 3 regions x 2 periods = 6 per-region).
run "defaults_preserve_full_policy_set" {
  command = plan

  variables {
    slo = {
      enable          = true
      enable_alerting = true
    }
  }

  assert {
    condition     = toset(output.alert_policy_keys.multi_region) == toset(["07", "30"])
    error_message = "defaults must create multi-region policies for both rolling periods"
  }
  assert {
    condition     = length(output.alert_policy_keys.per_region) == 6
    error_message = "defaults must create per-region policies for every region x period pair"
  }
  assert {
    condition     = length(output.alert_policy_keys.gclb) == 0
    error_message = "gclb policies must not exist without monitor_gclb"
  }
}

# A single-region service that wants one policy per incident.
run "opt_outs_reduce_to_one_policy" {
  command = plan

  variables {
    slo = {
      enable          = true
      enable_alerting = true
      alerting = {
        per_region_alerts = false
        rolling_periods   = ["07"]
      }
    }
  }

  assert {
    condition     = toset(output.alert_policy_keys.multi_region) == toset(["07"])
    error_message = "rolling_periods = [\"07\"] must gate the multi-region policy to the 07d period"
  }
  assert {
    condition     = length(output.alert_policy_keys.per_region) == 0
    error_message = "per_region_alerts = false must create no per-region policies"
  }
}

# SLOs themselves are never gated by the alerting knobs — only alert policies.
run "slos_survive_alerting_opt_outs" {
  command = plan

  variables {
    slo = {
      enable          = true
      enable_alerting = true
      alerting = {
        per_region_alerts = false
        rolling_periods   = ["07"]
      }
    }
  }

  assert {
    condition     = length(google_monitoring_slo.success_cr) == 2 && length(google_monitoring_slo.success_cr_per_region) == 6
    error_message = "alerting opt-outs must not remove any SLO"
  }
}

# An empty rolling_periods would silently disable all alerting while
# enable_alerting = true; the variable validation must reject it at plan time.
run "empty_rolling_periods_rejected" {
  command = plan

  variables {
    slo = {
      enable          = true
      enable_alerting = true
      alerting = {
        rolling_periods = []
      }
    }
  }

  expect_failures = [var.slo]
}

# Every SLO hangs off the custom service, and every burn-rate policy selects
# the SLO it alerts on; the IDs exist only after apply.
run "burn_rate_policies_select_their_own_slo" {
  command = apply

  variables {
    regions               = ["us-central1", "us-east4"]
    notification_channels = ["projects/fixture-project/notificationChannels/1234567890"]
    slo = {
      enable          = true
      enable_alerting = true
      monitor_gclb    = true
      alerting = {
        duration = "1800s"
        severity = "WARNING"
      }
    }
  }

  assert {
    condition     = google_monitoring_custom_service.this.service_id == "cloud_run-fixture-svc"
    error_message = "The default custom service ID must stay cloud_run-<service_name>."
  }

  assert {
    condition = alltrue([for slo in concat(values(google_monitoring_slo.success_cr), values(google_monitoring_slo.success_cr_per_region), values(google_monitoring_slo.success_gclb)) :
      slo.service == google_monitoring_custom_service.this.service_id && slo.project == "fixture-project" && slo.id != ""
    ])
    error_message = "Every SLO must belong to the custom service in project_id."
  }

  assert {
    condition = (
      alltrue([for k, policy in google_monitoring_alert_policy.slo_burn_rate_multi_region :
      strcontains(policy.conditions[0].condition_threshold[0].filter, "select_slo_burn_rate(\"${google_monitoring_slo.success_cr[k].id}\", \"60m\")")]) &&
      alltrue([for k, policy in google_monitoring_alert_policy.slo_burn_rate_per_region :
      strcontains(policy.conditions[0].condition_threshold[0].filter, "select_slo_burn_rate(\"${google_monitoring_slo.success_cr_per_region[k].id}\", \"60m\")")]) &&
      alltrue([for k, policy in google_monitoring_alert_policy.slo_burn_rate_gclb :
      strcontains(policy.conditions[0].condition_threshold[0].filter, "select_slo_burn_rate(\"${google_monitoring_slo.success_gclb[k].id}\", \"60m\")")])
    )
    error_message = "Each burn-rate policy must select the SLO for its own scope and rolling period."
  }

  assert {
    condition = alltrue([for policy in concat(values(google_monitoring_alert_policy.slo_burn_rate_multi_region), values(google_monitoring_alert_policy.slo_burn_rate_per_region), values(google_monitoring_alert_policy.slo_burn_rate_gclb)) :
      policy.notification_channels == tolist(var.notification_channels) && policy.conditions[0].condition_threshold[0].duration == "1800s" && policy.severity == "WARNING" && policy.name != ""
    ])
    error_message = "Every burn-rate policy must notify notification_channels with the configured duration and severity."
  }

  assert {
    condition     = length(google_monitoring_alert_policy.slo_burn_rate_multi_region) == 2 && length(google_monitoring_alert_policy.slo_burn_rate_per_region) == 4 && length(google_monitoring_alert_policy.slo_burn_rate_gclb) == 2
    error_message = "Two regions and both rolling periods must produce 2 multi-region, 4 per-region, and 2 GCLB policies."
  }
}

run "duplicate_regions_are_rejected" {
  command = plan

  variables {
    regions = ["us-central1", "us-central1"]
  }

  expect_failures = [var.regions]
}

run "longest_alert_duration_plans_cleanly" {
  command = plan

  variables {
    slo = {
      enable          = true
      enable_alerting = true
      alerting = {
        duration = "89940s"
      }
    }
  }

  assert {
    condition     = google_monitoring_alert_policy.slo_burn_rate_multi_region["07"].conditions[0].condition_threshold[0].duration == "89940s"
    error_message = "An 89,940s duration fits the 25-hour window with the 60s alignment and must plan."
  }
}

run "nine_fractional_digits_plan_cleanly" {
  command = plan

  variables {
    slo = {
      enable          = true
      enable_alerting = true
      alerting = {
        duration = "60.000000000s"
      }
    }
  }

  assert {
    condition     = google_monitoring_alert_policy.slo_burn_rate_multi_region["07"].conditions[0].condition_threshold[0].duration == "60s"
    error_message = "A whole-minute duration with nine fractional digits must plan as whole seconds."
  }
}

run "leading_zero_duration_plans_as_whole_seconds" {
  command = plan

  variables {
    slo = {
      enable          = true
      enable_alerting = true
      monitor_gclb    = true
      alerting = {
        duration = "060s"
      }
    }
  }

  assert {
    condition = alltrue([for policy in concat(values(google_monitoring_alert_policy.slo_burn_rate_multi_region), values(google_monitoring_alert_policy.slo_burn_rate_per_region), values(google_monitoring_alert_policy.slo_burn_rate_gclb)) :
      policy.conditions[0].condition_threshold[0].duration == "60s"
    ])
    error_message = "Every burn-rate policy must get the duration as whole seconds."
  }
}

run "alert_duration_past_25_hours_is_rejected" {
  command = plan

  variables {
    slo = {
      enable          = true
      enable_alerting = true
      alerting = {
        duration = "90000s"
      }
    }
  }

  expect_failures = [var.slo]
}

run "alert_duration_off_the_minute_is_rejected" {
  command = plan

  variables {
    slo = {
      enable          = true
      enable_alerting = true
      alerting = {
        duration = "90s"
      }
    }
  }

  expect_failures = [var.slo]
}

run "alert_duration_without_seconds_unit_is_rejected" {
  command = plan

  variables {
    slo = {
      enable          = true
      enable_alerting = true
      alerting = {
        duration = "60"
      }
    }
  }

  expect_failures = [var.slo]
}

run "alert_duration_with_ten_fractional_digits_is_rejected" {
  command = plan

  variables {
    slo = {
      enable          = true
      enable_alerting = true
      alerting = {
        duration = "60.0000000000s"
      }
    }
  }

  expect_failures = [var.slo]
}

# Without alerting, the duration and channels reach no policy.
run "alerting_inputs_are_unchecked_without_alerting" {
  command = plan

  variables {
    notification_channels = [for i in range(17) : "fixture-${i}"]
    slo = {
      enable = true
      alerting = {
        duration = "90s"
      }
    }
  }

  assert {
    condition     = length(output.alert_policy_keys.multi_region) == 0 && length(output.alert_policy_keys.per_region) == 0
    error_message = "Without enable_alerting, no burn-rate policy is created."
  }
}

run "sixteen_notification_channels_plan_cleanly" {
  command = plan

  variables {
    notification_channels = [for i in range(16) : "projects/fixture-project/notificationChannels/${i}"]
    slo = {
      enable          = true
      enable_alerting = true
    }
  }

  assert {
    condition     = length(google_monitoring_alert_policy.slo_burn_rate_multi_region["07"].notification_channels) == 16
    error_message = "Sixteen notification channels must reach the burn-rate policies."
  }
}

run "seventeen_notification_channels_are_rejected" {
  command = plan

  variables {
    notification_channels = [for i in range(17) : "projects/fixture-project/notificationChannels/${i}"]
    slo = {
      enable          = true
      enable_alerting = true
    }
  }

  expect_failures = [var.notification_channels]
}

run "malformed_notification_channel_is_rejected" {
  command = plan

  variables {
    notification_channels = ["fixture@example.com"]
    slo = {
      enable          = true
      enable_alerting = true
    }
  }

  expect_failures = [var.notification_channels]
}

run "non_numeric_channel_id_is_rejected" {
  command = plan

  variables {
    notification_channels = ["projects/fixture-project/notificationChannels/fixture"]
    slo = {
      enable          = true
      enable_alerting = true
    }
  }

  expect_failures = [var.notification_channels]
}

run "channel_with_invalid_project_is_rejected" {
  command = plan

  variables {
    notification_channels = ["projects/../notificationChannels/1"]
    slo = {
      enable          = true
      enable_alerting = true
    }
  }

  expect_failures = [var.notification_channels]
}

run "largest_project_number_channel_plans_cleanly" {
  command = plan

  variables {
    notification_channels = ["projects/9223372036854775807/notificationChannels/1"]
    slo = {
      enable          = true
      enable_alerting = true
    }
  }

  assert {
    condition     = contains(google_monitoring_alert_policy.slo_burn_rate_multi_region["07"].notification_channels, "projects/9223372036854775807/notificationChannels/1")
    error_message = "A channel in the project with the largest int64 project number must reach the burn-rate policies."
  }
}

run "project_number_past_int64_is_rejected" {
  command = plan

  variables {
    notification_channels = ["projects/9223372036854775808/notificationChannels/1"]
    slo = {
      enable          = true
      enable_alerting = true
    }
  }

  expect_failures = [var.notification_channels]
}

run "domain_scoped_project_channel_plans_cleanly" {
  command = plan

  variables {
    notification_channels = ["projects/example.com:fixture-project/notificationChannels/1"]
    slo = {
      enable          = true
      enable_alerting = true
    }
  }

  assert {
    condition     = contains(google_monitoring_alert_policy.slo_burn_rate_multi_region["07"].notification_channels, "projects/example.com:fixture-project/notificationChannels/1")
    error_message = "A channel in a domain-scoped project must reach the burn-rate policies."
  }
}

run "channel_with_invalid_project_domain_is_rejected" {
  command = plan

  variables {
    notification_channels = ["projects/..:fixture-project/notificationChannels/1"]
    slo = {
      enable          = true
      enable_alerting = true
    }
  }

  expect_failures = [var.notification_channels]
}

run "channel_with_hyphen_ending_domain_label_is_rejected" {
  command = plan

  variables {
    notification_channels = ["projects/example-.com:fixture-project/notificationChannels/1"]
    slo = {
      enable          = true
      enable_alerting = true
    }
  }

  expect_failures = [var.notification_channels]
}

run "channel_with_hyphen_starting_domain_label_is_rejected" {
  command = plan

  variables {
    notification_channels = ["projects/example.-alerts.com:fixture-project/notificationChannels/1"]
    slo = {
      enable          = true
      enable_alerting = true
    }
  }

  expect_failures = [var.notification_channels]
}

run "channel_with_63_byte_domain_label_plans_cleanly" {
  command = plan

  variables {
    notification_channels = ["projects/${join("", [for i in range(63) : "a"])}.com:fixture-project/notificationChannels/1"]
    slo = {
      enable          = true
      enable_alerting = true
    }
  }

  assert {
    condition     = contains(google_monitoring_alert_policy.slo_burn_rate_multi_region["07"].notification_channels, "projects/${join("", [for i in range(63) : "a"])}.com:fixture-project/notificationChannels/1")
    error_message = "A channel whose domain label is 63 bytes must reach the burn-rate policies."
  }
}

run "channel_with_64_byte_domain_label_is_rejected" {
  command = plan

  variables {
    notification_channels = ["projects/${join("", [for i in range(64) : "a"])}.com:fixture-project/notificationChannels/1"]
    slo = {
      enable          = true
      enable_alerting = true
    }
  }

  expect_failures = [var.notification_channels]
}

run "channel_with_64_byte_domain_label_after_a_dot_is_rejected" {
  command = plan

  variables {
    notification_channels = ["projects/example.${join("", [for i in range(64) : "a"])}.com:fixture-project/notificationChannels/1"]
    slo = {
      enable          = true
      enable_alerting = true
    }
  }

  expect_failures = [var.notification_channels]
}

run "channel_with_253_character_domain_plans_cleanly" {
  command = plan

  variables {
    notification_channels = ["projects/${join(".", [for n in [63, 63, 63, 61] : join("", [for i in range(n) : "a"])])}:fixture-project/notificationChannels/1"]
    slo = {
      enable          = true
      enable_alerting = true
    }
  }

  assert {
    condition     = contains(google_monitoring_alert_policy.slo_burn_rate_multi_region["07"].notification_channels, "projects/${join(".", [for n in [63, 63, 63, 61] : join("", [for i in range(n) : "a"])])}:fixture-project/notificationChannels/1")
    error_message = "A channel whose domain is 253 characters must reach the burn-rate policies."
  }
}

run "channel_with_254_character_domain_is_rejected" {
  command = plan

  variables {
    notification_channels = ["projects/${join(".", [for n in [63, 63, 63, 62] : join("", [for i in range(n) : "a"])])}:fixture-project/notificationChannels/1"]
    slo = {
      enable          = true
      enable_alerting = true
    }
  }

  expect_failures = [var.notification_channels]
}

run "channel_with_all_numeric_top_level_domain_is_rejected" {
  command = plan

  variables {
    notification_channels = ["projects/example.123:fixture-project/notificationChannels/1"]
    slo = {
      enable          = true
      enable_alerting = true
    }
  }

  expect_failures = [var.notification_channels]
}

run "null_channel_list_plans_cleanly" {
  command = plan

  variables {
    notification_channels = null
    slo = {
      enable          = true
      enable_alerting = true
    }
  }

  assert {
    condition     = google_monitoring_alert_policy.slo_burn_rate_multi_region["07"].notification_channels == null
    error_message = "A null notification_channels must leave the policies' channels unset."
  }
}

run "null_channel_entry_is_rejected" {
  command = plan

  variables {
    notification_channels = ["projects/fixture-project/notificationChannels/1", null]
    slo = {
      enable          = true
      enable_alerting = true
    }
  }

  expect_failures = [var.notification_channels]
}

# The multi-region display name is the longest whenever region names are
# shorter than "Multi-region".
run "longest_service_name_plans_cleanly" {
  command = plan

  variables {
    service_name = replace(format("%473s", ""), " ", "s")
    slo = {
      enable          = true
      enable_alerting = true
      monitor_gclb    = true
    }
  }

  assert {
    condition = (
      length(google_monitoring_alert_policy.slo_burn_rate_multi_region["07"].display_name) == 512 &&
      length(google_monitoring_alert_policy.slo_burn_rate_per_region["us-central1-07"].display_name) == 511 &&
      length(google_monitoring_alert_policy.slo_burn_rate_gclb["07"].display_name) < 512
    )
    error_message = "A service name that brings the multi-region display name to exactly 512 characters must plan."
  }
}

run "service_name_over_the_display_name_limit_is_rejected" {
  command = plan

  variables {
    service_name = replace(format("%474s", ""), " ", "s")
    slo = {
      enable          = true
      enable_alerting = true
    }
  }

  expect_failures = [google_monitoring_alert_policy.slo_burn_rate_multi_region]
}

run "longest_per_region_display_name_plans_cleanly" {
  command = plan

  variables {
    service_name = replace(format("%462s", ""), " ", "s")
    regions      = ["northamerica-northeast1"]
    slo = {
      enable          = true
      enable_alerting = true
    }
  }

  assert {
    condition     = length(google_monitoring_alert_policy.slo_burn_rate_per_region["northamerica-northeast1-30"].display_name) == 512
    error_message = "A service name and region that bring the per-region display name to exactly 512 characters must plan."
  }
}

run "per_region_display_name_over_the_limit_is_rejected" {
  command = plan

  variables {
    service_name = replace(format("%463s", ""), " ", "s")
    regions      = ["northamerica-northeast1"]
    slo = {
      enable          = true
      enable_alerting = true
    }
  }

  expect_failures = [google_monitoring_alert_policy.slo_burn_rate_per_region]
}

# A plan targeted at the GCLB policies leaves out the multi-region policies and
# their precondition.
run "targeted_gclb_display_name_over_the_limit_is_rejected" {
  command = plan

  plan_options {
    target = [google_monitoring_alert_policy.slo_burn_rate_gclb]
  }

  variables {
    service_name = replace(format("%482s", ""), " ", "s")
    slo = {
      enable          = true
      enable_alerting = true
      monitor_gclb    = true
    }
  }

  expect_failures = [google_monitoring_alert_policy.slo_burn_rate_gclb]
}
