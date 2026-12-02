# Copyright 2026 Chainguard, Inc.
# SPDX-License-Identifier: Apache-2.0
#
# Run in CI by .chainguard/ci/tf-module-tests.yaml.

mock_provider "google" {}
mock_provider "google-beta" {}

variables {
  name       = "fixture"
  project    = "fixture-project"
  network    = "fixture-network"
  region     = "us-central1"
  team       = "fixture"
  subnetwork = "fixture-subnetwork"
  pools      = {}
}

run "no_block_by_default" {
  command = plan

  assert {
    condition     = length(google_container_cluster.this.binary_authorization) == 0
    error_message = "an unset binary_authorization_evaluation_mode must render no binary_authorization block"
  }

  assert {
    condition     = output.binary_authorization_evaluation_mode == null
    error_message = "the binary_authorization_evaluation_mode output must be null when the input is unset"
  }
}

run "enforce_rides_through" {
  command = plan

  variables {
    binary_authorization_evaluation_mode = "PROJECT_SINGLETON_POLICY_ENFORCE"
  }

  assert {
    condition     = google_container_cluster.this.binary_authorization[0].evaluation_mode == "PROJECT_SINGLETON_POLICY_ENFORCE"
    error_message = "binary_authorization_evaluation_mode must render the binary_authorization block"
  }

  assert {
    condition     = output.binary_authorization_evaluation_mode == "PROJECT_SINGLETON_POLICY_ENFORCE"
    error_message = "the binary_authorization_evaluation_mode output must read the rendered block"
  }
}

run "disabled_rides_through" {
  command = plan

  variables {
    binary_authorization_evaluation_mode = "DISABLED"
  }

  assert {
    condition     = google_container_cluster.this.binary_authorization[0].evaluation_mode == "DISABLED"
    error_message = "DISABLED, the back-out mode, must render the binary_authorization block"
  }

  assert {
    condition     = output.binary_authorization_evaluation_mode == "DISABLED"
    error_message = "the binary_authorization_evaluation_mode output must read DISABLED back"
  }
}

run "rejects_an_unknown_mode" {
  command = plan

  variables {
    binary_authorization_evaluation_mode = "ENFORCE"
  }

  expect_failures = [var.binary_authorization_evaluation_mode]
}
