# Copyright 2026 Chainguard, Inc.
# SPDX-License-Identifier: Apache-2.0

terraform {
  required_version = ">= 1.9"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = ">= 8.7.0"
    }
    random = {
      source  = "hashicorp/random"
      version = ">= 3.9.1"
    }
  }
}

resource "random_id" "suffix" {
  byte_length = 4
}

resource "google_storage_bucket" "leases" {
  for_each = var.regions

  project       = var.project_id
  name          = "${var.name}-${each.key}-${random_id.suffix.hex}"
  location      = each.key
  storage_class = "STANDARD"
  force_destroy = var.force_destroy

  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"

  # Lease renewal overwrites small objects frequently. Historical versions are
  # not a recovery mechanism: restoring old ownership would violate the protocol.
  versioning {
    enabled = false
  }
  soft_delete_policy {
    retention_duration_seconds = 0
  }

  lifecycle {
    # A null team leaves a null squad value; the check skips null values.
    # The provider adds goog-terraform-provisioned to the bucket on create
    # (add_terraform_attribution_label defaults to true), so the configured
    # labels get 63 of the 64 a bucket allows. effective_labels would count it
    # directly, but it is unknown at plan under mock_provider.
    # https://docs.cloud.google.com/storage/docs/tags-and-labels
    postcondition {
      condition = length([for k, v in self.labels : k if v != null]) <= 63 && alltrue([
        for k, v in self.labels : v == null || (
          can(regex("^([a-z]|[^\\x00-\\x7F\\p{Lu}\\p{Lt}])([a-z0-9_-]|[^\\x00-\\x7F\\p{Lu}\\p{Lt}]){0,62}$", k)) &&
          can(regex("^([a-z0-9_-]|[^\\x00-\\x7F\\p{Lu}\\p{Lt}]){0,63}$", v))
        )
      ])
      error_message = "The lease bucket labels (labels plus the ones the module adds) allow at most 63 entries, leaving room for the goog-terraform-provisioned label the provider adds; keys must be 1-63 characters starting with a lowercase letter or international character, and keys and values may use only lowercase letters, digits, underscores, dashes, and international characters, with values at most 63 characters."
    }
  }

  labels = merge({
    terraform-module = "regional-leasepool"
    name             = var.name
    squad            = var.team
  }, var.labels)
}

resource "google_storage_bucket_iam_member" "participant" {
  for_each = var.regions

  bucket = google_storage_bucket.leases[each.key].name
  role   = "roles/storage.objectUser"
  member = var.identity
}
