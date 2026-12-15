variable "name" {
  type        = string
  description = "Name to prefix to created resources."
}

variable "project_id" {
  type        = string
  description = "The project that will host the cron job."
}

variable "region" {
  type        = string
  default     = "us-east4"
  description = "The region to run the job."
}

variable "schedule" {
  type        = string
  description = "The cron schedule on which to run the job."
}

variable "base_image" {
  type        = string
  default     = "cgr.dev/chainguard/static:latest-glibc@sha256:bf639cba19ba56329e6907ac26a7afcdde57a80b6aa66d5100da6883196e6b82"
  description = "The base image that will be used to build the container image."
}

variable "service_account" {
  type        = string
  description = "The email address of the service account to run the service as, and to invoke the job as."
}

variable "importpath" {
  type        = string
  description = "The import path that contains the cron application. Leave empty to run the unmodified base image as the application: for example, when running an `apko`-built image. This works by skipping the `ko` build and just use the base image directly in the cron job. A digest must be specified in this case."
  default     = ""
}

variable "ko_build_env" {
  type        = list(string)
  description = "A list of custom environment variables to pass to the ko build."
  default     = []
}

variable "working_dir" {
  type        = string
  description = "The working directory that contains the importpath."
}

variable "env" {
  type        = map(string)
  default     = {}
  description = "A map of custom environment variables (e.g. key=value)"
}

variable "secret_env" {
  type        = map(string)
  default     = {}
  description = "A map of secrets to mount as environment variables from Google Secrets Manager (e.g. secret_key=secret_name). A value may pin a version as secret_name@version; unpinned values mount latest, which breaks whenever a stray newer version exists — pin when the consumer must match a specific rotation (e.g. a SQL user's password)."
}

variable "execution_environment" {
  default     = "EXECUTION_ENVIRONMENT_GEN2"
  type        = string
  description = "The execution environment to use for the job."
}

variable "max_retries" {
  default     = 3 # 3 retries is the default for Cloud Run jobs
  type        = number
  description = "The maximum number of times to retry the job."
}

variable "timeout" {
  default     = "600s" # 10 minutes is the default for Cloud Run jobs
  type        = string
  description = "The maximum amount of time to allow the job to run, as a duration in seconds with an \"s\" suffix (e.g. \"600s\")."

  # The provider checks this only at apply; a bare number type-converts to a
  # string and passes plan.
  validation {
    condition     = var.timeout == null || can(regex("^[0-9]+(\\.[0-9]{1,9})?s$", var.timeout))
    error_message = "timeout must be a duration in seconds with an \"s\" suffix, e.g. \"600s\", not a bare number."
  }
}

variable "cpu" {
  type        = string
  default     = "1000m"
  description = "The CPU limit for the job."
}

variable "memory" {
  type        = string
  default     = "512Mi"
  description = "The memory limit for the job."
}

variable "task_count" {
  type        = number
  default     = 1
  description = "The number of tasks to run. "
}

variable "parallelism" {
  type        = number
  default     = 1
  description = "The number of parallel jobs to run. Must be <= task_count"
  validation {
    condition     = var.parallelism <= var.task_count
    error_message = "parallelism must be less than or equal to task_count"
  }
}

variable "vpc_access" {
  default = null
  type = object({
    # Currently, only one network interface is supported. Leave empty when
    # connector is set instead — Cloud Run accepts one or the other.
    network_interfaces = optional(list(object({
      network    = string
      subnetwork = string
      tags       = optional(list(string))
    })), [])
    # Optional Serverless VPC Access connector, as a fully qualified id
    # (projects/<project>/locations/<region>/connectors/<name>), egressing
    # through it instead of a per-job Direct VPC Egress network interface.
    connector = optional(string)
    # Egress is one of "PRIVATE_RANGES_ONLY", "ALL_TRAFFIC", or "ALL_PRIVATE_RANGES"
    egress = string
  })
  description = "The VPC to send egress to. For more information, visit https://cloud.google.com/run/docs/configuring/vpc-direct-vpc"

  validation {
    condition     = var.vpc_access == null ? true : (length(var.vpc_access.network_interfaces) > 0) != (var.vpc_access.connector != null)
    error_message = "vpc_access must set exactly one of network_interfaces or connector, not both and not neither."
  }
}

