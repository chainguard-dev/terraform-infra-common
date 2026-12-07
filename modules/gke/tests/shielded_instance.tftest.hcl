# Copyright 2026 Chainguard, Inc.
# SPDX-License-Identifier: Apache-2.0
#
# Run in CI by .chainguard/ci/tf-module-tests.yaml.
#
# The shielded-instance outputs read what the cluster and node pools render,
# so a caller can assert on what GKE receives rather than on its own locals.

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
    verified = {
      enable_secure_boot          = true
      enable_integrity_monitoring = true
    }
  }
}

run "pools_report_their_rendered_shielded_config" {
  command = plan

  assert {
    condition = output.node_pool_shielded_instance_configs == {
      plain    = { enable_secure_boot = false, enable_integrity_monitoring = true }
      verified = { enable_secure_boot = true, enable_integrity_monitoring = true }
    }
    error_message = "node_pool_shielded_instance_configs must carry each pool's rendered shielded_instance_config, defaults included"
  }

  assert {
    condition     = output.auto_provisioning_shielded_instance_config == null
    error_message = "auto_provisioning_shielded_instance_config must be null when node auto-provisioning is off"
  }
}

run "auto_provisioning_reports_its_rendered_shielded_config" {
  command = plan

  variables {
    cluster_autoscaling               = true
    cluster_autoscaling_memory_limits = {}
    cluster_autoscaling_provisioning_defaults = {
      shielded_instance_config = {
        enable_secure_boot          = true
        enable_integrity_monitoring = true
      }
    }
  }

  assert {
    condition     = output.auto_provisioning_shielded_instance_config == { enable_secure_boot = true, enable_integrity_monitoring = true }
    error_message = "auto_provisioning_shielded_instance_config must carry the rendered auto_provisioning_defaults shielded_instance_config"
  }
}

run "auto_provisioning_without_shielded_config_reports_null" {
  command = plan

  variables {
    cluster_autoscaling               = true
    cluster_autoscaling_memory_limits = {}
    cluster_autoscaling_provisioning_defaults = {
      disk_size = 100
    }
  }

  assert {
    condition     = output.auto_provisioning_shielded_instance_config == null
    error_message = "auto_provisioning_shielded_instance_config must be null when the defaults render no shielded_instance_config block"
  }
}
