// Copyright 2026 Chainguard, Inc.
// SPDX-License-Identifier: Apache-2.0

variable "project_id" {
  type = string
}

variable "name" {
  type = string
}

variable "regions" {
  description = "A map from region names to a network and subnetwork. A job and scheduler will be created in each region."
  type = map(object({
    network = optional(string)
    subnet  = optional(string)
  }))
}

variable "regional-cronspec" {
  description = "Per-region cron schedule configuration. Must contain an entry for every key in var.regions."
  type = map(object({
    schedule  = string
    time_zone = optional(string, "America/New_York")
    paused    = optional(bool, false)
  }))
}

variable "invokers" {
  description = "Additional IAM members granted roles/run.invoker on the job, beyond the dedicated invoker service account."
  type        = list(string)
  default     = []
}

variable "egress" {
  type        = string
  description = "Which type of egress traffic to route through the VPC. ALL_TRAFFIC or PRIVATE_RANGES_ONLY."
  default     = "ALL_TRAFFIC"
}

variable "regional-connector" {
  type        = map(string)
  description = <<EOD
Optional per-region Serverless VPC Access connector, keyed by region name, as a
fully qualified id: projects/<project>/locations/<region>/connectors/<name>.

A region present in this map egresses through that connector instead of direct
VPC egress, so its network_interfaces are omitted (Cloud Run accepts one or
the other). Regions absent from the map are unchanged. Besides the Shared-VPC
NAT-translation case regional-service documents this for, a connector also
amortizes network-interface provisioning across many job executions instead of
allocating one per execution, which avoids the concurrent-deploy contention
direct VPC egress can hit when many revisions in the same VPC start at once.
EOD
  default     = {}

  validation {
    // A bare connector name resolves in the job's own project, which for a
    // Shared VPC host-project connector silently is not where it lives.
    condition = alltrue([
      for id in values(var.regional-connector) :
      can(regex("^projects/[^/]+/locations/[^/]+/connectors/[^/]+$", id))
    ])
    error_message = "regional-connector values must be fully qualified as projects/<project>/locations/<region>/connectors/<name>."
  }
}

variable "network_tags" {
  type        = list(string)
  description = <<EOD
Optional network tags on the job's direct VPC egress, in every region that uses
network_interfaces. Egress VPC firewall rules can target the job by these tags.
Null leaves the job untagged.

Refused at plan when regional-connector names any region: a connector region
egresses through the connector's VMs, which do not carry the tags, so a
firewall rule on them would miss that traffic while it looked applied.
Refusing fails closed.
EOD
  default     = null

  validation {
    condition     = var.network_tags == null || length(var.regional-connector) == 0
    error_message = "network_tags is not supported with regional-connector: a connector region's traffic leaves through the connector's VMs, which do not carry the tags."
  }

  validation {
    condition = alltrue([
      for tag in coalesce(var.network_tags, []) :
      can(regex("^[a-z]([-a-z0-9]{0,61}[a-z0-9])?$", tag))
    ])
    error_message = "network_tags must be 1-63 characters of lowercase letters, digits and hyphens, starting with a letter and not ending with a hyphen (RFC 1035)."
  }
}

variable "service_account" {
  type        = string
  description = "The service account as which each job task runs."
}

variable "deletion_protection" {
  type        = bool
  description = "Whether to enable delete protection on the Cloud Run Jobs."
  default     = true
}

variable "enable_observability_iam" {
  type        = bool
  default     = true
  description = "Whether this module grants the service account the observability roles (monitoring.metricWriter, cloudtrace.agent, cloudprofiler.agent) on the project. Set false when the caller manages these grants itself, e.g. a service account shared across multiple services, where per-service grants would create overlapping non-authoritative IAM members that revoke each other on destroy."
}

