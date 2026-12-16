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
  oncall = concat(
    var.notification_channels_pager,
    var.notification_channels_email,
    var.notification_channels_pubsub
  )

  slack = concat(
    var.notification_channels_slack,
    var.notification_channels_email,
    var.notification_channels_pubsub
  )
}

locals {
  squad_log_filter       = var.team == "" ? "" : "labels.squad=\"${var.team}\""
  squad_proto_log_filter = var.team == "" ? "" : "protoPayload.response.metadata.labels.squad=\"${var.team}\""
  name                   = var.name != "" ? var.name : (var.team == "" ? "global" : var.team)
  squad_metric_filter    = var.team == "" ? "" : "metric.labels.team=\"${var.team}\""
  // Monitoring rejects OR across metadata.user_labels keys, and DLQ topics
  // created before the squad label shipped carry only team, so match on team.
  // Switch to squad once team is dropped. gcp-incident-events leaves team off
  // its DLQ topic to stay out of this alert; keep it out after the switch.
  squad_metric_user_label_filter = var.team == "" ? "" : "metadata.user_labels.\"team\"=\"${var.team}\""
  http_error_all_excluded_services = distinct(concat(
    var.http_error_exclude_services,
    keys(var.http_error_method_status_exclusions),
  ))
  http_error_exclude_filter = length(local.http_error_all_excluded_services) == 0 ? "" : "metric.labels.service_name != monitoring.regex.full_match(\"${join("|", local.http_error_all_excluded_services)}\")"
  // Normalize the single and multi forms into one methods list and one codes list per entry.
  http_error_method_status_exclusions = {
    for k, v in var.http_error_method_status_exclusions : k => {
      methods = v.method != null ? [v.method] : v.methods
      codes   = v.code != null ? [v.code] : v.codes
    }
  }
  // One method keeps the literal comparison the module has always rendered, so
  // a single-method policy's filter text does not change.
  http_error_method_matches = {
    for k, v in local.http_error_method_status_exclusions : k => length(v.methods) == 1 ? "\"${v.methods[0]}\"" : "monitoring.regex.full_match(\"${join("|", v.methods)}\")"
  }
}

// Each filter is empty unless a regex is set, and starts with its own line
// break, so an instance that sets neither renders exactly the text it did
// before these inputs existed. Logging's =~ matches anywhere in the value, so
// the regexes are anchored there; monitoring.regex.full_match and PromQL
// matchers anchor on their own. A Prometheus target's job resource label is
// the Cloud Run service name, and a dead-letter topic is named
// <trigger or workqueue>-dlq-<suffix>.
locals {
  service_log_filter = join("", [for f in compact([
    var.service_name_regex == "" ? "" : "(resource.labels.service_name=~\"^(?:${var.service_name_regex})$\" OR resource.labels.job_name=~\"^(?:${var.service_name_regex})$\")",
    var.exclude_service_name_regex == "" ? "" : "-resource.labels.service_name=~\"^(?:${var.exclude_service_name_regex})$\"\n-resource.labels.job_name=~\"^(?:${var.exclude_service_name_regex})$\"",
  ]) : "\n${f}"])
  service_metric_filter = join("", [for f in compact([
    var.service_name_regex == "" ? "" : "resource.labels.job=monitoring.regex.full_match(\"${var.service_name_regex}\")",
    var.exclude_service_name_regex == "" ? "" : "resource.labels.job!=monitoring.regex.full_match(\"${var.exclude_service_name_regex}\")",
  ]) : "\n${f}"])
  dlq_service_filter = join("", [for f in compact([
    var.service_name_regex == "" ? "" : "metadata.system_labels.\"name\"=monitoring.regex.full_match(\"(?:${var.service_name_regex})-dlq-.*\")",
    var.exclude_service_name_regex == "" ? "" : "metadata.system_labels.\"name\"!=monitoring.regex.full_match(\"(?:${var.exclude_service_name_regex})-dlq-.*\")",
  ]) : "\n${f}"])
  promql_service_filter = join("", compact([
    var.service_name_regex == "" ? "" : ", job=~\"${var.service_name_regex}\"",
    var.exclude_service_name_regex == "" ? "" : ", job!~\"${var.exclude_service_name_regex}\"",
  ]))
}

locals {
  bad_rollout_filter = <<EOT
resource.type="cloud_run_revision"
severity=ERROR
protoPayload.status.message:"Ready condition status changed to False"
protoPayload.response.kind="Revision"
${local.squad_log_filter}${local.service_log_filter}
EOT
}

// Create an alert policy to notify if the service is struggling to rollout.
resource "google_monitoring_alert_policy" "bad-rollout" {
  count = var.global_only_alerts ? 0 : 1

  severity = "CRITICAL"

  # In the absence of data, incident will auto-close after an hour
  alert_strategy {
    auto_close = "3600s"

    notification_rate_limit {
      period = "3600s" // re-alert hourly if condition still valid.
    }
  }

  display_name = "Failed Revision Rollout ${local.name}"
  combiner     = "OR"

  documentation {
    // variables reference: https://cloud.google.com/monitoring/alerts/doc-variables#doc-vars
    subject = "$${log.extracted_label.team}: Cloud Run service $${metric_or_resource.labels.service_name} failed to rollout"

    content = "$${metric_or_resource.labels.service_name} has failed to rollout a revision."
    links {
      display_name = "Logs Explorer"
      url          = "https://console.cloud.google.com/logs/query;query=${urlencode(local.bad_rollout_filter)}?project=${var.project_id}"
    }
  }

  conditions {
    display_name = "Failed Revision Rollout ${local.name}"

    condition_matched_log {
      filter = local.bad_rollout_filter

      label_extractors = {
        "service_name"  = "EXTRACT(resource.labels.service_name)"
        "revision_name" = "EXTRACT(resource.labels.revision_name)"
        "location"      = "EXTRACT(resource.labels.location)"
        "team"          = "EXTRACT(labels.squad)"
      }
    }
  }

  notification_channels = length(var.notification_channels) != 0 ? var.notification_channels : local.slack

  enabled = "true"
  project = var.project_id
}

locals {
  oom_filter = <<EOF
resource.type="cloud_run_revision" OR resource.type="cloud_run_job"
logName:"/logs/run.googleapis.com%2Fvarlog%2Fsystem" OR logName:"/logs/run.googleapis.com%2F%2Fvar%2Flog%2Fsystem"
textPayload:"Consider increasing the memory limit" OR textPayload:"Out-of-memory event detected in container"
${var.oom_filter}
${local.squad_log_filter}${local.service_log_filter}
EOF
}

resource "google_monitoring_alert_policy" "oom" {
  count = var.global_only_alerts ? 0 : 1

  severity = "ERROR"

  # In the absence of data, incident will auto-close after an hour
  alert_strategy {
    auto_close = "3600s"

    notification_rate_limit {
      period = "3600s" // re-alert once an hour if condition still valid.
    }
  }

  display_name = "OOM Alert ${local.name}"
  combiner     = "OR"

  documentation {
    // variables reference: https://cloud.google.com/monitoring/alerts/doc-variables#doc-vars
    subject = "$${log.extracted_label.team}: Cloud Run $${metric_or_resource.labels.service_name}$${metric_or_resource.labels.job_name} OOM"

    content = "$${metric_or_resource.labels.service_name}$${metric_or_resource.labels.job_name} has logged an OOM."
    links {
      display_name = "Logs Explorer"
      url          = "https://console.cloud.google.com/logs/query;query=${urlencode(local.oom_filter)}?project=${var.project_id}"
    }
  }

  conditions {
    display_name = "OOM Alert ${local.name}"

    condition_matched_log {
      filter = local.oom_filter

      label_extractors = {
        "service_name"  = "EXTRACT(resource.labels.service_name)"
        "revision_name" = "EXTRACT(resource.labels.revision_name)"
        "job_name"      = "EXTRACT(resource.labels.job_name)"
        "location"      = "EXTRACT(resource.labels.location)"
        "team"          = "EXTRACT(labels.squad)"
      }
    }
  }

  enabled = true

  notification_channels = length(var.notification_channels) != 0 ? var.notification_channels : local.slack
}

