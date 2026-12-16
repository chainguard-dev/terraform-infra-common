variable "name" {
  type = string
}

variable "project_id" {
  type = string
}

variable "regions" {
  type        = list(string)
  description = "The set of regions containing backends for the load balancer (regions must be added here before they can be added as serving regions)."
  default     = ["us-central1"]
}

variable "serving_regions" {
  type        = list(string)
  description = "The set of regions with backends suitable for serving traffic from the load balancer (regions must be removed from here before they can be removed from regions)."
  default     = ["us-central1"]
}

variable "dns_zone" {
  type        = string
  description = "The existing managed DNS zone in project_id for the frontend address records."
}

variable "public-services" {
  description = <<EOF
A map from hostnames to the regionalized Cloud Run services to which requests should be routed. DNS records point each hostname to the load balancer's global IP addresses. A managed SSL certificate is created for each hostname unless certificate_map is set.

external_managed_migration_state: The migration state for the load balancer, [PREPARE, TEST_BY_PERCENTAGE, and TEST_ALL_TRAFFIC].
external_managed_migration_testing_percentage: The percentage of traffic to route to new load balancer, [0, 100].
load_balancing_scheme: The backend service's load balancing scheme, EXTERNAL (classic) or EXTERNAL_MANAGED (Envoy-based). Pair EXTERNAL_MANAGED with forwarding_rule_load_balancing.load_balancing_scheme.
connection_draining_timeout_sec: How long a backend being removed keeps serving in-flight connections.
cors_policy: When set, the URL map answers cross-origin browser requests for this hostname at the edge (preflights included), so the Cloud Run service needs no CORS handling of its own. Requires EXTERNAL_MANAGED on both the service and the forwarding rule; the classic load balancer rejects a corsPolicy. allow_methods and allow_headers default to what a JSON API behind bearer-token auth needs; allow_credentials stays false because a bearer token is a plain header, not a credential in the CORS sense.
EOF
  type = map(object({
    name                                          = string
    disabled                                      = optional(bool, false)
    external_managed_migration_state              = optional(string, null)
    external_managed_migration_testing_percentage = optional(number, null)
    load_balancing_scheme                         = optional(string, "EXTERNAL")
    connection_draining_timeout_sec               = optional(number, 300)
    cors_policy = optional(object({
      allow_origins        = optional(list(string), [])
      allow_origin_regexes = optional(list(string), [])
      allow_methods        = optional(list(string), ["GET", "HEAD", "POST", "OPTIONS"])
      allow_headers        = optional(list(string), ["Authorization", "Content-Type"])
      expose_headers       = optional(list(string), [])
      max_age              = optional(number, 3600)
      allow_credentials    = optional(bool, false)
    }), null)
  }))

  validation {
    condition = alltrue([
      for host, svc in var.public-services :
      svc.cors_policy == null || length(concat(svc.cors_policy.allow_origins, svc.cors_policy.allow_origin_regexes)) > 0
    ])
    error_message = "cors_policy must allow at least one origin, via allow_origins or allow_origin_regexes."
  }
}

variable "buckets" {
  description = <<EOF
A map from hostnames to Cloud Storage buckets. Content comes straight from the bucket through a backend bucket, and through Cloud CDN by default. Managed certificates and DNS records follow the same configuration as public-services.

name: the name for the backend bucket, the certificate and the URL-map path matcher; unique across public-services and buckets.
bucket_name: the Cloud Storage bucket to serve, which must already exist.
enable_cdn: front the bucket with Cloud CDN (the default).
disabled: keep the hostname's records but route nothing to it.
cdn_policy: optional Cloud CDN policy for the backend bucket; omitted, Cloud CDN applies its defaults.

A bucket is public unless the caller arranges otherwise: its objects must be readable by allUsers. To serve a bucket to signed URLs only, the caller attaches Cloud CDN signed-URL keys to the backend bucket this module creates (output backend_buckets) and grants Cloud CDN's fill service agent read on the storage bucket, having removed public read (allUsers, allAuthenticatedUsers) from its IAM and ACLs as Cloud CDN's signed-URL guidance requires. The module holds no key: a deployment may attach its keys outside Terraform so their values never enter state.
EOF
  type = map(object({
    name        = string
    bucket_name = string
    enable_cdn  = optional(bool, true)
    disabled    = optional(bool, false)
    cdn_policy = optional(object({
      cache_mode                   = optional(string)
      client_ttl                   = optional(number)
      default_ttl                  = optional(number)
      max_ttl                      = optional(number)
      signed_url_cache_max_age_sec = optional(number)
    }))
  }))
  default = {}
}

