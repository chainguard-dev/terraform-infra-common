output "names" {
  value = {
    for k, v in google_cloud_run_v2_service.this : k => v.name
  }
}

output "name" {
  description = "The service name, which every region shares. Read off the services, so a resource that names the service is created after it."
  value       = one(distinct([for s in google_cloud_run_v2_service.this : s.name]))
}

output "locations" {
  value = {
    for k, v in google_cloud_run_v2_service.this : k => v.location
  }
}

output "uris" {
  value = {
    for k, v in google_cloud_run_v2_service.this : k => v.uri
  }
}

output "tag_binding_parents" {
  description = "Resource parent of each Cloud Run service tag binding, keyed by region/tag key."
  value       = { for k, b in google_tags_location_tag_binding.this : k => b.parent }
}

output "access_policy" {
  description = "Regional ingress, VPC egress, and invocation policy managed by this module; excludes out-of-band IAM grants."
  value = {
    for region, service in google_cloud_run_v2_service.this : region => {
      ingress = service.ingress
      egress  = service.template[0].vpc_access[0].egress
      # The Serverless VPC Access connector the region egresses through, null
      # with direct VPC egress. The provider stores an unset connector as an
      # empty string after apply, so fold that back to null.
      connector = try(coalesce(service.template[0].vpc_access[0].connector), null)

      public_invoker = contains(keys(google_cloud_run_v2_service_iam_member.public-services-are-unauthenticated), region)
    }
  }
}

output "custom_audiences" {
  description = "Per region, the audiences Cloud Run accepts on ID tokens besides the service's run.app URLs; null when none are set."
  value       = { for region, service in google_cloud_run_v2_service.this : region => service.custom_audiences }
}

output "network_tags" {
  description = "Network tags on each region's direct VPC egress interface, keyed by region. An untagged region and a region in regional-connector report null."
  value = {
    # coalescelist fails on an empty or null list, so both report null.
    for region, service in google_cloud_run_v2_service.this : region =>
    try(coalescelist(service.template[0].vpc_access[0].network_interfaces[0].tags), null)
  }
}

output "containers" {
  description = "Rendered regional container configuration, including environment and secret references."
  sensitive   = true
  value       = { for region, service in google_cloud_run_v2_service.this : region => service.template[0].containers }
}

output "scaling" {
  description = "Rendered revision and service instance limits, keyed by region."
  value = {
    for region, service in google_cloud_run_v2_service.this : region => {
      max_instances         = service.template[0].scaling[0].max_instance_count
      service_max_instances = try(service.scaling[0].max_instance_count, null)
    }
  }
}

output "request_concurrency" {
  description = "Rendered requests one instance serves at once, keyed by region. Cloud Run computes it when scaling leaves max_instance_request_concurrency unset."
  value       = { for region, service in google_cloud_run_v2_service.this : region => service.template[0].max_instance_request_concurrency }
}

output "tag_bindings" {
  description = "Cloud Run tag binding parents, values and locations, keyed by region/tag key."
  value = { for key, binding in google_tags_location_tag_binding.this : key => {
    parent    = binding.parent
    tag_value = binding.tag_value
    location  = binding.location
  } }
}
