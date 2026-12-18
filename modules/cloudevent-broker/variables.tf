variable "project_id" {
  type = string
}

variable "name" {
  type = string
}

variable "ingress_name" {
  description = "Optional name for the ingress Cloud Run service and its service account. Defaults to name; topic names are unaffected."
  type        = string
  default     = ""
}

variable "regions" {
  description = "A map from region names to a network and subnetwork.  A pub/sub topic and ingress service (publishing to the respective topic) will be created in each region, with the ingress service configured to egress all traffic via the specified subnetwork."
  type = map(object({
    network = string
    subnet  = string
  }))
}

variable "notification_channels" {
  description = "List of notification channels to alert."
  type        = list(string)
}

variable "scaling" {
  description = "The scaling configuration for the service."
  type = object({
    min_instances                    = optional(number, 0)
    max_instances                    = optional(number, 100)
    max_instance_request_concurrency = optional(number)
  })
  default = {}
}

variable "limits" {
  description = "Resource limits for the regional go service."
  type = object({
    cpu    = string
    memory = string
  })
  default = null
}

variable "trace_sampling_rate" {
  description = "Fraction of traces the ingress exports to Cloud Trace, from 0 to 1. The ingress joins the trace of each event it forwards, so when it drops a trace, the subscriber's spans in that trace have a missing parent. Match the rate of the publishers and subscribers whose traces must be complete. Null keeps the httpmetrics default."
  type        = number
  default     = null

  validation {
    condition     = var.trace_sampling_rate == null ? true : var.trace_sampling_rate >= 0 && var.trace_sampling_rate <= 1
    error_message = "trace_sampling_rate must be between 0 and 1."
  }
}

variable "enable_profiler" {
  type        = bool
  default     = false
  description = "Enable cloud profiler."
}



variable "team" {
  description = "Team label to apply to resources (replaces deprecated 'squad')."
  type        = string
}

variable "labels" {
  description = "Labels to apply to the broker resources."
  type        = map(string)
  default     = {}
}

variable "product" {
  description = "Product label to apply to the service."
  type        = string
  default     = ""
}

variable "deletion_protection" {
  type        = bool
  description = "Whether to enable delete protection for the service."
  default     = true
}

variable "cpu_idle" {
  description = "Set to false for a region in order to use instance-based billing. Defaults to true."
  type        = map(bool)
  default     = {}
}

variable "dedicated_topics" {
  description = "Map from CloudEvent ce-type to config for routing that type onto its own dedicated per-region topic instead of the shared broker firehose. Consumers of a dedicated type must subscribe to the dedicated topic (see the `dedicated` output) rather than the shared broker. Defaults to empty: every event goes to the shared topic, unchanged. Set route=false to create the topic and grants without yet routing to it (so consumers can create their dedicated-topic subscriptions before the type is routed there, making cutover lossless); flip to route=true once those subscriptions exist."
  type = map(object({
    route = optional(bool, true)
    # Topic retention for seek/replay. Defaults to the shared topic's 600s;
    # raise it for a high-volume dedicated stream where a longer incident
    # replay window is worth the storage.
    message_retention_duration = optional(string, "600s")
    # Grant publish on the dedicated topic to the ingress identity alone,
    # leaving out extra_publishers. Every message then went through the
    # ingress, which sets ce-actor to the verified sender, unless project-
    # or higher-level IAM grants publish to someone else.
    ingress_only = optional(bool, false)
  }))
  default = {}

  validation {
    // Keys become part of a Pub/Sub topic ID ("<name>-<type with dots as
    // dashes>-<region>"), so restrict them to characters that stay valid and
    // bound the length well under the 255-char topic-ID limit.
    condition = alltrue([
      for type in keys(var.dedicated_topics) :
      can(regex("^[a-zA-Z0-9]([a-zA-Z0-9._-]*[a-zA-Z0-9])?$", type)) && length(type) <= 100
    ])
    error_message = "dedicated_topics keys must be <=100 chars and contain only letters, digits, '.', '-', '_' (starting and ending alphanumeric)."
  }
}

variable "extra_publishers" {
  description = "Additional service account emails (without 'serviceAccount:' prefix) to grant roles/pubsub.publisher on each regional broker topic. Listed alongside the ingress SA in the authoritative IAM binding."
  type        = list(string)
  default     = []
}

variable "extra_publisher_groups" {
  description = "Google group emails (without 'group:' prefix) whose members may publish onto each shared regional broker topic, for operators who emit events by hand. Unlike extra_publishers they get no grant on the dedicated topics. Listed in the same authoritative IAM binding, which is what lets a caller avoid a project-wide roles/pubsub.publisher."
  type        = list(string)
  default     = []
  // An explicit null takes the default rather than failing inside the
  // validation below.
  nullable = false

  validation {
    // The local part is runs of letters, digits and _%+'- joined by single
    // dots, so ".", "a.", ".a" and "a..b" fail. Each domain label is 1 to 63
    // letters, digits and inner hyphens, as DNS allows, and the whole domain
    // at most 253 characters, so an empty label
    // (example..com), a trailing dot, a 64-character label or an overlong domain
    // fails here, not as an invalid principal that rejects the whole
    // authoritative binding at apply. HCL's && does not short-circuit, so a
    // null element reaches lower() only through try().
    condition = alltrue([
      for g in var.extra_publisher_groups :
      g != null
      && can(regex("^[A-Za-z0-9_%+'-]+(\\.[A-Za-z0-9_%+'-]+)*@([A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?\\.)+[A-Za-z]{2,63}$", g))
      && !endswith(try(lower(g), ""), ".gserviceaccount.com")
      && try(length(split("@", g)[1]) <= 253, false)
    ])
    error_message = "extra_publisher_groups takes bare group emails: a local part of ASCII letters, digits and _%+'- in runs joined by single dots, and a domain of at most 253 characters in labels of 1 to 63 letters, digits and inner hyphens, with no null entry, no 'group:' or other member prefix and no whitespace. Service accounts go in extra_publishers."
  }
}

variable "ingress" {
  description = "Which type of ingress traffic to accept for the broker ingress Cloud Run service. Defaults to INGRESS_TRAFFIC_INTERNAL_ONLY so existing consumers see no diff. Set to INGRESS_TRAFFIC_ALL only when the broker must be reachable from outside any VPC (e.g. a CI environment without VPC connectivity)."
  type        = string
  default     = "INGRESS_TRAFFIC_INTERNAL_ONLY"
  validation {
    condition = contains([
      "INGRESS_TRAFFIC_ALL",
      "INGRESS_TRAFFIC_INTERNAL_ONLY",
      "INGRESS_TRAFFIC_INTERNAL_LOAD_BALANCER",
    ], var.ingress)
    error_message = "ingress must be one of: INGRESS_TRAFFIC_ALL, INGRESS_TRAFFIC_INTERNAL_ONLY, INGRESS_TRAFFIC_INTERNAL_LOAD_BALANCER."
  }
}

variable "require_authenticated_invocations" {
  description = "When true, do not grant roles/run.invoker to allUsers on the broker ingress service, even when ingress is not INTERNAL_ONLY. Defaults to false to preserve existing behavior. Set to true alongside a non-internal ingress so the broker is reachable over the public internet but only invocable by callers explicitly granted run.invoker (e.g. a CI service account), rejecting unauthenticated requests."
  type        = bool
  default     = false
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

variable "resource_manager_tags" {
  description = "Resource Manager tags for this module's resources, as tagKeys/<id> => tagValues/<id>. Bound to the broker topics and forwarded to the regional ingress services."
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
