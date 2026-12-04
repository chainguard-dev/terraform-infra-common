/*
Copyright 2023 Chainguard, Inc.
SPDX-License-Identifier: Apache-2.0
*/

locals {
  failed_share = var.uptime_alert_failed_share != null
}

// Create an alert policy based on the uptime check.
resource "google_monitoring_alert_policy" "uptime_alert" {
  count   = var.enable_alert ? 1 : 0
  project = var.project_id

  severity = "CRITICAL"

  # In the absence of data, incident will auto-close in 7 days
  alert_strategy {
    auto_close = "${7 * 24 * 60 * 60}s"
  }
  combiner = "OR"

  conditions {
    condition_threshold {
      // By default: the number of failing locations, above threshold_value
      // for uptime_alert_duration. With uptime_alert_failed_share: the share
      // of checks that passed over the window, averaged across locations,
      // below 1 - threshold; the window does the smoothing, so no duration.
      aggregations {
        alignment_period     = local.failed_share ? var.uptime_alert_failed_share.window : var.period
        cross_series_reducer = local.failed_share ? "REDUCE_MEAN" : "REDUCE_COUNT_FALSE"
        group_by_fields      = ["resource.*"]
        per_series_aligner   = local.failed_share ? "ALIGN_FRACTION_TRUE" : "ALIGN_NEXT_OLDER"
      }

      comparison = local.failed_share ? "COMPARISON_LT" : "COMPARISON_GT"
      duration   = local.failed_share ? "0s" : var.uptime_alert_duration
      // With service_agent_auth the uptime check monitors the Cloud Run
      // service, so check_passed is emitted under cloud_run_revision
      // rather than uptime_url.
      filter = <<-EOT
        metric.type="monitoring.googleapis.com/uptime_check/check_passed"
        resource.type="${var.service_agent_auth ? "cloud_run_revision" : "uptime_url"}"
        metric.label.check_id="${local.uptime_check_id}"
      EOT

      // TODO(jason): Make the default count configurable.
      threshold_value = local.failed_share ? 1 - var.uptime_alert_failed_share.threshold : 2
      trigger {
        count   = 1
        percent = 0
      }
    }

    display_name = "${local.uptime_check_name} probe failure"
  }

  display_name = "${local.uptime_check_name} prober failed alert"
  enabled      = true

  documentation {
    content = var.alert_description

    dynamic "links" {
      for_each = var.alert_links
      content {
        display_name = links.value.display_name
        url          = links.value.url
      }
    }
  }

  notification_channels = var.notification_channels
}
