# `cloudevent-recorder`

This module provisions a regionalized event subscriber that consumes events of
particular types from each of the regional brokers, writes them to Google BigQuery.

```mermaid
flowchart LR
    subgraph "regional network"
    A[[Pub/Sub topic]] -- notifies --> B(Recorder Service)
    end

   B -- writes every 3m --> C[(Cloud Storage)]
   C --> D[Data Transfer Service]
   D -- loads every 15m --> E[(BigQuery)]
```

The recorder service writes to a regional GCS bucket where a periodic BigQuery Data-Transfer Service Job will pull events from into a BigQuery table schematized for that event type.

The intended usage of this module for publishing events is something like this:

```hcl
// Create a network with several regional subnets
module "networking" {
  source = "chainguard-dev/common/infra//modules/networking"

  name       = "my-networking"
  project_id = var.project_id
  regions    = [...]
}

// Create the Broker abstraction.
module "cloudevent-broker" {
  source = "chainguard-dev/common/infra//modules/cloudevent-broker"

  name       = "my-broker"
  project_id = var.project_id
  regions    = module.networking.regional-networks
}

// Record cloudevents of type com.example.foo and com.example.bar
module "foo-emits-events" {
  source = "chainguard-dev/common/infra//modules/cloudevent-recorder"

  name       = "my-recorder"
  project_id = var.project_id
  regions    = module.networking.regional-networks
  broker     = module.cloudevent-broker.broker

  retention-period = 30 // keep around 30 days worth of event data

  provisioner = "user:sally@chainguard.dev"

  types = {
    "com.example.foo": {
      schema = file("${path.module}/foo.schema.json")
    }
    "com.example.bar": {
      schema = file("${path.module}/bar.schema.json")
    }
  }
}
```

The default behavior of this module is to deploy a cloud event trigger that consumes events from a broker and uses log
rotate to write them to a GCS bucket. The GCS bucket is then used as a source for a BigQuery Data Transfer Service job.

To override this behavior, you can choose a different `method`.

i.e. to use GCP native integration for pubsub to GCS:

```hcl
module "foo-emits-events" {
  source = "chainguard-dev/common/infra//modules/cloudevent-recorder"
  method = "gcs"

  ...
}
```

## Changing a table's schema

Some schema changes replace the table instead of changing it in place, such as
one that drops a column and adds another, or one that adds a `REQUIRED` column.
The import identity's grant on the table is replaced in the same apply.

Tables are protected by default: `deletion_protection` defaults to `true`, and
`append_only` forces it on. The provider reads `deletion_protection` from the
prior state when it destroys a table, so turning protection off and replacing
the table cannot happen in one apply. To replace a protected table:

1. Set the type's `deletion_protection = false`, and apply. An `append_only`
   type cannot set it, so it has to drop `append_only` in the same step.
2. Apply the schema change.
3. Restore the type's protection settings, and apply.

