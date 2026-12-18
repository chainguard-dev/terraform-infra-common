variable "project_id" {
  description = "GCP project ID"
  type        = string
}

variable "service_name" {
  description = "Name of service to setup SLO for."
  type        = string
}

variable "service_type" {
  description = "Type of service to setup SLO for."
  type        = string
  default     = "CLOUD_RUN"
}

variable "regions" {
  description = "A list of regions that the cloudrun service is deployed in."
  type        = list(string)

  validation {
    condition     = length(distinct(var.regions)) == length(var.regions)
    error_message = "regions must not repeat a region: each region gets its own per-region SLOs."
  }
}

variable "slo" {
  description = "Configuration for setting up SLO"
  type = object({
    enable          = optional(bool, false)
    enable_alerting = optional(bool, false)
    success = optional(object(
      {
        multi_region_goal = optional(number, 0.999)
        per_region_goal   = optional(number, 0.999)
      }
    ), {})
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
        #
        # ["07", "30"] here, in the validation below, and in
        # local.rolling_periods (main.tf) must stay in sync — validation
        # blocks cannot reference locals, so the duplication is forced.
        per_region_alerts = optional(bool, true)
        rolling_periods   = optional(list(string), ["07", "30"])
      }
    ), {})
  })
  default = {}

  validation {
    # Non-empty: an empty list (easy to produce with compact() or a filtered
    # [for ...]) would silently disable every burn-rate alert policy while
    # enable_alerting = true still reads as "alerting on".
    condition = length(var.slo.alerting.rolling_periods) > 0 && alltrue([
      for p in var.slo.alerting.rolling_periods : contains(["07", "30"], p)
    ])
    error_message = "slo.alerting.rolling_periods must be a non-empty subset of [\"07\", \"30\"]."
  }

  // Cloud Monitoring accepts only whole-minute durations, and alignment period
  // plus duration may total at most 25 hours: https://cloud.google.com/monitoring/quotas
  // The 60 added here must equal alignment_period in the alert policies in main.tf.
  validation {
    condition     = !var.slo.enable_alerting || (can(regex("^[0-9]+(\\.[0-9]{1,9})?s$", var.slo.alerting.duration)) && try(tonumber(trimsuffix(var.slo.alerting.duration, "s")) % 60 == 0 && tonumber(trimsuffix(var.slo.alerting.duration, "s")) + 60 <= 90000, false))
    error_message = "slo.alerting.duration must be a whole number of minutes in seconds, such as \"0s\" or \"1800s\", and at most 89940s: with the 60s alignment period, Cloud Monitoring evaluates a threshold condition over at most 25 hours."
  }
}

variable "notification_channels" {
  description = "List of notification channels to alert."
  type        = list(string)

  // A null list leaves the policies' notification_channels unset. Terraform
  // before 1.12 reports an error from either operand of ||, so the right side
  // must accept null even when alerting is off. The domain of a domain-scoped
  // project is a registered DNS name: labels of 1 to 63 characters (RFC 1035
  // s2.3.4), at most 253 characters in all, which is 255 octets in wire form
  // with its length bytes (RFC 1034 s3.1), and a top-level label that is not
  // all digits (RFC 3696 s2). A project number is an int64.
  //
  // !anytrue over every violation, the count included, skips a computed entry
  // and still finds a known violation. alltrue returns unknown at the first
  // computed entry, and && before Terraform 1.12 returns unknown when either
  // side is, so either would defer a known violation to apply.
  validation {
    condition = !var.slo.enable_alerting || !anytrue(concat(
      [length(var.notification_channels == null ? [] : var.notification_channels) > 16],
      [for c in(var.notification_channels == null ? [] : var.notification_channels) :
        !can(regex("^projects/(([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)+:)?[a-z][a-z0-9-]{4,28}[a-z0-9]|[0-9]+)/notificationChannels/[0-9]+$", c)) ||
        can(regex("^projects/[^/:]{254,}:", c)) ||
        can(regex("^projects/[^/:]*\\.[0-9]+:", c)) ||
        try(tonumber(regex("^projects/([0-9]+)/", c)[0]) > 9223372036854775807, false)
      ]
    ))
    error_message = "With slo.enable_alerting, notification_channels may hold at most 16 entries, each projects/<project ID, domain-scoped project ID or project number>/notificationChannels/<numeric channel ID>."
  }
}
