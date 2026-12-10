variable "project_id" {
  type = string
}

variable "name" {
  type = string
}

variable "regions" {
  description = "A map from region names to a network and subnetwork.  A service will be created in each region configured to egress the specified traffic via the specified subnetwork."
  type = map(object({
    network = string
    subnet  = string
  }))
}

variable "ingress" {
  type        = string
  description = <<EOD
Which type of ingress traffic to accept for the service.

- INGRESS_TRAFFIC_ALL accepts all traffic, enabling the public .run.app URL for the service
- INGRESS_TRAFFIC_INTERNAL_LOAD_BALANCER accepts traffic only from a load balancer
- INGRESS_TRAFFIC_INTERNAL_ONLY accepts internal traffic only
EOD
  default     = "INGRESS_TRAFFIC_INTERNAL_ONLY"
}

variable "default_uri_disabled" {
  description = <<EOD
Turn off the default run.app URL of the service in every region, so it answers
only through load balancers and domain mappings. Cloud Run counts every VM,
pod, and Google service in the project as internal on the run.app URL, so a
service meant to answer only through its internal load balancer (for example a
private-service-connect producer) needs this to keep those callers off the
side door. The uris output still reports the URL, which no longer resolves.
EOD
  type        = bool
  default     = false
}

variable "manage_traffic" {
  type        = bool
  description = <<EOD
Whether Terraform owns the service's traffic split.

Cloud Run's traffic field is Optional+Computed, so leaving it undeclared (the
default) lets an out-of-band `gcloud run services update-traffic` pin survive
every subsequent apply: new revisions keep deploying but never serve. Setting
this declares 100% to the latest ready revision, which reverts such a pin on
the next apply and keeps it reverted.
EOD
  default     = false
}

variable "custom_audiences" {
  type        = list(string)
  description = <<EOD
Forwarded to regional-service. Optional list of custom audiences accepted by the
Cloud Run service's ID-token validation, in addition to the *.run.app URL. Use
for services reached by a non-run.app hostname or IP (e.g. behind an internal
HTTP ALB / Private Service Connect). Empty leaves custom audiences unset.
EOD
  default     = []
}

variable "egress" {
  type        = string
  description = <<EOD
Which type of egress traffic to send through the VPC.

- ALL_TRAFFIC sends all traffic through regional VPC network. This should be used if service is not expected to egress to the Internet.
- PRIVATE_RANGES_ONLY sends only traffic to private IP addresses through regional VPC network
EOD
  default     = "ALL_TRAFFIC"
}

variable "regional-egress" {
  type        = map(string)
  description = <<EOD
Forwarded to regional-service. Optional per-region override of var.egress,
keyed by region name. Regions absent from the map fall back to var.egress. Use
to route a single region's public egress through the VPC (e.g. for a stable
Cloud NAT egress IP) without changing the others.
EOD
  default     = {}
}

variable "regional-connector" {
  type        = map(string)
  description = <<EOD
Forwarded to regional-service. Optional per-region Serverless VPC Access
connector, keyed by region name, as a fully qualified id
projects/<project>/locations/<region>/connectors/<name>. A region present here
egresses through the connector instead of direct VPC egress. Needed on a Shared
VPC, where Cloud NAT does not translate Cloud Run direct VPC egress from a
service project.
EOD
  default     = {}
}

variable "network_tags" {
  type        = list(string)
  description = <<EOD
Forwarded to regional-service. Optional network tags on the service's direct
VPC egress, for egress VPC firewall rules to target. Regions in
regional-connector do not carry them. Null leaves the service untagged.
EOD
  default     = null
}

variable "service_account" {
  type        = string
  description = "The service account as which to run the service."
}

variable "deletion_protection" {
  type        = bool
  description = "Whether to enable delete protection for the service."
  default     = true
}

