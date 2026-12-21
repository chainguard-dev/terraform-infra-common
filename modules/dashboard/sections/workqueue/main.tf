terraform {
  required_version = ">= 1.9"
}

variable "title" {
  type    = string
  default = "Workqueue State"
}
variable "filter" {
  type    = list(string)
  default = []
}
variable "collapsed" {
  type    = bool
  default = false
}
variable "service_name" {
  type = string
}
variable "receiver_name" {
  type    = string
  default = ""
}
variable "dispatcher_name" {
  type    = string
  default = ""
}
variable "max_retry" {
  type    = number
  default = 0
}
variable "concurrent_work" {
  type = number
}
variable "shards" {
  description = "Number of workqueue shards. When > 1, filters match all shards."
  type        = number
  default     = 1
}

variable "time_to_drain" {
  description = "Add a chart estimating the hours until the queued backlog drains, by priority class. Off by default: a dashboard already at Cloud Monitoring's 50-widget limit cannot take another tile."
  type        = bool
  default     = false
}

variable "latency_titles" {
  description = "Optional titles for the processing and scheduled-wait latency charts."
  type = object({
    process = optional(string, "Work processing latency (p99)")
    wait    = optional(string, "Work wait times (p99 by priority)")
  })
  default = {}
}

locals {
  // Use provided names or derive from service_name
  rcv_name = var.receiver_name != "" ? var.receiver_name : "${var.service_name}-rcv"
  dsp_name = var.dispatcher_name != "" ? var.dispatcher_name : "${var.service_name}-dsp"

  // gmp_filter is a subset of var.filter that does not include the "resource.type" string
  gmp_filter = [for f in var.filter : f if !strcontains(f, "resource.type")]

  // Per-shard concurrency threshold (ceiling division)
  shard_concurrent_work = ceil(var.concurrent_work / var.shards)

  // Filter pattern: exact match for single shard, regex for multiple
  dsp_filter = var.shards == 1 ? (
    "metric.label.\"service_name\"=\"${local.dsp_name}\""
    ) : (
    "metric.label.\"service_name\"=monitoring.regex.full_match(\"${var.service_name}-[0-9]+-dsp\")"
  )
  rcv_filter = var.shards == 1 ? (
    "metric.label.\"service_name\"=\"${local.rcv_name}\""
    ) : (
    "metric.label.\"service_name\"=monitoring.regex.full_match(\"${var.service_name}-[0-9]+-rcv\")"
  )
}

module "width" { source = "../width" }

module "work-in-progress" {
  source = "../../widgets/xy"
  title  = "Amount of work in progress"
  filter = concat(local.gmp_filter, [
    "resource.type=\"prometheus_target\"",
    "metric.type=\"prometheus.googleapis.com/workqueue_in_progress_keys/gauge\"",
    local.dsp_filter,
  ])
  group_by_fields = ["metric.label.\"service_name\"", "metric.label.\"queue_name\""]
  primary_align   = "ALIGN_MAX"
  primary_reduce  = "REDUCE_MAX"
  thresholds      = [local.shard_concurrent_work]
}

// Queued (dispatchable now) and waiting (deferred by a not-before) are
// disjoint counts of the same backlog, so stacking them on one chart
// reads as total pending work, and a shift between the two bands
// distinguishes backoff from queue growth. The queued band is split by
// priority class to show how much of the backlog is expedited work.
//
// Every dispatcher replica reports the whole backlog, so the reducer
// dedups replicas; priority_class stays in the grouping so it collapses
// only those copies, never one class into another.
module "work-queued" {
  source = "../../widgets/xy"
  title  = "Amount of work pending (queued by priority class vs not-before)"
  filter = concat(local.gmp_filter, [
    "resource.type=\"prometheus_target\"",
    "metric.type=\"prometheus.googleapis.com/workqueue_queued_keys_by_priority_class/gauge\"",
    local.dsp_filter,
  ])
  group_by_fields = ["metric.label.\"service_name\"", "metric.label.\"queue_name\"", "metric.label.\"priority_class\""]
  plot_type       = "STACKED_AREA"
  primary_align   = "ALIGN_MIN"
  primary_reduce  = "REDUCE_MIN"
  legend          = "queued $${metric.labels.priority_class}"

