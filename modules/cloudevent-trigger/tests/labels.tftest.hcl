# Copyright 2026 Chainguard, Inc.
# SPDX-License-Identifier: Apache-2.0
#
# Run in CI by .chainguard/ci/tf-module-tests.yaml.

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

run "labels_appear_on_subscription" {
  command = plan
  variables {
    labels            = { service = "eventing" }
    enable_dlq_bucket = true
  }
  assert {
    condition     = google_pubsub_subscription.this.labels["service"] == "eventing"
    error_message = "a passed label must appear on the subscription"
  }
  assert {
    condition     = google_pubsub_subscription.dead-letter-pull-sub.labels["service"] == "eventing"
    error_message = "a passed label must appear on the dead-letter subscription"
  }
  assert {
    condition     = google_storage_bucket.dlq_bucket[0].labels["service"] == "eventing"
    error_message = "a passed label must appear on the dead-letter bucket"
  }
}

run "default_labels_unchanged" {
  command = plan
  assert {
    condition = google_pubsub_subscription.this.labels == tomap({
      cloudevent-trigger = "fixture"
      terraform-module   = "cloudevent-trigger"
    })
    error_message = "with no labels passed the subscription keeps the current label set"
  }
  assert {
    condition = google_pubsub_topic.dead-letter.labels == tomap({
      cloudevent-trigger = "fixture"
      terraform-module   = "cloudevent-trigger"
      team               = "fixture"
      squad              = "fixture"
    })
    error_message = "with no labels passed the dead-letter topic keeps the current label set"
  }
}

run "caller_team_label_cannot_overwrite_team" {
  command = plan
  variables {
    labels = { team = "other", squad = "other" }
  }
  assert {
    condition     = google_pubsub_topic.dead-letter.labels["team"] == "fixture"
    error_message = "a caller team label must not overwrite team on the dead-letter topic"
  }
  assert {
    condition     = google_pubsub_topic.dead-letter.labels["squad"] == "fixture"
    error_message = "a caller squad label must not overwrite squad on the dead-letter topic"
  }
}
