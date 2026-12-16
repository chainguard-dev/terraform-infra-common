terraform {
  required_version = ">= 1.9"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = ">= 8.7.0"
    }
  }
}

// Create the IPv4 address for our LB to serve on.
resource "google_compute_global_address" "this" {
  project    = var.project_id
  name       = var.name
  ip_version = "IPV4"
}

// Create the IPv6 address for our LB to serve on.
resource "google_compute_global_address" "this-v6" {
  count      = var.enable_ipv6 ? 1 : 0
  project    = var.project_id
  name       = "${var.name}-v6"
  ip_version = "IPV6"
}

// Create A records for each of our public service hostnames.
resource "google_dns_record_set" "public-service" {
  for_each = var.public-services

  project      = var.project_id
  name         = "${each.key}."
  managed_zone = var.dns_zone
  type         = "A"
  ttl          = 60

  rrdatas = [google_compute_global_address.this.address]
}

// Create AAAA records for each of our public service hostnames.
resource "google_dns_record_set" "public-service-v6" {
  for_each = var.enable_ipv6 ? var.public-services : {}

  project      = var.project_id
  name         = "${each.key}."
  managed_zone = var.dns_zone
  type         = "AAAA"
  ttl          = 60

  rrdatas = [google_compute_global_address.this-v6[0].address]
}

// Per-hostname managed certs are provisioned when no certificate_map is set, or
// while retain_managed_certificates keeps them attached during a map migration.
// A target HTTPS proxy must always have either >=1 SSL certificate or a
// certificate map, and the google provider updates ssl_certificates before
// certificate_map, so flipping an existing proxy straight from certs to map in
// one apply strips the certs before the map lands and GCP rejects it (Error
// 412). retain_managed_certificates lets an existing proxy migrate in two steps.
// See README "Migrating an existing proxy to a certificate map". Both operands
// are input variables, so this stays known at plan time (for_each cannot depend
// on a value that is unknown until apply).
locals {
  manage_per_host_certs = var.certificate_map == "" || var.retain_managed_certificates
}

// Provision a managed SSL certificate for each of our public services.
resource "google_compute_managed_ssl_certificate" "public-service" {
  for_each = local.manage_per_host_certs ? var.public-services : {}

  name = each.value.name

  managed {
    domains = [google_dns_record_set.public-service[each.key].name]
  }
}

// Create the cross-product of public services and regions so we can for_each over it.
locals {
  regional-backends = merge([
    for svcinfo in values(var.public-services) : merge([
      for region in var.regions : {
        "${svcinfo.name}-${region}" : {
          name     = svcinfo.name
          region   = region
          disabled = svcinfo.disabled
        }
      }
    ]...)
  ]...)
}

// Create a network endpoint group for each service in each region.
resource "google_compute_region_network_endpoint_group" "regional-backends" {
  for_each = local.regional-backends

  name                  = each.value.name
  network_endpoint_type = "SERVERLESS"
  region                = each.value.region
  cloud_run {
    service = each.value.name
  }
}

// Create a backend service for each public service with a backend in each region.
resource "google_compute_backend_service" "public-services" {
  for_each = var.public-services

  project = var.project_id
  name    = each.value.name

  // The scheme must match the forwarding rule's. Set it explicitly: the
  // provider default moved from EXTERNAL to EXTERNAL_MANAGED in google 8, and
  // the API rejects that flip on a live backend without a staged migration.
  load_balancing_scheme                         = each.value.load_balancing_scheme
  external_managed_migration_state              = each.value.external_managed_migration_state
  external_managed_migration_testing_percentage = each.value.external_managed_migration_testing_percentage
  connection_draining_timeout_sec               = each.value.connection_draining_timeout_sec

  // Create a backend for each region hosting this cloud run service.
  dynamic "backend" {
    for_each = toset(var.serving_regions)
    content {
      group = google_compute_region_network_endpoint_group.regional-backends["${each.value.name}-${backend.key}"]["id"]
    }
  }

  dynamic "iap" {
    for_each = var.iap[*]
    content {
      oauth2_client_id     = iap.value["oauth2_client_id"]
      oauth2_client_secret = iap.value["oauth2_client_secret"]
      enabled              = iap.value["enabled"]
    }
  }

  security_policy = var.security-policy
}

