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

override_resource {
  target          = google_project_iam_custom_role.append-only-import
  override_during = plan
  values = {
    id = "projects/fixture-project/roles/fixture_rec_append_import"
  }
}
mock_provider "random" {}
mock_provider "ko" {}
mock_provider "cosign" {}

variables {
  project_id          = "fixture-project"
  name                = "fixture-rec"
  provisioner         = "user:fixture@example.com"
  retention-period    = 30
  deletion_protection = false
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
      schema      = "[]"
      append_only = true
    }
    "dev.example.other.v1" = {
      schema = "[]"
    }
  }
  notification_channels = []
  team                  = "fixture"
}

run "append_only_narrows_import_role" {
  command = plan

  assert {
    condition     = google_project_iam_custom_role.append-only-import[0].role_id == "fixture_rec_append_import"
    error_message = "an append_only type must create the append-only import role"
  }

  assert {
    condition     = toset(google_project_iam_custom_role.append-only-import[0].permissions) == toset(["bigquery.tables.get", "bigquery.tables.updateData"])
    error_message = "the append-only import role must hold only what an appending load job needs"
  }

  assert {
    condition     = google_bigquery_table_iam_binding.import-writes-to-tables["dev.example.audit.v1"].role == "projects/fixture-project/roles/fixture_rec_append_import"
    error_message = "an append_only type must grant the import identity the append-only role, not roles/bigquery.admin"
  }

  assert {
    condition     = google_bigquery_table_iam_binding.import-writes-to-tables["dev.example.other.v1"].role == "roles/bigquery.admin"
    error_message = "a type without append_only must keep roles/bigquery.admin"
  }

  assert {
    condition     = google_bigquery_table.types["dev.example.audit.v1"].deletion_protection
    error_message = "an append_only table must be deletion protected even when var.deletion_protection is false"
  }

  assert {
    condition     = !google_bigquery_table.types["dev.example.other.v1"].deletion_protection
    error_message = "a type without append_only must follow var.deletion_protection"
  }
}

run "no_append_only_creates_no_role" {
  command = plan

  variables {
    types = {
      "dev.example.other.v1" = {
        schema = "[]"
      }
    }
  }

  assert {
    condition     = length(google_project_iam_custom_role.append-only-import) == 0
    error_message = "without an append_only type the module must not create the role"
  }
}

run "append_only_refuses_deletion_protection_false" {
  command = plan

  variables {
    types = {
      "dev.example.audit.v1" = {
        schema              = "[]"
        append_only         = true
        deletion_protection = false
      }
    }
  }

  expect_failures = [var.types]
}
