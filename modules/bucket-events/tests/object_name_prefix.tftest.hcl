# Copyright 2026 Chainguard, Inc.
# SPDX-License-Identifier: Apache-2.0
#
# Run in CI by .chainguard/ci/tf-module-tests.yaml.

mock_provider "google" {
  mock_data "google_storage_bucket" {
    defaults = {
      location = "US-EAST4"
    }
  }
  mock_data "google_project" {
    defaults = {
      number = "123456789"
    }
  }
}
mock_provider "google-beta" {}
mock_provider "random" {}

override_module {
  target = module.this
  outputs = {
    names     = { "us-east4" = "fixture" }
    name      = "fixture"
    locations = ["us-east4"]
    uris      = { "us-east4" = "https://fixture.example.invalid" }
  }
}

variables {
  project_id = "fixture-project"
  name       = "fixture"
  bucket     = "fixture-bucket"
  regions = {
    "us-east4" = {
      network = "fixture-network"
      subnet  = "fixture-subnet"
    }
  }
  ingress               = { name = "fixture-ingress" }
  notification_channels = []
  team                  = "fixture"
}

run "omitted_prefix_watches_whole_bucket" {
  command = plan

  assert {
    condition     = google_storage_notification.notification.object_name_prefix == null
    error_message = "A caller that omits object_name_prefix must plan the notification with no prefix, as before the input existed."
  }
}

run "prefix_reaches_notification" {
  command = plan

  variables {
    object_name_prefix = "changes/"
  }

  assert {
    condition     = google_storage_notification.notification.object_name_prefix == "changes/"
    error_message = "object_name_prefix must be passed to the bucket notification."
  }
}

run "empty_prefix_refused" {
  command = plan

  variables {
    object_name_prefix = ""
  }

  expect_failures = [var.object_name_prefix]
}

# "é" is 2 bytes in UTF-8, so 512 of them are 1,024 bytes in 512 characters.
run "multibyte_prefix_at_byte_limit_accepted" {
  command = plan

  variables {
    object_name_prefix = join("", [for i in range(512) : "é"])
  }

  assert {
    condition     = google_storage_notification.notification.object_name_prefix == join("", [for i in range(512) : "é"])
    error_message = "A 1,024-byte prefix is within Cloud Storage's limit and must reach the notification."
  }
}

# 1,026 bytes in 513 characters: refused although length() is under 1,024.
run "multibyte_prefix_over_byte_limit_refused" {
  command = plan

  variables {
    object_name_prefix = join("", [for i in range(513) : "é"])
  }

  expect_failures = [var.object_name_prefix]
}

# 1,025 bytes ("€" is 3 bytes), whose base64 ends in one "=": one byte over.
run "prefix_one_byte_over_limit_refused" {
  command = plan

  variables {
    object_name_prefix = "${join("", [for i in range(341) : "€"])}é"
  }

  expect_failures = [var.object_name_prefix]
}