  datasets = [{
    filter = concat(local.gmp_filter, [
      "resource.type=\"prometheus_target\"",
      "metric.type=\"prometheus.googleapis.com/workqueue_notbefore_keys/gauge\"",
      local.dsp_filter,
    ])
    group_by_fields = ["metric.label.\"service_name\"", "metric.label.\"queue_name\""]
    plot_type       = "STACKED_AREA"
    align           = "ALIGN_MAX"
    reduce          = "REDUCE_MAX"
    legend          = "waiting (not-before)"
  }]
}

locals {
  // PromQL label matcher for the dispatcher, mirroring dsp_filter.
  dsp_selector = var.shards == 1 ? (
    "service_name=\"${local.dsp_name}\""
    ) : (
    "service_name=~\"${var.service_name}-[0-9]+-dsp\""
  )

  // The labels that name one queue in the time-to-drain estimate. Each shard
  // has its own dispatcher service_name, but shards drain in parallel, so a
  // sharded queue pools its shards' backlog and throughput into one queue
  // rather than stacking one drain time per shard.
  drain_queue = var.shards == 1 ? "service_name, queue_name" : "queue_name"
  drain_class = "${local.drain_queue}, priority_class"

  // The mean processing time of an attempt over the last hour, for each
  // priority class with completions and for the whole queue. "> 0" drops a
  // class with no completions instead of dividing by zero, so it takes the
  // queue mean.
  mean_latency = {
    for name, by in {
      class = local.drain_class
      queue = local.drain_queue
      } : name => format(
      "sum by (%[1]s) (rate(workqueue_process_latency_seconds_sum{%[2]s}[1h])) / (sum by (%[1]s) (rate(workqueue_process_latency_seconds_count{%[2]s}[1h])) > 0)",
      by, local.dsp_selector,
    )
  }

  // Every replica of a dispatcher reports its whole backlog, so min dedups
  // the replicas: a replica at capacity skips the queued read and keeps an
  // older count, and min prefers the fresh one (drained classes read 0, not
  // missing, for this). A sharded queue then sums its shards.
  queued_by_class = var.shards == 1 ? (
    "min by (${local.drain_class}) (workqueue_queued_keys_by_priority_class{${local.dsp_selector}})"
    ) : (
    "sum by (${local.drain_class}) (min by (service_name, queue_name, priority_class) (workqueue_queued_keys_by_priority_class{${local.dsp_selector}}))"
  )
}

// An estimate of how long the queued backlog takes to drain: for each
// priority class, the processing time its queued keys need (keys times the
// class's recent mean processing time), divided by the processing time the
// queue completed per second over the last hour. Each band is one class's
// share; the top of the stack is the time until the queue is empty. The
// chart does not stack bands in priority order, so a band's top edge is not
// when that class finishes. With one class this is backlog over measured
// throughput.
//
// The divisor is completed work, not workqueue_in_progress_keys: held leases
// that are not finishing (orphans, slow retries) count as in progress but
// drain nothing, so the key count overstates throughput.
//
// Limits: latency averages over the mix of recent work, so the estimate is
// off when the backlog's keys are much larger or smaller than recent ones.
// It is per attempt, so keys that need retries cost more than shown. An
// attempt counts as work only when it ends, so builds longer than the hour
// window make the estimate swing. It ignores new arrivals and keys waiting
// on a not-before, shows nothing while no work completes, and matches the
// dispatcher by service name only, not var.filter.
module "time-to-drain" {
  source       = "../../widgets/xy-promql"
  title        = "Estimated hours to drain queued work (by priority class)"
  promql_query = <<-EOT
    (
      ${local.queued_by_class}
      * on (${local.drain_class}) (
        (${local.mean_latency.class})
        or on (${local.drain_class}) (
          0 * ${local.queued_by_class}
          + on (${local.drain_queue}) group_left () (${local.mean_latency.queue})
        )
      )
    )
    / on (${local.drain_queue}) group_left ()
    (sum by (${local.drain_queue}) (rate(workqueue_process_latency_seconds_sum{${local.dsp_selector}}[1h])) > 0)
    / 3600
  EOT
  plot_type    = "STACKED_AREA"
}

