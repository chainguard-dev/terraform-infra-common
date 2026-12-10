# Copyright 2026 Chainguard, Inc.
# SPDX-License-Identifier: Apache-2.0

# regional-go-service must forward regional-scaling to regional-service. If the
# input is dropped, a region's override is silently ignored and the region
# plans back to scaling. The rendered limits are read through the scaling
# output, because test assertions cannot reference resources inside child
# modules.

mock_provider "google-beta" {}
mock_provider "ko" {}
mock_provider "cosign" {}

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
      source = {
        working_dir = "."
        importpath  = "example.com/fixture/cmd/app"
      }
      ports = [{ container_port = 8080 }]
    }
  }
  scaling = { max_instances = 10, service_max_instances = 10 }
}

run "forwards_regional_scaling" {
  command = plan

  variables {
    regional-scaling = { "us-central1" = { max_instances = 20, service_max_instances = 20 } }
  }

  assert {
    condition     = output.scaling["us-central1"].max_instances == 20 && output.scaling["us-central1"].service_max_instances == 20
    error_message = "us-central1 must render its regional-scaling override"
  }

  assert {
    condition     = output.scaling["us-west1"].max_instances == 10 && output.scaling["us-west1"].service_max_instances == 10
    error_message = "a region absent from regional-scaling must keep scaling"
  }
}
