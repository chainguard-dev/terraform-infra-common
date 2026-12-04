# Copyright 2026 Chainguard, Inc.
# SPDX-License-Identifier: Apache-2.0

# This module does not declare google-beta, which regional-service requires.
# Each run maps the mocks explicitly so they reach that child module instead
# of a real provider that needs credentials.
mock_provider "google" {
  mock_data "google_project" {
    defaults = { number = "123456789" }
  }
}
mock_provider "google-beta" {}
mock_provider "ko" {}
mock_provider "cosign" {}

variables {
  project_id            = "fixture-project"
  name                  = "fixture"
  team                  = "fixture-team"
  notification_channels = []
  regions = {
    us-central1 = { network = "fixture-network", subnet = "fixture-subnet" }
  }
}

run "unset_rate_adds_no_env" {
  command = plan
  providers = {
    google      = google
    google-beta = google-beta
    ko          = ko
    cosign      = cosign
  }
  assert {
    condition = length(flatten([
      for c in module.this.containers["us-central1"] : [
        for e in c.env : e if e.name == "OTEL_TRACE_SAMPLING_RATE"
      ]
    ])) == 0
    error_message = "An unset trace_sampling_rate must not set OTEL_TRACE_SAMPLING_RATE."
  }
}

run "set_rate_reaches_ingress" {
  command = plan
  providers = {
    google      = google
    google-beta = google-beta
    ko          = ko
    cosign      = cosign
  }
  variables {
    trace_sampling_rate = 1.0
  }
  assert {
    condition = flatten([
      for c in module.this.containers["us-central1"] : [
        for e in c.env : e.value if e.name == "OTEL_TRACE_SAMPLING_RATE"
      ]
    ]) == ["1"]
    error_message = "trace_sampling_rate must set OTEL_TRACE_SAMPLING_RATE on the ingress container."
  }
}

run "out_of_range_rate_fails" {
  command = plan
  providers = {
    google      = google
    google-beta = google-beta
    ko          = ko
    cosign      = cosign
  }
  variables {
    trace_sampling_rate = 1.5
  }
  expect_failures = [var.trace_sampling_rate]
}