If the schema change is applied while the table is still protected, the apply
fails at the table's destroy, after it has removed the import identity's grant
on that table, and the transfer job cannot load into the table. Every apply
that still carries the schema change fails the same way, including one that
also turns protection off. To recover, revert the schema change and apply
step 1, which restores the grant.

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
| ---- | ------- |
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.9 |
| <a name="requirement_google"></a> [google](#requirement\_google) | >= 8.7.0 |
| <a name="requirement_google-beta"></a> [google-beta](#requirement\_google-beta) | >= 8.7.0 |
| <a name="requirement_random"></a> [random](#requirement\_random) | >= 3.9.1 |

## Providers

| Name | Version |
| ---- | ------- |
| <a name="provider_google"></a> [google](#provider\_google) | >= 8.7.0 |
| <a name="provider_google-beta"></a> [google-beta](#provider\_google-beta) | >= 8.7.0 |
| <a name="provider_random"></a> [random](#provider\_random) | >= 3.9.1 |

## Modules

| Name | Source | Version |
| ---- | ------ | ------- |
| <a name="module_extra-triggers"></a> [extra-triggers](#module\_extra-triggers) | ../cloudevent-trigger | n/a |
| <a name="module_recorder-dashboard"></a> [recorder-dashboard](#module\_recorder-dashboard) | ../dashboard/cloudevent-receiver | n/a |
| <a name="module_this"></a> [this](#module\_this) | ../regional-go-service | n/a |
| <a name="module_triggers"></a> [triggers](#module\_triggers) | ../cloudevent-trigger | n/a |

## Resources

| Name | Type |
| ---- | ---- |
| [google-beta_google_project_service_identity.pubsub](https://registry.terraform.io/providers/hashicorp/google-beta/latest/docs/resources/google_project_service_identity) | resource |
| [google_bigquery_data_transfer_config.import-job](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/bigquery_data_transfer_config) | resource |
| [google_bigquery_dataset.this](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/bigquery_dataset) | resource |
| [google_bigquery_table.types](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/bigquery_table) | resource |
| [google_bigquery_table_iam_binding.import-writes-to-tables](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/bigquery_table_iam_binding) | resource |
| [google_monitoring_alert_policy.bq_dts](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/monitoring_alert_policy) | resource |
| [google_project_iam_custom_role.append-only-import](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/project_iam_custom_role) | resource |
| [google_pubsub_subscription.dead-letter-pull-sub](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/pubsub_subscription) | resource |
| [google_pubsub_subscription.this](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/pubsub_subscription) | resource |
| [google_pubsub_subscription_iam_binding.allow-pubsub-to-ack](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/pubsub_subscription_iam_binding) | resource |
| [google_pubsub_topic.dead-letter](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/pubsub_topic) | resource |
| [google_pubsub_topic_iam_binding.allow-pubsub-to-send-to-dead-letter](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/pubsub_topic_iam_binding) | resource |
| [google_service_account.import-identity](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/service_account) | resource |
| [google_service_account.recorder](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/service_account) | resource |
| [google_service_account_iam_binding.bq-dts-assumes-import-identity](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/service_account_iam_binding) | resource |
| [google_service_account_iam_binding.provisioner-acts-as-import-identity](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/service_account_iam_binding) | resource |
| [google_storage_bucket.recorder](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/storage_bucket) | resource |
| [google_storage_bucket_iam_binding.broker-writes-to-gcs-buckets](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/storage_bucket_iam_binding) | resource |
| [google_storage_bucket_iam_binding.import-reads-from-gcs-buckets](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/storage_bucket_iam_binding) | resource |
| [google_storage_bucket_iam_binding.recorder-writes-to-gcs-buckets](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/storage_bucket_iam_binding) | resource |
| [google_tags_location_tag_binding.bigquery_dataset](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/tags_location_tag_binding) | resource |
| [google_tags_location_tag_binding.bigquery_table](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/tags_location_tag_binding) | resource |
| [google_tags_location_tag_binding.recorder_bucket](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/tags_location_tag_binding) | resource |
| [google_tags_tag_binding.dead_letter_subscription](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/tags_tag_binding) | resource |
| [google_tags_tag_binding.dead_letter_topic](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/tags_tag_binding) | resource |
| [google_tags_tag_binding.subscription](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/tags_tag_binding) | resource |
| [random_id.suffix](https://registry.terraform.io/providers/hashicorp/random/latest/docs/resources/id) | resource |
| [random_id.trigger-suffix](https://registry.terraform.io/providers/hashicorp/random/latest/docs/resources/id) | resource |
| [random_string.suffix](https://registry.terraform.io/providers/hashicorp/random/latest/docs/resources/string) | resource |
| [google_project.project](https://registry.terraform.io/providers/hashicorp/google/latest/docs/data-sources/project) | data source |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| <a name="input_ack_deadline_seconds"></a> [ack\_deadline\_seconds](#input\_ack\_deadline\_seconds) | The number of seconds to acknowledge a message before it is redelivered. | `number` | `300` | no |
| <a name="input_broker"></a> [broker](#input\_broker) | A map from each of the input region names to the name of the Broker topic in that region. | `map(string)` | n/a | yes |
| <a name="input_cloud_storage_config_max_bytes"></a> [cloud\_storage\_config\_max\_bytes](#input\_cloud\_storage\_config\_max\_bytes) | The maximum bytes that can be written to a Cloud Storage file before a new file is created. Min 1 KB, max 10 GiB. | `number` | `1000000000` | no |
| <a name="input_cloud_storage_config_max_duration"></a> [cloud\_storage\_config\_max\_duration](#input\_cloud\_storage\_config\_max\_duration) | The maximum duration that can elapse before a new Cloud Storage file is created. Min 1 minute, max 10 minutes, default 5 minutes. | `number` | `300` | no |
| <a name="input_cpu_idle"></a> [cpu\_idle](#input\_cpu\_idle) | A map of region names to cpu\_idle settings. When true, CPU is throttled when no requests are being processed. | `map(bool)` | `{}` | no |
| <a name="input_deletion_protection"></a> [deletion\_protection](#input\_deletion\_protection) | Whether to enable deletion protection on data resources. | `bool` | `true` | no |
| <a name="input_drop_shared_types"></a> [drop\_shared\_types](#input\_drop\_shared\_types) | ce-types to NOT subscribe to on the shared `broker`. Use after a type has been routed to a dedicated topic (and recorded via extra\_brokers) to remove the now-idle shared-topic subscription, which otherwise keeps paying delivery fees on the residual firehose. Requires method = "trigger". | `set(string)` | `[]` | no |
| <a name="input_dts_alert_documentation"></a> [dts\_alert\_documentation](#input\_dts\_alert\_documentation) | Markdown documentation attached to every BQ DTS Success alert (e.g. what to check and a Logs Explorer link). Empty (default) attaches none. | `string` | `""` | no |
| <a name="input_enable_profiler"></a> [enable\_profiler](#input\_enable\_profiler) | Enable cloud profiler. | `bool` | `false` | no |
| <a name="input_extra_brokers"></a> [extra\_brokers](#input\_extra\_brokers) | Additional broker topics to also subscribe recorder triggers to, keyed by ce-type then region. Creates extra cloudevent-triggers (filtered to that type) on the given topics alongside the shared-broker triggers, so a type routed onto a dedicated topic keeps being recorded. Wire to the cloudevent-broker `dedicated` output. Requires method = "trigger". | `map(map(string))` | `{}` | no |
| <a name="input_flush_interval"></a> [flush\_interval](#input\_flush\_interval) | Flush interval for logrotate, as a duration string. | `string` | `""` | no |
| <a name="input_ignore_unknown_values"></a> [ignore\_unknown\_values](#input\_ignore\_unknown\_values) | Whether to ignore unknown values in the data, when transferring data to BigQuery. | `bool` | `false` | no |
| <a name="input_labels"></a> [labels](#input\_labels) | Labels to apply to the BigQuery and storage resources. | `map(string)` | `{}` | no |
| <a name="input_limits"></a> [limits](#input\_limits) | Resource limits for the regional go service. | <pre>object({<br/>    cpu    = string<br/>    memory = string<br/>  })</pre> | `null` | no |
| <a name="input_local_disk_mount"></a> [local\_disk\_mount](#input\_local\_disk\_mount) | Whether to use alpha local disk mount option. | `bool` | `false` | no |
| <a name="input_location"></a> [location](#input\_location) | The location to create the BigQuery dataset in, and in which to run the data transfer jobs from GCS. | `string` | `"US"` | no |
| <a name="input_max_delivery_attempts"></a> [max\_delivery\_attempts](#input\_max\_delivery\_attempts) | The maximum number of delivery attempts for any event. | `number` | `5` | no |
| <a name="input_maximum_backoff"></a> [maximum\_backoff](#input\_maximum\_backoff) | The maximum delay between consecutive deliveries of a given message. | `number` | `600` | no |
| <a name="input_method"></a> [method](#input\_method) | The method used to transfer events (e.g., trigger, gcs). | `string` | `"trigger"` | no |
| <a name="input_minimum_backoff"></a> [minimum\_backoff](#input\_minimum\_backoff) | The minimum delay between consecutive deliveries of a given message. | `number` | `10` | no |
| <a name="input_name"></a> [name](#input\_name) | n/a | `string` | n/a | yes |
| <a name="input_notification_channels"></a> [notification\_channels](#input\_notification\_channels) | List of notification channels to alert (for service-level issues). | `list(string)` | n/a | yes |
| <a name="input_observability_role"></a> [observability\_role](#input\_observability\_role) | Fully-qualified id of a single role (e.g. from the observability-role module) to grant the service account in place of the three built-in observability roles (monitoring.metricWriter, cloudtrace.agent, cloudprofiler.agent). Collapsing to one role keeps large projects under the 1,500-member IAM policy limit. | `string` | `null` | no |
| <a name="input_product"></a> [product](#input\_product) | Product label to apply to the service. | `string` | `""` | no |
| <a name="input_project_id"></a> [project\_id](#input\_project\_id) | n/a | `string` | n/a | yes |
| <a name="input_provisioner"></a> [provisioner](#input\_provisioner) | The identity as which this module will be applied (so it may be granted permission to 'act as' the DTS service account).  This should be in the form expected by an IAM subject (e.g. user:sally@example.com) | `string` | n/a | yes |
| <a name="input_regions"></a> [regions](#input\_regions) | A map from region names to a network and subnetwork.  A recorder service and cloud storage bucket (into which the service writes events) will be created in each region. | <pre>map(object({<br/>    network = string<br/>    subnet  = string<br/>  }))</pre> | n/a | yes |
| <a name="input_resource_manager_tags"></a> [resource\_manager\_tags](#input\_resource\_manager\_tags) | Resource Manager tags to bind to this module's taggable resources, as tagKeys/<id> => tagValues/<id>. A multi-region location requires tag\_bigquery = false. | `map(string)` | `{}` | no |
| <a name="input_retention-period"></a> [retention-period](#input\_retention-period) | The number of days to retain data in BigQuery. | `number` | n/a | yes |
| <a name="input_scaling"></a> [scaling](#input\_scaling) | The scaling configuration for the service. | <pre>object({<br/>    min_instances                    = optional(number, 0)<br/>    max_instances                    = optional(number, 100)<br/>    max_instance_request_concurrency = optional(number)<br/>  })</pre> | `{}` | no |
| <a name="input_service_account_id"></a> [service\_account\_id](#input\_service\_account\_id) | Optional account-id for the recorder's runtime service account. Defaults to var.name. Override only the SA name (e.g. to release the bare var.name account-id for another workload) without renaming the dataset, buckets, subscriptions, or service, which stay keyed on var.name. | `string` | `""` | no |
| <a name="input_service_name"></a> [service\_name](#input\_service\_name) | Optional name for the recorder's Cloud Run service (and the trigger delivery target + dashboard). Defaults to var.name. Override to rename the service without renaming the dataset, buckets, or subscriptions, which stay keyed on var.name. | `string` | `""` | no |
| <a name="input_split_triggers"></a> [split\_triggers](#input\_split\_triggers) | Opt-in flag to split into per-trigger dashboards. Helpful when hitting widget limits | `bool` | `false` | no |
| <a name="input_tag_bigquery"></a> [tag\_bigquery](#input\_tag\_bigquery) | Whether to bind resource\_manager\_tags to the BigQuery dataset and tables. Set to false to tag only the other resources, which is required when location is a multi-region. | `bool` | `true` | no |
| <a name="input_tag_triggers"></a> [tag\_triggers](#input\_tag\_triggers) | Whether to bind resource\_manager\_tags to each event type's subscription, dead-letter topic and dead-letter subscription, under either method. That is three bindings per type, region and tag. Every plan reads each binding back against the project's Resource Manager tags read quota. Set to false when the project's tags name the same owner, since these resources inherit them. | `bool` | `true` | no |
| <a name="input_team"></a> [team](#input\_team) | Team label to apply to resources (replaces deprecated 'squad'). | `string` | n/a | yes |
| <a name="input_types"></a> [types](#input\_types) | A map from cloudevent types to the BigQuery schema associated with them, as well as an alert threshold and a list of notification channels (for subscription-level issues). | <pre>map(object({<br/>    schema = string<br/>    // Per-type override for how many days of partitions the BigQuery table<br/>    // keeps. When null (the default), the module-wide var.retention-period<br/>    // applies. 0 means the partitions never expire: the table is created<br/>    // with no partition expiration. Two caveats follow from how the google<br/>    // provider models expiration_ms (Optional+Computed): a table that<br/>    // already carries an expiration keeps it until an operator clears it<br/>    // once (bq update --time_partitioning_expiration -1 <table>, or ALTER<br/>    // TABLE ... SET OPTIONS (partition_expiration_days = NULL)), and a table<br/>    // created new in a dataset whose default_partition_expiration_ms is set<br/>    // (this module sets it from var.retention-period) inherits that default<br/>    // at creation and needs the same one-time clear.<br/>    retention_period_days = optional(number, null)<br/>    alert_threshold       = optional(number, 50000)<br/>    notification_channels = optional(list(string), [])<br/>    // Markdown documentation for this type's unacked-messages alert. Empty<br/>    // (the default) attaches none.<br/>    alert_documentation = optional(string, "")<br/>    // Per-type overrides for this type's BQ DTS Success alert. When null<br/>    // (the default), var.notification_channels and var.dts_alert_documentation<br/>    // apply.<br/>    dts_notification_channels = optional(list(string), null)<br/>    dts_alert_documentation   = optional(string, null)<br/>    partition_field           = optional(string)<br/>    clustering                = optional(list(string), null)<br/>    // Per-type override for the BigQuery table's deletion_protection<br/>    // terraform attribute. When null (the default), the module-wide<br/>    // var.deletion_protection applies. Intended for tables whose shapes<br/>    // aren't fully defined yet — event types that may still be renamed,<br/>    // re-partitioned, or removed — so iterating on the schema doesn't<br/>    // require the schema-deletion playbook dance.<br/>    deletion_protection = optional(bool, null)<br/>    // Swaps the import identity's roles/bigquery.admin for a role with only<br/>    // bigquery.tables.get and bigquery.tables.updateData, and forces deletion<br/>    // protection. The import identity can no longer drop the table or change<br/>    // its schema, expiration or IAM, but updateData still lets a job run as<br/>    // it truncate or DML-delete rows. Principals with BigQuery roles on the<br/>    // project or dataset can still delete rows.<br/>    // The role exists while any type sets append_only. Re-adding one within<br/>    // 7 days of removing the last undeletes it; 7 to 37 days after, the role<br/>    // ID is still reserved and creating it fails.<br/>    append_only = optional(bool, false)<br/>  }))</pre> | n/a | yes |

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_dataset_id"></a> [dataset\_id](#output\_dataset\_id) | n/a |
| <a name="output_table_ids"></a> [table\_ids](#output\_table\_ids) | n/a |
<!-- END_TF_DOCS -->