locals {
  signal_filter = <<EOT
resource.type="cloud_run_revision" OR resource.type="cloud_run_job"
logName="projects/${var.project_id}/logs/run.googleapis.com%2Fvarlog%2Fsystem"
severity=WARNING
textPayload=~"^Container terminated on signal [^01]+\.$"
${var.signal_filter}
-resource.labels.service_name:"-ing-vuln"
${local.squad_log_filter}${local.service_log_filter}
EOT
}

resource "google_monitoring_alert_policy" "signal" {
  count = var.global_only_alerts ? 0 : 1

  severity = "ERROR"

  # In the absence of data, incident will auto-close after an hour
  alert_strategy {
    auto_close = "3600s"

    notification_rate_limit {
      period = "3600s" // re-alert once an hour if condition still valid.
    }
  }

  display_name = "Signal Alert ${local.name}"
  combiner     = "OR"

  documentation {
    // variables reference: https://cloud.google.com/monitoring/alerts/doc-variables#doc-vars
    subject = "$${log.extracted_label.team}: Cloud Run $${metric_or_resource.labels.service_name}$${metric_or_resource.labels.job_name} Signal $${log.extracted_label.signal}"

    content = "$${metric_or_resource.labels.service_name}$${metric_or_resource.labels.job_name} has logged a termination signal."
    links {
      display_name = "Logs Explorer"
      url          = "https://console.cloud.google.com/logs/query;query=${urlencode(local.oom_filter)}?project=${var.project_id}"
    }
  }

  conditions {
    display_name = "Signal Alert ${local.name}"

    condition_matched_log {
      filter = local.signal_filter

      label_extractors = {
        "service_name"  = "EXTRACT(resource.labels.service_name)"
        "revision_name" = "EXTRACT(resource.labels.revision_name)"
        "job_name"      = "EXTRACT(resource.labels.job_name)"
        "location"      = "EXTRACT(resource.labels.location)"
        "signal"        = "REGEXP_EXTRACT(textPayload, \"^Container terminated on signal ([^01]+)\\.$\")"
        "team"          = "EXTRACT(labels.squad)"
      }
    }
  }

  enabled = true

  notification_channels = length(var.notification_channels) != 0 ? var.notification_channels : local.slack
}

locals {
  panic_filter = <<EOF
resource.type="cloud_run_revision" OR resource.type="cloud_run_job"
severity<=ERROR
textPayload=~"panic: .*" OR textPayload=~"runtime/panic"
-textPayload=~"^[{]"
${var.panic_filter}
${local.squad_log_filter}${local.service_log_filter}
EOF
}

resource "google_monitoring_alert_policy" "panic" {
  count = var.global_only_alerts ? 0 : 1

  severity = "ERROR"

  # In the absence of data, incident will auto-close after an hour
  alert_strategy {
    auto_close = "3600s"

    notification_rate_limit {
      period = "3600s" // re-alert hourly if condition still valid.
    }
  }

  display_name = "Panic log entry ${local.name}"
  combiner     = "OR"

  documentation {
    // variables reference: https://cloud.google.com/monitoring/alerts/doc-variables#doc-vars
    subject = "$${log.extracted_label.team}: Cloud Run $${metric_or_resource.labels.service_name}$${metric_or_resource.labels.job_name} Panic"

    content = "$${metric_or_resource.labels.service_name}$${metric_or_resource.labels.job_name} has logged a panic."
    links {
      display_name = "Logs Explorer"
      url          = "https://console.cloud.google.com/logs/query;query=${urlencode(local.panic_filter)}?project=${var.project_id}"
    }
  }

  conditions {
    display_name = "Panic log entry ${local.name}"

    condition_matched_log {
      filter = local.panic_filter

      label_extractors = {
        "revision_name" = "EXTRACT(resource.labels.revision_name)"
        "job_name"      = "EXTRACT(resource.labels.job_name)"
        "location"      = "EXTRACT(resource.labels.location)"
        "team"          = "EXTRACT(labels.squad)"
      }
    }
  }

  notification_channels = length(var.notification_channels) != 0 ? var.notification_channels : local.slack

  enabled = "true"
  project = var.project_id
}

locals {
  panic_stacktrace_filter = <<EOF
resource.type="cloud_run_revision" OR resource.type="cloud_run_job"
jsonPayload.stacktrace:"runtime.gopanic"
${local.squad_log_filter}${local.service_log_filter}
EOF
}

resource "google_monitoring_alert_policy" "panic-stacktrace" {
  count = var.global_only_alerts ? 0 : 1

  severity = "ERROR"

  # In the absence of data, incident will auto-close after an hour
  alert_strategy {
    auto_close = "3600s"

    notification_rate_limit {
      period = "3600s" // re-alert hourly if condition still valid.
    }
  }

  display_name = "Panic stacktrace log entry ${local.name}"
  combiner     = "OR"

  documentation {
    // variables reference: https://cloud.google.com/monitoring/alerts/doc-variables#doc-vars
    subject = "$${log.extracted_label.team}: Cloud Run $${metric_or_resource.labels.service_name}$${metric_or_resource.labels.job_name} Panic stacktrace"

    content = "$${metric_or_resource.labels.service_name}$${metric_or_resource.labels.job_name} has logged a panic stacktrace."
    links {
      display_name = "Logs Explorer"
      url          = "https://console.cloud.google.com/logs/query;query=${urlencode(local.panic_stacktrace_filter)}&project=${var.project_id}"
    }
  }

  conditions {
    display_name = "Panic stacktrace log entry ${local.name}"

    condition_matched_log {
      filter = local.panic_stacktrace_filter

      label_extractors = {
        "revision_name" = "EXTRACT(resource.labels.revision_name)"
        "job_name"      = "EXTRACT(resource.labels.job_name)"
        "location"      = "EXTRACT(resource.labels.location)"
        "team"          = "EXTRACT(labels.squad)"
      }
    }
  }

  notification_channels = length(var.notification_channels) != 0 ? var.notification_channels : local.slack

  enabled = "true"
  project = var.project_id
}

locals {
  fatal_filter = <<EOF
resource.type="cloud_run_revision" OR resource.type="cloud_run_job"
textPayload:"fatal error: "
-textPayload:"caught signal: terminated"
-textPayload=~"^[{]"
${local.squad_log_filter}${local.service_log_filter}
EOF
  # Exclude "caught signal: terminated" from watcher.go - this is expected behavior during graceful shutdown
  # Exclude text payloads that start with "{" (here and in panic_filter): a JSON log line
  # too long for Cloud Logging to parse lands as truncated text, and a "panic: " or
  # "fatal error: " it quotes, such as build output in an agent trace, is not a crash.
}

