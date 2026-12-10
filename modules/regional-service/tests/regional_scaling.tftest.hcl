# Copyright 2026 Chainguard, Inc.
# SPDX-License-Identifier: Apache-2.0

# Plan-only tests for regional-scaling: a region in the map takes its own
# instance bounds, and every other region keeps scaling unchanged.

mock_provider "google-beta" {}

mock_provider "google" {}

variables {
  project_id = "fixture-project"
  name       = "fixture"
  regions = {
    "us-central1" = {
      network = "projects/fixture-project/global/networks/fixture"
      subnet  = "projects/fixture-project/regions/us-central1/subnetworks/fixture"
    }
    "us-west1" = {
      network = "projects/fixture-project/global/networks/fixture"
      subnet  = "projects/fixture-project/regions/us-west1/subnetworks/fixture"
    }
  }
  service_account       = "fixture@fixture-project.iam.gserviceaccount.com"
  notification_channels = []
  team                  = "fixture"
  containers = {
    "main" = {
      image = "cgr.dev/chainguard/static:latest"
      ports = [{ container_port = 8080 }]
    }
  }
}

run "without_overrides_every_region_keeps_scaling" {
  command = plan

  variables {
    scaling = { min_instances = 1, max_instances = 10, service_max_instances = 10 }
  }

  assert {
    condition = alltrue([for r in ["us-central1", "us-west1"] :
      google_cloud_run_v2_service.this[r].template[0].scaling[0].max_instance_count == 10 &&
      google_cloud_run_v2_service.this[r].template[0].scaling[0].min_instance_count == 1 &&
      google_cloud_run_v2_service.this[r].scaling[0].max_instance_count == 10
    ])
    error_message = "with regional-scaling unset, every region must use scaling"
  }
}

run "override_applies_to_its_region_only" {
  command = plan

  variables {
    scaling          = { min_instances = 1, max_instances = 10, service_max_instances = 10 }
    regional-scaling = { "us-central1" = { max_instances = 20, service_max_instances = 20 } }
  }

  assert {
    condition     = google_cloud_run_v2_service.this["us-central1"].template[0].scaling[0].max_instance_count == 20 && google_cloud_run_v2_service.this["us-central1"].scaling[0].max_instance_count == 20
    error_message = "us-central1 must take its override for both the revision and the service cap"
  }

  assert {
    condition     = google_cloud_run_v2_service.this["us-central1"].template[0].scaling[0].min_instance_count == 1
    error_message = "a field the override leaves unset must keep scaling's value"
  }

  assert {
    condition     = google_cloud_run_v2_service.this["us-west1"].template[0].scaling[0].max_instance_count == 10 && google_cloud_run_v2_service.this["us-west1"].scaling[0].max_instance_count == 10
    error_message = "a region absent from regional-scaling must keep scaling"
  }
}

run "override_can_add_a_service_cap" {
  command = plan

  variables {
    regional-scaling = { "us-west1" = { service_max_instances = 15 } }
  }

  assert {
    condition     = length(google_cloud_run_v2_service.this["us-central1"].scaling) == 0 && google_cloud_run_v2_service.this["us-west1"].scaling[0].max_instance_count == 15
    error_message = "a service cap set only by the override must render in that region only"
  }
}

run "rejects_an_unknown_region" {
  command = plan

  variables {
    regional-scaling = { "europe-west1" = { max_instances = 5 } }
  }

  expect_failures = [var.regional-scaling]
}
