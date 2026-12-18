# Copyright 2026 Chainguard, Inc.
# SPDX-License-Identifier: Apache-2.0

# Who may publish onto the broker topics. Human groups get the shared regional
# topics only, never the dedicated topics the ingress routes to, and never a
# project-wide grant. Against mocked providers; the ingress service module is
# replaced so nothing is built.
#
# This module does not declare google-beta, which regional-service requires.
# Each run maps the mocks explicitly, as trace_sampling_rate.tftest.hcl does,
# so they reach that child module instead of a real provider.

mock_provider "ko" {}
mock_provider "cosign" {}
mock_provider "google" {}
mock_provider "google-beta" {}

override_module {
  target = module.this
  outputs = {
    names     = {}
    locations = {}
    uris      = {}
  }
}

variables {
  project_id = "fixture-project"
  name       = "fixture-ingress"
  regions = {
    "us-central1" = {
      network = "projects/fixture-project/global/networks/fixture"
      subnet  = "projects/fixture-project/regions/us-central1/subnetworks/fixture"
    }
  }
  notification_channels = []
  team                  = "fixture"
  dedicated_topics      = { "dev.example.routed.v1" = {} }
  extra_publishers      = ["producer@fixture-project.iam.gserviceaccount.com"]
}

run "groups_publish_on_the_shared_topics_only" {
  command = apply

  providers = {
    google      = google
    google-beta = google-beta
    ko          = ko
    cosign      = cosign
  }

  variables {
    extra_publisher_groups = ["operators@example.invalid"]
  }

  assert {
    condition     = contains(google_pubsub_topic_iam_binding.ingress-publishes-events["us-central1"].members, "group:operators@example.invalid")
    error_message = "A listed group must be able to publish onto the shared regional topic."
  }

  assert {
    condition     = contains(google_pubsub_topic_iam_binding.ingress-publishes-events["us-central1"].members, "serviceAccount:producer@fixture-project.iam.gserviceaccount.com")
    error_message = "extra_publishers must keep their grant."
  }

  assert {
    condition     = contains(google_pubsub_topic_iam_binding.ingress-publishes-events["us-central1"].members, "serviceAccount:${google_service_account.this.email}")
    error_message = "The ingress must keep its grant on the shared regional topic it publishes to."
  }

  # Index the fixture's dedicated binding directly: alltrue over an empty map
  # would pass if the dedicated bindings disappeared.
  assert {
    condition     = contains(google_pubsub_topic_iam_binding.ingress-publishes-dedicated-events["us-central1-dev.example.routed.v1"].members, "serviceAccount:${google_service_account.this.email}")
    error_message = "The ingress must keep its grant on the dedicated topic it routes to."
  }

  assert {
    condition     = !contains(google_pubsub_topic_iam_binding.ingress-publishes-dedicated-events["us-central1-dev.example.routed.v1"].members, "group:operators@example.invalid")
    error_message = "A group must not publish onto a dedicated topic, which the ingress alone routes to."
  }
}

run "no_groups_by_default" {
  command = apply

  providers = {
    google      = google
    google-beta = google-beta
    ko          = ko
    cosign      = cosign
  }

  assert {
    condition     = length([for m in google_pubsub_topic_iam_binding.ingress-publishes-events["us-central1"].members : m if startswith(m, "group:")]) == 0
    error_message = "With no extra_publisher_groups the binding must hold service accounts only."
  }
}

run "rejects_a_prefixed_or_non_group_value" {
  command = plan

  providers = {
    google      = google
    google-beta = google-beta
    ko          = ko
    cosign      = cosign
  }

  variables {
    extra_publisher_groups = ["group:operators@example.invalid"]
  }

  expect_failures = [var.extra_publisher_groups]
}

run "rejects_a_non_ascii_space" {
  command = plan

  providers = {
    google      = google
    google-beta = google-beta
    ko          = ko
    cosign      = cosign
  }

  variables {
    # A no-break space pasted into the local part. RE2's \s does not match it.
    extra_publisher_groups = ["operators\u00a0@example.invalid"]
  }

  expect_failures = [var.extra_publisher_groups]
}

# A service account would render as group:<sa> and fail the whole
# authoritative binding at apply time.
run "rejects_a_service_account_email" {
  command = plan

  providers = {
    google      = google
    google-beta = google-beta
    ko          = ko
    cosign      = cosign
  }

  variables {
    extra_publisher_groups = ["producer@fixture-project.iam.gserviceaccount.com"]
  }

  expect_failures = [var.extra_publisher_groups]
}

# A mixed-case service-account suffix is still a service account: IAM domains
# are case-insensitive, and the binding would send it as a group: member and
# fail at apply.
run "rejects_a_mixed_case_service_account_email" {
  command = plan

  providers = {
    google      = google
    google-beta = google-beta
    ko          = ko
    cosign      = cosign
  }

  variables {
    extra_publisher_groups = ["producer@fixture-project.iam.Gserviceaccount.com"]
  }

  expect_failures = [var.extra_publisher_groups]
}

# Email domains are case-insensitive, and IAM compares members that way, so a
# valid group address with an uppercase final label must pass validation.
run "accepts_an_uppercase_group_domain" {
  command = plan

  providers = {
    google      = google
    google-beta = google-beta
    ko          = ko
    cosign      = cosign
  }

  variables {
    extra_publisher_groups = ["Operators@Example.INVALID"]
  }

  assert {
    condition     = contains(google_pubsub_topic_iam_binding.ingress-publishes-events["us-central1"].members, "group:Operators@Example.INVALID")
    error_message = "A group address whose domain is uppercase must pass validation and be granted on the shared topic."
  }
}

