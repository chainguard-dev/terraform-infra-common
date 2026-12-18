terraform {
  required_version = ">= 1.9"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = ">= 8.7.0"
    }
  }
}

locals {
  rolling_periods = {
    "07" = 7
    "30" = 30
  }
  region_rolling_period_map = {
    for pair in setproduct(var.regions, keys(local.rolling_periods)) :
    "${pair[0]}-${pair[1]}" => {
      region              = pair[0]
      rolling_period_key  = pair[1]
      rolling_period_days = local.rolling_periods[pair[1]]
    }
  }

  # SLOs are always created for every rolling period (and per region); these
  # locals only gate which of them get burn-rate alert policies.
  alerting_rolling_periods = {
    for k, v in local.rolling_periods : k => v
    if contains(var.slo.alerting.rolling_periods, k)
  }
  alerting_region_rolling_period_map = var.slo.alerting.per_region_alerts ? {
    for k, v in local.region_rolling_period_map : k => v
    if contains(var.slo.alerting.rolling_periods, v.rolling_period_key)
  } : {}

  # Each policy's display_name and its length precondition read the same
  # string. A precondition runs before the provider writes the policy, so a
  # service_name known only at apply is checked before the policy is created.
  # The custom service and SLOs carry the same name and are written first.
  multi_region_alert_names = {
    for k, _ in local.alerting_rolling_periods : k => "${var.service_name} - Multi-region ${k}d SLO Burn Rate Alert"
  }
  per_region_alert_names = {
    for k, v in local.alerting_region_rolling_period_map : k => "${var.service_name} - ${v.region} ${v.rolling_period_key}d SLO Burn Rate Alert"
  }
  gclb_alert_names = {
    for k, _ in local.alerting_rolling_periods : k => "${var.service_name} - GCLB ${k}d SLO Burn Rate Alert"
  }

  # Cloud Monitoring reads a duration back as whole seconds, so any other
  # accepted spelling ("60.000000000s", "060s") would plan a diff on every run.
  # Without enable_alerting the duration is unvalidated and reaches no policy.
  alert_duration = try(format("%ds", tonumber(trimsuffix(var.slo.alerting.duration, "s"))), var.slo.alerting.duration)
}

resource "google_monitoring_custom_service" "this" {
  service_id = "${lower(var.service_type)}-${lower(var.service_name)}"
  project    = var.project_id
}

resource "google_monitoring_slo" "success_cr" {
  for_each = local.rolling_periods

  service      = google_monitoring_custom_service.this.service_id
  slo_id       = "${var.service_name}-success-multi-region-${each.key}d"
  display_name = "${var.service_name} - Multi-region Success ${each.key}d Cloud Run SLO"
  project      = var.project_id

  goal                = var.slo.success.multi_region_goal
  rolling_period_days = each.value

  request_based_sli {
    good_total_ratio {
      # Total requests
      total_service_filter = join(" AND ", [
        "metric.type=\"run.googleapis.com/request_count\"",
        "resource.type=\"cloud_run_revision\"",
        "resource.label.service_name=\"${var.service_name}\""
      ])

      # Bad requests
      bad_service_filter = join(" AND ", [
        "metric.type=\"run.googleapis.com/request_count\"",
        "resource.type=\"cloud_run_revision\"",
        "resource.label.service_name=\"${var.service_name}\"",
        "metric.label.response_code_class=\"5xx\""
      ])
    }
  }
}

resource "google_monitoring_slo" "success_cr_per_region" {
  for_each = local.region_rolling_period_map

  service      = google_monitoring_custom_service.this.service_id
  slo_id       = "${var.service_name}-success-${each.value.region}-${each.value.rolling_period_key}d"
  display_name = "${var.service_name} - ${each.value.region} Success ${each.value.rolling_period_key}d Cloud Run SLO"
  project      = var.project_id

  goal                = var.slo.success.per_region_goal
  rolling_period_days = each.value.rolling_period_days

  request_based_sli {
    good_total_ratio {
      # Total requests
      total_service_filter = join(" AND ", [
        "metric.type=\"run.googleapis.com/request_count\"",
        "resource.type=\"cloud_run_revision\"",
        "resource.label.\"service_name\"=\"${var.service_name}\"",
        "resource.label.\"location\"=\"${each.value.region}\""
      ])

      # Bad requests
      bad_service_filter = join(" AND ", [
        "metric.type=\"run.googleapis.com/request_count\"",
        "resource.type=\"cloud_run_revision\"",
        "resource.label.\"service_name\"=\"${var.service_name}\"",
        "metric.label.response_code_class=\"5xx\""
      ])
    }
  }
}

resource "google_monitoring_slo" "success_gclb" {
  for_each = var.slo.monitor_gclb ? local.rolling_periods : {}

  service      = google_monitoring_custom_service.this.service_id
  slo_id       = "${var.service_name}-success-gclb-multi-region-${each.key}d"
  display_name = "${var.service_name} - Multi-region Success ${each.key}d GCLB SLO"
  project      = var.project_id

  goal                = var.slo.success.multi_region_goal
  rolling_period_days = each.value

  request_based_sli {
    good_total_ratio {
      # Total requests
      total_service_filter = join(" AND ", [
        "metric.type=\"loadbalancing.googleapis.com/https/request_count\"",
        "resource.type=\"https_lb_rule\"",
        "resource.label.\"backend_name\"=\"${var.service_name}\""
      ])

      # Bad requests
      bad_service_filter = join(" AND ", [
        "metric.type=\"loadbalancing.googleapis.com/https/request_count\"",
        "resource.type=\"https_lb_rule\"",
        "resource.label.\"backend_name\"=\"${var.service_name}\"",
        "metric.label.\"response_code_class\"=\"500\""
      ])
    }
  }
}