variable "notification_channels" {
  description = "The set of notification channels to which to send alerts."
  type        = list(string)
  default     = []
}

variable "iap" {
  description = "IAP configuration for the load balancer."
  type = object({
    oauth2_client_id     = optional(string, null)
    oauth2_client_secret = optional(string, null)
    enabled              = bool
  })
  default = null
}

variable "security-policy" {
  description = "The security policy associated with the backend service."
  type        = string
  default     = null
}



variable "team" {
  description = "Unused: cost attribution comes from Resource Manager tags, not labels. Kept so existing callers still plan."
  type        = string

}

variable "product" {
  description = "Unused: cost attribution comes from Resource Manager tags, not labels. Kept so existing callers still plan."
  type        = string
  default     = null
}

variable "forwarding_rule_load_balancing" {
  type = object({
    external_managed_backend_bucket_migration_state              = optional(string, null)
    external_managed_backend_bucket_migration_testing_percentage = optional(number, null)
    load_balancing_scheme                                        = optional(string, "EXTERNAL")
  })
  default = {}
}

variable "enable_ipv6" {
  type        = bool
  description = "Enable dualstack ipv6+ipv4 support on the edge/public loadbalancer end point. When false (default), ipv4-only is deployed."
  default     = false
}

variable "certificate_map" {
  type        = string
  nullable    = false
  description = "Optional Certificate Manager certificate map id, formatted as \"//certificatemanager.googleapis.com/projects/.../certificateMaps/...\". When set, the HTTPS proxy serves TLS from this map and the module creates no per-hostname managed SSL certificates, escaping the 15-certificate-per-proxy limit (e.g. with a wildcard certificate). Create the map in an earlier apply than the one that sets this, so its id is known at plan time. When empty (the default), the module keeps its per-hostname managed-certificate behaviour. Migrating an existing proxy between the two modes is a two-apply operation, see retain_managed_certificates and the module README."
  default     = ""
}

variable "tls_profile" {
  description = <<EOF
The TLS policy the load balancer offers clients. Each keeps post-quantum key
exchange on.
- "modern-tls12" (default): GCP's MODERN profile, TLS 1.2 minimum.
- "cnsa-tls12": TLS 1.2 minimum, with TLS 1.2 limited to the CNSA 1.0 suites
  (ECDHE with AES-256-GCM and SHA-384). For an endpoint whose clients still
  need TLS 1.2.
- "restricted-tls13": GCP's RESTRICTED profile, TLS 1.3 minimum.
EOF
  type        = string
  default     = "modern-tls12"

  validation {
    condition     = contains(["modern-tls12", "cnsa-tls12", "restricted-tls13"], var.tls_profile)
    error_message = "tls_profile must be modern-tls12, cnsa-tls12 or restricted-tls13."
  }
}

variable "retain_managed_certificates" {
  type        = bool
  nullable    = false
  description = "Only meaningful when certificate_map is set. When true, the per-hostname managed SSL certificates are still created and stay attached to the HTTPS proxy alongside the certificate map, which is the legal intermediate state for migrating an existing proxy without a TLS gap. A target HTTPS proxy must always have >=1 SSL certificate or a certificate map, and the provider strips ssl_certificates before attaching the map, so flipping straight from certs to map in one apply is rejected (Error 412). Instead set certificate_map with this true in one apply (both attached), then set this back to false in a follow-up apply to drop the per-hostname certs. Roll back the same way in reverse, waiting for the recreated certs to be ACTIVE before removing the map. See the module README. Defaults to false, so greenfield proxies and existing callers are unaffected."
  default     = false
}
