// Copyright 2026 Chainguard, Inc.
// SPDX-License-Identifier: Apache-2.0

output "job_name" {
  description = "The name of the Cloud Run Job created in each region."
  value       = var.name

  # This allows callers to refer to `module.[module_name].job_name`, and get
  # ordered after the job's resources are created.
  depends_on = [google_cloud_run_v2_job.this]
}

output "job_etag" {
  description = "The etag of the Cloud Run Job in each region, changes whenever the job definition changes."
  value       = { for k, v in google_cloud_run_v2_job.this : k => v.etag }
}

output "job_ids" {
  description = "The ID of the Cloud Run Job in each region."
  value       = { for k, v in google_cloud_run_v2_job.this : k => v.id }
}

output "invocation_grants" {
  description = "Job invocation bindings managed by this module, keyed by region. Excludes inherited and out-of-band IAM grants."
  value = {
    for region, grant in google_cloud_run_v2_job_iam_binding.authorize-calls : region => {
      project   = grant.project
      location  = grant.location
      name      = grant.name
      role      = grant.role
      members   = grant.members
      condition = grant.condition
    }
  }
}

output "image_refs" {
  description = "The signed image reference for each container, keyed by container name. Computed by ko/cosign before the Cloud Run Job is updated, so stable during apply."
  value       = { for k, v in cosign_sign.this : k => v.signed_ref }
}

output "execution_policy" {
  description = "Regional job VPC egress, execution bounds, and scheduler cadence."
  value = {
    for region, job in google_cloud_run_v2_job.this : region => {
      egress = one(job.template[0].template[0].vpc_access[*].egress)
      # Null with direct VPC egress; the provider stores an unset connector as
      # an empty string after apply, so fold that back to null.
      connector   = try(coalesce(one(job.template[0].template[0].vpc_access[*].connector)), null)
      timeout     = job.template[0].template[0].timeout
      max_retries = job.template[0].template[0].max_retries
      task_count  = job.template[0].task_count
      parallelism = job.template[0].parallelism
      schedule    = google_cloud_scheduler_job.this[region].schedule
      time_zone   = google_cloud_scheduler_job.this[region].time_zone
    }
  }
}

output "tag_binding_parents" {
  description = "Resource parent of each Cloud Run job tag binding, keyed by region/tag key."
  value       = { for k, b in google_tags_location_tag_binding.this : k => b.parent }
}

output "containers" {
  description = "Rendered regional job container configuration, including environment and secret references."
  sensitive   = true
  value       = { for region, job in google_cloud_run_v2_job.this : region => job.template[0].template[0].containers }
}

output "tag_bindings" {
  description = "Cloud Run tag binding parents, values and locations, keyed by region/tag key."
  value = { for key, binding in google_tags_location_tag_binding.this : key => {
    parent    = binding.parent
    tag_value = binding.tag_value
    location  = binding.location
  } }
}

output "network_tags" {
  description = "Network tags on each region's direct VPC egress interface, keyed by region. An untagged region and a region in regional-connector report null."
  value = {
    # coalescelist fails on an empty or null list, so both report null.
    for region, job in google_cloud_run_v2_job.this : region =>
    try(coalescelist(job.template[0].template[0].vpc_access[0].network_interfaces[0].tags), null)
  }
}
