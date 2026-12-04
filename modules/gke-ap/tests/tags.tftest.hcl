# Copyright 2026 Chainguard, Inc.
# SPDX-License-Identifier: Apache-2.0

mock_provider "google" {
  mock_resource "google_container_cluster" {
    override_during = plan
    defaults = {
      id       = "projects/fixture-project/locations/us-central1/clusters/fixture"
      location = "us-central1"
    }
  }
  mock_resource "google_service_account" {
    defaults = {
      email = "fixture-gke-default@fixture-project.iam.gserviceaccount.com"
    }
  }
  mock_resource "google_tags_location_tag_binding" {
    defaults = {
      name = "tagBindings/fixture"
    }
  }
}

variables {
  name       = "fixture"
  project    = "fixture-project"
  network    = "fixture-network"
  region     = "us-central1"
  team       = "fixture"
  subnetwork = "fixture-subnetwork"
}

run "resource_manager_tags_default_to_empty" {
  command = plan

  assert {
    condition     = length(google_tags_location_tag_binding.cluster) == 0
    error_message = "default resource_manager_tags must create no tag bindings"
  }
}

run "resource_manager_tags_bind_cluster" {
  command = plan

  variables {
    resource_manager_tags = { "tagKeys/123" = "tagValues/456" }
  }

  assert {
    condition     = google_tags_location_tag_binding.cluster["tagKeys/123"].parent == "//container.googleapis.com/projects/fixture-project/locations/us-central1/clusters/fixture"
    error_message = "GKE tag binding must use the documented cluster full resource name"
  }

  assert {
    condition     = google_tags_location_tag_binding.cluster["tagKeys/123"].location == "us-central1"
    error_message = "GKE tag binding must use the cluster location"
  }

  assert {
    condition     = google_tags_location_tag_binding.cluster["tagKeys/123"].tag_value == "tagValues/456"
    error_message = "GKE tag binding must preserve the requested tag value"
  }
}

run "namespaced_tag_value_is_rejected" {
  command = plan

  variables {
    resource_manager_tags = { "tagKeys/123" = "fixture-project/env/prod" }
  }

  expect_failures = [var.resource_manager_tags]
}

run "fifty_tags_bind" {
  command = plan

  variables {
    resource_manager_tags = { for i in range(50) : "tagKeys/${i}" => "tagValues/${i}" }
  }

  assert {
    condition     = length(google_tags_location_tag_binding.cluster) == 50
    error_message = "50 tags, the per-resource limit, must plan"
  }
}

run "fifty_one_tags_are_rejected" {
  command = plan

  variables {
    resource_manager_tags = { for i in range(51) : "tagKeys/${i}" => "tagValues/${i}" }
  }

  expect_failures = [var.resource_manager_tags]
}

run "tag_key_without_a_parent_is_rejected" {
  command = plan

  variables {
    resource_manager_tags = { "env" = "tagValues/456" }
  }

  expect_failures = [var.resource_manager_tags]
}

run "tag_value_without_a_key_is_rejected" {
  command = plan

  variables {
    resource_manager_tags = { "tagKeys/123" = "fixture-project/prod" }
  }

  expect_failures = [var.resource_manager_tags]
}

# The file's cluster mock fills computed values at plan, which apply would
# then contradict, so this run mocks them at apply only.
run "apply_binds_the_created_cluster" {
  command = apply

  variables {
    resource_manager_tags = { "tagKeys/123" = "tagValues/456" }
  }

  override_resource {
    target          = google_container_cluster.this
    override_during = apply
    values = {
      id       = "projects/fixture-project/locations/us-central1/clusters/fixture"
      location = "us-central1"
    }
  }

  assert {
    condition = (
      google_tags_location_tag_binding.cluster["tagKeys/123"].name == "tagBindings/fixture" &&
      google_tags_location_tag_binding.cluster["tagKeys/123"].parent == "//container.googleapis.com/projects/fixture-project/locations/us-central1/clusters/fixture"
    )
    error_message = "the binding must be created on the cluster"
  }
}
