# Copyright 2026 Chainguard, Inc.
# SPDX-License-Identifier: Apache-2.0

# tls_profile picks the SSL policy. The default is MODERN with a TLS 1.2
# minimum. cnsa-tls12 limits TLS 1.2 to the two CNSA 1.0 suites, and
# restricted-tls13 sets a TLS 1.3 minimum. Post-quantum key exchange stays on
# in every profile.
mock_provider "google" {
  mock_resource "google_compute_target_https_proxy" {
    defaults = {
      id = "projects/fixture-project/global/targetHttpsProxies/fixture"
    }
  }
}

override_resource {
  target          = google_compute_ssl_policy.ssl_policy
  override_during = plan
  values = {
    id = "projects/fixture-project/global/sslPolicies/fixture"
  }
}

variables {
  project_id       = "fixture-project"
  name             = "fixture"
  ipv4_address     = "projects/fixture-project/global/addresses/fixture"
  ssl_certificates = ["projects/fixture-project/global/sslCertificates/api"]
  public-services  = {}
}

run "default_is_modern_tls12" {
  command = plan

  assert {
    condition     = google_compute_ssl_policy.ssl_policy.profile == "MODERN"
    error_message = "the default profile must stay MODERN"
  }
  assert {
    condition     = google_compute_ssl_policy.ssl_policy.min_tls_version == "TLS_1_2"
    error_message = "the default minimum must stay TLS_1_2"
  }
  assert {
    condition     = length(coalesce(google_compute_ssl_policy.ssl_policy.custom_features, [])) == 0
    error_message = "the default profile must set no custom features"
  }
  assert {
    condition     = google_compute_ssl_policy.ssl_policy.post_quantum_key_exchange == "ENABLED"
    error_message = "post-quantum key exchange must stay on"
  }
}

run "cnsa_tls12_limits_tls12_to_cnsa_suites" {
  command = plan

  variables {
    tls_profile = "cnsa-tls12"
  }

  assert {
    condition     = google_compute_target_https_proxy.public-service.ssl_policy == google_compute_ssl_policy.ssl_policy.id
    error_message = "the HTTPS proxy must use the cnsa-tls12 policy"
  }
  assert {
    condition     = google_compute_ssl_policy.ssl_policy.profile == "CUSTOM"
    error_message = "cnsa-tls12 must use the CUSTOM profile"
  }
  assert {
    condition     = google_compute_ssl_policy.ssl_policy.min_tls_version == "TLS_1_2"
    error_message = "cnsa-tls12 must keep a TLS_1_2 minimum"
  }
  assert {
    condition = toset(google_compute_ssl_policy.ssl_policy.custom_features) == toset([
      "TLS_ECDHE_ECDSA_WITH_AES_256_GCM_SHA384",
      "TLS_ECDHE_RSA_WITH_AES_256_GCM_SHA384",
    ])
    error_message = "cnsa-tls12 must offer exactly the two CNSA 1.0 TLS 1.2 suites"
  }
  assert {
    condition     = google_compute_ssl_policy.ssl_policy.post_quantum_key_exchange == "ENABLED"
    error_message = "post-quantum key exchange must stay on"
  }
}

run "restricted_tls13_sets_tls13_minimum" {
  command = plan

  variables {
    tls_profile = "restricted-tls13"
  }

  assert {
    condition     = google_compute_target_https_proxy.public-service.ssl_policy == google_compute_ssl_policy.ssl_policy.id
    error_message = "the HTTPS proxy must use the restricted-tls13 policy"
  }
  assert {
    condition     = google_compute_ssl_policy.ssl_policy.profile == "RESTRICTED"
    error_message = "restricted-tls13 must use the RESTRICTED profile"
  }
  assert {
    condition     = google_compute_ssl_policy.ssl_policy.min_tls_version == "TLS_1_3"
    error_message = "restricted-tls13 must set a TLS_1_3 minimum"
  }
  assert {
    condition     = google_compute_ssl_policy.ssl_policy.post_quantum_key_exchange == "ENABLED"
    error_message = "post-quantum key exchange must stay on"
  }
}

run "unknown_profile_is_refused" {
  command = plan

  variables {
    tls_profile = "legacy"
  }

  expect_failures = [var.tls_profile]
}
