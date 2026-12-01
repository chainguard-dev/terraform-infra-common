# Copyright 2026 Chainguard, Inc.
# SPDX-License-Identifier: Apache-2.0
#
# Run in CI by .chainguard/ci/tf-module-tests.yaml.

mock_provider "google" {}
mock_provider "google-beta" {}

variables {
  name       = "fixture"
  project    = "fixture-project"
  network    = "fixture-network"
  region     = "us-central1"
  team       = "fixture"
  subnetwork = "fixture-subnetwork"
  pools      = {}
}

run "allow_all_by_default" {
  command = plan

  assert {
    condition = [
      for b in google_container_cluster.this.master_authorized_networks_config[0].cidr_blocks : [b.cidr_block, b.display_name]
    ] == [["0.0.0.0/0", "Everywhere"]]
    error_message = "an unset master_authorized_networks must keep the single 0.0.0.0/0 Everywhere entry"
  }

  assert {
    condition     = output.master_authorized_networks == [{ cidr_block = "0.0.0.0/0", display_name = "Everywhere" }]
    error_message = "the master_authorized_networks output must read the rendered allow-all entry"
  }

  assert {
    condition     = output.cluster_dns_endpoint == null && output.dns_endpoint_allow_external_traffic == null
    error_message = "an unset dns_endpoint_allow_external_traffic must render no DNS endpoint config"
  }
}

run "restricted_with_dns_endpoint" {
  command = plan

  variables {
    master_authorized_networks          = []
    gcp_public_cidrs_access_enabled     = false
    dns_endpoint_allow_external_traffic = true
  }

  assert {
    condition     = length(google_container_cluster.this.master_authorized_networks_config[0].cidr_blocks) == 0
    error_message = "an empty master_authorized_networks must render no cidr_blocks"
  }

  assert {
    condition     = google_container_cluster.this.master_authorized_networks_config[0].gcp_public_cidrs_access_enabled == false
    error_message = "gcp_public_cidrs_access_enabled must carry through"
  }

  assert {
    condition     = google_container_cluster.this.control_plane_endpoints_config[0].dns_endpoint_config[0].allow_external_traffic == true
    error_message = "dns_endpoint_allow_external_traffic must render the DNS endpoint config"
  }

  assert {
    condition     = output.master_authorized_networks == []
    error_message = "the master_authorized_networks output must read the rendered, empty list"
  }

  assert {
    condition     = output.gcp_public_cidrs_access_enabled == false
    error_message = "the gcp_public_cidrs_access_enabled output must read the rendered flag"
  }

  assert {
    condition     = output.dns_endpoint_allow_external_traffic == true
    error_message = "the dns_endpoint_allow_external_traffic output must read the rendered DNS endpoint config"
  }
}

run "dns_endpoint_output_reads_the_cluster" {
  command = plan

  variables {
    dns_endpoint_allow_external_traffic = false
  }

  override_resource {
    target          = google_container_cluster.this
    override_during = plan
    values = {
      control_plane_endpoints_config = {
        dns_endpoint_config = {
          endpoint = "gke-fixture.us-central1.gke.goog"
        }
      }
    }
  }

  assert {
    condition     = output.cluster_dns_endpoint == "gke-fixture.us-central1.gke.goog"
    error_message = "cluster_dns_endpoint must read the DNS endpoint from the rendered cluster"
  }

  assert {
    condition     = output.dns_endpoint_allow_external_traffic == false
    error_message = "an explicit false must reach the rendered DNS endpoint config"
  }
}

run "named_networks_ride_through" {
  command = plan

  variables {
    master_authorized_networks = [
      { cidr_block = "203.0.113.0/24", display_name = "office" },
    ]
    gcp_public_cidrs_access_enabled = false
  }

  assert {
    condition = [
      for b in google_container_cluster.this.master_authorized_networks_config[0].cidr_blocks : [b.cidr_block, b.display_name]
    ] == [["203.0.113.0/24", "office"]]
    error_message = "master_authorized_networks entries must replace the allow-all entry"
  }
}

run "rejects_a_malformed_cidr" {
  command = plan

  variables {
    master_authorized_networks = [
      { cidr_block = "203.0.113.0", display_name = "no prefix length" },
    ]
    gcp_public_cidrs_access_enabled = false
  }

  expect_failures = [var.master_authorized_networks]
}

run "a_restricted_list_needs_an_explicit_gcp_cidrs_setting" {
  command = plan

  variables {
    master_authorized_networks = []
  }

  expect_failures = [var.master_authorized_networks]
}