resource "google_monitoring_alert_policy" "fatal" {
  count = var.global_only_alerts ? 0 : 1

  severity = "ERROR"

  # In the absence of data, incident will auto-close after an hour
  alert_strategy {
    auto_close = "3600s"

    notification_rate_limit {
      period = "3600s" // re-alert hourly if condition still valid.
    }
  }

  display_name = "Fatal log entry ${local.name}"
  combiner     = "OR"

  documentation {
    // variables reference: https://cloud.google.com/monitoring/alerts/doc-variables#doc-vars
    subject = "$${log.extracted_label.team}: Cloud Run $${metric_or_resource.labels.service_name}$${metric_or_resource.labels.job_name} Fatal"

    content = "$${metric_or_resource.labels.service_name}$${metric_or_resource.labels.job_name} has logged a fatal error."
    links {
      display_name = "Logs Explorer"
      url          = "https://console.cloud.google.com/logs/query;query=${urlencode(local.fatal_filter)}&project=${var.project_id}"
    }
  }

  conditions {
    display_name = "Fatal log entry ${local.name}"

    condition_matched_log {
      filter = local.fatal_filter

      label_extractors = {
        "revision_name" = "EXTRACT(resource.labels.revision_name)"
        "job_name"      = "EXTRACT(resource.labels.job_name)"
        "location"      = "EXTRACT(resource.labels.location)"
        "team"          = "EXTRACT(labels.squad)"
      }
    }
  }

  notification_channels = length(var.notification_channels) != 0 ? var.notification_channels : local.slack

  enabled = "true"
  project = var.project_id
}

locals {
  # ignore exit 0 and 130-149 (used by build job failures)
  exit_filter = <<EOF
resource.type="cloud_run_revision"
textPayload:"Container called exit("
-textPayload="Container called exit(0)."
${local.squad_log_filter}${local.service_log_filter}
${var.exitcode_filter}
EOF
}

# Alert policy for non-zero exit code for cloud run jobs and services
resource "google_monitoring_alert_policy" "nonzero-exitcode-svc" {
  count = var.global_only_alerts ? 0 : 1

  severity = "ERROR"

  # In the absence of data, incident will auto-close after an hour
  alert_strategy {
    auto_close = "3600s"

    notification_rate_limit {
      period = "3600s" // re-alert hourly if condition still valid.
    }
  }

  display_name = "Non-zero exit code cloud run service log entry ${local.name}"
  combiner     = "OR"

  documentation {
    // variables reference: https://cloud.google.com/monitoring/alerts/doc-variables#doc-vars
    subject = "$${log.extracted_label.team}: Cloud Run Service $${metric_or_resource.labels.service_name} exitcode $${log.extracted_label.exit_code}"

    content = "$${metric_or_resource.labels.service_name} service has logged a non-zero exitcode."
    links {
      display_name = "Logs Explorer"
      url          = "https://console.cloud.google.com/logs/query;query=${urlencode(local.exit_filter)}&project=${var.project_id}"
    }
  }

  conditions {
    display_name = "Non-zero exit code cloud run service log entry ${local.name}"

    condition_matched_log {
      filter = local.exit_filter

      label_extractors = {
        "revision_name" = "EXTRACT(resource.labels.revision_name)"
        "location"      = "EXTRACT(resource.labels.location)"
        "team"          = "EXTRACT(labels.squad)"
        "exit_code"     = "REGEXP_EXTRACT(textPayload, \"^Container called exit\\\\(([0-9]+)\\\\)\\\\.$\")"
      }
    }
  }

  notification_channels = length(var.notification_channels) != 0 ? var.notification_channels : local.slack

  enabled = "true"
  project = var.project_id
}

locals {
  job_exitcode_filter = <<EOF
resource.type="cloud_run_job"
log_name="projects/${var.project_id}/logs/cloudaudit.googleapis.com%2Fsystem_event"
protoPayload.response.spec.template.spec.maxRetries!="0"
-protoPayload.status.code="0"
${local.squad_proto_log_filter}${local.service_log_filter}
${var.job_exitcode_filter}
EOF
}

resource "google_monitoring_alert_policy" "nonzero-exitcode-job" {
  count = var.global_only_alerts ? 0 : 1

  severity = "ERROR"

  # In the absence of data, incident will auto-close after an hour
  alert_strategy {
    auto_close = "3600s"

    notification_rate_limit {
      period = "3600s" // re-alert hourly if condition still valid.
    }
  }

  display_name = "Non-zero exit code for cloud run job log entry ${local.name}"
  combiner     = "OR"

  documentation {
    // variables reference: https://cloud.google.com/monitoring/alerts/doc-variables#doc-vars
    subject = "$${log.extracted_label.team}: Cloud Run Job $${metric_or_resource.labels.job_name} has failed"

    content = join("\n\n", compact([
      "$${metric_or_resource.labels.job_name} job has failed.",
      var.job_exitcode_documentation,
    ]))
    links {
      display_name = "Logs Explorer"
      url          = "https://console.cloud.google.com/logs/query;query=${urlencode(local.job_exitcode_filter)}&project=${var.project_id}"
    }
  }

  conditions {
    display_name = "Non-zero exit code cloud run job with log entry ${local.name}"

    condition_matched_log {
      filter = local.job_exitcode_filter

      label_extractors = {
        "revision_name" = "EXTRACT(labels.\"run.googleapis.com/execution_name\")"
        "job_name"      = "EXTRACT(resource.labels.job_name)"
        "location"      = "EXTRACT(resource.labels.location)"
        "team"          = "EXTRACT(protoPayload.response.metadata.labels.squad)"
        "exit_code"     = "EXTRACT(protoPayload.status.code)"
      }
    }
  }

  notification_channels = length(var.notification_channels) != 0 ? var.notification_channels : local.slack

  enabled = "true"
  project = var.project_id
}

locals {
  promql_squad_filter = var.team == "" ? "" : ", team=\"${var.team}\""
}

