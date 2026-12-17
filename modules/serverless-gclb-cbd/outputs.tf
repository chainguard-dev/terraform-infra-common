/*
Copyright 2026 Chainguard, Inc.
SPDX-License-Identifier: Apache-2.0
*/

output "backend_service_ids" {
  description = "The numeric ID (generated_id) of each backend service, keyed by the Cloud Run service name it routes to. An app behind IAP builds its expected assertion audience, /projects/NUMBER/global/backendServices/ID, from this."
  value = {
    for backend in google_compute_backend_service.public-services :
    backend.name => backend.generated_id
  }
}