module "work-queued-lower-bound" {
  source = "../../widgets/xy"
  title  = "Queued work (exact or lower bound)"
  filter = concat(local.gmp_filter, [
    "resource.type=\"prometheus_target\"",
    "metric.type=\"prometheus.googleapis.com/workqueue_queued_keys_lower_bound/gauge\"",
    local.dsp_filter,
  ])
  group_by_fields = ["metric.label.\"service_name\"", "metric.label.\"queue_name\""]
  primary_align   = "ALIGN_MAX"
  primary_reduce  = "REDUCE_MAX"
}

module "work-added" {
  source = "../../widgets/xy"
  title  = "Amount of work added"
  filter = concat(local.gmp_filter, [
    "resource.type=\"prometheus_target\"",
    "metric.type=\"prometheus.googleapis.com/workqueue_added_keys_total/counter\"",
    local.rcv_filter,
  ])
  group_by_fields = ["metric.label.\"service_name\"", "metric.label.\"queue_name\"", "resource.label.\"location\""]
  plot_type       = "STACKED_AREA"
  primary_align   = "ALIGN_RATE"
  primary_reduce  = "REDUCE_SUM"
}

module "process-latency" {
  source = "../../widgets/latency"
  title  = var.latency_titles.process
  filter = concat(local.gmp_filter, [
    "resource.type=\"prometheus_target\"",
    "metric.type=\"prometheus.googleapis.com/workqueue_process_latency_seconds/histogram\"",
    local.dsp_filter,
  ])
  group_by_fields = ["metric.label.\"service_name\"", "metric.label.\"queue_name\"", "resource.label.\"location\""]
  unit            = "s"
}

module "wait-latency" {
  source = "../../widgets/latency"
  title  = var.latency_titles.wait
  filter = concat(local.gmp_filter, [
    "resource.type=\"prometheus_target\"",
    "metric.type=\"prometheus.googleapis.com/workqueue_wait_latency_from_scheduled_seconds/histogram\"",
    local.dsp_filter,
  ])
  group_by_fields = ["metric.label.\"service_name\"", "metric.label.\"queue_name\"", "metric.label.\"priority_class\""]
  unit            = "s"
}

module "percent-deduped" {
  source    = "../../widgets/xy-ratio"
  title     = "Percentage of work deduplicated"
  legend    = ""
  plot_type = "LINE"

  numerator_filter = concat(local.gmp_filter, [
    "resource.type=\"prometheus_target\"",
    "metric.type=\"prometheus.googleapis.com/workqueue_deduped_keys_total/counter\"",
    local.rcv_filter,
  ])
  denominator_filter = concat(local.gmp_filter, [
    "resource.type=\"prometheus_target\"",
    "metric.type=\"prometheus.googleapis.com/workqueue_added_keys_total/counter\"",
    local.rcv_filter,
  ])

  alignment_period            = "60s"
  thresholds                  = []
  numerator_align             = "ALIGN_RATE"
  numerator_group_by_fields   = ["metric.label.\"service_name\"", "metric.label.\"queue_name\""]
  numerator_reduce            = "REDUCE_SUM"
  denominator_align           = "ALIGN_RATE"
  denominator_group_by_fields = ["metric.label.\"service_name\"", "metric.label.\"queue_name\""]
  denominator_reduce          = "REDUCE_SUM"
}

