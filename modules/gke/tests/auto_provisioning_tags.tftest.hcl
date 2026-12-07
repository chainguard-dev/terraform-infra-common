# Copyright 2026 Chainguard, Inc.
# SPDX-License-Identifier: Apache-2.0
#
# Run in CI by the tf-module-tests check in .chainguard/ci/tf-module-tests.yaml.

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
  name                = "fixture"
  project             = "fixture-project"
  network             = "fixture-network"
  region              = "us-central1"
  team                = "fixture"
  subnetwork          = "fixture-subnetwork"
  pools               = {}
  cluster_autoscaling = true
  # The module has no default for memory limits once auto-provisioning is on.
  cluster_autoscaling_memory_limits = {}
}

run "no_node_pool_auto_config_by_default" {
  command = plan

  assert {
    condition     = length(google_container_cluster.this.node_pool_auto_config) == 0
    error_message = "empty auto_provisioning_network_tags must render no node_pool_auto_config block, so existing callers plan no change"
  }

  assert {
    condition     = output.auto_provisioning_network_tags == null
    error_message = "the auto_provisioning_network_tags output must be null when no tags are set"
  }
}

run "tags_reach_auto_provisioned_pools" {
  command = plan

  variables {
    auto_provisioning_network_tags = ["egress-inet", "fixture"]
  }

  assert {
    condition     = output.auto_provisioning_network_tags == tolist(["egress-inet", "fixture"])
    error_message = "the tags must render in node_pool_auto_config.network_tags"
  }
}

run "resource_manager_tags_reach_auto_provisioned_pools" {
  command = plan

  variables {
    node_resource_manager_tags = { "tagKeys/123" = "tagValues/456" }
  }

  assert {
    condition     = output.auto_provisioning_resource_manager_tags == tomap({ "tagKeys/123" = "tagValues/456" }) && output.auto_provisioning_network_tags == null
    error_message = "node_resource_manager_tags must reach node_pool_auto_config.resource_manager_tags with auto-provisioning on, without network tags"
  }
}

run "resource_manager_tags_stay_off_clusters_without_auto_provisioning" {
  command = plan

  variables {
    cluster_autoscaling        = false
    node_resource_manager_tags = { "tagKeys/123" = "tagValues/456" }
  }

  assert {
    condition     = length(google_container_cluster.this.node_pool_auto_config) == 0
    error_message = "a cluster without auto-provisioning must render no node_pool_auto_config block, so fixed-pool callers plan no change"
  }
}

# The block holds both inputs while either is set, so the network tags left
# out while Resource Manager tags are set render as no network_tags, which
# clears them from the pools, as the variables document.
run "network_tags_left_out_beside_resource_manager_tags_render_none" {
  command = plan

  variables {
    auto_provisioning_network_tags = []
    node_resource_manager_tags     = { "tagKeys/123" = "tagValues/456" }
  }

  assert {
    condition     = length(google_container_cluster.this.node_pool_auto_config) == 1 && length(google_container_cluster.this.node_pool_auto_config[0].network_tags) == 0
    error_message = "with Resource Manager tags set and no network tags, the block must stay and render no network_tags"
  }
}
