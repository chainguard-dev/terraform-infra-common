# Copyright 2026 Chainguard, Inc.
# SPDX-License-Identifier: Apache-2.0

mock_provider "google" {
  mock_resource "google_container_cluster" {
    defaults = {
      id       = "projects/fixture-project/locations/us-central1/clusters/fixture"
      endpoint = "203.0.113.10"
    }
  }
  mock_resource "google_service_account" {
    defaults = {
      email = "fixture-gke-default@fixture-project.iam.gserviceaccount.com"
      id    = "projects/fixture-project/serviceAccounts/fixture-gke-default@fixture-project.iam.gserviceaccount.com"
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

run "defaults_plan_a_regional_autopilot_cluster" {
  command = plan

  assert {
    condition = (
      google_container_cluster.this.name == "fixture" &&
      google_container_cluster.this.location == "us-central1" &&
      google_container_cluster.this.enable_autopilot &&
      google_container_cluster.this.release_channel[0].channel == "REGULAR" &&
      google_container_cluster.this.workload_identity_config[0].workload_pool == "fixture-project.svc.id.goog"
    )
    error_message = "the cluster must be a regional Autopilot cluster on REGULAR with workload identity."
  }
  assert {
    condition     = google_service_account.cluster_default.account_id == "fixture-gke-default"
    error_message = "the node service account must be named <name>-gke-default."
  }
  assert {
    condition     = toset(keys(google_project_iam_member.cluster)) == toset(["gcr", "acr", "log-writer", "metrics-writer", "monitoring-viewer"])
    error_message = "the node service account must get exactly the default grants."
  }
  assert {
    condition = google_container_cluster.this.resource_labels == tomap({
      gke-ap           = "fixture"
      terraform-module = "gke-ap"
      squad            = "fixture"
    })
    error_message = "the cluster must carry the module's name and squad labels."
  }
}

run "zones_in_the_region_plan" {
  command = plan

  variables {
    zones = ["us-central1-a", "us-central1-f"]
  }

  assert {
    condition     = toset(google_container_cluster.this.node_locations) == toset(["us-central1-a", "us-central1-f"])
    error_message = "zones of the cluster region must reach node_locations."
  }
}

run "zone_in_another_region_is_rejected" {
  command = plan

  variables {
    zones = ["us-central1-a", "europe-west1-b"]
  }

  expect_failures = [var.zones]
}

run "documented_release_channels_plan" {
  command = plan

  variables {
    release_channel = "STABLE"
  }

  assert {
    condition     = google_container_cluster.this.release_channel[0].channel == "STABLE"
    error_message = "the STABLE channel must plan."
  }
}

run "rapid_release_channel_plans" {
  command = plan

  variables {
    release_channel = "RAPID"
  }

  assert {
    condition     = google_container_cluster.this.release_channel[0].channel == "RAPID"
    error_message = "the RAPID channel must plan."
  }
}

run "extended_release_channel_is_rejected" {
  command = plan

  variables {
    release_channel = "EXTENDED"
  }

  expect_failures = [var.release_channel]
}

run "unspecified_release_channel_is_rejected" {
  command = plan

  variables {
    release_channel = "UNSPECIFIED"
  }

  expect_failures = [var.release_channel]
}

run "extra_roles_add_grants" {
  command = plan

  variables {
    extra_roles = {
      workload-identity = "roles/iam.workloadIdentityUser"
      custom            = "projects/fixture-project/roles/fixture"
      org-custom        = "organizations/123456789/roles/fixture"
    }
  }

  assert {
    condition = (
      google_project_iam_member.cluster["workload-identity"].role == "roles/iam.workloadIdentityUser" &&
      google_project_iam_member.cluster["custom"].role == "projects/fixture-project/roles/fixture" &&
      google_project_iam_member.cluster["org-custom"].role == "organizations/123456789/roles/fixture" &&
      google_project_iam_member.cluster["gcr"].role == "roles/storage.objectViewer"
    )
    error_message = "extra roles must be granted alongside the defaults."
  }
}

run "extra_role_that_is_not_a_role_name_is_rejected" {
  command = plan

  variables {
    extra_roles = { fixture = "storage.objectViewer" }
  }

  expect_failures = [var.extra_roles]
}

run "extra_role_reusing_a_default_key_replaces_that_grant" {
  command = plan

  variables {
    extra_roles = { acr = "roles/artifactregistry.writer" }
  }

  assert {
    condition = (
      google_project_iam_member.cluster["acr"].role == "roles/artifactregistry.writer" &&
      length(google_project_iam_member.cluster) == 5
    )
    error_message = "an extra role under a default key must replace that default grant."
  }
}

run "name_of_18_characters_plans" {
  command = plan

  variables {
    name = replace(format("%18s", ""), " ", "g")
  }

  assert {
    condition     = length(google_service_account.cluster_default.account_id) == 30
    error_message = "an 18 character name gives a 30 character service account ID and must plan."
  }
}

run "name_of_19_characters_is_rejected" {
  command = plan

  variables {
    name = replace(format("%19s", ""), " ", "g")
  }

  expect_failures = [var.name]
}

run "name_starting_with_a_digit_is_rejected" {
  command = plan

  variables {
    name = "1fixture"
  }

  expect_failures = [var.name]
}

run "uppercase_name_is_rejected" {
  command = plan

  variables {
    name = "Fixture"
  }

  expect_failures = [var.name]
}

run "team_that_is_not_a_label_value_is_rejected" {
  command = plan

  variables {
    team = "Fixture Team"
  }

  expect_failures = [google_container_cluster.this]
}

run "squad_label_value_at_63_characters_plans" {
  command = plan

  variables {
    team = replace(format("%63s", ""), " ", "t")
  }

  assert {
    condition     = length(google_container_cluster.this.resource_labels["squad"]) == 63
    error_message = "a 63 character team, written as the squad label, must plan."
  }
}

run "squad_label_value_over_63_characters_is_rejected" {
  command = plan

  variables {
    team = replace(format("%64s", ""), " ", "t")
  }

  expect_failures = [google_container_cluster.this]
}


run "unset_team_plans" {
  command = plan

  variables {
    team = null
  }

  assert {
    condition     = google_container_cluster.this.resource_labels["gke-ap"] == "fixture"
    error_message = "a null team, which leaves its label empty, must plan."
  }
}

run "apply_grants_the_created_node_service_account" {
  command = apply

  assert {
    condition = (
      output.cluster_id == "projects/fixture-project/locations/us-central1/clusters/fixture" &&
      output.cluster_name == "fixture" &&
      output.service_account_email == "fixture-gke-default@fixture-project.iam.gserviceaccount.com"
    )
    error_message = "the outputs must expose the created cluster and its node service account."
  }
  assert {
    condition     = nonsensitive(output.cluster_endpoint) == "203.0.113.10"
    error_message = "the endpoint output must expose the created cluster's endpoint."
  }

  assert {
    condition = (
      google_container_cluster.this.cluster_autoscaling[0].auto_provisioning_defaults[0].service_account == "fixture-gke-default@fixture-project.iam.gserviceaccount.com" &&
      google_project_iam_member.cluster["log-writer"].member == "serviceAccount:fixture-gke-default@fixture-project.iam.gserviceaccount.com"
    )
    error_message = "Autopilot nodes must run as the created service account, which must get the default grants."
  }
}
