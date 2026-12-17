# Copyright 2026 Chainguard, Inc.
# SPDX-License-Identifier: Apache-2.0
#
# The OOM, signal and panic policies append the caller's documentation below
# the line the module writes. An instance that sets none keeps the exact text
# it had before the inputs existed. The signal policy's Logs Explorer link
# does change on every instance: it used to open the OOM query.

mock_provider "google" {}

variables {
  project_id = "fixture-project"
  team       = "fixture"
}

run "unset_documentation_keeps_the_summary_line_alone" {
  command = plan

  assert {
    condition     = google_monitoring_alert_policy.oom[0].documentation[0].content == "$${metric_or_resource.labels.service_name}$${metric_or_resource.labels.job_name} has logged an OOM."
    error_message = "the OOM policy's documentation must be unchanged when oom_documentation is unset."
  }
  assert {
    condition     = google_monitoring_alert_policy.signal[0].documentation[0].content == "$${metric_or_resource.labels.service_name}$${metric_or_resource.labels.job_name} has logged a termination signal."
    error_message = "the signal policy's documentation must be unchanged when signal_documentation is unset."
  }
  assert {
    condition     = google_monitoring_alert_policy.panic[0].documentation[0].content == "$${metric_or_resource.labels.service_name}$${metric_or_resource.labels.job_name} has logged a panic."
    error_message = "the panic policy's documentation must be unchanged when panic_documentation is unset."
  }
  assert {
    condition     = google_monitoring_alert_policy.signal[0].documentation[0].links[0].url == "https://console.cloud.google.com/logs/query;query=${urlencode(google_monitoring_alert_policy.signal[0].conditions[0].condition_matched_log[0].filter)}?project=fixture-project"
    error_message = "the signal policy's Logs Explorer link must open the signal condition's query."
  }
}

run "documentation_follows_the_summary_line" {
  command = plan

  variables {
    oom_documentation    = "OOM guidance."
    signal_documentation = "Signal guidance."
    panic_documentation  = "Panic guidance."
  }

  assert {
    condition     = google_monitoring_alert_policy.oom[0].documentation[0].content == "$${metric_or_resource.labels.service_name}$${metric_or_resource.labels.job_name} has logged an OOM.\n\nOOM guidance."
    error_message = "the OOM policy must append oom_documentation below its summary line."
  }
  assert {
    condition     = google_monitoring_alert_policy.signal[0].documentation[0].content == "$${metric_or_resource.labels.service_name}$${metric_or_resource.labels.job_name} has logged a termination signal.\n\nSignal guidance."
    error_message = "the signal policy must append signal_documentation below its summary line."
  }
  assert {
    condition     = google_monitoring_alert_policy.panic[0].documentation[0].content == "$${metric_or_resource.labels.service_name}$${metric_or_resource.labels.job_name} has logged a panic.\n\nPanic guidance."
    error_message = "the panic policy must append panic_documentation below its summary line."
  }
}
