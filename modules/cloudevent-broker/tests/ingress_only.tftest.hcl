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

override_resource {
  target          = google_service_account.this
  override_during = plan
  values          = { email = "ingress@fixture-project.iam.gserviceaccount.com" }
}

variables {
  project_id            = "fixture-project"
  name                  = "fixture"
  team                  = "fixture-team"
  notification_channels = []
  regions = {
    us-central1 = { network = "fixture-network", subnet = "fixture-subnet" }
  }
  extra_publishers = ["direct@fixture-project.iam.gserviceaccount.com"]
  dedicated_topics = {
    "dev.example.evidence.v1" = { ingress_only = true }
    "dev.example.other.v1"    = {}
  }
}

run "ingress_only_leaves_extra_publishers_off_the_dedicated_topic" {
  command = plan
  providers = {
    google      = google
    google-beta = google-beta
    ko          = ko
    cosign      = cosign
  }

  assert {
    condition     = google_pubsub_topic_iam_binding.ingress-publishes-dedicated-events["us-central1-dev.example.evidence.v1"].members == toset(["serviceAccount:ingress@fixture-project.iam.gserviceaccount.com"])
    error_message = "An ingress_only dedicated topic must grant publish to the ingress identity alone."
  }

  assert {
    condition     = contains(google_pubsub_topic_iam_binding.ingress-publishes-dedicated-events["us-central1-dev.example.other.v1"].members, "serviceAccount:direct@fixture-project.iam.gserviceaccount.com")
    error_message = "A dedicated topic without ingress_only keeps its extra_publishers."
  }

  assert {
    condition     = contains(google_pubsub_topic_iam_binding.ingress-publishes-events["us-central1"].members, "serviceAccount:direct@fixture-project.iam.gserviceaccount.com")
    error_message = "ingress_only must not change the shared topic's publishers."
  }
}