# An empty domain label is no valid principal: IAM would reject the whole
# authoritative binding at apply.
run "rejects_an_empty_domain_label" {
  command = plan

  providers = {
    google      = google
    google-beta = google-beta
    ko          = ko
    cosign      = cosign
  }

  variables {
    extra_publisher_groups = ["ops@example..com"]
  }

  expect_failures = [var.extra_publisher_groups]
}

# A label that ends in a hyphen is not a valid DNS label.
run "rejects_a_domain_label_ending_in_a_hyphen" {
  command = plan

  providers = {
    google      = google
    google-beta = google-beta
    ko          = ko
    cosign      = cosign
  }

  variables {
    extra_publisher_groups = ["ops@example-.com"]
  }

  expect_failures = [var.extra_publisher_groups]
}

# A DNS label holds at most 63 characters, so a 64-character label is no
# valid principal: IAM would reject the whole authoritative binding at apply.
run "rejects_a_64_character_domain_label" {
  command = plan

  providers = {
    google      = google
    google-beta = google-beta
    ko          = ko
    cosign      = cosign
  }

  variables {
    extra_publisher_groups = ["ops@aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.example"]
  }

  expect_failures = [var.extra_publisher_groups]
}

# A 63-character label is the longest DNS allows, so it must pass: the bound
# above is not off by one.
run "accepts_a_63_character_domain_label" {
  command = plan

  providers = {
    google      = google
    google-beta = google-beta
    ko          = ko
    cosign      = cosign
  }

  variables {
    extra_publisher_groups = ["ops@aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.example"]
  }

  assert {
    condition     = contains(google_pubsub_topic_iam_binding.ingress-publishes-events["us-central1"].members, "group:ops@aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.example")
    error_message = "A group address whose longest domain label has 63 characters must pass validation and be granted on the shared topic."
  }
}

# DNS caps a domain at 253 characters, so a domain of valid labels that runs
# longer is no valid principal either.
run "rejects_a_254_character_domain" {
  command = plan

  providers = {
    google      = google
    google-beta = google-beta
    ko          = ko
    cosign      = cosign
  }

  variables {
    extra_publisher_groups = ["ops@aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb.ccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc.dddddddddddddddddddddddddddddddddddddddddddddddddddddddddd.com"]
  }

  expect_failures = [var.extra_publisher_groups]
}

# A 253-character domain is the longest DNS allows, so it must pass.
run "accepts_a_253_character_domain" {
  command = plan

  providers = {
    google      = google
    google-beta = google-beta
    ko          = ko
    cosign      = cosign
  }

  variables {
    extra_publisher_groups = ["ops@aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb.ccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc.ddddddddddddddddddddddddddddddddddddddddddddddddddddddddd.com"]
  }

  assert {
    condition     = contains(google_pubsub_topic_iam_binding.ingress-publishes-events["us-central1"].members, "group:ops@aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb.ccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc.ddddddddddddddddddddddddddddddddddddddddddddddddddddddddd.com")
    error_message = "A group address whose domain has 253 characters must pass validation and be granted on the shared topic."
  }
}

# A null entry fails with the variable's own diagnostic, not inside it.
run "rejects_a_null_entry" {
  command = plan

  providers = {
    google      = google
    google-beta = google-beta
    ko          = ko
    cosign      = cosign
  }

  variables {
    extra_publisher_groups = ["ops@example.invalid", null]
  }

  expect_failures = [var.extra_publisher_groups]
}

# An explicit null list takes the [] default: no group is granted.
run "a_null_list_takes_the_default" {
  command = plan

  providers = {
    google      = google
    google-beta = google-beta
    ko          = ko
    cosign      = cosign
  }

  variables {
    extra_publisher_groups = null
  }

  assert {
    condition     = length([for m in google_pubsub_topic_iam_binding.ingress-publishes-events["us-central1"].members : m if startswith(m, "group:")]) == 0
    error_message = "An explicit null extra_publisher_groups must take the empty default and grant no group."
  }
}

# A local part of dots only.
run "rejects_a_dot_only_local_part" {
  command = plan

  providers = {
    google      = google
    google-beta = google-beta
    ko          = ko
    cosign      = cosign
  }

  variables {
    extra_publisher_groups = ["...@example.invalid"]
  }

  expect_failures = [var.extra_publisher_groups]
}

# Two dots in a row leave an empty segment.
run "rejects_a_local_part_with_an_empty_segment" {
  command = plan

  providers = {
    google      = google
    google-beta = google-beta
    ko          = ko
    cosign      = cosign
  }

  variables {
    extra_publisher_groups = ["ops..team@example.invalid"]
  }

  expect_failures = [var.extra_publisher_groups]
}

# A trailing dot leaves an empty segment.
run "rejects_a_local_part_ending_in_a_dot" {
  command = plan

  providers = {
    google      = google
    google-beta = google-beta
    ko          = ko
    cosign      = cosign
  }

  variables {
    extra_publisher_groups = ["ops.@example.invalid"]
  }

  expect_failures = [var.extra_publisher_groups]
}

run "accepts_a_dotted_local_part" {
  command = plan

  providers = {
    google      = google
    google-beta = google-beta
    ko          = ko
    cosign      = cosign
  }

  variables {
    extra_publisher_groups = ["eco.ops-team@example.invalid"]
  }
}