variable "containers" {
  description = "The containers to run in each job task. Optional names are honored only when the job is created; later name changes are ignored. Ports, probes, and cpu_idle are accepted for type compatibility with regional-go-service but are not used in job tasks."
  type = map(object({
    name = optional(string)
    source = object({
      base_image  = optional(string, "cgr.dev/chainguard/static:latest-glibc@sha256:bf639cba19ba56329e6907ac26a7afcdde57a80b6aa66d5100da6883196e6b82")
      working_dir = string
      importpath  = string
      env         = optional(list(string), [])
    })
    command = optional(list(string), [])
    args    = optional(list(string), [])
    ports = optional(list(object({
      name           = optional(string, "h2c")
      container_port = number
    })), [])
    resources = optional(object({
      limits = optional(object({
        cpu    = string
        memory = string
      }), null)
      cpu_idle          = optional(bool)
      startup_cpu_boost = optional(bool, true)
    }), {})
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
    startup_probe  = optional(any)
    liveness_probe = optional(any)
  }))
  default = {}
}

variable "labels" {
  description = "Additional labels to apply to all resources."
  type        = map(string)
  default     = {}
}

variable "team" {
  description = "Team label to apply to resources."
  type        = string
}

variable "product" {
  description = "Product label to apply to resources."
  type        = string
  default     = ""
}

variable "volumes" {
  description = "Volumes to make available to job task containers."
  type = list(object({
    name = string
    empty_dir = optional(object({
      medium     = optional(string, "MEMORY")
      size_limit = optional(string)
    }))
    secret = optional(object({
      secret = string
      items = list(object({
        version = string
        path    = string
      }))
    }))
    nfs = optional(object({
      server    = string
      path      = string
      read_only = optional(bool, true)
    }))
    gcs = optional(object({
      bucket        = string
      read_only     = optional(bool, true)
      mount_options = optional(list(string), [])
    }))
  }))
  default = []
}

variable "notification_channels" {
  description = "Notification channels for alerts."
  type        = list(string)
  default     = []
}

variable "execution_environment" {
  type    = string
  default = "EXECUTION_ENVIRONMENT_GEN2"
}

variable "launch_stage" {
  type    = string
  default = "GA"
}

variable "max_retries" {
  description = "Maximum number of times a task is retried on failure. 0 means no retries."
  type        = number
  default     = 0
}

variable "timeout" {
  description = "Maximum time allowed for a single task execution, as a duration in seconds with an \"s\" suffix (e.g. \"600s\")."
  type        = string
  default     = "600s"

  # The provider checks this only at apply; a bare number type-converts to a
  # string and passes plan.
  validation {
    condition     = var.timeout == null || can(regex("^[0-9]+(\\.[0-9]{1,9})?s$", var.timeout))
    error_message = "timeout must be a duration in seconds with an \"s\" suffix, e.g. \"600s\", not a bare number."
  }
}

variable "task_count" {
  type    = number
  default = 1
}

variable "parallelism" {
  type    = number
  default = 1
}

variable "enable_otel_sidecar" {
  type    = bool
  default = true
}

variable "otel_collector_image" {
  type = string
  // digestabot keeps this digest current and needs the tag to look it up.
  default     = "chainguard/opentelemetry-collector-contrib:latest@sha256:14515b5ab8053fa9f330cd6d855b25e5a7d6cbe0aad75d5df17d5a113d5c604f"
  description = "The otel collector sidecar image. Cloud Run pulls it directly, so it must be in Artifact Registry (including gcr.io), or public on Docker Hub or GHCR; a cgr.dev image needs an Artifact Registry remote repository. Pin it by digest, since Cloud Run resolves a tag on every deploy. The bundled scrape config enables native histogram scraping by default, which needs opentelemetry-collector-contrib v0.142.0 or later; older collectors reject the config at startup."
}

variable "scrape_native_histograms" {
  type        = bool
  default     = true
  description = "Scrape native (exponential) histograms from metrics targets. Requires opentelemetry-collector-contrib v0.142.0 or later. Set to false when pinning otel_collector_image to an older collector, which rejects the scrape keys at startup."
}

