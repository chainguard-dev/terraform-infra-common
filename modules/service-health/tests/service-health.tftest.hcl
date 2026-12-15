# Copyright 2026 Chainguard, Inc.
# SPDX-License-Identifier: Apache-2.0

mock_provider "google" {}

variables {
  project_id                  = "fixture-project"
  notification_channels_slack = ["projects/fixture-project/notificationChannels/slack-1"]
}

run "notifies_every_channel_type" {
  command = plan
  variables {
    notification_channels_slack = [
      "projects/fixture-project/notificationChannels/slack-1",
      "projects/fixture-project/notificationChannels/slack-2",
    ]
    notification_channels_email  = ["projects/fixture-project/notificationChannels/email-1"]
    notification_channels_pubsub = ["projects/fixture-project/notificationChannels/pubsub-1"]
    notification_channels        = ["projects/fixture-project/notificationChannels/slack-1"]
  }
  assert {
    condition = toset(google_monitoring_alert_policy.incident.notification_channels) == toset([
      "projects/fixture-project/notificationChannels/slack-1",
      "projects/fixture-project/notificationChannels/slack-2",
      "projects/fixture-project/notificationChannels/email-1",
      "projects/fixture-project/notificationChannels/pubsub-1",
    ])
    error_message = "the policy must notify every Slack, email, Pub/Sub, and generic channel"
  }
  assert {
    condition     = length(google_monitoring_alert_policy.incident.notification_channels) == 4
    error_message = "a channel passed in more than one input must only be notified once"
  }
}

run "requires_a_channel" {
  command = plan
  variables {
    notification_channels_slack = []
  }
  expect_failures = [google_monitoring_alert_policy.incident]
}

run "rejects_malformed_channel" {
  command = plan
  variables {
    notification_channels_email = ["email-1"]
  }
  expect_failures = [var.notification_channels_email]
}

run "default_filter_matches_all_incidents" {
  command = plan
  assert {
    condition     = !strcontains(output.filter, "impactedProducts") && !strcontains(output.filter, "impactedLocations")
    error_message = "with no products or locations, the filter must not narrow by either"
  }
  assert {
    condition     = strcontains(output.filter, "jsonPayload.category=\"INCIDENT\"")
    error_message = "the filter must only match incidents"
  }
}

run "filters_by_product_and_location" {
  command = plan
  variables {
    products  = ["Cloud Run", "Google Kubernetes Engine"]
    locations = ["us-central1"]
  }
  assert {
    condition     = strcontains(output.filter, "AND (jsonPayload.impactedProducts:\"Cloud Run\" OR jsonPayload.impactedProducts:\"Google Kubernetes Engine\")")
    error_message = "products must be OR'd together and AND'd with the base filter"
  }
  assert {
    condition     = strcontains(output.filter, "AND (jsonPayload.impactedLocations:\"us-central1\")")
    error_message = "locations must be AND'd with the base filter"
  }
}

run "name_prefixes_subject" {
  command = plan
  variables {
    name = "prod.example.com"
  }
  assert {
    condition     = startswith(google_monitoring_alert_policy.incident.documentation[0].subject, "[prod.example.com] GCP incident")
    error_message = "name must prefix the notification subject"
  }
}

run "api_enablement_is_optional" {
  command = plan
  variables {
    enable_api = false
  }
  assert {
    condition     = length(google_project_service.servicehealth) == 0
    error_message = "enable_api = false must not manage the Service Health API"
  }
}

run "enables_the_api_and_alerts_in_project" {
  command = apply
  variables {
    name     = "prod.example.com"
    severity = "ERROR"
  }
  assert {
    condition     = google_project_service.servicehealth[0].service == "servicehealth.googleapis.com" && google_project_service.servicehealth[0].project == "fixture-project"
    error_message = "enable_api must enable the Service Health API in project_id"
  }
  assert {
    condition     = output.alert_policy_name == google_monitoring_alert_policy.incident.name && output.alert_policy_name != ""
    error_message = "alert_policy_name must expose the server-assigned name of the created policy"
  }
  assert {
    condition = (
      google_monitoring_alert_policy.incident.project == "fixture-project" &&
      google_monitoring_alert_policy.incident.display_name == "[prod.example.com] Google Cloud Service Health incident" &&
      google_monitoring_alert_policy.incident.severity == "ERROR" &&
      google_monitoring_alert_policy.incident.conditions[0].condition_matched_log[0].filter == output.filter &&
      google_monitoring_alert_policy.incident.documentation[0].links[0].url == "https://console.cloud.google.com/servicehealth/incidents?project=fixture-project"
    )
    error_message = "the policy must alert in project_id on the Service Health filter and link to the project's dashboard"
  }
}

run "alert_strategy_limits_plan_cleanly" {
  command = plan
  variables {
    auto_close              = "604800s"
    notification_rate_limit = "300.000000000s"
  }
  assert {
    condition = (
      google_monitoring_alert_policy.incident.alert_strategy[0].auto_close == "604800s" &&
      google_monitoring_alert_policy.incident.alert_strategy[0].notification_rate_limit[0].period == "300.000000000s"
    )
    error_message = "a 7-day auto-close and a 5-minute rate limit with nine fractional digits must plan"
  }
}

run "shortest_auto_close_plans_cleanly" {
  command = plan
  variables {
    auto_close = "1800.000000000s"
  }
  assert {
    condition     = google_monitoring_alert_policy.incident.alert_strategy[0].auto_close == "1800.000000000s"
    error_message = "a 30-minute auto-close must plan"
  }
}

run "omitted_auto_close_uses_the_module_default" {
  command = plan
  assert {
    condition     = google_monitoring_alert_policy.incident.alert_strategy[0].auto_close == "1800s"
    error_message = "an omitted auto_close must plan the module default of 1800s"
  }
}

