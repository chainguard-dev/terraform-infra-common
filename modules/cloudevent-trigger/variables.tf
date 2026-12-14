variable "project_id" {
  type = string
}

variable "name" {
  type = string
}

variable "gcs_region" {
  description = "The region in which the GCS Bucket will be created if enabling dead letter queue to send messages to the GCS bucket."
  type        = string
  default     = "US"
}

variable "broker" {
  description = "The name of the pubsub topic we are using as a broker."
  type        = string
}

variable "raw_filter" {
  description = "Raw PubSub filter to apply, ignores other variables. https://cloud.google.com/pubsub/docs/subscription-message-filter#filtering_syntax"
  type        = string
  default     = ""
}

variable "filter" {
  description = <<EOD
A Knative Trigger-style filter over the cloud event attributes.

This is normally used to filter relevant event types, for example:

  { "type" : "dev.chainguard.foo" }

In this case, only events with a type attribute of "dev.chainguard.foo" will be delivered.
EOD
  type        = map(string)
  default     = {}
}

variable "filter_prefix" {
  description = <<EOD
A Knative Trigger-style filter over the cloud event attribute prefixes.

This can be used to filter relevant event types, for example:

  { "type" : "dev.chainguard." }

In this case, any event with a type attribute that starts with "dev.chainguard." will be delivered.
EOD
  type        = map(string)
  default     = {}
}

variable "filter_has_attributes" {
  description = <<EOD
A Knative Trigger-style filter over the cloud event attribute prefixes.

This can be used to filter on the presence of an event attribute, for example:

  ["location"]

In this case, any event with a type attribute of "location" will be delivered.
EOD
  type        = list(string)
  default     = []
}

variable "filter_not" {
  description = <<EOD
A Knative Trigger-style negative-equality filter over the cloud event
attributes. Each entry generates a `NOT attributes.ce-<key>="<value>"`
clause, AND-composed with the other filter elements.

Use a list (not a map) so the same key can appear multiple times — e.g.
to skip events from several authors:

  filter_not = [
    { key = "authorid", value = "user-uuid-1" },
    { key = "authorid", value = "user-uuid-2" },
  ]
EOD
  type = list(object({
    key   = string
    value = string
  }))
  default = []
}

variable "filter_not_has_attributes" {
  description = <<EOD
A Knative Trigger-style filter over the cloud event attribute prefixes.

This can be used to filter on the absence of an event attribute, for example:

  ["location"]

In this case, any event with a type attribute of "location" will NOT be delivered.
EOD
  type        = list(string)
  default     = []
}

variable "private-service" {
  description = "The private cloud run service that is subscribing to these events."
  type = object({
    name   = string
    region = string
  })
}

variable "max_delivery_attempts" {
  description = "The maximum number of delivery attempts for any event."
  type        = number
  default     = 20
}

variable "dead_letter_retention" {
  description = "How long the dead-letter subscription keeps an event that nothing has pulled, as a duration in seconds such as \"604800s\". Dead-lettered events are only replayable within this window."
  type        = string
  default     = "86400s"

  validation {
    condition     = can(regex("^[0-9]+s$", var.dead_letter_retention)) && try(tonumber(trimsuffix(var.dead_letter_retention, "s")) >= 600 && tonumber(trimsuffix(var.dead_letter_retention, "s")) <= 2678400, false)
    error_message = "Pub/Sub accepts a retention of 600s to 2678400s (10 minutes to 31 days)."
  }
}

variable "alert_on_dead_letter" {
  description = "Alert (via notification_channels) when events are dead-lettered. Dead-lettered events have exhausted their delivery attempts and will not be redelivered, so without this alert they are a silent failure mode."
  type        = bool
  default     = false
}

variable "dead_letter_alert_documentation" {
  description = "Markdown documentation attached to the dead-letter alert (e.g. what to check and a Logs Explorer link). Empty (default) attaches none."
  type        = string
  default     = ""
}

variable "notification_channels" {
  description = "List of notification channels to alert."
  type        = list(string)
}

variable "minimum_backoff" {
  description = "The minimum delay between consecutive deliveries of a given message."
  type        = number
  default     = 10
}

variable "maximum_backoff" {
  description = "The maximum delay between consecutive deliveries of a given message."
  type        = number
  default     = 600
}

variable "ack_deadline_seconds" {
  description = "The deadline for acking a message."
  type        = number
  default     = 300
}



variable "team" {
  description = "Sets the squad label and the transitional team label on the dead-letter topic. The alerting module's per-team DLQ alert matches on team, so team stays until that alert switches to squad. Cost attribution comes from Resource Manager tags, not labels."
  type        = string

}

variable "labels" {
  description = "Labels to apply to the trigger resources."
  type        = map(string)
  default     = {}
}

variable "product" {
  description = "Unused: cost attribution comes from Resource Manager tags, not labels. Kept so existing callers still plan."
  type        = string
  default     = null
}

variable "enable_dlq_bucket" {
  description = "Enable the messages to sink in the bucket for the dead letter."
  type        = bool
  default     = false
}

variable "enable_message_ordering" {
  description = <<EOD
Whether to deliver messages that share an ordering key in the order they
were published.

Note: Pub/Sub does not allow this setting to change on an existing
subscription, so flipping it replaces the subscription.
EOD
  type        = bool
  default     = false
}

variable "project_number" {
  description = <<EOD
Optional project number of project_id, used to build tag binding parents. When
set, the module does not read the google_project data source. Pass it when a
caller uses a module-level depends_on, which would otherwise defer the data
source to apply and force every tag binding to be replaced. Must be known at
plan time (for example the number of an existing project read from a
`google_project` data source with no `depends_on`); leave it unset when the
project is created in the same apply.
EOD
  type        = string
  default     = null

  validation {
    condition     = var.project_number == null || can(regex("^[0-9]+$", var.project_number))
    error_message = "project_number must contain only digits."
  }
}

variable "resource_manager_tags" {
  description = "Resource Manager tags to bind to this module's taggable resources, as tagKeys/<id> => tagValues/<id>."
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
