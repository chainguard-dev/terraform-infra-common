output "cluster_name" {
  value = google_container_cluster.this.name
}

output "cluster_id" {
  value = google_container_cluster.this.id
}

output "service_account_email" {
  value = google_service_account.cluster_default.email
}

output "cluster_endpoint" {
  value     = google_container_cluster.this.endpoint
  sensitive = true
}

output "cluster_private_endpoint" {
  description = "Private control-plane IP for clients on the cluster VPC."
  value       = one(google_container_cluster.this.private_cluster_config[*].private_endpoint)
  sensitive   = true
}

output "cluster_dns_endpoint" {
  description = "DNS control-plane endpoint (*.gke.goog). It serves a publicly trusted certificate, so clients connect without cluster_ca_certificate. Reachable from outside the cluster VPC only when dns_endpoint_allow_external_traffic is true. Null when the cluster reports no DNS endpoint config, so a client that dials it must check for null rather than fall back to another host."
  # Nested splats rather than [0]: a cluster may report
  # control_plane_endpoints_config with no dns_endpoint_config, and that must
  # read as null, not fail every plan of the stage.
  value = one(flatten(google_container_cluster.this.control_plane_endpoints_config[*].dns_endpoint_config[*].endpoint))
}

output "master_authorized_networks" {
  description = "The CIDR blocks the control plane's public IP endpoint accepts, read from the rendered cluster."
  value = [
    for b in google_container_cluster.this.master_authorized_networks_config[0].cidr_blocks : {
      cidr_block   = b.cidr_block
      display_name = b.display_name
    }
  ]
}

output "gcp_public_cidrs_access_enabled" {
  description = "Whether Google Cloud's public IP ranges bypass master_authorized_networks, read from the rendered cluster."
  value       = google_container_cluster.this.master_authorized_networks_config[0].gcp_public_cidrs_access_enabled
}

output "dns_endpoint_allow_external_traffic" {
  description = "Whether the DNS endpoint accepts clients outside the cluster VPC, read from the rendered cluster. Null when the cluster reports no DNS endpoint config."
  value       = one(flatten(google_container_cluster.this.control_plane_endpoints_config[*].dns_endpoint_config[*].allow_external_traffic))
}

output "cluster_ca_certificate" {
  # one() instead of [0]: master_auth is computed and empty in mocked test
  # plans; on a real cluster it always has exactly one element.
  value     = one(google_container_cluster.this.master_auth[*].cluster_ca_certificate)
  sensitive = true
}

output "cluster_pod_ipv4_cidr_block" {
  description = "The cluster's pod secondary IPv4 CIDR range (ip_allocation_policy.cluster_ipv4_cidr_block)."
  value       = google_container_cluster.this.ip_allocation_policy[0].cluster_ipv4_cidr_block
}

output "logging_components" {
  description = "The components the cluster's logging_config enables, read from the rendered cluster. Null when logging_components is unset and GKE's default applies."
  value       = one(google_container_cluster.this.logging_config[*].enable_components)
}

output "monitoring_components" {
  description = "The components the cluster's monitoring_config enables, read from the rendered cluster."
  value       = one(google_container_cluster.this.monitoring_config[*].enable_components)
}

output "auto_provisioning_shielded_instance_config" {
  description = "The shielded_instance_config node auto-provisioning gives the pools it creates, read from the rendered cluster. Null when no auto_provisioning_defaults or no shielded_instance_config block renders."
  value = one(flatten([
    for ca in google_container_cluster.this.cluster_autoscaling : [
      for d in ca.auto_provisioning_defaults : d.shielded_instance_config
    ]
  ]))
}

output "node_pool_shielded_instance_configs" {
  description = "Each node pool's shielded_instance_config, keyed by pool name, read from the rendered node pools."
  value = {
    for name, pool in google_container_node_pool.pools :
    name => one(pool.node_config[0].shielded_instance_config)
  }
}

output "default_node_pool_service_account" {
  description = "The service account the temporary default node pool runs as, read from the planned cluster: the node service account when secure_default_node_pool is set, and null when it isn't, which means the Compute Engine default service account. For plan-time checks only: after a refresh, GKE reports the first remaining node pool's service account here, whether the flag is set or not."
  value       = one(google_container_cluster.this.node_config[*].service_account)
}

output "default_node_pool_shielded_instance_config" {
  description = "The temporary default node pool's shielded_instance_config, read from the planned cluster. Null unless secure_default_node_pool is set. For plan-time checks only: after a refresh, GKE reports the first remaining node pool's config here, whether the flag is set or not."
  value       = one(flatten(google_container_cluster.this.node_config[*].shielded_instance_config))
}

output "node_service_account_impersonation_member" {
  description = "The member granted roles/iam.serviceAccountUser on the node service account, read from the rendered binding. Null when service_account_impersonation_email is unset."
  value       = one(google_service_account_iam_member.terraform_gke_impersonation[*].member)
}

output "node_service_account_roles" {
  description = "The project roles granted to the node service account, keyed as in extra_roles (the module's own keys are gcr, acr, log-writer, metrics-writer and monitoring-viewer)."
  value       = { for k, m in google_project_iam_member.cluster : k => m.role }
}

output "binary_authorization_evaluation_mode" {
  description = "The cluster's Binary Authorization evaluation mode, read from the rendered cluster. Null when binary_authorization_evaluation_mode is unset."
  value       = one(google_container_cluster.this.binary_authorization[*].evaluation_mode)
}

output "cluster_autoscaling" {
  description = "The cluster's node auto-provisioning settings (enabled, resource_limits and auto_provisioning_defaults), read from the rendered cluster. Null when neither cluster_autoscaling nor cluster_autoscaling_profile is set."
  value       = one(google_container_cluster.this.cluster_autoscaling[*])
}

output "auto_provisioning_network_tags" {
  description = "The network tags on auto-provisioned node pools, read from the rendered cluster. Null when auto_provisioning_network_tags is empty."
  value       = try(google_container_cluster.this.node_pool_auto_config[0].network_tags[0].tags, null)
}

output "auto_provisioning_resource_manager_tags" {
  description = "The Resource Manager tags on auto-provisioned node pools, read from the rendered cluster. Null when none are set."
  value       = try(google_container_cluster.this.node_pool_auto_config[0].resource_manager_tags, null)
}

output "cluster_resource_manager_tags" {
  description = "The Resource Manager tags bound to the cluster, as tagKeys/<id> => tagValues/<id>, read from the bindings."
  value       = { for k, b in google_tags_location_tag_binding.cluster : k => b.tag_value }
}