variable "volumes" {
  description = "The volumes to make available to the container in the job for mounting."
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

variable "volume_mounts" {
  description = "The volume mounts to mount the volumes to the container in the job."
  type = list(object({
    name       = string
    mount_path = string
  }))
  default = []
}

variable "notification_channels" {
  description = "List of notification channels to alert."
  type        = list(string)
}

variable "paused" {
  description = "Whether the cron scheduler is paused or not."
  type        = bool
  default     = false
}

variable "invokers" {
  description = "List of iam members invoker perimssions to invoke the job."
  type        = list(string)
  default     = []
}

variable "exec" {
  description = "Whether to execute job on modify."
  type        = bool
  default     = false
}

variable "exec_triggers" {
  description = "Values whose change re-runs the exec'd job. Empty (the default) re-runs whenever a container image or the job's env, secret_env, command, args, volumes or volume_mounts change. Set it when the job's work is keyed to something narrower — a schema file's hash, a list of grantees — so a rebuild that changes none of it does not re-execute (and, with exec_wait, does not hold the apply)."
  type        = map(string)
  default     = {}
}

variable "exec_additional_triggers" {
  description = "Extra execution change signals, preserving the selected default or custom triggers. Keys must not overlap the existing execution trigger keys."
  type        = map(string)
  default     = {}
  nullable    = false
}

variable "exec_include_image_refs" {
  description = "Retain container image changes alongside custom exec_triggers. False preserves the existing custom-trigger behavior. The image_refs key is reserved when enabled."
  type        = bool
  default     = false
  nullable    = false

  validation {
    condition = var.exec_include_image_refs ? (
      var.exec_triggers == null ? false : !contains(keys(var.exec_triggers), "image_refs")
    ) : true
    error_message = "When exec_include_image_refs is enabled, exec_triggers must be a non-null map without the reserved image_refs key."
  }
}

variable "exec_wait" {
  description = "Whether the apply blocks until the exec'd job execution completes. When false, the apply only waits for the execution to be created, and a failed run does not fail the apply — pair with failed_execution_alert so failures are seen at all."
  type        = bool
  default     = true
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
  description = "How long the absence of successful executions must persist before the alert fires. If not set or 0, defaults to success_alert_alignment_period_seconds for backward compatibility. This is the 'trigger absence time' in GCP monitoring terms."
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

variable "enable_otel_sidecar" {
  description = "Enable otel sidecar for metrics"
  type        = bool
  default     = true
}

variable "otel_collector_image" {
  type = string
  // digestabot keeps this digest current and needs the tag to look it up.
  default     = "chainguard/opentelemetry-collector-contrib:latest@sha256:14515b5ab8053fa9f330cd6d855b25e5a7d6cbe0aad75d5df17d5a113d5c604f"
  description = "The otel collector sidecar image. Cloud Run pulls it directly, so it must be in Artifact Registry (including gcr.io), or public on Docker Hub or GHCR; a cgr.dev image needs an Artifact Registry remote repository. Pin it by digest, since Cloud Run resolves a tag on every deploy. The bundled scrape config enables native histogram scraping by default, which needs opentelemetry-collector-contrib v0.142.0 or later; older collectors reject the config at startup."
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
  description = "The resource clause for the otel sidecar container, passed to regional-go-cron. When null, the sidecar gets 250m CPU and 512Mi memory, with its CPU raised as needed to bring the task to the 1 vCPU total that Cloud Run jobs require."
}

variable "scrape_native_histograms" {
  type        = bool
  default     = true
  description = "Scrape native (exponential) histograms from metrics targets. Requires opentelemetry-collector-contrib v0.142.0 or later. Set to false when pinning otel_collector_image to an older collector, which rejects the scrape keys at startup."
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

variable "deletion_protection" {
  type        = bool
  description = "Whether to enable delete protection for the service."
  default     = true
}

variable "enable_observability_iam" {
  type        = bool
  default     = true
  description = "Whether this module grants the service account the observability roles (monitoring.metricWriter, cloudtrace.agent, cloudprofiler.agent) on the project. Set false when the caller manages these grants itself, e.g. a service account shared across multiple services, where per-service grants would create overlapping non-authoritative IAM members that revoke each other on destroy."
}

variable "labels" {
  description = "Labels to apply to the job."
  type        = map(string)
  default     = {}
}

variable "team" {
  description = "Team label to apply to resources (replaces deprecated 'squad')."
  type        = string
}

variable "command" {
  description = "Override the container entrypoint command."
  type        = list(string)
  default     = []
}

variable "args" {
  description = "Override the container args (CMD)."
  type        = list(string)
  default     = []
}

variable "product" {
  description = "Product label to apply to the service."
  type        = string
  default     = ""
}

variable "launch_stage" {
  description = "The launch stage of the Cloud Run job (e.g. BETA to leverage features like disk volumes)."
  type        = string
  default     = "GA"
}

variable "resource_manager_tags" {
  description = "Forwarded to regional-go-cron. Resource Manager tags to bind to the job, as tagKeys/<id> => tagValues/<id>."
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
  description = "Forwarded to regional-go-cron. Resource Manager tag values to bind to the job, as a label chosen by the caller => tagValues/<id>. Unlike resource_manager_tags, the values may be created in the same apply, because only the labels name the bindings. A label names one binding per region, so renaming a label replaces its bindings."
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
  description = "Forwarded to regional-go-cron. Optional project number used to build tag binding parents so the google_project data source is not read. Pass it when a caller uses a module-level depends_on. Must be known at plan time (for example the number of an existing project read from a `google_project` data source with no `depends_on`); leave it unset when the project is created in the same apply."
  type        = string
  default     = null
}

variable "container_name" {
  description = "Optional application container name, honored only when the job is created. Null lets Cloud Run assign the name. Later changes are ignored; execution overrides must use the deployed name."
  type        = string
  default     = null
}
