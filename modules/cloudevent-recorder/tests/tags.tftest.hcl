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
mock_provider "random" {}
mock_provider "ko" {}
mock_provider "cosign" {}

variables {
  project_id       = "fixture-project"
  name             = "fixture"
  provisioner      = "user:fixture@example.com"
  retention-period = 30
  regions = {
    us-central1 = {
      network = "fixture-network"
      subnet  = "fixture-subnet"
    }
  }
  broker = {
    us-central1 = "projects/fixture-project/topics/fixture-broker"
  }
  types = {
    "dev.example.fixture.v1" = {
      schema = "[]"
    }
  }
  notification_channels = []
  team                  = "fixture"
  resource_manager_tags = { "tagKeys/123" = "tagValues/456" }
  tag_bigquery          = false
}

run "triggers_tagged_by_default" {
  command = plan

  assert {
    condition     = length(module.triggers["us-central1-dev.example.fixture.v1"].tag_binding_parents) == 3
    error_message = "with tag_triggers left at its default, each trigger must bind the tag to its subscription, dead-letter topic and dead-letter subscription"
  }
}

run "tag_triggers_false_skips_trigger_bindings" {
  command = plan

  variables {
    tag_triggers = false
  }

  assert {
    condition     = length(module.triggers["us-central1-dev.example.fixture.v1"].tag_binding_parents) == 0
    error_message = "tag_triggers = false must leave the trigger's Pub/Sub resources unbound"
  }
  assert {
    condition     = length(google_tags_location_tag_binding.recorder_bucket) == 1
    error_message = "tag_triggers = false must still bind the recorder bucket"
  }
}

run "tag_triggers_false_skips_gcs_method_bindings" {
  command = plan

  variables {
    method       = "gcs"
    tag_triggers = false
  }

  assert {
    condition = (
      length(google_tags_tag_binding.subscription) +
      length(google_tags_tag_binding.dead_letter_topic) +
      length(google_tags_tag_binding.dead_letter_subscription)
    ) == 0
    error_message = "tag_triggers = false must leave the gcs method's per-type Pub/Sub resources unbound"
  }
}

run "gcs_method_tagged_by_default" {
  command = plan

  variables {
    method = "gcs"
  }

  assert {
    condition = (
      length(google_tags_tag_binding.subscription) +
      length(google_tags_tag_binding.dead_letter_topic) +
      length(google_tags_tag_binding.dead_letter_subscription)
    ) == 3
    error_message = "with tag_triggers left at its default, the gcs method must bind the tag to each per-type Pub/Sub resource"
  }
}
