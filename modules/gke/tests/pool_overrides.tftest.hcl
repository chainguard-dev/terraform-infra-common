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
  name                       = "fixture"
  project                    = "fixture-project"
  network                    = "fixture-network"
  region                     = "us-central1"
  team                       = "fixture"
  subnetwork                 = "fixture-subnetwork"
  node_resource_manager_tags = { "tagKeys/123" = "tagValues/456" }
}

run "pools_inherit_module_tags_and_team_by_default" {
  command = plan

  variables {
    pools = { p = {} }
  }

  assert {
    condition     = google_container_node_pool.pools["p"].node_config[0].resource_manager_tags["tagKeys/123"] == "tagValues/456"
    error_message = "a pool with no override must carry the module-wide node tags"
  }

  assert {
    condition     = google_container_node_pool.pools["p"].node_config[0].resource_labels["team"] == "fixture" && google_container_node_pool.pools["p"].node_config[0].resource_labels["squad"] == "fixture"
    error_message = "a pool with no override must carry var.team as its squad and team labels"
  }
}

run "empty_pool_tags_clear_only_that_pool" {
  command = plan

  variables {
    pools = {
      held = { node_resource_manager_tags = {} }
      p    = {}
    }
  }

  assert {
    condition     = google_container_node_pool.pools["held"].node_config[0].resource_manager_tags == null
    error_message = "node_resource_manager_tags = {} must leave the pool with no node tags"
  }

  assert {
    condition     = google_container_node_pool.pools["p"].node_config[0].resource_manager_tags["tagKeys/123"] == "tagValues/456"
    error_message = "other pools must keep the module-wide node tags"
  }
}

run "pool_tags_replace_module_tags" {
  command = plan

  variables {
    pools = {
      p = { node_resource_manager_tags = { "tagKeys/789" = "tagValues/12" } }
    }
  }

  assert {
    condition     = google_container_node_pool.pools["p"].node_config[0].resource_manager_tags == tomap({ "tagKeys/789" = "tagValues/12" })
    error_message = "a pool's own node tags must replace the module-wide map"
  }
}

run "team_override_changes_only_that_pool" {
  command = plan

  variables {
    pools = {
      held = { team = "other" }
      p    = {}
    }
  }

  assert {
    condition     = google_container_node_pool.pools["held"].node_config[0].resource_labels["team"] == "other" && google_container_node_pool.pools["held"].node_config[0].resource_labels["squad"] == "other"
    error_message = "a pool's team must set its squad and team labels"
  }

  assert {
    condition     = google_container_node_pool.pools["p"].node_config[0].resource_labels["team"] == "fixture" && google_container_node_pool.pools["p"].node_config[0].resource_labels["squad"] == "fixture"
    error_message = "other pools must keep var.team"
  }
}

run "product_override_changes_only_that_pool" {
  command = plan

  variables {
    product = "fixture-product"
    pools = {
      held = { product = "other" }
      none = { product = "" }
      p    = {}
    }
  }

  assert {
    condition     = google_container_node_pool.pools["held"].node_config[0].resource_labels["product"] == "other"
    error_message = "a pool's product must set its product label"
  }

  assert {
    condition     = !contains(keys(google_container_node_pool.pools["none"].node_config[0].resource_labels), "product")
    error_message = "product = \"\" must leave the pool with no product label"
  }

  assert {
    condition     = google_container_node_pool.pools["p"].node_config[0].resource_labels["product"] == "fixture-product"
    error_message = "other pools must keep var.product"
  }
}

run "product_override_wins_over_labels" {
  command = plan

  variables {
    labels = { product = "from-labels" }
    pools = {
      held = { product = "other" }
      none = { product = "" }
      p    = {}
    }
  }

  assert {
    condition     = google_container_node_pool.pools["held"].node_config[0].resource_labels["product"] == "other"
    error_message = "a pool's product must replace a product in var.labels"
  }

  assert {
    condition     = !contains(keys(google_container_node_pool.pools["none"].node_config[0].resource_labels), "product")
    error_message = "product = \"\" must clear a product in var.labels"
  }

  assert {
    condition     = google_container_node_pool.pools["p"].node_config[0].resource_labels["product"] == "from-labels"
    error_message = "a pool with no product must keep var.labels' product"
  }
}

run "cluster_labels_reach_only_the_cluster" {
  command = plan

  variables {
    labels         = { team = "x" }
    cluster_labels = { service = "svc" }
    pools          = { p = {} }
  }

  assert {
    condition     = google_container_cluster.this.resource_labels["service"] == "svc"
    error_message = "cluster_labels must merge into the cluster's resource_labels"
  }

  assert {
    condition     = !contains(keys(google_container_node_pool.pools["p"].node_config[0].resource_labels), "service")
    error_message = "cluster_labels must never reach node pool resource_labels"
  }
}

run "refuses_malformed_pool_tags" {
  command = plan

  variables {
    pools = {
      p = { node_resource_manager_tags = { "owner" = "me" } }
    }
  }

  expect_failures = [var.pools]
}