module "attempts-at-completion" {
  source = "../../widgets/xy"
  title  = "Attempts at completion (p95)"
  filter = concat(local.gmp_filter, [
    "resource.type=\"prometheus_target\"",
    "metric.type=\"prometheus.googleapis.com/workqueue_attempts_at_completion/histogram\"",
    local.dsp_filter,
  ])
  group_by_fields = ["metric.label.\"service_name\"", "metric.label.\"queue_name\""]
  primary_align   = "ALIGN_DELTA"
  primary_reduce  = "REDUCE_PERCENTILE_95"
  thresholds      = var.max_retry > 0 ? [var.max_retry] : []
}

module "max-attempts" {
  source = "../../widgets/xy"
  title  = "Maximum task attempts"
  filter = concat(local.gmp_filter, [
    "resource.type=\"prometheus_target\"",
    "metric.type=\"prometheus.googleapis.com/workqueue_max_attempts/gauge\"",
    local.dsp_filter,
  ])
  group_by_fields = ["metric.label.\"service_name\"", "metric.label.\"queue_name\""]
  primary_align   = "ALIGN_MAX"
  primary_reduce  = "REDUCE_MAX"
  thresholds      = var.max_retry > 0 ? [var.max_retry] : []
}

module "time-to-completion" {
  source = "../../widgets/latency"
  title  = "Time to completion (p95 by priority)"
  filter = concat(local.gmp_filter, [
    "resource.type=\"prometheus_target\"",
    "metric.type=\"prometheus.googleapis.com/workqueue_time_to_completion_seconds/histogram\"",
    local.dsp_filter,
  ])
  group_by_fields = ["metric.label.\"service_name\"", "metric.label.\"queue_name\"", "metric.label.\"priority_class\""]
  band            = 95
  unit            = "s"
}

module "dead-letter-queue" {
  count  = var.max_retry > 0 ? 1 : 0
  source = "../../widgets/xy"
  title  = "Dead-letter queue size"
  filter = concat(local.gmp_filter, [
    "resource.type=\"prometheus_target\"",
    "metric.type=\"prometheus.googleapis.com/workqueue_dead_lettered_keys/gauge\"",
    local.dsp_filter,
  ])
  group_by_fields = ["metric.label.\"service_name\"", "metric.label.\"queue_name\""]
  plot_type       = "STACKED_AREA"
  primary_align   = "ALIGN_MAX"
  primary_reduce  = "REDUCE_MAX"
}

module "lease-age" {
  source = "../../widgets/latency"
  title  = "Active lease age (p99)"
  filter = concat(local.gmp_filter, [
    "resource.type=\"prometheus_target\"",
    "metric.type=\"prometheus.googleapis.com/workqueue_lease_age_seconds/histogram\"",
    local.dsp_filter,
  ])
  group_by_fields = ["metric.label.\"service_name\"", "metric.label.\"queue_name\""]
  unit            = "s"
}

module "expired-leases" {
  source = "../../widgets/xy"
  title  = "Expired leases rate"
  filter = concat(local.gmp_filter, [
    "resource.type=\"prometheus_target\"",
    "metric.type=\"prometheus.googleapis.com/workqueue_expired_leases_total/counter\"",
    local.dsp_filter,
  ])
  group_by_fields = ["metric.label.\"service_name\"", "metric.label.\"queue_name\"", "resource.label.\"location\""]
  plot_type       = "STACKED_AREA"
  primary_align   = "ALIGN_RATE"
  primary_reduce  = "REDUCE_SUM"
}

module "time-until-eligible" {
  source = "../../widgets/latency"
  title  = "Time until eligible (p99)"
  filter = concat(local.gmp_filter, [
    "resource.type=\"prometheus_target\"",
    "metric.type=\"prometheus.googleapis.com/workqueue_time_until_eligible_seconds/histogram\"",
    local.dsp_filter,
  ])
  group_by_fields = ["metric.label.\"service_name\"", "metric.label.\"queue_name\""]
  unit            = "s"
}