variable "containers" {
  description = "The containers to run in the service.  Each container will be run in each region."
  type = map(object({
    source = object({
      base_image  = optional(string, "cgr.dev/chainguard/static:latest-glibc@sha256:bf639cba19ba56329e6907ac26a7afcdde57a80b6aa66d5100da6883196e6b82")
      working_dir = string
      importpath  = string
      env         = optional(list(string), [])
    })
    command = optional(list(string), [])
    args    = optional(list(string), [])
    ports = optional(list(object({
      name           = optional(string, "http1")
      container_port = number
    })), [])
    resources = optional(
      object(
        {
          limits = optional(object(
            {
              cpu    = string
              memory = string
            }
          ), null)
          cpu_idle          = optional(bool)
          startup_cpu_boost = optional(bool, true)
        }
      ),
      {}
    )
    env = optional(list(object({
      name  = string
      value = optional(string)
      value_source = optional(object({
        secret_key_ref = object({
          secret  = string
          version = string
        })
      }), null)
    })), [])
    regional-env = optional(list(object({
      name  = string
      value = map(string)
    })), [])
    regional-cpu-idle = optional(map(bool), {})
    volume_mounts = optional(list(object({
      name       = string
      mount_path = string
    })), [])
    startup_probe = optional(object({
      initial_delay_seconds = optional(number)
      // GCP Terraform provider defaults differ from Cloud Run defaults.
      // See https://cloud.google.com/run/docs/configuring/healthchecks#tcp-startup-probe
      period_seconds    = optional(number, 240)
      timeout_seconds   = optional(number, 240)
      failure_threshold = optional(number, 1)
      http_get = optional(object({
        path = string
        port = optional(number)
      }), null)
      tcp_socket = optional(object({
        port = optional(number)
      }), null)
      grpc = optional(object({
        service = optional(string)
        port    = optional(number)
      }), null)
    }))
    liveness_probe = optional(object({
      initial_delay_seconds = optional(number)
      // GCP Terraform provider defaults differ from Cloud Run defaults.
      // See https://cloud.google.com/run/docs/configuring/healthchecks#tcp-startup-probe
      period_seconds    = optional(number, 240)
      timeout_seconds   = optional(number, 240)
      failure_threshold = optional(number, 1)
      http_get = optional(object({
        path = string
        port = optional(number)
      }), null)
      tcp_socket = optional(object({
        port = optional(number)
      }), null)
      grpc = optional(object({
        service = optional(string)
        port    = optional(number)
      }), null)
    }))
  }))
}

variable "scaling" {
  description = "The scaling configuration for the service. max_instances bounds each revision individually; service_max_instances additionally bounds all revisions receiving traffic combined, which Cloud Run requires when per-instance ephemeral disk reservations must fit the regional quota across rollouts."
  type = object({
    min_instances                    = optional(number, 0)
    max_instances                    = optional(number, 100)
    service_max_instances            = optional(number)
    max_instance_request_concurrency = optional(number)
  })
  default = {}
}

variable "regional-scaling" {
  description = "Per-region overrides of scaling, keyed by region name. Each field set here replaces the same field of scaling in that region only; unset fields and regions absent from the map keep scaling."
  type = map(object({
    min_instances         = optional(number)
    max_instances         = optional(number)
    service_max_instances = optional(number)
  }))
  default = {}
}

variable "regional-volumes" {
  description = "The volumes to make available to the containers in the service for mounting."
  type = list(object({
    name = string
    gcs = optional(map(object({
      bucket        = string
      read_only     = optional(bool, true)
      mount_options = optional(list(string), [])
    })), {})
    nfs = optional(map(object({
      server    = string
      path      = string
      read_only = optional(bool, true)
    })), {})
  }))
  default = []
}

variable "volumes" {
  description = "The volumes to make available to the containers in the service for mounting."
  type = list(object({
    name = string
    empty_dir = optional(object({
      medium     = optional(string, "MEMORY")
      size_limit = optional(string, "2G")
    }))
    secret = optional(object({
      secret = string
      items = list(object({
        version = string
        path    = string
      }))
    }))
  }))
  default = []
}

// https://cloud.google.com/run/docs/configuring/request-timeout
variable "request_timeout_seconds" {
  description = "The timeout for requests to the service, in seconds."
  type        = number
  default     = 300
}

variable "notification_channels" {
  description = "List of notification channels to alert."
  type        = list(string)
}

variable "execution_environment" {
  description = "The execution environment for the service"
  type        = string
  default     = "EXECUTION_ENVIRONMENT_GEN2"
  validation {
    error_message = "Must be EXECUTION_ENVIRONMENT_GEN1 or EXECUTION_ENVIRONMENT_GEN2. Got ${var.execution_environment}"
    condition     = var.execution_environment == "EXECUTION_ENVIRONMENT_GEN1" || var.execution_environment == "EXECUTION_ENVIRONMENT_GEN2"
  }
}

variable "labels" {
  description = "Labels to apply to the service."
  type        = map(string)
  default     = {}
}

variable "team" {
  description = "Team label to apply to resources (replaces deprecated 'squad')."
  type        = string
}

