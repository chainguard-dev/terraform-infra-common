# Copyright 2026 Chainguard, Inc.
# SPDX-License-Identifier: Apache-2.0
#
# Run in CI by .chainguard/ci/tf-module-tests.yaml.
#
# A replaced table must take its import grant with it, and an in-place change
# must leave the grant alone. Each run sets the grant's etag to its own
# marker. The grant keeps an earlier run's marker unless that run recreated
# it.
#
# The runs apply, so each targets the grant and what it depends on. The mocks
# could not apply the rest of the module: the container build and signing
# reject mocked image references.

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
  name             = "fixture-rec"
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
    "dev.example.audit.v1" = {
      schema = "[{\"name\":\"a\",\"type\":\"STRING\",\"mode\":\"NULLABLE\"}]"
    }
  }
  notification_channels = []
  team                  = "fixture"
}

run "create" {
  plan_options {
    target = [google_bigquery_table_iam_binding.import-writes-to-tables]
  }

  override_resource {
    target = google_bigquery_table_iam_binding.import-writes-to-tables
    values = { etag = "create" }
  }

  assert {
    condition     = google_bigquery_table_iam_binding.import-writes-to-tables["dev.example.audit.v1"].etag == "create"
    error_message = "the import grant must be created with its table"
  }
}

run "in_place_schema_change_keeps_grant" {
  plan_options {
    target = [google_bigquery_table_iam_binding.import-writes-to-tables]
  }

  variables {
    types = {
      "dev.example.audit.v1" = {
        schema = "[{\"name\":\"a\",\"type\":\"STRING\",\"mode\":\"NULLABLE\"},{\"name\":\"b\",\"type\":\"STRING\",\"mode\":\"NULLABLE\"}]"
      }
    }
  }

  override_resource {
    target = google_bigquery_table_iam_binding.import-writes-to-tables
    values = { etag = "in-place" }
  }

  assert {
    condition     = google_bigquery_table_iam_binding.import-writes-to-tables["dev.example.audit.v1"].etag == "create"
    error_message = "an in-place table update must not replace the import grant"
  }
}

run "table_replace_replaces_grant" {
  variables {
    types = {
      "dev.example.audit.v1" = {
        schema = "[{\"name\":\"a\",\"type\":\"STRING\",\"mode\":\"NULLABLE\"},{\"name\":\"b\",\"type\":\"STRING\",\"mode\":\"NULLABLE\"}]"
      }
    }
  }

  plan_options {
    replace = [google_bigquery_table.types["dev.example.audit.v1"]]
    target  = [google_bigquery_table_iam_binding.import-writes-to-tables]
  }

  override_resource {
    target = google_bigquery_table_iam_binding.import-writes-to-tables
    values = { etag = "replace" }
  }

  assert {
    condition     = google_bigquery_table_iam_binding.import-writes-to-tables["dev.example.audit.v1"].etag == "replace"
    error_message = "a replaced table must get a new import grant in the same apply"
  }
}
