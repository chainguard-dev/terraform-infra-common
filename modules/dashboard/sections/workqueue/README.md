# Workqueue Section Module

This module creates a dashboard section for monitoring workqueue state, including queue metrics, processing latency, and retry patterns.

## Usage

```hcl
module "workqueue-state" {
  source = "../sections/workqueue"

  title           = "My Workqueue"
  service_name    = "my-service"
  max_retry       = 5
  concurrent_work = 10
  scope           = "regional"
  filter          = []
  collapsed       = false
}
```

## Variables

- `title` - Section title (default: "Workqueue State")
- `service_name` - Base name of the workqueue service
- `receiver_name` - Optional explicit receiver service name (defaults to `${service_name}-rcv`)
- `dispatcher_name` - Optional explicit dispatcher service name (defaults to `${service_name}-dsp`)
- `max_retry` - Maximum retry limit for display thresholds
- `concurrent_work` - Concurrent work limit for display thresholds
- `scope` - Workqueue scope: "regional" or "global"
- `filter` - Additional metric filters to apply
- `collapsed` - Whether the section starts collapsed
- `latency_titles` - Optional titles for the processing and scheduled-wait latency charts
- `time_to_drain` - Add the estimated time-to-drain chart (default: `false`). Off by default because a dashboard already at Cloud Monitoring's 50-widget limit cannot take another tile

## Included Metrics

The section displays:
- Work in progress, queued, and added
- Work waiting (not-before / deferred, e.g. in retry backoff)
- Queued-work lower bound is exact when capacity is available and bounded while full
- Processing and wait latency
- Deduplication percentage
- Attempts at completion (95th percentile)
- Maximum task attempts
- Time to completion by priority
- Dead letter queue size (when max_retry > 0)
- Estimated hours to drain the queued backlog, by priority class (when `time_to_drain = true`). For each class it takes the queued keys times the class's recent mean processing time, falling back to the queue's mean for a class with no recent completions, divided by the processing time the queue completed per second over the last hour. The top of the stack is the time until the queue is empty; a sharded queue pools its shards, since they drain in parallel. It assumes queued keys cost about what recent ones did, and ignores new arrivals and keys waiting on a not-before

All widgets group by `queue_name` in addition to `service_name`, so that
multiple reconcilers (workqueues) running inside the same Cloud Run service —
each registered with a distinct `gcs.WithName` — are plotted as separate series
rather than commingled. Queues that don't set a name report the empty
`queue_name` label, preserving the existing single-series appearance.

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
| ---- | ------- |
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.9 |

## Providers

No providers.

## Modules

| Name | Source | Version |
| ---- | ------ | ------- |
| <a name="module_attempts-at-completion"></a> [attempts-at-completion](#module\_attempts-at-completion) | ../../widgets/xy | n/a |
| <a name="module_collapsible"></a> [collapsible](#module\_collapsible) | ../collapsible | n/a |
| <a name="module_dead-letter-queue"></a> [dead-letter-queue](#module\_dead-letter-queue) | ../../widgets/xy | n/a |
| <a name="module_enumerate-latency"></a> [enumerate-latency](#module\_enumerate-latency) | ../../widgets/latency | n/a |
| <a name="module_expired-leases"></a> [expired-leases](#module\_expired-leases) | ../../widgets/xy | n/a |
| <a name="module_lease-age"></a> [lease-age](#module\_lease-age) | ../../widgets/latency | n/a |
| <a name="module_max-attempts"></a> [max-attempts](#module\_max-attempts) | ../../widgets/xy | n/a |
| <a name="module_percent-deduped"></a> [percent-deduped](#module\_percent-deduped) | ../../widgets/xy-ratio | n/a |
| <a name="module_process-latency"></a> [process-latency](#module\_process-latency) | ../../widgets/latency | n/a |
| <a name="module_time-to-completion"></a> [time-to-completion](#module\_time-to-completion) | ../../widgets/latency | n/a |
| <a name="module_time-to-drain"></a> [time-to-drain](#module\_time-to-drain) | ../../widgets/xy-promql | n/a |
| <a name="module_time-until-eligible"></a> [time-until-eligible](#module\_time-until-eligible) | ../../widgets/latency | n/a |
| <a name="module_wait-latency"></a> [wait-latency](#module\_wait-latency) | ../../widgets/latency | n/a |
| <a name="module_width"></a> [width](#module\_width) | ../width | n/a |
| <a name="module_work-added"></a> [work-added](#module\_work-added) | ../../widgets/xy | n/a |
| <a name="module_work-in-progress"></a> [work-in-progress](#module\_work-in-progress) | ../../widgets/xy | n/a |
| <a name="module_work-queued"></a> [work-queued](#module\_work-queued) | ../../widgets/xy | n/a |
| <a name="module_work-queued-lower-bound"></a> [work-queued-lower-bound](#module\_work-queued-lower-bound) | ../../widgets/xy | n/a |

## Resources

No resources.

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| <a name="input_collapsed"></a> [collapsed](#input\_collapsed) | n/a | `bool` | `false` | no |
| <a name="input_concurrent_work"></a> [concurrent\_work](#input\_concurrent\_work) | n/a | `number` | n/a | yes |
| <a name="input_dispatcher_name"></a> [dispatcher\_name](#input\_dispatcher\_name) | n/a | `string` | `""` | no |
| <a name="input_filter"></a> [filter](#input\_filter) | n/a | `list(string)` | `[]` | no |
| <a name="input_latency_titles"></a> [latency\_titles](#input\_latency\_titles) | Optional titles for the processing and scheduled-wait latency charts. | <pre>object({<br/>    process = optional(string, "Work processing latency (p99)")<br/>    wait    = optional(string, "Work wait times (p99 by priority)")<br/>  })</pre> | `{}` | no |
| <a name="input_max_retry"></a> [max\_retry](#input\_max\_retry) | n/a | `number` | `0` | no |
| <a name="input_receiver_name"></a> [receiver\_name](#input\_receiver\_name) | n/a | `string` | `""` | no |
| <a name="input_service_name"></a> [service\_name](#input\_service\_name) | n/a | `string` | n/a | yes |
| <a name="input_shards"></a> [shards](#input\_shards) | Number of workqueue shards. When > 1, filters match all shards. | `number` | `1` | no |
| <a name="input_time_to_drain"></a> [time\_to\_drain](#input\_time\_to\_drain) | Add a chart estimating the hours until the queued backlog drains, by priority class. Off by default: a dashboard already at Cloud Monitoring's 50-widget limit cannot take another tile. | `bool` | `false` | no |
| <a name="input_title"></a> [title](#input\_title) | n/a | `string` | `"Workqueue State"` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_section"></a> [section](#output\_section) | n/a |
<!-- END_TF_DOCS -->
