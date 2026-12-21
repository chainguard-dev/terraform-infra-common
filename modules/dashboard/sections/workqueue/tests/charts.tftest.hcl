# Copyright 2026 Chainguard, Inc.
# SPDX-License-Identifier: Apache-2.0

# The pending-work chart stacks the queued backlog by priority class over the
# not-before band. Every dispatcher replica reports the whole backlog, so MIN
# and MAX reducers dedup the replicas' copies; the grouping must keep every
# label that splits the backlog, or the reducer would pick one class instead
# of the total.

variables {
  service_name    = "fixture"
  concurrent_work = 10
}

run "pending_work_by_priority_class" {
  command = plan

  assert {
    condition     = length([for tile in output.section : tile if try(tile.widget.title, "") == "Amount of work pending (queued by priority class vs not-before)"]) == 1
    error_message = "The section must have exactly one pending-work chart."
  }

  assert {
    condition = alltrue([
      for tile in output.section : (
        tile.widget.xyChart.dataSets[0].timeSeriesQuery.timeSeriesFilter.aggregation.groupByFields == tolist([
          "metric.label.\"service_name\"", "metric.label.\"queue_name\"", "metric.label.\"priority_class\"",
        ]) &&
        tile.widget.xyChart.dataSets[0].timeSeriesQuery.timeSeriesFilter.aggregation.perSeriesAligner == "ALIGN_MIN" &&
        tile.widget.xyChart.dataSets[0].timeSeriesQuery.timeSeriesFilter.aggregation.crossSeriesReducer == "REDUCE_MIN" &&
        strcontains(tile.widget.xyChart.dataSets[0].timeSeriesQuery.timeSeriesFilter.filter, "metric.type=\"prometheus.googleapis.com/workqueue_queued_keys_by_priority_class/gauge\"")
      ) if try(tile.widget.title, "") == "Amount of work pending (queued by priority class vs not-before)"
    ])
    error_message = "The queued band must read workqueue_queued_keys_by_priority_class and keep priority_class in its MIN grouping, so the reducer dedups replicas and never merges classes."
  }

  assert {
    condition = alltrue([
      for tile in output.section : (
        length(tile.widget.xyChart.dataSets) == 2 &&
        tile.widget.xyChart.dataSets[1].timeSeriesQuery.timeSeriesFilter.aggregation.groupByFields == tolist([
          "metric.label.\"service_name\"", "metric.label.\"queue_name\"",
        ]) &&
        tile.widget.xyChart.dataSets[1].timeSeriesQuery.timeSeriesFilter.aggregation.perSeriesAligner == "ALIGN_MAX" &&
        tile.widget.xyChart.dataSets[1].timeSeriesQuery.timeSeriesFilter.aggregation.crossSeriesReducer == "REDUCE_MAX" &&
        strcontains(tile.widget.xyChart.dataSets[1].timeSeriesQuery.timeSeriesFilter.filter, "metric.type=\"prometheus.googleapis.com/workqueue_notbefore_keys/gauge\"")
      ) if try(tile.widget.title, "") == "Amount of work pending (queued by priority class vs not-before)"
    ])
    error_message = "The not-before band must stay a single workqueue_notbefore_keys series per queue, deduped with MAX."
  }
}

# The time-to-drain estimate reads the per-class backlog from the queue's
# dispatcher, and divides by completed work rather than the in-progress count.
run "time_to_drain_off_by_default" {
  command = plan

  assert {
    condition     = length([for tile in output.section : tile if try(tile.widget.title, "") == "Estimated hours to drain queued work (by priority class)"]) == 0
    error_message = "The time-to-drain chart is opt-in, so dashboards at the 50-widget limit do not grow."
  }
}

