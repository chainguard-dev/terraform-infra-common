# Copyright 2026 Chainguard, Inc.
# SPDX-License-Identifier: Apache-2.0
#
# Run in CI by .github/workflows/tf-module-tests.yaml.

mock_provider "google" {
  mock_resource "google_container_cluster" {
    override_during = plan
    defaults = {
      id       = "projects/fixture-project/locations/us-central1/clusters/fixture"
      location = "us-central1"
    }
  }
}

mock_provider "google-beta" {}

variables {
  name       = "fixture"
  project    = "fixture-project"
  network    = "fixture-network"
  region     = "us-central1"
  team       = "fixture"
  subnetwork = "fixture-subnetwork"
  pools = {
    plain = {}
    private = {
      network_config = {
        enable_private_nodes = true
      }
    }
    on-range = {
      network_config = {
        enable_private_nodes = true
        create_pod_range     = false
        pod_range            = "x"
      }
    }
  }
}

run "named_range_passes_through" {
  command = plan

  assert {
    condition     = google_container_node_pool.pools["on-range"].network_config[0].pod_range == "x"
    error_message = "pod_range must carry through to the node pool's network_config"
  }

  assert {
    condition     = google_container_node_pool.pools["on-range"].network_config[0].create_pod_range == false
    error_message = "a pool on a named range must not ask GKE to create one"
  }
}

# The provider computes pod_range, so an unset one is unknown on the
# planned resource and cannot be asserted there. The module's part is
# passing null, which leaves the pool on the cluster's pod range.
run "unset_range_stays_null" {
  command = plan

  assert {
    condition     = var.pools["private"].network_config.pod_range == null
    error_message = "pod_range must default to null so existing pools stay on the cluster's pod range"
  }

  assert {
    condition     = length(google_container_node_pool.pools["plain"].network_config) == 0
    error_message = "a pool without network_config must still render no network_config block"
  }
}