variable "otel_resources" {
  type = object({
    limits = optional(object(
      {
        cpu    = string
        memory = string
      }
    ), null)
  })
  default     = null
  description = "The resource clause for the otel sidecar container. When null, the sidecar gets 250m CPU and 512Mi memory, with its CPU raised as needed to bring the task to the 1 vCPU total that Cloud Run jobs require."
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

variable "success_alert_alignment_period_seconds" {
  description = "Alignment period for successful completion alert. 0 (default) to not create alert."
  type        = number
  default     = 0
  validation {
    condition     = var.success_alert_alignment_period_seconds <= 60 * 60 * 20
    error_message = "Alignment period must be less than or equal to 20h (in seconds). Note: When combined with a custom duration, the total alert horizon (alignment_period + duration) must be <= 25h per GCP limits."
  }
}

variable "success_alert_duration_seconds" {
  description = "How long the absence of successful executions must persist before the alert fires. If not set or 0, defaults to success_alert_alignment_period_seconds for backward compatibility."
  type        = number
  default     = 0
  validation {
    # Cloud Monitoring refuses an absence condition shorter than 2 minutes, and
    # only at apply time, so a mock-provider plan passes. It also caps the
    # duration at 23.5 hours.
    condition = var.success_alert_duration_seconds == 0 || (
      var.success_alert_duration_seconds >= 120 &&
      var.success_alert_duration_seconds <= 84600
    )
    error_message = "success_alert_duration_seconds must be 0 (to use the alignment period) or between 120 seconds (the GCP minimum for an absence condition) and 84600 seconds (23.5 hours, the GCP maximum)."
  }
  validation {
    # A duration of 0 makes the alignment period the duration, so the same
    # 2-minute minimum applies to it.
    condition = (
      var.success_alert_duration_seconds > 0 ||
      var.success_alert_alignment_period_seconds == 0 ||
      var.success_alert_alignment_period_seconds >= 120
    )
    error_message = "With success_alert_duration_seconds at 0, the alert uses success_alert_alignment_period_seconds as its duration, so the alignment period must be at least 120 seconds (the GCP minimum for an absence condition). Set success_alert_duration_seconds to 120 or more, or raise the alignment period."
  }
}

variable "success_alert_documentation" {
  description = "Markdown documentation attached to the success-absence alert. Shown in the incident and notification (e.g. a runbook or a Logs Explorer link). Empty (default) attaches none."
  type        = string
  default     = ""
}

variable "failed_execution_alert" {
  description = "Alert whenever a job execution completes as failed. Unlike the success-absence alert, this fits jobs with no fixed schedule (e.g. exec-on-apply jobs)."
  type        = bool
  default     = false
}

variable "failed_execution_alert_documentation" {
  description = "Markdown documentation attached to the failed-execution alert. Shown in the incident and notification (e.g. a runbook or a Logs Explorer link). Empty (default) attaches none, which is the same shape as success_alert_documentation -- but the two alerts differ in who is likely to need it. A job with no fixed schedule reaches on-call only when someone ran it deliberately, so the receiver may be the one person who knows least about why it exists."
  type        = string
  default     = ""
}

variable "resource_manager_tags" {
  description = "Resource Manager tags to bind to each Cloud Run job, as tagKeys/<id> => tagValues/<id>."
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

variable "resource_manager_tag_values" {
  description = "Resource Manager tag values to bind to each Cloud Run job, as a label chosen by the caller => tagValues/<id>. Unlike resource_manager_tags, the values may be created in the same apply, because only the labels name the bindings. A label names one binding per region, so renaming a label replaces its bindings."
  type        = map(string)
  default     = {}
  nullable    = false

  validation {
    condition = alltrue([
      for label, value in var.resource_manager_tag_values :
      can(regex("^tagValues/[0-9]+$", value))
    ])
    error_message = "resource_manager_tag_values values must be tagValues/<numeric-id>."
  }
}

variable "project_number" {
  description = "Optional project number of project_id, used to build tag binding parents. When set, the module does not read the google_project data source. Pass it when a caller uses a module-level depends_on, which would otherwise defer the data source to apply and force every tag binding to be replaced. Must be known at plan time (for example the number of an existing project read from a `google_project` data source with no `depends_on`); leave it unset when the project is created in the same apply."
  type        = string
  default     = null

  validation {
    condition     = var.project_number == null || can(regex("^[0-9]+$", var.project_number))
    error_message = "project_number must be the numeric project number, not the project ID."
  }
}
