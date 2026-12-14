# Copyright 2026 Chainguard, Inc.
# SPDX-License-Identifier: Apache-2.0
#
# Run in CI by .chainguard/ci/tf-module-tests.yaml.

mock_provider "google" {
  override_resource {
    target = google_secret_manager_secret_iam_binding.authorize-access
    values = {
      etag = "fixture-access-etag"
    }
  }
}

variables {
  project_id            = "fixture-project"
  name                  = "fixture"
  data                  = "fixture-data"
  service-account       = "fixture@fixture-project.iam.gserviceaccount.com"
  notification-channels = []
  team                  = "fixture"
}

run "access_binding_etag_is_the_accessor_binding" {
  command = apply

  assert {
    condition     = output.access_binding_etag == "fixture-access-etag"
    error_message = "access_binding_etag must be the etag of the secret accessor IAM binding"
  }
}