variable "raw_containers" {
  description = "Additional containers to run from prebuilt images rather than built from Go source — e.g. a cloud-sql-proxy sidecar. Same shape as regional-service's containers; keys must not collide with var.containers. Images are not cosign-signed by this module, so pin them by digest or a version tag you trust."
  type = map(object({
    image   = string
    command = optional(list(string), [])
    args    = optional(list(string), [])
    ports = optional(list(object({
      name           = optional(string, "http1")
      container_port = number
    })), [])
    resources = optional(
      object(
        {
          limits = optional(object(
            {
              cpu    = string
              memory = string
            }
          ), null)
          cpu_idle          = optional(bool)
          startup_cpu_boost = optional(bool, true)
        }
      ),
      {}
    )
    env = optional(list(object({
      name  = string
      value = optional(string)
      value_source = optional(object({
        secret_key_ref = object({
          secret  = string
          version = string
        })
      }), null)
    })), [])
    regional-env = optional(list(object({
      name  = string
      value = map(string)
    })), [])
    regional-cpu-idle = optional(map(bool), {})
    volume_mounts = optional(list(object({
      name       = string
      mount_path = string
    })), [])
    startup_probe = optional(object({
      initial_delay_seconds = optional(number)
      // GCP Terraform provider defaults differ from Cloud Run defaults.
      // See https://cloud.google.com/run/docs/configuring/healthchecks#tcp-startup-probe
      period_seconds    = optional(number, 240)
      timeout_seconds   = optional(number, 240)
      failure_threshold = optional(number, 1)
      http_get = optional(object({
        path = string
        port = optional(number)
      }), null)
      tcp_socket = optional(object({
        port = optional(number)
      }), null)
      grpc = optional(object({
        service = optional(string)
        port    = optional(number)
      }), null)
    }))
    liveness_probe = optional(object({
      initial_delay_seconds = optional(number)
      // GCP Terraform provider defaults differ from Cloud Run defaults.
      // See https://cloud.google.com/run/docs/configuring/healthchecks#tcp-startup-probe
      period_seconds    = optional(number, 240)
      timeout_seconds   = optional(number, 240)
      failure_threshold = optional(number, 1)
      http_get = optional(object({
        path = string
        port = optional(number)
      }), null)
      tcp_socket = optional(object({
        port = optional(number)
      }), null)
      grpc = optional(object({
        service = optional(string)
        port    = optional(number)
      }), null)
    }))
  }))
  default = {}
}

variable "enable_otel_sidecar" {
  description = "Enable otel sidecar for metrics. Enabled by default, should only be disabled for exceptional cases."
  type        = bool
  default     = true
}

variable "otel_collector_image" {
  type = string
  // digestabot keeps this digest current and needs the tag to look it up.
  default     = "chainguard/opentelemetry-collector-contrib:latest@sha256:14515b5ab8053fa9f330cd6d855b25e5a7d6cbe0aad75d5df17d5a113d5c604f"
  description = "The otel collector sidecar image. Cloud Run pulls it directly, so it must be in Artifact Registry (including gcr.io), or public on Docker Hub or GHCR; a cgr.dev image needs an Artifact Registry remote repository. Pin it by digest, since Cloud Run resolves a tag on every deploy. The bundled scrape config enables native histogram scraping by default, which needs opentelemetry-collector-contrib v0.142.0 or later; older collectors reject the config at startup."
}

variable "scrape_interval" {
  type        = string
  default     = "30s"
  description = "How often the otel sidecar scrapes the metrics targets, as a Prometheus duration. PromQL rate() and increase() windows over these metrics should span at least four intervals."
  validation {
    condition     = can(regex("^[1-9][0-9]*(s|m)$", var.scrape_interval))
    error_message = "scrape_interval must be a whole number of seconds or minutes, such as \"10s\" or \"1m\"."
  }
}

variable "scrape_native_histograms" {
  type        = bool
  default     = true
  description = "Scrape native (exponential) histograms from metrics targets. Requires opentelemetry-collector-contrib v0.142.0 or later. Set to false when pinning otel_collector_image to an older collector, which rejects the scrape keys at startup."
}

variable "keep_go_metrics" {
  type        = list(string)
  default     = []
  description = "Go runtime (go_*) and process (process_*) series to export from the metrics targets. The sidecar drops every go_* and process_* series by default; the names listed here are kept and the rest are still dropped."

  validation {
    condition     = alltrue([for m in var.keep_go_metrics : can(regex("^(go|process)_[a-zA-Z0-9_]+$", m))])
    error_message = "keep_go_metrics entries must be Prometheus series names starting with go_ or process_."
  }
}

variable "enable_profiler" {
  type        = bool
  default     = false
  description = "Enable cloud profiler."
}

