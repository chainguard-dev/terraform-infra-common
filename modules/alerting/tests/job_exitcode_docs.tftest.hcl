# Copyright 2026 Chainguard, Inc.
# SPDX-License-Identifier: Apache-2.0
#
# The job failure policy's documentation is rendered from the module inputs,
# so a mocked plan shows the text Cloud Monitoring receives with and without
# job_exitcode_documentation.

mock_provider "google" {}

variables {
  project_id = "fixture-project"
  team       = "fixture"
}

run "default_keeps_the_summary_line_alone" {
  command = plan

  assert {
    condition     = google_monitoring_alert_policy.nonzero-exitcode-job[0].documentation[0].content == "$${metric_or_resource.labels.job_name} job has failed."
    error_message = "without job_exitcode_documentation the content must stay the summary line alone: ${google_monitoring_alert_policy.nonzero-exitcode-job[0].documentation[0].content}"
  }
}

run "documentation_follows_the_summary_line" {
  command = plan

  variables {
    job_exitcode_documentation = "**What to check**\n1. The job's logs."
  }

  assert {
    condition     = google_monitoring_alert_policy.nonzero-exitcode-job[0].documentation[0].content == "$${metric_or_resource.labels.job_name} job has failed.\n\n**What to check**\n1. The job's logs."
    error_message = "job_exitcode_documentation must follow the summary line after a blank line: ${google_monitoring_alert_policy.nonzero-exitcode-job[0].documentation[0].content}"
  }
}

run "documentation_over_limit_rejected" {
  command = plan

  variables {
    job_exitcode_documentation = format("%8001s", "x")
  }

  expect_failures = [var.job_exitcode_documentation]
}