# Alert policy for multi-region success SLO burn rate
resource "google_monitoring_alert_policy" "slo_burn_rate_multi_region" {
  for_each = var.slo.enable_alerting ? local.alerting_rolling_periods : {}

  display_name = local.multi_region_alert_names[each.key]
  project      = var.project_id
  combiner     = "OR"
  severity     = var.slo.alerting.severity

  conditions {
    display_name = "Multi-region ${each.key}d SLO burn rate too high"

    condition_threshold {
      filter = <<-EOT
        select_slo_burn_rate("${google_monitoring_slo.success_cr[each.key].id}", "60m")
      EOT

      duration        = local.alert_duration
      comparison      = "COMPARISON_GT"
      threshold_value = var.slo.alerting.threshold

      aggregations {
        alignment_period   = "60s"
        per_series_aligner = "ALIGN_NEXT_OLDER"
      }
    }
  }

  notification_channels = var.notification_channels

  alert_strategy {
    auto_close = "604800s" # 7 days
  }

  documentation {
    content   = <<-EOT
      The multi-region SLO for ${var.service_name} is burning through its error budget too quickly.

      Current SLO target: ${var.slo.success.multi_region_goal * 100}% success over ${each.key} days
      Monitored regions: us-central1, us-west1, us-east1

      Please investigate the Cloud Run service for errors or performance issues across regions.
    EOT
    mime_type = "text/markdown"
  }

  lifecycle {
    precondition {
      condition     = length(local.multi_region_alert_names[each.key]) <= 512
      error_message = "service_name makes the SLO burn-rate alert display name longer than the 512 characters Cloud Monitoring accepts."
    }
  }
}

# Alert policies for per-region success SLO burn rates
resource "google_monitoring_alert_policy" "slo_burn_rate_per_region" {
  for_each = var.slo.enable_alerting ? local.alerting_region_rolling_period_map : {}

  display_name = local.per_region_alert_names[each.key]
  project      = var.project_id
  combiner     = "OR"
  severity     = var.slo.alerting.severity

  conditions {
    display_name = "${var.service_name} ${each.value.region} ${each.value.rolling_period_key}d SLO burn rate too high"

    condition_threshold {
      filter = <<-EOT
        select_slo_burn_rate("${google_monitoring_slo.success_cr_per_region[each.key].id}", "60m")
      EOT

      duration        = local.alert_duration
      comparison      = "COMPARISON_GT"
      threshold_value = var.slo.alerting.threshold

      aggregations {
        alignment_period   = "60s"
        per_series_aligner = "ALIGN_NEXT_OLDER"
      }
    }
  }

  notification_channels = var.notification_channels

  alert_strategy {
    auto_close = "604800s" # 7 days
  }

  documentation {
    content   = <<-EOT
      The SLO for ${var.service_name} in ${each.value.region} is burning through its error budget too quickly.

      Current SLO target: ${var.slo.success.per_region_goal * 100}% success over ${each.value.rolling_period_key} days

      Please investigate the Cloud Run service in ${each.value.region} for errors or performance issues.
    EOT
    mime_type = "text/markdown"
  }

  lifecycle {
    precondition {
      condition     = length(local.per_region_alert_names[each.key]) <= 512
      error_message = "service_name and the region make the per-region SLO burn-rate alert display name longer than the 512 characters Cloud Monitoring accepts."
    }
  }
}

# Alert policy for success GCLB SLO burn rate
resource "google_monitoring_alert_policy" "slo_burn_rate_gclb" {
  for_each = var.slo.enable_alerting && var.slo.monitor_gclb ? local.alerting_rolling_periods : {}

  display_name = local.gclb_alert_names[each.key]
  project      = var.project_id
  combiner     = "OR"
  severity     = var.slo.alerting.severity

  conditions {
    display_name = "GCLB ${each.key}d SLO burn rate too high"

    condition_threshold {
      filter = <<-EOT
        select_slo_burn_rate("${google_monitoring_slo.success_gclb[each.key].id}", "60m")
      EOT

      duration        = local.alert_duration
      comparison      = "COMPARISON_GT"
      threshold_value = var.slo.alerting.threshold

      aggregations {
        alignment_period   = "60s"
        per_series_aligner = "ALIGN_NEXT_OLDER"
      }
    }
  }

  notification_channels = var.notification_channels

  alert_strategy {
    auto_close = "604800s" # 7 days
  }

  documentation {
    content   = <<-EOT
      The GCLB SLO for ${var.service_name} is burning through its error budget too quickly.

      Current SLO target: ${var.slo.success.multi_region_goal * 100}% success over ${each.key} days

      Please investigate the Cloud Run service for errors or performance issues across regions.
    EOT
    mime_type = "text/markdown"
  }

  lifecycle {
    precondition {
      condition     = length(local.gclb_alert_names[each.key]) <= 512
      error_message = "service_name makes the GCLB SLO burn-rate alert display name longer than the 512 characters Cloud Monitoring accepts."
    }
  }
}
