# Copyright 2026 Chainguard, Inc.
# SPDX-License-Identifier: Apache-2.0
#
# Run in CI by .chainguard/ci/tf-module-tests.yaml.
#
# secure_default_node_pool configures the temporary default pool GKE creates
# with the cluster. Unset, the cluster renders no node_config, so existing
# callers keep their plan.

mock_provider "google" {
  mock_resource "google_container_cluster" {
    override_during = plan
    defaults = {
      id       = "projects/fixture-project/locations/us-central1/clusters/fixture"
      location = "us-central1"
    }
  }
  mock_resource "google_service_account" {
    override_during = plan
    defaults = {
      id    = "projects/fixture-project/serviceAccounts/fixture-us-central1@fixture-project.iam.gserviceaccount.com"
      email = "fixture-us-central1@fixture-project.iam.gserviceaccount.com"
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
  pools      = { plain = {} }
}

run "default_renders_no_node_config" {
  command = plan

  assert {
    condition     = length(google_container_cluster.this.node_config) == 0
    error_message = "the cluster must render no node_config unless secure_default_node_pool is set"
  }

  assert {
    condition     = output.default_node_pool_service_account == null && output.default_node_pool_shielded_instance_config == null
    error_message = "the default pool outputs must be null when no node_config renders"
  }

  assert {
    condition     = output.node_service_account_impersonation_member == null
    error_message = "node_service_account_impersonation_member must be null when service_account_impersonation_email is unset"
  }
}

run "impersonation_member_reports_the_binding" {
  command = plan

  variables {
    service_account_impersonation_email = "deployer@fixture-project.iam.gserviceaccount.com"
  }

  assert {
    condition     = output.node_service_account_impersonation_member == "serviceAccount:deployer@fixture-project.iam.gserviceaccount.com"
    error_message = "node_service_account_impersonation_member must carry the member bound serviceAccountUser on the node account"
  }
}

run "secure_default_pool_runs_shielded_as_node_account" {
  command = plan

  variables {
    secure_default_node_pool = true
  }

  assert {
    condition     = google_container_cluster.this.node_config[0].service_account == "fixture-us-central1@fixture-project.iam.gserviceaccount.com"
    error_message = "the default pool must run as the module's node service account"
  }

  assert {
    condition = google_container_cluster.this.node_config[0].shielded_instance_config == tolist([{
      enable_secure_boot          = true
      enable_integrity_monitoring = true
    }])
    error_message = "the default pool must turn on Secure Boot and integrity monitoring"
  }

  assert {
    condition     = google_container_cluster.this.node_config[0].workload_metadata_config[0].mode == "GKE_METADATA"
    error_message = "the default pool must run the GKE metadata server"
  }

  assert {
    condition = google_container_cluster.this.node_config[0].metadata == tomap({
      disable-legacy-endpoints = "true"
      block-project-ssh-keys   = "true"
    })
    error_message = "the default pool must set the same instance metadata as the node pools"
  }

  assert {
    condition = output.default_node_pool_service_account == "fixture-us-central1@fixture-project.iam.gserviceaccount.com" && output.default_node_pool_shielded_instance_config == {
      enable_secure_boot          = true
      enable_integrity_monitoring = true
    }
    error_message = "the default pool outputs must report the rendered service account and shielded config"
  }
}

# The next two runs apply the same cluster twice, turning the flag on in the
# second. node_config is in ignore_changes, so the second apply leaves the
# cluster's node_config as the first one stored it: none. Without the ignore,
# the second apply would write the block into state, the change that would
# replace a real cluster, since node_config is ForceNew. Mocked providers
# never plan the replacement itself, so this checks the ignore, not the
# ForceNew.
#
# The file's mocks fix values at plan, which leaves these resources' other
# computed attributes to change between plan and apply. These runs fix them
# at apply instead, as writable_cgroups.tftest.hcl does.
run "existing_cluster" {
  command = apply
  module {
    source = "./tests/lifecycle"
  }

  override_resource {
    target          = google_container_cluster.this
    override_during = apply
    values = {
      id       = "projects/fixture-project/locations/us-central1/clusters/fixture"
      location = "us-central1"
    }
  }

  override_resource {
    target          = google_service_account.cluster_default
    override_during = apply
    values = {
      email = "fixture-us-central1@fixture-project.iam.gserviceaccount.com"
    }
  }
}

run "enabling_on_existing_cluster_changes_nothing" {
  command = apply
  module {
    source = "./tests/lifecycle"
  }

  variables {
    secure_default_node_pool = true
  }

  override_resource {
    target          = google_container_cluster.this
    override_during = apply
    values = {
      id       = "projects/fixture-project/locations/us-central1/clusters/fixture"
      location = "us-central1"
    }
  }

  override_resource {
    target          = google_service_account.cluster_default
    override_during = apply
    values = {
      email = "fixture-us-central1@fixture-project.iam.gserviceaccount.com"
    }
  }

  assert {
    condition     = length(google_container_cluster.this.node_config) == 0
    error_message = "secure_default_node_pool must not change an existing cluster's node_config, which is ForceNew; keep node_config in the cluster's ignore_changes"
  }
}
