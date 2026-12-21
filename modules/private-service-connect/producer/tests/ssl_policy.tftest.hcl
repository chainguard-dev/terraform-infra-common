# Copyright 2026 Chainguard, Inc.
# SPDX-License-Identifier: Apache-2.0

# The HTTPS frontend carries an SSL policy, so it never falls back to GCP's
# default (TLS 1.0 minimum). The plain-HTTP frontend has no TLS and gets none.
mock_provider "google" {}

variables {
  project                  = "fixture-project"
  region                   = "us-central1"
  name                     = "fixture"
  network                  = "projects/fixture-project/global/networks/fixture"
  subnetwork               = "projects/fixture-project/regions/us-central1/subnetworks/frontend"
  proxy_only_subnet        = "projects/fixture-project/regions/us-central1/subnetworks/proxy"
  psc_nat_subnets          = ["projects/fixture-project/regions/us-central1/subnetworks/psc-nat"]
  cloud_run_service_name   = "fixture"
  consumer_accept_projects = ["consumer-project"]
}

run "https_frontend_has_policy" {
  command = apply

  variables {
    tls_certificates = ["projects/fixture-project/locations/us-central1/certificates/fixture"]
  }

  assert {
    condition     = google_compute_region_target_https_proxy.this[0].ssl_policy == google_compute_region_ssl_policy.this[0].id
    error_message = "the HTTPS proxy must carry the module's SSL policy"
  }

  assert {
    condition     = google_compute_region_ssl_policy.this[0].min_tls_version == "TLS_1_2" && google_compute_region_ssl_policy.this[0].profile == "MODERN"
    error_message = "the SSL policy must set a TLS 1.2 floor with the MODERN profile"
  }

  assert {
    condition     = google_compute_region_ssl_policy.this[0].post_quantum_key_exchange == "ENABLED"
    error_message = "the SSL policy must keep hybrid post-quantum key exchange on"
  }
}

run "http_frontend_has_no_policy" {
  command = plan

  assert {
    condition     = length(google_compute_region_ssl_policy.this) == 0
    error_message = "the plain-HTTP frontend has no TLS, so no SSL policy is created"
  }
}