module "enumerate-latency" {
  source = "../../widgets/latency"
  title  = "Enumerate latency (p99)"
  filter = concat(local.gmp_filter, [
    "resource.type=\"prometheus_target\"",
    "metric.type=\"prometheus.googleapis.com/workqueue_enumerate_latency_seconds/histogram\"",
    local.dsp_filter,
  ])
  group_by_fields = ["metric.label.\"service_name\"", "metric.label.\"queue_name\"", "resource.label.\"location\""]
  unit            = "s"
}

locals {
  columns = 3
  unit    = module.width.size / local.columns

  // https://www.terraform.io/language/functions/range
  // N columns, unit width each  ([0, unit, 2 * unit, ...])
  col = range(0, local.columns * local.unit, local.unit)

  tiles = concat([
    {
      yPos   = 0,
      xPos   = local.col[0],
      height = local.unit,
      width  = local.unit,
      widget = module.work-in-progress.widget,
    },
    {
      yPos   = 0,
      xPos   = local.col[1],
      height = local.unit,
      width  = local.unit,
      widget = module.work-queued.widget,
    },
    {
      yPos   = 0,
      xPos   = local.col[2],
      height = local.unit,
      width  = local.unit,
      widget = module.work-added.widget,
    },
    {
      yPos   = local.unit,
      xPos   = local.col[0],
      height = local.unit,
      width  = local.unit,
      widget = module.process-latency.widget,
    },
    {
      yPos   = local.unit,
      xPos   = local.col[1],
      height = local.unit,
      width  = local.unit,
      widget = module.wait-latency.widget,
    },
    {
      yPos   = local.unit,
      xPos   = local.col[2],
      height = local.unit,
      width  = local.unit,
      widget = module.percent-deduped.widget,
    },
    {
      yPos   = local.unit * 2,
      xPos   = local.col[0],
      height = local.unit,
      width  = local.unit,
      widget = module.attempts-at-completion.widget,
    },
    {
      yPos   = local.unit * 2,
      xPos   = local.col[1],
      height = local.unit,
      width  = local.unit,
      widget = module.max-attempts.widget,
    },
    {
      yPos   = local.unit * 3,
      xPos   = local.col[0],
      height = local.unit,
      width  = local.unit,
      widget = module.time-to-completion.widget,
    },
    {
      yPos   = local.unit * 3,
      xPos   = local.col[1],
      height = local.unit,
      width  = local.unit,
      widget = module.lease-age.widget,
    },
    {
      yPos   = local.unit * 3,
      xPos   = local.col[2],
      height = local.unit,
      width  = local.unit,
      widget = module.expired-leases.widget,
    },
    {
      yPos   = local.unit * 4,
      xPos   = local.col[0],
      height = local.unit,
      width  = local.unit,
      widget = module.enumerate-latency.widget,
    },
    {
      yPos   = local.unit * 4,
      xPos   = local.col[1],
      height = local.unit,
      width  = local.unit,
      widget = module.time-until-eligible.widget,
    },
    {
      yPos   = local.unit * 4,
      xPos   = local.col[2],
      height = local.unit,
      width  = local.unit,
      widget = module.work-queued-lower-bound.widget,
    }
    ],
    var.time_to_drain ? [
      {
        yPos   = local.unit * 5,
        xPos   = local.col[0],
        height = local.unit,
        width  = local.unit,
        widget = module.time-to-drain.widget,
      }
    ] : [],
    var.max_retry > 0 ? [
      {
        yPos   = local.unit * 2,
        xPos   = local.col[2],
        height = local.unit,
        width  = local.unit,
        widget = module.dead-letter-queue[0].widget,
      }
  ] : [])
}

module "collapsible" {
  source = "../collapsible"

  title     = var.title
  tiles     = local.tiles
  collapsed = var.collapsed
}

output "section" {
  value = module.collapsible.section
}