run "null_auto_close_omits_the_field" {
  command = plan
  variables {
    auto_close = null
  }
  assert {
    condition     = google_monitoring_alert_policy.incident.alert_strategy[0].auto_close == null
    error_message = "auto_close = null must reach the provider as null, so it omits autoClose and Cloud Monitoring applies its 7-day default"
  }
}

run "empty_auto_close_omits_the_field" {
  command = plan
  variables {
    auto_close = ""
  }
  assert {
    condition     = google_monitoring_alert_policy.incident.alert_strategy[0].auto_close == ""
    error_message = "auto_close = \"\" must reach the provider as an empty string, so it omits autoClose and Cloud Monitoring applies its 7-day default"
  }
}

run "auto_close_under_30_minutes_is_rejected" {
  command = plan
  variables {
    auto_close = "1799s"
  }
  expect_failures = [var.auto_close]
}

run "auto_close_over_7_days_is_rejected" {
  command = plan
  variables {
    auto_close = "604801s"
  }
  expect_failures = [var.auto_close]
}

run "auto_close_without_seconds_unit_is_rejected" {
  command = plan
  variables {
    auto_close = "1800"
  }
  expect_failures = [var.auto_close]
}

run "auto_close_with_ten_fractional_digits_is_rejected" {
  command = plan
  variables {
    auto_close = "1800.0000000000s"
  }
  expect_failures = [var.auto_close]
}

run "rate_limit_under_5_minutes_is_rejected" {
  command = plan
  variables {
    notification_rate_limit = "299s"
  }
  expect_failures = [var.notification_rate_limit]
}

run "rate_limit_without_seconds_unit_is_rejected" {
  command = plan
  variables {
    notification_rate_limit = "300"
  }
  expect_failures = [var.notification_rate_limit]
}

run "rate_limit_with_ten_fractional_digits_is_rejected" {
  command = plan
  variables {
    notification_rate_limit = "300.0000000000s"
  }
  expect_failures = [var.notification_rate_limit]
}

run "longest_rate_limit_plans_cleanly" {
  command = plan
  variables {
    notification_rate_limit = "315576000000.999999999s"
  }
}

run "rate_limit_over_the_duration_range_is_rejected" {
  command = plan
  variables {
    notification_rate_limit = "315576000001s"
  }
  expect_failures = [var.notification_rate_limit]
}

run "longest_name_plans_cleanly" {
  command = plan
  variables {
    name = replace(format("%473s", ""), " ", "n")
  }
  assert {
    condition     = length(google_monitoring_alert_policy.incident.display_name) == 512
    error_message = "a name that brings the display name to exactly 512 characters must plan"
  }
}

run "name_over_the_display_name_limit_is_rejected" {
  command = plan
  variables {
    name = replace(format("%474s", ""), " ", "n")
  }
  expect_failures = [var.name]
}

run "name_with_a_newline_counts_the_newline" {
  command = plan
  variables {
    name = "${replace(format("%473s", ""), " ", "n")}\n"
  }
  expect_failures = [var.name]
}

run "null_name_omits_the_prefix" {
  command = plan
  variables {
    name = null
  }
  assert {
    condition     = google_monitoring_alert_policy.incident.display_name == "Google Cloud Service Health incident"
    error_message = "name = null must plan like the default, with no prefix"
  }
}

run "longest_name_with_a_multi_code_point_grapheme_plans_cleanly" {
  command = plan
  variables {
    name = "${replace(format("%471s", ""), " ", "n")}🇨🇦"
  }
}

run "name_counted_in_code_points_is_rejected" {
  command = plan
  variables {
    name = "${replace(format("%472s", ""), " ", "n")}🇨🇦"
  }
  expect_failures = [var.name]
}

# Channels repeated across inputs are notified once, so they count once.
run "sixteen_distinct_channels_plan_cleanly" {
  command = plan
  variables {
    notification_channels_slack = [for i in range(16) : "projects/fixture-project/notificationChannels/${i}"]
    notification_channels       = ["projects/fixture-project/notificationChannels/0"]
  }
  assert {
    condition     = length(google_monitoring_alert_policy.incident.notification_channels) == 16
    error_message = "sixteen distinct channels must plan"
  }
}

run "seventeen_distinct_channels_are_rejected" {
  command = plan
  variables {
    notification_channels_slack = [for i in range(16) : "projects/fixture-project/notificationChannels/${i}"]
    notification_channels_email = ["projects/fixture-project/notificationChannels/email"]
  }
  expect_failures = [google_monitoring_alert_policy.incident]
}

run "longest_filter_plans_cleanly" {
  command = plan
  variables {
    products = [replace(format("%19783s", ""), " ", "p")]
  }
  assert {
    condition     = length(google_monitoring_alert_policy.incident.conditions[0].condition_matched_log[0].filter) == 20000
    error_message = "a 20,000-character filter must plan"
  }
}

run "filter_over_the_log_query_limit_is_rejected" {
  command = plan
  variables {
    products = [replace(format("%19784s", ""), " ", "p")]
  }
  expect_failures = [google_monitoring_alert_policy.incident]
}

run "longest_filter_with_a_multi_code_point_grapheme_plans_cleanly" {
  command = plan
  variables {
    products = ["${replace(format("%19781s", ""), " ", "p")}🇨🇦"]
  }
}

run "filter_counted_in_code_points_is_rejected" {
  command = plan
  variables {
    products = ["${replace(format("%19782s", ""), " ", "p")}🇨🇦"]
  }
  expect_failures = [google_monitoring_alert_policy.incident]
}
