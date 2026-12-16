# Copyright 2026 Chainguard, Inc.
# SPDX-License-Identifier: Apache-2.0

# serverless-gclb passes tls_profile to serverless-load-balancer, so its
# callers can choose the SSL policy too. The default is MODERN with a TLS 1.2
# minimum, and an unknown profile is refused here.
mock_provider "google" {}

variables {
  project_id      = "fixture-project"
  name            = "fixture"
  dns_zone        = "fixture-zone"
  team            = "fixture"
  public-services = {}
}

run "default_is_modern_tls12" {
  command = plan

  assert {
    condition     = output.ssl_policy.profile == "MODERN" && output.ssl_policy.min_tls_version == "TLS_1_2"
    error_message = "the default policy must stay MODERN with a TLS_1_2 minimum"
  }
}

run "cnsa_tls12_reaches_the_policy" {
  command = plan

  variables {
    tls_profile = "cnsa-tls12"
  }

  assert {
    condition     = output.ssl_policy.profile == "CUSTOM"
    error_message = "cnsa-tls12 must reach serverless-load-balancer's policy"
  }
  assert {
    condition = toset(output.ssl_policy.custom_features) == toset([
      "TLS_ECDHE_ECDSA_WITH_AES_256_GCM_SHA384",
      "TLS_ECDHE_RSA_WITH_AES_256_GCM_SHA384",
    ])
    error_message = "cnsa-tls12 must offer exactly the two CNSA 1.0 TLS 1.2 suites"
  }
}

run "restricted_tls13_reaches_the_policy" {
  command = plan

  variables {
    tls_profile = "restricted-tls13"
  }

  assert {
    condition     = output.ssl_policy.profile == "RESTRICTED" && output.ssl_policy.min_tls_version == "TLS_1_3"
    error_message = "restricted-tls13 must reach serverless-load-balancer's policy"
  }
}

run "unknown_profile_is_refused" {
  command = plan

  variables {
    tls_profile = "legacy"
  }

  expect_failures = [var.tls_profile]
}
