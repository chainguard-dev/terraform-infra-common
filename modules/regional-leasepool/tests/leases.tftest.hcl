# Copyright 2026 Chainguard, Inc.
# SPDX-License-Identifier: Apache-2.0

mock_provider "google" {}
mock_provider "random" {}

variables {
  project_id = "fixture-project"
  name       = "maintenance"
  team       = "platform"
  identity   = "serviceAccount:worker@fixture-project.iam.gserviceaccount.com"
  regions = {
    us-central1 = { network = "unused", subnet = "unused" }
    us-east1    = {}
  }
}

run "regional_buckets_and_single_identity" {
  command = plan

  assert {
    condition     = length(google_storage_bucket.leases) == 2 && length(google_storage_bucket_iam_member.participant) == 2
    error_message = "Create exactly one bucket and one identity grant per region."
  }
  assert {
    condition     = alltrue([for region, b in google_storage_bucket.leases : lower(b.location) == region && b.project == var.project_id && b.storage_class == "STANDARD"])
    error_message = "Buckets must reside in their requested regions and project."
  }
  assert {
    condition     = alltrue([for b in google_storage_bucket.leases : b.uniform_bucket_level_access && b.public_access_prevention == "enforced" && !b.force_destroy && !b.versioning[0].enabled && b.soft_delete_policy[0].retention_duration_seconds == 0])
    error_message = "Lease buckets must be private, protected from destruction, and must not retain overwritten lease versions."
  }
  assert {
    condition     = alltrue([for g in google_storage_bucket_iam_member.participant : g.member == var.identity && g.role == "roles/storage.objectUser"])
    error_message = "Only the supplied identity gets object access; bucket administration is not granted."
  }
}

run "reject_public_identity" {
  command = plan
  variables { identity = "allUsers" }
  expect_failures = [var.identity]
}

run "require_regions" {
  command = plan
  variables { regions = {} }
  expect_failures = [var.regions]
}

run "team_and_product_are_not_labels" {
  command = plan
  variables { product = "containers" }
  assert {
    condition     = alltrue([for b in google_storage_bucket.leases : !contains(keys(b.labels), "team") && !contains(keys(b.labels), "product")])
    error_message = "Buckets support tags, so team and product must not become labels."
  }
}

run "caller_labels_override_defaults" {
  command = plan
  variables {
    product = "containers"
    labels  = { team = "custom", product = "override", terraform-module = "custom-module" }
  }
  assert {
    condition     = alltrue([for b in google_storage_bucket.leases : b.labels["team"] == "custom" && b.labels["product"] == "override" && b.labels["terraform-module"] == "custom-module"])
    error_message = "Caller labels must take precedence, matching regional-go-cron."
  }
}

# Bucket names cannot start with "goog" or contain "google" or close
# misspellings of it; name is the prefix of every lease bucket name.
run "name_starting_with_goog_is_rejected" {
  command = plan
  variables { name = "goog-leases" }
  expect_failures = [var.name]
}

run "name_containing_google_is_rejected" {
  command = plan
  variables { name = "my-google-leases" }
  expect_failures = [var.name]
}

run "name_containing_zero_spelling_of_google_is_rejected" {
  command = plan
  variables { name = "my-g00gle-leases" }
  expect_failures = [var.name]
}

run "name_near_reserved_strings" {
  command = plan
  variables { name = "goo-xgoog-googl" }
  assert {
    condition     = alltrue([for region, b in google_storage_bucket.leases : startswith(b.name, "goo-xgoog-googl-${region}-")])
    error_message = "A name that neither starts with goog nor contains a spelling of google must be accepted as the bucket prefix."
  }
}

# Label rules apply to the final labels map. Overriding the module's own keys
# with their default values keeps the count independent of which keys the
# module adds. The limit is 63, one below the bucket's 64, because the provider
# adds goog-terraform-provisioned on create.
run "labels_at_limits" {
  command = plan
  variables {
    labels = merge(
      { for i in range(55) : "key-${i}" => "value-${i}" },
      {
        terraform-module                        = "regional-leasepool"
        name                                    = "maintenance"
        team                                    = "platform"
        squad                                   = "platform"
        (replace(format("%63s", ""), " ", "k")) = replace(format("%63s", ""), " ", "v")
        empty                                   = ""
        owner                                   = "équipe"
        "a_b-0"                                 = "x_y-9"
      },
    )
  }
  assert {
    condition     = alltrue([for b in google_storage_bucket.leases : length(b.labels) == 63 && b.labels["owner"] == "équipe" && b.labels["empty"] == ""])
    error_message = "Each bucket must carry all 63 labels."
  }
}

run "labels_over_count_limit_are_rejected" {
  command = plan
  variables {
    labels = merge(
      { for i in range(60) : "key-${i}" => "value" },
      { terraform-module = "regional-leasepool", name = "maintenance", team = "platform", squad = "platform" },
    )
  }
  expect_failures = [google_storage_bucket.leases]
}

# The provider rejects keys outside [a-z0-9_-]{1,63} at plan; a leading digit
# passes it but not the bucket label rules.
run "label_key_must_start_with_letter" {
  command = plan
  variables { labels = { "1key" = "value" } }
  expect_failures = [google_storage_bucket.leases]
}

run "label_value_over_length_limit_is_rejected" {
  command = plan
  variables { labels = { key = replace(format("%64s", ""), " ", "v") } }
  expect_failures = [google_storage_bucket.leases]
}

run "label_value_rejects_uppercase" {
  command = plan
  variables { labels = { key = "Value" } }
  expect_failures = [google_storage_bucket.leases]
}

run "label_value_rejects_period" {
  command = plan
  variables { labels = { key = "v1.2" } }
  expect_failures = [google_storage_bucket.leases]
}

# The bucket names embed the random suffix and the grants reference the
# created buckets, so both are known only after apply.
run "apply_wires_buckets_grants_and_output" {
  command = apply
  assert {
    condition     = output.buckets == { for region in keys(var.regions) : region => "maintenance-${region}-${random_id.suffix.hex}" }
    error_message = "The output must map each region to its bucket, named with the random suffix."
  }
  assert {
    condition     = alltrue([for region, b in google_storage_bucket.leases : b.name == output.buckets[region] && lower(b.location) == region])
    error_message = "Each region's bucket must be the one the output names."
  }
  assert {
    condition     = alltrue([for region, g in google_storage_bucket_iam_member.participant : g.bucket == google_storage_bucket.leases[region].name && g.member == var.identity])
    error_message = "Each grant must target its region's bucket and the supplied identity."
  }
}

# team may be null; its squad label value is then null and the label check
# skips it.
run "null_team_plans" {
  command = plan
  variables { team = null }
  assert {
    condition     = alltrue([for b in google_storage_bucket.leases : b.labels["squad"] == null && b.labels["name"] == "maintenance"])
    error_message = "A null team must plan with a null squad label value."
  }
}