variable "observability_role" {
  type        = string
  default     = null
  description = "Fully-qualified id of a single role (e.g. from the observability-role module) to grant the service account in place of the three built-in observability roles (monitoring.metricWriter, cloudtrace.agent, cloudprofiler.agent). Collapsing to one role keeps large projects under the 1,500-member IAM policy limit."

  validation {
    condition     = var.observability_role == null || can(regex("^(projects|organizations)/[^/]+/roles/[^/]+$", var.observability_role))
    error_message = "observability_role must be a fully-qualified role id: projects/{project}/roles/{role_id} or organizations/{org}/roles/{role_id}."
  }
}

variable "enable_observability_iam" {
  type        = bool
  default     = true
  description = "Whether this module grants the service account the observability roles (monitoring.metricWriter, cloudtrace.agent, cloudprofiler.agent) on the project. Set false when the caller manages these grants itself, e.g. a service account shared across multiple services, where per-service grants would create overlapping non-authoritative IAM members that revoke each other on destroy."
}

variable "otel_resources" {
  type = object({
    limits = optional(object(
      {
        cpu    = string
        memory = string
      }
    ), null)
    cpu_idle          = optional(bool)
    startup_cpu_boost = optional(bool)
  })
  default = {
    limits = {
      cpu    = "250m"
      memory = "512Mi"
    }
  }
  description = "The resource clause for otel sidecar container."
}

variable "product" {
  description = "Product label to apply to the service."
  type        = string
  default     = ""
}

variable "slo" {
  description = "Configuration for setting up SLO for the cloud run service"
  type = object({
    enable          = optional(bool, false)
    enable_alerting = optional(bool, false)
    success = optional(object(
      {
        multi_region_goal = optional(number, 0.999)
        per_region_goal   = optional(number, 0.999)
      }
    ), null)
    monitor_gclb = optional(bool, false)
    alerting = optional(object(
      {
        threshold = optional(number, 10)
        duration  = optional(string, "0s")
        severity  = optional(string, null)
        # Single-region services get identical multi-region and per-region
        # alerts; burn rate over the 60m lookback is also independent of the
        # rolling period, so the 07d and 30d policies fire together. These
        # knobs let such services alert once per incident instead of 4x.
        per_region_alerts = optional(bool, true)
        rolling_periods   = optional(list(string), ["07", "30"])
      }
    ), {})
  })
  default = {}
}

variable "launch_stage" {
  description = "The launch stage of the Cloud Run service (e.g. BETA to leverage features like disk volumes)."
  type        = string
  default     = "GA"
}

variable "require_authenticated_invocations" {
  description = "Forwarded to regional-service. When true, do not grant `roles/run.invoker` to `allUsers`. See regional-service for details."
  type        = bool
  default     = false
}

variable "resource_manager_tags" {
  description = "Forwarded to regional-service. Resource Manager tags to bind to the service, as tagKeys/<id> => tagValues/<id>."
  type        = map(string)
  default     = {}
  nullable    = false

  validation {
    condition = alltrue([
      for key, value in var.resource_manager_tags :
      can(regex("^tagKeys/[0-9]+$", key)) && can(regex("^tagValues/[0-9]+$", value))
    ])
    error_message = "resource_manager_tags keys must be tagKeys/<numeric-id> and values must be tagValues/<numeric-id>."
  }
}

variable "project_number" {
  description = "Forwarded to regional-service. Optional project number used to build tag binding parents so the google_project data source is not read. Pass it when a caller uses a module-level depends_on. Must be known at plan time (for example the number of an existing project read from a `google_project` data source with no `depends_on`); leave it unset when the project is created in the same apply."
  type        = string
  default     = null
}

variable "iap_members" {
  description = <<EOD
IAM members allowed to access the service through Identity-Aware Proxy, for
example user:alice@example.com or group:developers@example.com. A non-empty
set enables IAP on every regional service, grants these members
roles/iap.httpsResourceAccessor, grants the IAP service agent roles/run.invoker,
and suppresses the public invoker grant regardless of require_authenticated_invocations.
An empty set disables IAP and preserves the existing invocation policy,
unless iap_enabled is set.
The module enables the project IAP API without disabling it on removal and
creates its service agent. Google OAuth setup for external users or projects
outside an organization must be configured separately. Inherited IAP access
at the project or organization level still applies.
EOD
  type        = set(string)
  default     = []
  nullable    = false
}

variable "iap_enabled" {
  description = <<EOD
Enable Identity-Aware Proxy on every regional service even when iap_members is
empty. IAP is also enabled whenever iap_members is non-empty. With no members,
the module still owns the service's roles/iap.httpsResourceAccessor binding,
so no member holds standing IAP access to the service and any out-of-band
grant on it is removed at the next apply; access then comes only from parent
policies, for example a time-bound PAM grant.
EOD
  type        = bool
  default     = false
  nullable    = false
}