// Create a URL map that routes each hostname to the appropriate backend service.
resource "google_compute_url_map" "public-service" {
  project = var.project_id
  name    = var.name

  default_url_redirect {
    host_redirect = "chainguard.dev"
    strip_query   = true
  }

  // For each of the public services create a host rule.
  dynamic "host_rule" {
    for_each = { for k, v in var.public-services : k => v if !v.disabled }
    content {
      hosts        = [host_rule.key]
      path_matcher = host_rule.value.name
    }
  }

  // For each of the public services create an empty path matcher
  // that routes to its backend service.
  dynamic "path_matcher" {
    for_each = { for k, v in var.public-services : k => v if !v.disabled }
    content {
      name            = path_matcher.value.name
      default_service = google_compute_backend_service.public-services[path_matcher.key].id
    }
  }

  // https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/compute_backend_service
  // Recreating a google_compute_backend_service that references other dependent
  // resources like google_compute_url_map will give a
  // resourceInUseByAnotherResource error, when modifying the number of other
  // dependent resources. Use lifecycle.create_before_destroy on the dependent
  // resources to avoid this type of error as shown in the Dynamic Backends example.
  lifecycle {
    create_before_destroy = true
  }

}

locals {
  # GCP accepts a TLS 1.3 minimum only with the RESTRICTED profile.
  tls_profiles = {
    modern-tls12 = {
      profile         = "MODERN"
      min_tls_version = "TLS_1_2"
      custom_features = null
    }
    cnsa-tls12 = {
      profile         = "CUSTOM"
      min_tls_version = "TLS_1_2"
      custom_features = [
        "TLS_ECDHE_ECDSA_WITH_AES_256_GCM_SHA384",
        "TLS_ECDHE_RSA_WITH_AES_256_GCM_SHA384",
      ]
    }
    restricted-tls13 = {
      profile         = "RESTRICTED"
      min_tls_version = "TLS_1_3"
      custom_features = null
    }
  }
  tls_profile = local.tls_profiles[var.tls_profile]
}

# SSL policy to control the features of SSL.
resource "google_compute_ssl_policy" "ssl_policy" {
  name                      = "${var.name}-ssl-policy"
  profile                   = local.tls_profile.profile
  min_tls_version           = local.tls_profile.min_tls_version
  custom_features           = local.tls_profile.custom_features
  post_quantum_key_exchange = "ENABLED"

  lifecycle {
    # tf-ssl-policy-lint judges only a literal min_tls_version, so this keeps
    # its TLS 1.2 floor for values that come from tls_profiles. It checks
    # every entry, so a weak one fails every plan, whichever is selected.
    precondition {
      condition     = alltrue([for p in values(local.tls_profiles) : contains(["TLS_1_2", "TLS_1_3"], p.min_tls_version)])
      error_message = "Every tls_profiles entry must set min_tls_version to TLS_1_2 or TLS_1_3."
    }
  }
}

// Create an HTTPS proxy for our URL map.
resource "google_compute_target_https_proxy" "public-service" {
  project = var.project_id
  name    = var.name
  url_map = google_compute_url_map.public-service.id

  # The proxy serves TLS from the per-hostname certs, the certificate map, or
  # both at once (the legal intermediate state while migrating between them; see
  # the retain_managed_certificates variable). The map, when used, can hold a
  # wildcard, sidestepping the 15-certificate-per-proxy cap.
  ssl_certificates = local.manage_per_host_certs ? [for domain, cert in google_compute_managed_ssl_certificate.public-service : cert.id if !var.public-services[domain].disabled] : null
  certificate_map  = var.certificate_map != "" ? var.certificate_map : null
  ssl_policy       = google_compute_ssl_policy.ssl_policy.id
}

// Attach the HTTPS proxy to the global IP address via a forwarding rule.
resource "google_compute_global_forwarding_rule" "this" {
  project     = var.project_id
  name        = var.name
  ip_protocol = "TCP"
  port_range  = 443
  ip_address  = google_compute_global_address.this.id
  target      = google_compute_target_https_proxy.public-service.id

  external_managed_backend_bucket_migration_state              = var.forwarding_rule_load_balancing.external_managed_backend_bucket_migration_state
  external_managed_backend_bucket_migration_testing_percentage = var.forwarding_rule_load_balancing.external_managed_backend_bucket_migration_testing_percentage
  load_balancing_scheme                                        = var.forwarding_rule_load_balancing.load_balancing_scheme
}

resource "google_compute_global_forwarding_rule" "this-v6" {
  count       = var.enable_ipv6 ? 1 : 0
  project     = var.project_id
  name        = "${var.name}-v6"
  ip_protocol = "TCP"
  port_range  = 443
  ip_address  = google_compute_global_address.this-v6[0].id
  target      = google_compute_target_https_proxy.public-service.id

  external_managed_backend_bucket_migration_state              = var.forwarding_rule_load_balancing.external_managed_backend_bucket_migration_state
  external_managed_backend_bucket_migration_testing_percentage = var.forwarding_rule_load_balancing.external_managed_backend_bucket_migration_testing_percentage
  load_balancing_scheme                                        = var.forwarding_rule_load_balancing.load_balancing_scheme
}
