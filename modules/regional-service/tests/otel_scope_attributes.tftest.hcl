# Copyright 2026 Chainguard, Inc.
# SPDX-License-Identifier: Apache-2.0

# Plan-only guards on the otel sidecar's metrics pipeline: the processor that
# copies scope attributes to data points runs, and every processor in the
# pipeline is defined. A collector does not start with an undefined one.

mock_provider "google-beta" {}

mock_provider "google" {}

variables {
  project_id = "fixture-project"
  name       = "fixture"
  regions = {
    "us-central1" = {
      network = "projects/fixture-project/global/networks/fixture"
      subnet  = "projects/fixture-project/regions/us-central1/subnetworks/fixture"
    }
  }
  service_account       = "fixture@fixture-project.iam.gserviceaccount.com"
  notification_channels = []
  team                  = "fixture"
  containers = {
    "main" = {
      image = "cgr.dev/chainguard/static:latest"
      ports = [{ container_port = 8080 }]
    }
  }
}

run "scope_attributes_are_copied_to_data_points" {
  command = plan

  assert {
    condition = contains(
      yamldecode(one([for e in google_cloud_run_v2_service.this["us-central1"].template[0].containers[1].env : e.value if e.name == "OTEL_CONFIG"])).service.pipelines.metrics.processors,
      "transform/scope_attributes",
    )
    error_message = "the metrics pipeline must run transform/scope_attributes, or two instances of one component export points with identical labels"
  }

  assert {
    condition = jsonencode(
      yamldecode(one([for e in google_cloud_run_v2_service.this["us-central1"].template[0].containers[1].env : e.value if e.name == "OTEL_CONFIG"])).processors["transform/scope_attributes"].metric_statements
      ) == jsonencode([{
        context    = "datapoint"
        statements = ["merge_maps(datapoint.attributes, instrumentation_scope.attributes, \"insert\")"]
    }])
    error_message = "the processor must insert each scope's attributes into its data points and nothing else: with upsert a scope attribute would replace a data point's own attribute"
  }

  assert {
    condition = (
      index(yamldecode(one([for e in google_cloud_run_v2_service.this["us-central1"].template[0].containers[1].env : e.value if e.name == "OTEL_CONFIG"])).service.pipelines.metrics.processors, "transform/scope_attributes") >
      index(yamldecode(one([for e in google_cloud_run_v2_service.this["us-central1"].template[0].containers[1].env : e.value if e.name == "OTEL_CONFIG"])).service.pipelines.metrics.processors, "attributes")
    )
    error_message = "transform/scope_attributes must run after attributes: before it, a scope attribute called team or service_name replaces the label that the module sets, because both processors insert"
  }

  assert {
    condition = alltrue([
      for p in yamldecode(one([for e in google_cloud_run_v2_service.this["us-central1"].template[0].containers[1].env : e.value if e.name == "OTEL_CONFIG"])).service.pipelines.metrics.processors :
      contains(keys(yamldecode(one([for e in google_cloud_run_v2_service.this["us-central1"].template[0].containers[1].env : e.value if e.name == "OTEL_CONFIG"])).processors), p)
    ])
    error_message = "every processor in the metrics pipeline must be defined under processors"
  }
}
