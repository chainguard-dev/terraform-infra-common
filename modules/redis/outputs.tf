/**
 * Copyright 2025 Chainguard, Inc.
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *     http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */

output "id" {
  description = "Redis instance ID."
  value       = google_redis_instance.default.id
}

output "host" {
  description = "The IP address of the instance."
  value       = google_redis_instance.default.host
}

output "port" {
  description = "The port number of the instance."
  value       = google_redis_instance.default.port
}

output "region" {
  description = "The region the instance lives in."
  value       = google_redis_instance.default.region
}

output "current_location_id" {
  description = "The zone where the instance is currently located."
  value       = google_redis_instance.default.current_location_id
}

output "redis_version" {
  description = "The version of Redis software."
  value       = google_redis_instance.default.redis_version
}

output "memory_size_gb" {
  description = "Redis memory size in GiB."
  value       = google_redis_instance.default.memory_size_gb
}

output "connection_name" {
  description = "The connection name of the instance to be used in connection strings."
  value       = "${var.project_id}:${google_redis_instance.default.region}:${google_redis_instance.default.name}"
}

output "uri" {
  description = "The connection URI to be used for accessing Redis."
  value       = "redis://${google_redis_instance.default.host}:${google_redis_instance.default.port}"
  depends_on  = [google_redis_instance.default]
}

output "persistence_mode" {
  description = "The persistence mode of the Redis instance."
  value       = var.persistence_config.persistence_mode
}

output "rdb_snapshot_period" {
  description = "The snapshot period for RDB persistence."
  value       = var.persistence_config.persistence_mode == "RDB" ? var.persistence_config.rdb_snapshot_period : null
}

output "auth_secret_id" {
  description = "The ID of the Secret Manager secret containing the Redis AUTH string"
  value       = var.auth_enabled ? module.redis_auth_secret[0].secret_id : null

  # The secret ID survives an instance replacement, but the AUTH string does
  # not. Consumers that resolve the "latest" version (for example a Cloud Run
  # revision) must not read it until the current auth string is stored, or
  # they pin the replaced instance's password.
  depends_on = [google_secret_manager_secret_version.auth]
}

output "authorized_auth_secret_id" {
  description = "The ID of the Redis AUTH secret once its accessor binding is applied and the current AUTH string is stored, for consumers that must not start before they can read it"
  # authorized_secret_id is read from the secret's accessor IAM binding, so a
  # consumer referencing this output is created only after that grant exists.
  # secret_id carries the same value without that ordering. Terraform tests
  # cannot observe ordering, so nothing else pins this.
  value = var.auth_enabled ? module.redis_auth_secret[0].authorized_secret_id : null

  # As for auth_secret_id: a consumer must not read "latest" before the
  # current AUTH string is stored.
  depends_on = [google_secret_manager_secret_version.auth]
}

output "auth_secret_accessor_members" {
  description = "Members of the Redis AUTH secret's roles/secretmanager.secretAccessor binding, empty when AUTH is disabled, so a root can test who reads its AUTH string"
  value       = var.auth_enabled ? module.redis_auth_secret[0].accessor_members : toset([])
}

output "auth_enabled" {
  description = "Whether AUTH is enabled for the Redis instance"
  value       = var.auth_enabled
}

output "transit_encryption_mode" {
  description = "The transit encryption mode planned for the Redis instance (DISABLED or SERVER_AUTHENTICATION). Callers' tests assert it to check the mode reaches the instance."
  value       = google_redis_instance.default.transit_encryption_mode
}

output "tag_binding_count" {
  description = "Number of Resource Manager tag bindings on the Redis instance"
  value       = length(google_tags_location_tag_binding.this)
}

output "server_ca_cert" {
  description = "The server CA certificate for the Redis instance"
  value       = google_redis_instance.default.server_ca_certs
}
