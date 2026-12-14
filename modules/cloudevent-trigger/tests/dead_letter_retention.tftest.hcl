# Copyright 2026 Chainguard, Inc.
# SPDX-License-Identifier: Apache-2.0
#
# Run in CI by .github/workflows/tf-module-tests.yaml.

mock_provider "google" {
  mock_data "google_project" {
    defaults = {
      number = "123456789"
    }
  }
}
mock_provider "google-beta" {}
mock_provider "random" {
  mock_resource "random_string" {
    override_during = plan
    defaults = {
      result = "abc123"
    }
  }
}

variables {
  project_id = "fixture-project"
  name       = "fixture"
  broker     = "projects/fixture-project/topics/fixture-broker"
  private-service = {
    name   = "fixture-service"
    region = "us-central1"
  }
  notification_channels = []
  team                  = "fixture"
}

run "default_keeps_a_day" {
  command = plan

  assert {
    condition     = google_pubsub_subscription.dead-letter-pull-sub.message_retention_duration == "86400s"
    error_message = "the dead-letter subscription must keep events for 86400s by default"
  }
}

run "retention_is_configurable" {
  command = plan

  variables {
    dead_letter_retention = "2678400s"
  }

  assert {
    condition     = google_pubsub_subscription.dead-letter-pull-sub.message_retention_duration == "2678400s"
    error_message = "dead_letter_retention must set the dead-letter subscription's retention"
  }
}

run "retention_above_pubsub_max_is_refused" {
  command = plan

  variables {
    dead_letter_retention = "2678401s"
  }

  expect_failures = [var.dead_letter_retention]
}

run "retention_without_seconds_unit_is_refused" {
  command = plan

  variables {
    dead_letter_retention = "7d"
  }

  expect_failures = [var.dead_letter_retention]
}