resource "google_monitoring_alert_policy" "service_failure_rate_non_eventing" {
  count = var.global_only_alerts ? 0 : 1

  severity = "WARNING"

  # In the absence of data, incident will auto-close after an hour
  alert_strategy {
    auto_close = "3600s"
  }

  combiner = "OR"

  conditions {
    condition_prometheus_query_language {
      duration            = "${var.failure_rate_duration}s"
      evaluation_interval = "60s"

      // Using custom prometheus metric to avoid counting failed health check non-503 5xx, should be a separate alert
      // First part of the query calculates the error rate (non-503 5xx / all) and the rate should be greater than var.failure_rate_ratio_threshold
      // Second part ensures services has non-zero traffic over last 5 min.
      query = <<EOT
        (sum by (team, service_name)
           (rate(http_request_status_total{service_name!~"${join("|", var.failure_rate_exclude_services)}", code=~"5..", code!="503", ce_type!~"dev.chainguard.*"${local.promql_squad_filter}${local.promql_service_filter}}[2m]))
         /
         sum by (team, service_name)
           (rate(http_request_status_total{service_name!~"${join("|", var.failure_rate_exclude_services)}", ce_type!~"dev.chainguard.*"${local.promql_squad_filter}${local.promql_service_filter}}[2m]))
        ) > ${var.failure_rate_ratio_threshold}
        and
        sum by (team, service_name)
          (rate(http_request_status_total{service_name!~"${join("|", var.failure_rate_exclude_services)}", ce_type!~"dev.chainguard.*"${local.promql_squad_filter}${local.promql_service_filter}}[5m]))
        > 0.0001
      EOT
    }

    display_name = "cloudrun service non-503 5xx failure rate above ${var.failure_rate_ratio_threshold} ${local.name}"
  }

  display_name = "cloudrun service non-503 5xx failure rate above ${var.failure_rate_ratio_threshold} ${local.name}"

  documentation {
    // variables reference: https://cloud.google.com/monitoring/alerts/doc-variables#doc-vars
    subject = "$${metric.label.team}: Cloud Run service $${metric_or_resource.labels.service_name} had non-503 5xx error rate above ${var.failure_rate_ratio_threshold} for ${var.failure_rate_duration}s"

    content = <<-EOT
    Please consult the playbook entry [here](https://wiki.inky.wtf/docs/teams/engineering/enforce/playbooks/5xx/) for troubleshooting information.
    EOT
  }

  notification_channels = length(var.notification_channels) != 0 ? var.notification_channels : local.oncall

  enabled = "true"
  project = var.project_id
}

resource "google_monitoring_alert_policy" "service_503_failure_rate_non_eventing" {
  count = var.global_only_alerts ? 0 : 1

  severity = "WARNING"

  # In the absence of data, incident will auto-close after an hour
  alert_strategy {
    auto_close = "3600s"
  }

  combiner = "OR"

  conditions {
    condition_prometheus_query_language {
      duration            = "${var.failure_rate_duration}s"
      evaluation_interval = "60s"

      // Using custom prometheus metric to avoid counting failed health check 503, should be a separate alert
      // First part of the query calculates the error rate (503 / all) and the rate should be greater than var.failure_rate_ratio_threshold
      // Second part ensures services has non-zero traffic over last 5 min.
      query = <<EOT
        (sum by (team, service_name)
           (rate(http_request_status_total{service_name!~"${join("|", var.failure_rate_exclude_services)}", code="503", ce_type!~"dev.chainguard.*"${local.promql_squad_filter}${local.promql_service_filter}}[2m]))
         /
         sum by (team, service_name)
           (rate(http_request_status_total{service_name!~"${join("|", var.failure_rate_exclude_services)}", ce_type!~"dev.chainguard.*"${local.promql_squad_filter}${local.promql_service_filter}}[2m]))
        ) > ${var.failure_rate_ratio_threshold}
        and
        sum by (team, service_name)
          (rate(http_request_status_total{service_name!~"${join("|", var.failure_rate_exclude_services)}", ce_type!~"dev.chainguard.*"${local.promql_squad_filter}${local.promql_service_filter}}[5m]))
        > 0.0001
      EOT
    }

    display_name = "cloudrun service 503 failure rate above ${var.failure_rate_ratio_threshold} ${local.name}"
  }

  display_name = "cloudrun service 503 failure rate above ${var.failure_rate_ratio_threshold} ${local.name}"

  documentation {
    // variables reference: https://cloud.google.com/monitoring/alerts/doc-variables#doc-vars
    subject = "$${metric.label.team}: Cloud Run service $${metric_or_resource.labels.service_name} had 503 error rate above ${var.failure_rate_ratio_threshold} for ${var.failure_rate_duration}s"

    content = <<-EOT
    Please consult the playbook entry [here](https://wiki.inky.wtf/docs/teams/engineering/enforce/playbooks/5xx/) for troubleshooting information.
    EOT
  }

  notification_channels = length(var.notification_channels) != 0 ? var.notification_channels : local.slack

  enabled = "true"
  project = var.project_id
}

resource "google_monitoring_alert_policy" "service_failure_rate_eventing" {
  count = var.global_only_alerts ? 0 : 1

  severity = "WARNING"

  # In the absence of data, incident will auto-close after an hour
  alert_strategy {
    auto_close = "3600s"
  }

  combiner = "OR"

  conditions {
    condition_prometheus_query_language {
      duration            = "${var.failure_rate_duration}s"
      evaluation_interval = "60s"

      // Using custom prometheus metric to avoid counting failed health check 5xx, should be a separate alert
      // First part of the query calculates the error rate (5xx / all) and the rate should be greater than var.failure_rate_ratio_threshold
      // Second part ensures services has non-zero traffic over last 5 min.
      query = <<EOT
        (sum by (team, service_name)
           (rate(http_request_status_total{service_name!~"${join("|", var.failure_rate_exclude_services)}", code=~"5..", ce_type=~"dev.chainguard.*"${local.promql_squad_filter}${local.promql_service_filter}}[2m]))
         /
         sum by (team, service_name)
           (rate(http_request_status_total{service_name!~"${join("|", var.failure_rate_exclude_services)}", ce_type=~"dev.chainguard.*"${local.promql_squad_filter}${local.promql_service_filter}}[2m]))
        ) > ${var.failure_rate_ratio_threshold}
        and
        sum by (team, service_name)
          (rate(http_request_status_total{service_name!~"${join("|", var.failure_rate_exclude_services)}", ce_type=~"dev.chainguard.*"${local.promql_squad_filter}${local.promql_service_filter}}[5m]))
        > 0.0001
      EOT
    }

    display_name = "eventing services 5xx failure rate above ${var.failure_rate_ratio_threshold} ${local.name}"
  }

  display_name = "eventing services 5xx failure rate above ${var.failure_rate_ratio_threshold} ${local.name}"

  documentation {
    // variables reference: https://cloud.google.com/monitoring/alerts/doc-variables#doc-vars
    subject = "$${metric.label.team}: Eventing service $${metric_or_resource.labels.service_name} had 5xx error rate above ${var.failure_rate_ratio_threshold} for ${var.failure_rate_duration}s"

    content = <<-EOT
    Please consult the playbook entry [here](https://wiki.inky.wtf/docs/teams/engineering/enforce/playbooks/5xx/) for troubleshooting information.
    EOT

    links {
      display_name = "Playbook"
      url          = "https://wiki.inky.wtf/docs/teams/engineering/enforce/playbooks/5xx/"
    }
  }

  notification_channels = length(var.notification_channels) != 0 ? var.notification_channels : local.slack

  enabled = "true"
  project = var.project_id
}

resource "google_monitoring_alert_policy" "grpc_service_failure_rate" {
  count = var.global_only_alerts ? 0 : 1

  severity = "WARNING"

  # In the absence of data, incident will auto-close after an hour
  alert_strategy {
    auto_close = "3600s"
  }

  combiner = "OR"

  conditions {
    condition_prometheus_query_language {
      duration            = "${var.failure_rate_duration}s"
      evaluation_interval = "60s"

      // First part of the query calculates the error rate (non-ok grpc codes / all) and the rate should be greater than var.failure_rate_ratio_threshold
      // Second part ensures services has non-zero traffic over last 5 min.
      query = <<EOT
        (sum by (team, job)
           (rate(grpc_server_handled_total{job!~"${join("|", var.grpc_failure_rate_exclude_services)}", grpc_code!~"${join("|", var.grpc_non_error_codes)}"${local.promql_squad_filter}${local.promql_service_filter}}[2m]))
         /
         sum by (team, job)
           (rate(grpc_server_handled_total{job!~"${join("|", var.grpc_failure_rate_exclude_services)}"${local.promql_squad_filter}${local.promql_service_filter}}[2m]))
        ) > ${var.failure_rate_ratio_threshold}
        and
        sum by (team, job)
          (rate(grpc_server_handled_total{job!~"${join("|", var.grpc_failure_rate_exclude_services)}"${local.promql_squad_filter}${local.promql_service_filter}}[5m]))
        > 0.0001
      EOT
    }

    display_name = "grpc failure rate above ${var.failure_rate_ratio_threshold} ${local.name}"
  }

  display_name = "grpc failure rate above ${var.failure_rate_ratio_threshold} ${local.name}"

  documentation {
    // variables reference: https://cloud.google.com/monitoring/alerts/doc-variables#doc-vars
    subject = "$${metric.label.team}: $${resource.label.job} had grpc failure rate above ${var.failure_rate_ratio_threshold} for ${var.failure_rate_duration}s"

    content = <<-EOT
    Please consult the playbook entry [here](https://wiki.inky.wtf/docs/teams/engineering/enforce/playbooks/5xx/) for troubleshooting information.
    EOT

    links {
      display_name = "Playbook"
      url          = "https://wiki.inky.wtf/docs/teams/engineering/enforce/playbooks/5xx/"
    }
  }

  notification_channels = length(var.notification_channels) != 0 ? var.notification_channels : local.slack

  enabled = "true"
  project = var.project_id
}

resource "google_logging_metric" "cloud-run-scaling-failure" {
  count = var.team == "" ? 1 : 0

  name   = "cloud_run_scaling_failure"
  filter = <<EOT
        resource.type="cloud_run_revision"
        logName="projects/${var.project_id}/logs/run.googleapis.com%2Frequests"
        severity=ERROR
        textPayload:"The request was aborted because there was no available instance."
      EOT
  metric_descriptor {
    metric_kind = "DELTA"
    value_type  = "INT64"
    labels {
      key         = "location"
      value_type  = "STRING"
      description = "location of service."
    }
    labels {
      key         = "service_name"
      value_type  = "STRING"
      description = "name of service."
    }
    labels {
      key         = "team"
      value_type  = "STRING"
      description = "team associated with service"
    }
  }

  label_extractors = {
    "location"     = "EXTRACT(resource.labels.location)"
    "service_name" = "EXTRACT(resource.labels.service_name)"
    "team"         = "EXTRACT(labels.squad)"
  }
}

locals {
  scaling_failure_filter = <<EOT
        resource.type="cloud_run_revision"
        logName="projects/${var.project_id}/logs/run.googleapis.com%2Frequests"
        severity=ERROR
        textPayload:"The request was aborted because there was no available instance."
        ${var.scaling_issue_filter}
        ${local.squad_log_filter}${local.service_log_filter}
      EOT
}

resource "google_monitoring_alert_policy" "cloud-run-scaling-failure" {
  count = var.global_only_alerts ? 0 : 1

  severity = "WARNING"

  # In the absence of data, incident will auto-close after an hour
  alert_strategy {
    auto_close = "3600s"

    notification_rate_limit {
      period = "3600s" // re-alert hourly if condition still valid.
    }
  }

  display_name = "Cloud Run scaling issue ${local.name}"
  combiner     = "OR"

  documentation {
    // variables reference: https://cloud.google.com/monitoring/alerts/doc-variables#doc-vars
    subject = "$${log.extracted_label.team}: Cloud Run $${metric_or_resource.labels.service_name} had no instance available"

    content = <<-EOT
    Cloud Run aborted requests to $${metric_or_resource.labels.service_name} because no instance was free to serve them: the service was at its maximum instance count, or new instances were not starting fast enough for the load. The callers received 429 or 500 responses for those requests, so this is user-visible for a serving service and a backlog for an event-driven one.

    **What to check**
    1. How many requests were aborted and when: [Logs Explorer](https://console.cloud.google.com/logs/query;query=${urlencode(local.scaling_failure_filter)}?project=${var.project_id}).
    2. The service's instance count against its limit, and its startup latency, on the Metrics tab of the service in the [Cloud Run console](https://console.cloud.google.com/run?project=${var.project_id}).
    3. Whether a revision rolled out shortly before the alert: a slow or failing startup starves the service of instances under the same traffic.

    Likely causes: a traffic spike above the service's max instances, a revision with a slow cold start, or a slow dependency holding requests open so every instance fills. Raise max instances or set a minimum in the service's Terraform, or roll back a slow revision; otherwise escalate to the owning team in the channel this alert posted to.
    EOT

    links {
      display_name = "Logs Explorer"
      url          = "https://console.cloud.google.com/logs/query;query=${urlencode(local.scaling_failure_filter)}?project=${var.project_id}"
    }
    links {
      display_name = "Cloud Run services"
      url          = "https://console.cloud.google.com/run?project=${var.project_id}"
    }
  }

  conditions {
    display_name = "Cloud Run scaling issue ${local.name}"

    condition_matched_log {
      filter = local.scaling_failure_filter

      label_extractors = {
        "service_name"  = "EXTRACT(resource.labels.service_name)"
        "revision_name" = "EXTRACT(resource.labels.revision_name)"
        "location"      = "EXTRACT(resource.labels.location)"
        "team"          = "EXTRACT(labels.squad)"
      }
    }
  }

  notification_channels = length(var.notification_channels) != 0 ? var.notification_channels : local.slack

  enabled = var.enable_scaling_alerts
  project = var.project_id
}

resource "google_logging_metric" "cloud-run-failed-req" {
  count = var.team == "" ? 1 : 0

  name   = "cloud_run_failed_req"
  filter = <<EOT
        resource.type="cloud_run_revision"
        logName="projects/${var.project_id}/logs/run.googleapis.com%2Frequests"
        severity=ERROR
        textPayload:"The request failed because either the HTTP response was malformed or connection to the instance had an error."
      EOT
  metric_descriptor {
    metric_kind = "DELTA"
    value_type  = "INT64"
    labels {
      key         = "location"
      value_type  = "STRING"
      description = "location of service."
    }
    labels {
      key         = "service_name"
      value_type  = "STRING"
      description = "name of service."
    }
    labels {
      key         = "team"
      value_type  = "STRING"
      description = "team associated with service"
    }
  }

  label_extractors = {
    "location"     = "EXTRACT(resource.labels.location)"
    "service_name" = "EXTRACT(resource.labels.service_name)"
    "team"         = "EXTRACT(labels.squad)"
  }
}

locals {
  failed_request_filter = <<EOT
        resource.type="cloud_run_revision"
        logName="projects/${var.project_id}/logs/run.googleapis.com%2Frequests"
        severity=ERROR
        textPayload:"The request failed because either the HTTP response was malformed or connection to the instance had an error."
        ${var.failed_req_filter}
        ${local.squad_log_filter}${local.service_log_filter}
      EOT
  // The service's own log lines around the failure, without the request log
  // the alert matched on.
  failed_request_app_logs_filter = <<EOT
        resource.type="cloud_run_revision"
        severity>=ERROR
        NOT log_id("run.googleapis.com/requests")
        ${local.squad_log_filter}${local.service_log_filter}
      EOT
}

resource "google_monitoring_alert_policy" "cloud-run-failed-req" {
  # In the absence of data, incident will auto-close after an hour
  alert_strategy {
    auto_close = "3600s"

    notification_rate_limit {
      period = "3600s" // re-alert hourly if condition still valid.
    }
  }

  display_name = "Cloud Run failed request ${local.name}"
  combiner     = "OR"

  severity = "WARNING"

  documentation {
    // variables reference: https://cloud.google.com/monitoring/alerts/doc-variables#doc-vars
    subject = "$${log.extracted_label.team}: Cloud Run $${metric_or_resource.labels.service_name} dropped a request mid-flight"

    content = <<-EOT
    Cloud Run could not relay a response from $${metric_or_resource.labels.service_name}: the container closed the connection or wrote a malformed response, which is what the request log records when an instance crashes, is killed for exceeding its memory limit, or hits the request timeout while still writing. The caller received a 5xx for that request.

    **What to check**
    1. The failed requests, their revision and when they clustered: [Logs Explorer](https://console.cloud.google.com/logs/query;query=${urlencode(local.failed_request_filter)}?project=${var.project_id}).
    2. The service's own error logs at the same time, for a crash, panic or out-of-memory kill: [Logs Explorer](https://console.cloud.google.com/logs/query;query=${urlencode(local.failed_request_app_logs_filter)}?project=${var.project_id}).
    3. Whether the OOM, Signal or Panic alert for this team fired for the same service, which names the cause directly.

    Likely causes: a container crash under load, a memory limit too low for the request, or a handler still writing after the request timeout. Fix the crash, or raise the memory limit or timeout in the service's Terraform; otherwise escalate to the owning team in the channel this alert posted to.
    EOT

    links {
      display_name = "Logs Explorer"
      url          = "https://console.cloud.google.com/logs/query;query=${urlencode(local.failed_request_filter)}?project=${var.project_id}"
    }
    links {
      display_name = "Service error logs"
      url          = "https://console.cloud.google.com/logs/query;query=${urlencode(local.failed_request_app_logs_filter)}?project=${var.project_id}"
    }
  }

  conditions {
    display_name = "Cloud Run failed request ${local.name}"

    condition_matched_log {
      filter = local.failed_request_filter

      label_extractors = {
        "service_name"  = "EXTRACT(resource.labels.service_name)"
        "revision_name" = "EXTRACT(resource.labels.revision_name)"
        "location"      = "EXTRACT(resource.labels.location)"
        "team"          = "EXTRACT(labels.squad)"
      }
    }
  }

  notification_channels = length(var.notification_channels) != 0 ? var.notification_channels : local.slack

  enabled = var.enable_scaling_alerts
  project = var.project_id
}

resource "google_monitoring_alert_policy" "pubsub_dead_letter_queue_messages" {
  count = var.global_only_alerts ? 0 : 1

  severity = "WARNING"

  alert_strategy {
    auto_close = "3600s" // 1 hour
  }

  combiner = "OR"

  conditions {
    condition_threshold {
      aggregations {
        alignment_period   = "600s"
        per_series_aligner = "ALIGN_MAX"
      }

      comparison = "COMPARISON_GT"
      duration   = var.dlq_alert_duration
      filter     = <<EOT
        metric.type="pubsub.googleapis.com/topic/send_request_count"
        resource.type="pubsub_topic"
        metadata.system_labels."name"=monitoring.regex.full_match(".*-dlq-.*")
        ${var.dlq_filter}
        ${local.squad_metric_user_label_filter}${local.dlq_service_filter}
      EOT

      trigger {
        count = "1"
      }

      threshold_value = var.dlq_alert_threshold
    }

    display_name = "Dead-letter queue messages above ${var.dlq_alert_threshold}"
  }
  display_name = "Dead-letter queue messages above ${var.dlq_alert_threshold}"

  documentation {
    // variables reference: https://cloud.google.com/monitoring/alerts/doc-variables#doc-vars
    subject = "$${metadata.user_labels.team}: PubSub DLQ: $${resource.label.topic_id}"
    content = "$${metadata.user_labels.team}: PubSub DLQ: $${resource.label.topic_id}"
  }

  notification_channels = length(var.notification_channels) != 0 ? var.notification_channels : local.slack

  enabled = "true"
  project = var.project_id
}

resource "google_monitoring_alert_policy" "cloudrun_timeout" {
  count = var.global_only_alerts ? 0 : 1

  severity = "WARNING"

  # In the absence of data, incident will auto-close after an hour
  alert_strategy {
    auto_close = "3600s"

    notification_rate_limit {
      period = "3600s" // re-alert once an hour if condition still valid.
    }
  }

  display_name = "Timeout Alert ${local.name}"
  combiner     = "OR"

  conditions {
    display_name = "Timeout Alert ${local.name}"

    condition_matched_log {
      filter = <<EOT
        logName="projects/${var.project_id}/logs/run.googleapis.com%2Frequests"
        severity=ERROR
        textPayload="The request has been terminated because it has reached the maximum request timeout. To change this limit, see https://cloud.google.com/run/docs/configuring/request-timeout"
        ${var.timeout_filter}
        ${local.squad_log_filter}${local.service_log_filter}
        -resource.labels.service_name:"-ing-vuln"
      EOT

      label_extractors = {
        "service_name"  = "EXTRACT(resource.labels.service_name)"
        "revision_name" = "EXTRACT(resource.labels.revision_name)"
        "job_name"      = "EXTRACT(resource.labels.job_name)"
        "location"      = "EXTRACT(resource.labels.location)"
        "team"          = "EXTRACT(labels.squad)"
      }
    }
  }

  documentation {
    // variables reference: https://cloud.google.com/monitoring/alerts/doc-variables#doc-vars
    subject = "$${log.extracted_label.team}: Cloud Run service $${metric_or_resource.labels.service_name} request timed out"
    content = "$${log.extracted_label.team}: Cloud Run service $${metric_or_resource.labels.service_name} request timed out"
  }

  enabled = false

  notification_channels = length(var.notification_channels) != 0 ? var.notification_channels : local.slack
}

resource "google_logging_metric" "cloudrun_timeout" {
  count = var.team == "" ? 1 : 0

  name   = "cloudrun_timeout"
  filter = <<EOT
    resource.type="cloud_run_revision"
    logName="projects/${var.project_id}/logs/run.googleapis.com%2Frequests"
    severity=ERROR
    textPayload="The request has been terminated because it has reached the maximum request timeout. To change this limit, see https://cloud.google.com/run/docs/configuring/request-timeout"
  EOT
  metric_descriptor {
    metric_kind = "DELTA"
    value_type  = "INT64"
    labels {
      key         = "location"
      value_type  = "STRING"
      description = "location of service."
    }
    labels {
      key         = "service_name"
      value_type  = "STRING"
      description = "name of service."
    }
    labels {
      key         = "team"
      value_type  = "STRING"
      description = "team associated with service"
    }
  }

  label_extractors = {
    "location"     = "EXTRACT(resource.labels.location)"
    "service_name" = "EXTRACT(resource.labels.service_name)"
    "team"         = "EXTRACT(labels.squad)"
  }
}

resource "google_logging_metric" "dockerhub_ratelimit" {
  count = var.team == "" ? 1 : 0

  name   = "dockerhub_ratelimit"
  filter = <<EOT
    (resource.type="cloud_run_job" OR resource.type="cloud_run_revision")
    logName="projects/${var.project_id}/logs/run.googleapis.com%2Fstderr"
    severity>=WARNING
    textPayload:"You have reached your pull rate limit. You may increase the limit by authenticating and upgrading: https://www.docker.com/increase-rate-limit"
  EOT
  metric_descriptor {
    metric_kind = "DELTA"
    value_type  = "INT64"
    labels {
      key         = "location"
      value_type  = "STRING"
      description = "location of service."
    }
    labels {
      key         = "service_name"
      value_type  = "STRING"
      description = "name of service."
    }
    labels {
      key         = "job_name"
      value_type  = "STRING"
      description = "name of job."
    }
    labels {
      key         = "team"
      value_type  = "STRING"
      description = "team associated with service"
    }
  }

  label_extractors = {
    "location"     = "EXTRACT(resource.labels.location)"
    "service_name" = "EXTRACT(resource.labels.service_name)"
    "job_name"     = "EXTRACT(resource.labels.job_name)"
    "team"         = "EXTRACT(labels.squad)"
  }
}

resource "google_logging_metric" "github_ratelimit" {
  count = var.team == "" ? 1 : 0

  name   = "github_ratelimit"
  filter = <<EOT
    (resource.type="cloud_run_job" OR resource.type="cloud_run_revision")
    logName="projects/${var.project_id}/logs/run.googleapis.com%2Fstderr"
    severity>=WARNING
    textPayload:"You have exceeded a secondary rate limit and have been temporarily blocked from content creation"
  EOT
  metric_descriptor {
    metric_kind = "DELTA"
    value_type  = "INT64"
    labels {
      key         = "location"
      value_type  = "STRING"
      description = "location of service."
    }
    labels {
      key         = "service_name"
      value_type  = "STRING"
      description = "name of service."
    }
    labels {
      key         = "job_name"
      value_type  = "STRING"
      description = "name of job."
    }
    labels {
      key         = "team"
      value_type  = "STRING"
      description = "team associated with service"
    }
  }

  label_extractors = {
    "location"     = "EXTRACT(resource.labels.location)"
    "service_name" = "EXTRACT(resource.labels.service_name)"
    "job_name"     = "EXTRACT(resource.labels.job_name)"
    "team"         = "EXTRACT(labels.squad)"
  }
}

resource "google_logging_metric" "r2_same_ratelimit" {
  count = var.team == "" ? 1 : 0

  name   = "r2_same_ratelimit"
  filter = <<EOT
    (resource.type="cloud_run_job" OR resource.type="cloud_run_revision")
    logName="projects/${var.project_id}/logs/run.googleapis.com%2Fstderr"
    severity>=WARNING
    textPayload:"Reduce your concurrent request rate for the same object"
  EOT
  metric_descriptor {
    metric_kind = "DELTA"
    value_type  = "INT64"
    labels {
      key         = "location"
      value_type  = "STRING"
      description = "location of service."
    }
    labels {
      key         = "service_name"
      value_type  = "STRING"
      description = "name of service."
    }
    labels {
      key         = "job_name"
      value_type  = "STRING"
      description = "name of job."
    }
    labels {
      key         = "team"
      value_type  = "STRING"
      description = "team associated with service"
    }
  }

  label_extractors = {
    "location"     = "EXTRACT(resource.labels.location)"
    "service_name" = "EXTRACT(resource.labels.service_name)"
    "job_name"     = "EXTRACT(resource.labels.job_name)"
    "team"         = "EXTRACT(labels.squad)"
  }
}

locals {
  pinned_filter = <<EOF
resource.type="cloud_run_revision"
severity=INFO
logName="projects/${var.project_id}/logs/cloudaudit.googleapis.com%2Fsystem_event"
protoPayload.methodName="/Services.UpdateService"
protoPayload.resourceName:"namespaces/${var.project_id}/services/"
-protoPayload.response.spec.traffic.latestRevision="true"
-protoPayload.response.status.traffic.latestRevision="true"
${local.squad_proto_log_filter}${local.service_log_filter}
EOF
}

resource "google_monitoring_alert_policy" "pinned" {
  count = var.global_only_alerts ? 0 : 1

  severity = "ERROR"

  # In the absence of data, incident will auto-close after an hour
  alert_strategy {
    auto_close = "3600s"

    notification_rate_limit {
      period = "3600s" // re-alert hourly if condition still valid.
    }
  }

  display_name = "Pinned log entry ${local.name}"
  combiner     = "OR"

  documentation {
    // variables reference: https://cloud.google.com/monitoring/alerts/doc-variables#doc-vars
    subject = "$${log.extracted_label.team}: Cloud Run service $${metric_or_resource.labels.service_name} revision pinned to non-latest"

    content = "$${metric_or_resource.labels.service_name} has logged a pinned."
    links {
      display_name = "Logs Explorer"
      url          = "https://console.cloud.google.com/logs/query;query=${urlencode(local.pinned_filter)}?project=${var.project_id}"
    }
  }

  conditions {
    display_name = "Pinned log entry ${local.name}"

    condition_matched_log {
      filter = local.pinned_filter

      label_extractors = {
        "service_name" = "EXTRACT(resource.labels.service_name)"
        "location"     = "EXTRACT(resource.labels.location)"
        "team"         = "EXTRACT(protoPayload.response.metadata.labels.squad)"
      }
    }
  }

  notification_channels = length(var.notification_channels) != 0 ? var.notification_channels : local.slack

  enabled = "true"
  project = var.project_id
}

resource "google_monitoring_alert_policy" "http_error_rate" {
  count = var.global_only_alerts ? 0 : 1

  severity = "WARNING"

  alert_strategy {
    auto_close = "3600s" // 1 hour
  }

  combiner = "OR"

  conditions {
    condition_threshold {
      aggregations {
        alignment_period     = "60s"
        cross_series_reducer = "REDUCE_MEAN"
        per_series_aligner   = "ALIGN_RATE"
        group_by_fields = [
          "metric.label.\"team\"",
          "resource.label.\"job\"",
        ]
      }

      comparison = "COMPARISON_GT"
      duration   = "300s"
      # ignore registry service - valid 4xx use cases
      # ignore prober - handled by prober alerts
      # ignore 2xx and 3xx, only care 4xx and 5xx
      filter = <<EOT
        resource.type = "prometheus_target"
        metric.type = "prometheus.googleapis.com/http_request_status_total/counter"
        metric.labels.service_name != monitoring.regex.full_match(".*-registry")
        metric.labels.service_name != monitoring.regex.full_match("prb-.*")
        metric.labels.code != monitoring.regex.full_match("[23]..")
        ${local.http_error_exclude_filter}
        ${local.squad_metric_filter}${local.service_metric_filter}
      EOT

      evaluation_missing_data = "EVALUATION_MISSING_DATA_INACTIVE"

      trigger {
        count = "1"
      }

      threshold_value = var.http_error_threshold
    }

    display_name = "http error rate ${local.name}"
  }

  // For each service with method+status exclusions, generate two conditions:
  // 1. Errors on methods other than the METHOD(s) for the service
  // 2. METHOD(s) errors excluding the specific CODE(s) for the service
  dynamic "conditions" {
    for_each = local.http_error_method_status_exclusions
    content {
      condition_threshold {
        aggregations {
          alignment_period     = "60s"
          cross_series_reducer = "REDUCE_MEAN"
          per_series_aligner   = "ALIGN_RATE"
          group_by_fields = [
            "metric.label.\"team\"",
            "resource.label.\"job\"",
          ]
        }

        comparison = "COMPARISON_GT"
        duration   = "300s"
        filter     = <<EOT
          resource.type = "prometheus_target"
          metric.type = "prometheus.googleapis.com/http_request_status_total/counter"
          metric.labels.service_name = monitoring.regex.full_match("${conditions.key}")
          metric.labels.method != ${local.http_error_method_matches[conditions.key]}
          metric.labels.code != monitoring.regex.full_match("[23]..")
          ${local.squad_metric_filter}${local.service_metric_filter}
        EOT

        evaluation_missing_data = "EVALUATION_MISSING_DATA_INACTIVE"

        trigger {
          count = "1"
        }

        threshold_value = var.http_error_threshold
      }

      display_name = "${conditions.key} http error rate (non-${length(conditions.value.methods) == 1 ? conditions.value.methods[0] : "(${join("|", conditions.value.methods)})"})"
    }
  }

  dynamic "conditions" {
    for_each = local.http_error_method_status_exclusions
    content {
      condition_threshold {
        aggregations {
          alignment_period     = "60s"
          cross_series_reducer = "REDUCE_MEAN"
          per_series_aligner   = "ALIGN_RATE"
          # REDUCE_MEAN divides by the number of series matched, so several
          # methods in one group would dilute each other's error rate; each
          # method keeps its own mean, as a single-method entry has.
          group_by_fields = concat([
            "metric.label.\"team\"",
            "resource.label.\"job\"",
          ], length(conditions.value.methods) > 1 ? ["metric.label.\"method\""] : [])
        }

        comparison = "COMPARISON_GT"
        duration   = "300s"
        filter     = <<EOT
          resource.type = "prometheus_target"
          metric.type = "prometheus.googleapis.com/http_request_status_total/counter"
          metric.labels.service_name = monitoring.regex.full_match("${conditions.key}")
          metric.labels.method = ${local.http_error_method_matches[conditions.key]}
          metric.labels.code != monitoring.regex.full_match("[23]..")
          metric.labels.code != monitoring.regex.full_match("${join("|", conditions.value.codes)}")
          ${local.squad_metric_filter}${local.service_metric_filter}
        EOT

        evaluation_missing_data = "EVALUATION_MISSING_DATA_INACTIVE"

        trigger {
          count = "1"
        }

        threshold_value = var.http_error_threshold
      }

      display_name = "${conditions.key} http error rate (${join("|", conditions.value.methods)}, non-${join(",", conditions.value.codes)})"
    }
  }

  display_name = "http error rate ${local.name}"

  documentation {
    // variables reference: https://cloud.google.com/monitoring/alerts/doc-variables#doc-vars
    subject = "$${metric.label.team}: Cloud Run service $${metric_or_resource.labels.job}: HTTP error rate above ${var.http_error_threshold}"
    content = join("\n\n", compact([
      "$${metric.label.team}: Cloud Run service $${metric_or_resource.labels.job}: HTTP error rate above ${var.http_error_threshold}",
      var.http_error_documentation,
    ]))
  }

  notification_channels = length(var.notification_channels) != 0 ? var.notification_channels : local.slack

  enabled = "true"
  project = var.project_id
}

resource "google_monitoring_alert_policy" "grpc_error_rate" {
  count = var.global_only_alerts ? 0 : 1

  severity = "WARNING"

  alert_strategy {
    auto_close = "3600s" // 1 hour
  }

  combiner = "OR"

  conditions {
    condition_threshold {
      aggregations {
        alignment_period     = "60s"
        cross_series_reducer = "REDUCE_MEAN"
        per_series_aligner   = "ALIGN_RATE"
        group_by_fields = [
          "metric.label.\"grpc_service\"",
          "metric.label.\"grpc_method\"",
          "metric.label.\"grpc_code\"",
          "metric.label.\"team\"",
          "resource.label.\"job\"",
        ]
      }

      comparison = "COMPARISON_GT"
      duration   = "300s"
      filter     = <<EOT
        resource.type = "prometheus_target"
        metric.type = "prometheus.googleapis.com/grpc_server_handled_total/counter"
        metric.labels.grpc_code != monitoring.regex.full_match("${join("|", var.grpc_non_error_codes)}")
        ${local.squad_metric_filter}${local.service_metric_filter}
      EOT

      evaluation_missing_data = "EVALUATION_MISSING_DATA_INACTIVE"

      trigger {
        count = "1"
      }

      threshold_value = var.grpc_error_threshold
    }

    display_name = "grpc error rate ${local.name}"
  }
  display_name = "grpc error rate ${local.name}"

  documentation {
    // variables reference: https://cloud.google.com/monitoring/alerts/doc-variables#doc-vars
    subject = "$${metric.label.team}: Cloud Run service $${metric_or_resource.labels.job}: GRPC error rate above ${var.grpc_error_threshold}"
    content = "$${metric.label.team}: Cloud Run service $${metric_or_resource.labels.job}: GRPC error rate above ${var.grpc_error_threshold}"
  }
  notification_channels = length(var.notification_channels) != 0 ? var.notification_channels : local.slack

  enabled = "true"
  project = var.project_id
}

resource "google_logging_metric" "violation_metric" {
  count = var.global_only_alerts ? 1 : 0

  name   = "violation_metric"
  filter = <<EOT
    logName="projects/${var.project_id}/logs/monitoring.googleapis.com%2FViolationOpenEventv1"
  EOT
  metric_descriptor {
    metric_kind = "DELTA"
    value_type  = "INT64"
    labels {
      key         = "name"
      value_type  = "STRING"
      description = "name of policy."
    }
    labels {
      key         = "team"
      value_type  = "STRING"
      description = "team associated with policy"
    }
  }

  label_extractors = {
    "name" = "EXTRACT(labels.policy_display_name)"
    "team" = "REGEXP_EXTRACT(labels.verbose_message, \".*team=([^ ,}]+)\")"
  }
}

resource "google_monitoring_alert_policy" "workqueue_high_retry" {
  count = var.global_only_alerts || !var.enable_high_retry ? 0 : 1

  severity = "WARNING"

  alert_strategy {
    auto_close = "3600s" // 1 hour
  }

  combiner = "OR"

  conditions {
    condition_threshold {
      aggregations {
        alignment_period     = "600s"
        cross_series_reducer = "REDUCE_MAX"
        per_series_aligner   = "ALIGN_MAX"
        group_by_fields = [
          "metric.label.team",
          "metric.label.service_name",
          "metric.label.queue_name",
        ]
      }

      comparison = "COMPARISON_GT"
      duration   = "0s"
      filter     = <<EOT
        resource.type = "prometheus_target"
        metric.type = "prometheus.googleapis.com/workqueue_max_attempts/gauge"
        ${local.squad_metric_filter}${local.service_metric_filter}
      EOT

      trigger {
        count = "1"
      }

      threshold_value = 20
    }

    display_name = "Workqueue queues with over 20 attempts ${local.name}"
  }
  display_name = "Workqueue queues with over 20 attempts ${local.name}"

  documentation {
    // variables reference: https://cloud.google.com/monitoring/alerts/doc-variables#doc-vars
    subject = "$${metric.label.team}: Workqueue $${metric.label.service_name}/$${metric.label.queue_name} has a task with more than 20 attempts"
    content = "$${metric.label.team}: Workqueue $${metric.label.service_name}/$${metric.label.queue_name} has a task with more than 20 attempts"
  }

  notification_channels = length(var.notification_channels) != 0 ? var.notification_channels : local.slack

  enabled = "true"
  project = var.project_id
}
