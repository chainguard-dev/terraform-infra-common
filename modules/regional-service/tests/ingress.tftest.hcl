# Copyright 2026 Chainguard, Inc.
# SPDX-License-Identifier: Apache-2.0

# A service behind an external load balancer can take load-balancer-only
# ingress, which closes its run.app URL to the internet. The load balancer
# forwards unauthenticated requests, so such a service must still grant
# allUsers run.invoker in every region, as a fully public one does. An
# internal-only service grants it nowhere.
mock_provider "google-beta" {}

mock_provider "google" {
  mock_data "google_project" {
    defaults = {
      number = "123456789"
    }
  }
}

variables {
  project_id = "fixture-project"
  name       = "fixture"
  regions = {
    "us-central1" = {
      network = "projects/fixture-project/global/networks/fixture"
      subnet  = "projects/fixture-project/regions/us-central1/subnetworks/fixture"
    }
    "us-east4" = {
      network = "projects/fixture-project/global/networks/fixture"
      subnet  = "projects/fixture-project/regions/us-east4/subnetworks/fixture"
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

run "load_balancer_only_ingress_stays_publicly_invocable" {
  command = plan

  variables {
    ingress = "INGRESS_TRAFFIC_INTERNAL_LOAD_BALANCER"
  }

  assert {
    condition     = alltrue([for s in google_cloud_run_v2_service.this : s.ingress == "INGRESS_TRAFFIC_INTERNAL_LOAD_BALANCER"])
    error_message = "load-balancer-only ingress must reach the service in every region"
  }
  assert {
    condition = (
      length(google_cloud_run_v2_service_iam_member.public-services-are-unauthenticated) == 2 &&
      alltrue([for m in google_cloud_run_v2_service_iam_member.public-services-are-unauthenticated : m.member == "allUsers" && m.role == "roles/run.invoker"])
    )
    error_message = "a load-balancer-only service must grant allUsers run.invoker in every region, or the load balancer's requests get 403"
  }
}

run "internal_only_ingress_grants_no_public_invoker" {
  command = plan

  variables {
    ingress = "INGRESS_TRAFFIC_INTERNAL_ONLY"
  }

  assert {
    condition     = length(google_cloud_run_v2_service_iam_member.public-services-are-unauthenticated) == 0
    error_message = "an internal-only service must not grant allUsers run.invoker"
  }
}