run "time_to_drain_single_shard" {
  command = plan

  variables {
    time_to_drain = true
  }

  assert {
    condition = length([
      for tile in output.section : tile
      if try(tile.widget.title, "") == "Estimated hours to drain queued work (by priority class)" &&
      strcontains(tile.widget.xyChart.dataSets[0].timeSeriesQuery.prometheusQuery, "workqueue_queued_keys_by_priority_class{service_name=\"fixture-dsp\"}") &&
      strcontains(tile.widget.xyChart.dataSets[0].timeSeriesQuery.prometheusQuery, "rate(workqueue_process_latency_seconds_sum{service_name=\"fixture-dsp\"}[1h])") &&
      !strcontains(tile.widget.xyChart.dataSets[0].timeSeriesQuery.prometheusQuery, "workqueue_in_progress_keys")
    ]) == 1
    error_message = "The section must have one time-to-drain chart over the dispatcher's per-class backlog, divided by completed work."
  }

  # A class with no recent completions has no per-class mean, so without the
  # fallback to the queue mean a just-enqueued batch would drop out of the
  # estimate and the total would read too low.
  assert {
    condition = length([
      for tile in output.section : tile
      if try(tile.widget.title, "") == "Estimated hours to drain queued work (by priority class)" &&
      strcontains(tile.widget.xyChart.dataSets[0].timeSeriesQuery.prometheusQuery, "or on (service_name, queue_name, priority_class)") &&
      strcontains(tile.widget.xyChart.dataSets[0].timeSeriesQuery.prometheusQuery, "group_left () (sum by (service_name, queue_name) (rate(workqueue_process_latency_seconds_sum") &&
      strcontains(tile.widget.xyChart.dataSets[0].timeSeriesQuery.prometheusQuery, "sum by (service_name, queue_name) (rate(workqueue_process_latency_seconds_count{service_name=\"fixture-dsp\"}[1h])) > 0")
    ]) == 1
    error_message = "A class with no recent completions must fall back to the queue's mean processing time."
  }

  # A replica at capacity keeps an older per-class count, so the backlog is
  # read with min across replicas, as the pending-work chart reads it; max
  # would let a stale replica's count inflate the estimate.
  assert {
    condition = length([
      for tile in output.section : tile
      if try(tile.widget.title, "") == "Estimated hours to drain queued work (by priority class)" &&
      strcontains(tile.widget.xyChart.dataSets[0].timeSeriesQuery.prometheusQuery, "min by (service_name, queue_name, priority_class) (workqueue_queued_keys_by_priority_class{service_name=\"fixture-dsp\"})") &&
      !strcontains(tile.widget.xyChart.dataSets[0].timeSeriesQuery.prometheusQuery, "max by")
    ]) == 1
    error_message = "The per-class backlog must be deduped across dispatcher replicas with min, never max."
  }
}

run "time_to_drain_sharded" {
  command = plan

  variables {
    shards        = 3
    time_to_drain = true
  }

  assert {
    condition = length([
      for tile in output.section : tile
      if try(tile.widget.title, "") == "Estimated hours to drain queued work (by priority class)" &&
      strcontains(tile.widget.xyChart.dataSets[0].timeSeriesQuery.prometheusQuery, "service_name=~\"fixture-[0-9]+-dsp\"") &&
      !strcontains(tile.widget.xyChart.dataSets[0].timeSeriesQuery.prometheusQuery, "service_name=\"fixture-dsp\"")
    ]) == 1
    error_message = "A sharded queue's time-to-drain chart must match every shard's dispatcher."
  }

  # Shards drain in parallel, so stacking one drain time per shard would
  # overstate the time to empty by about the shard count. The estimate pools
  # the shards: it dedups each shard's replicas, sums the shards' backlog and
  # throughput, and never matches on service_name.
  assert {
    condition = length([
      for tile in output.section : tile
      if try(tile.widget.title, "") == "Estimated hours to drain queued work (by priority class)" &&
      strcontains(tile.widget.xyChart.dataSets[0].timeSeriesQuery.prometheusQuery, "sum by (queue_name, priority_class) (min by (service_name, queue_name, priority_class) (workqueue_queued_keys_by_priority_class") &&
      !strcontains(tile.widget.xyChart.dataSets[0].timeSeriesQuery.prometheusQuery, "max by") &&
      strcontains(tile.widget.xyChart.dataSets[0].timeSeriesQuery.prometheusQuery, "/ on (queue_name) group_left ()") &&
      !strcontains(tile.widget.xyChart.dataSets[0].timeSeriesQuery.prometheusQuery, "on (service_name")
    ]) == 1
    error_message = "A sharded queue's time-to-drain estimate must pool its shards' backlog and throughput instead of stacking one drain time per shard."
  }
}
